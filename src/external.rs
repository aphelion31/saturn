//! External integrations: Unsplash, AI Assistant (LLM), Issue Exports, Analytics Export, User Activity Export.
//! Mirrors Plane's external views, exporter views, and analytic export bgtask.
use std::collections::HashMap;

use axum::{
    Json, Router,
    body::Body,
    extract::{Path, Query, State},
    http::{HeaderValue, StatusCode, header},
    response::{IntoResponse, Response},
    routing::{get, post},
};
use chrono::NaiveDate;
use serde_json::{Value, json};
use uuid::Uuid;

use crate::common::*;

pub fn routes() -> Router<AppState> {
    Router::new()
        // 1. Unsplash proxy
        .route("/api/unsplash/", get(unsplash_proxy))
        // 2. AI assistant
        .route("/api/workspaces/{slug}/ai-assistant/", post(workspace_ai_assistant))
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/ai-assistant/",
            post(project_ai_assistant),
        )
        // 3. Issue exports
        .route(
            "/api/workspaces/{slug}/export-issues/",
            get(list_exporters).post(create_export),
        )
        .route(
            "/api/workspaces/{slug}/export-issues/{token}/download/",
            get(download_export),
        )
        // 4. Export analytics
        .route("/api/workspaces/{slug}/export-analytics/", post(export_analytics))
        // 5. User activity CSV export
        .route(
            "/api/workspaces/{slug}/user-activity/{user_id}/export/",
            get(user_activity_export_get).post(user_activity_export_post),
        )
}

type Q = HashMap<String, String>;

// ============================================================================
// 1. Unsplash Proxy
// ============================================================================

fn unsplash_http() -> &'static reqwest::Client {
    static CLIENT: std::sync::OnceLock<reqwest::Client> = std::sync::OnceLock::new();
    CLIENT.get_or_init(|| {
        reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .timeout(std::time::Duration::from_secs(10))
            .connect_timeout(std::time::Duration::from_secs(10))
            .user_agent("saturn")
            .build()
            .expect("unsplash http client")
    })
}

fn unsplash_request_parts<'a>(
    query: &'a str,
    page: &'a str,
    per_page: &'a str,
) -> (&'static str, Vec<(&'static str, &'a str)>) {
    let mut params = vec![("page", page), ("per_page", per_page)];
    let url = if !query.is_empty() {
        params.push(("query", query));
        "https://api.unsplash.com/search/photos/"
    } else {
        "https://api.unsplash.com/photos/"
    };
    (url, params)
}

async fn unsplash_proxy(State(st): State<AppState>, _user: CurrentUser, Query(q): Query<Q>) -> ApiResult<Response> {
    let key = crate::outbound::config(&st, "UNSPLASH_ACCESS_KEY", "").await;
    if key.is_empty() {
        return Ok(Json(json!([])).into_response());
    }

    let query = q.get("query").map(String::as_str).unwrap_or("");
    let page = q.get("page").map(String::as_str).unwrap_or("1");
    let per_page = q.get("per_page").map(String::as_str).unwrap_or("20");
    let (url, params) = unsplash_request_parts(query, page, per_page);

    // Key goes in the Authorization header (Unsplash accepts `Client-ID`), never in a URL that could be logged.
    let resp = match unsplash_http()
        .get(url)
        .query(&params)
        .header(header::AUTHORIZATION, format!("Client-ID {key}"))
        .header("Content-Type", "application/json")
        .send()
        .await
    {
        Ok(r) => r,
        Err(e) => {
            tracing::warn!("unsplash request failed: {}", e.without_url());
            return Ok((
                StatusCode::BAD_GATEWAY,
                Json(json!({"error": "Could not reach Unsplash"})),
            )
                .into_response());
        }
    };

    let status = StatusCode::from_u16(resp.status().as_u16()).unwrap_or(StatusCode::OK);
    let Ok(bytes) = resp.bytes().await else {
        return Ok((
            StatusCode::BAD_GATEWAY,
            Json(json!({"error": "Could not reach Unsplash"})),
        )
            .into_response());
    };
    let Ok(val) = serde_json::from_slice::<Value>(&bytes) else {
        return Ok((
            StatusCode::BAD_GATEWAY,
            Json(json!({"error": "Could not reach Unsplash"})),
        )
            .into_response());
    };

    Ok((status, Json(val)).into_response())
}

// Simple percent-encoding helper without external dependency
mod urlencoding {
    pub fn encode(s: &str) -> String {
        url::form_urlencoded::byte_serialize(s.as_bytes()).collect()
    }
}

// ============================================================================
// 2. AI Assistant (LLM)
// ============================================================================

struct LlmConfig {
    api_key: String,
    provider: String,
    model: String,
}

async fn get_llm_config(st: &AppState) -> Option<LlmConfig> {
    let api_key = crate::outbound::config(st, "LLM_API_KEY", "").await;
    if api_key.is_empty() {
        return None;
    }
    let provider = crate::outbound::config(st, "LLM_PROVIDER", "openai")
        .await
        .to_lowercase();
    let model = crate::outbound::config(st, "LLM_MODEL", "").await;

    let default_model = match provider.as_str() {
        "openai" => "gpt-4o-mini",
        "anthropic" => "claude-3-sonnet-20240229",
        "gemini" => "gemini-pro",
        _ => return None,
    };

    let resolved_model = if model.is_empty() {
        default_model.to_string()
    } else {
        model
    };

    Some(LlmConfig {
        api_key,
        provider,
        model: resolved_model,
    })
}

async fn call_llm(cfg: &LlmConfig, task: &str, prompt: &str) -> Result<String, String> {
    let final_text = if prompt.is_empty() {
        task.to_string()
    } else {
        format!("{task}\n{prompt}")
    };

    let client = crate::outbound::http();

    match cfg.provider.as_str() {
        "openai" => {
            let body = json!({
                "model": cfg.model,
                "messages": [
                    {"role": "user", "content": final_text}
                ]
            });
            let res = client
                .post("https://api.openai.com/v1/chat/completions")
                .bearer_auth(&cfg.api_key)
                .json(&body)
                .send()
                .await
                .map_err(|e| e.to_string())?;

            if !res.status().is_success() {
                let err_text = res.text().await.unwrap_or_default();
                return Err(format!("OpenAI error: {err_text}"));
            }
            let data: Value = res.json().await.map_err(|e| e.to_string())?;
            let content = data["choices"][0]["message"]["content"]
                .as_str()
                .unwrap_or("")
                .to_string();
            Ok(content)
        }
        "anthropic" => {
            let body = json!({
                "model": cfg.model,
                "max_tokens": 4096,
                "messages": [
                    {"role": "user", "content": final_text}
                ]
            });
            let res = client
                .post("https://api.anthropic.com/v1/messages")
                .header("x-api-key", &cfg.api_key)
                .header("anthropic-version", "2023-06-01")
                .header("content-type", "application/json")
                .json(&body)
                .send()
                .await
                .map_err(|e| e.to_string())?;

            if !res.status().is_success() {
                let err_text = res.text().await.unwrap_or_default();
                return Err(format!("Anthropic error: {err_text}"));
            }
            let data: Value = res.json().await.map_err(|e| e.to_string())?;
            let content = data["content"][0]["text"].as_str().unwrap_or("").to_string();
            Ok(content)
        }
        "gemini" => {
            let model = cfg.model.strip_prefix("gemini/").unwrap_or(&cfg.model);
            let url = format!(
                "https://generativelanguage.googleapis.com/v1beta/models/{}:generateContent",
                urlencoding::encode(model),
            );
            let body = json!({
                "contents": [
                    {
                        "parts": [
                            {"text": final_text}
                        ]
                    }
                ]
            });
            let res = client
                .post(&url)
                .header("x-goog-api-key", &cfg.api_key)
                .header("content-type", "application/json")
                .json(&body)
                .send()
                .await
                .map_err(|e| e.to_string())?;

            if !res.status().is_success() {
                let err_text = res.text().await.unwrap_or_default();
                return Err(format!("Gemini error: {err_text}"));
            }
            let data: Value = res.json().await.map_err(|e| e.to_string())?;
            let content = data["candidates"][0]["content"]["parts"][0]["text"]
                .as_str()
                .unwrap_or("")
                .to_string();
            Ok(content)
        }
        _ => Err("Unsupported LLM provider".to_string()),
    }
}

async fn workspace_ai_assistant(
    State(st): State<AppState>,
    user: CurrentUser,
    Path(slug): Path<String>,
    Json(body): Json<Value>,
) -> ApiResult {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    ws.require(&[ADMIN, MEMBER])?;

    let cfg = match get_llm_config(&st).await {
        Some(c) => c,
        None => return Err(ApiError::bad("LLM provider API key and model are required")),
    };

    let task = body
        .get("task")
        .and_then(Value::as_str)
        .filter(|t| !t.trim().is_empty())
        .ok_or_else(|| ApiError::bad("Task is required"))?;
    let prompt = body.get("prompt").and_then(Value::as_str).unwrap_or("");

    match call_llm(&cfg, task, prompt).await {
        Ok(text) => Ok(Json(json!({
            "response": text,
            "response_html": text.replace('\n', "<br/>"),
        }))),
        Err(e) => {
            tracing::error!("LLM generation failed: {e}");
            Err(ApiError(
                StatusCode::INTERNAL_SERVER_ERROR,
                json!({"error": "An internal error has occurred."}),
            ))
        }
    }
}

async fn project_ai_assistant(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id)): Path<(String, Uuid)>,
    Json(body): Json<Value>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER])?;

    let cfg = match get_llm_config(&st).await {
        Some(c) => c,
        None => return Err(ApiError::bad("LLM provider API key and model are required")),
    };

    let task = body
        .get("task")
        .and_then(Value::as_str)
        .filter(|t| !t.trim().is_empty())
        .ok_or_else(|| ApiError::bad("Task is required"))?;
    let prompt = body.get("prompt").and_then(Value::as_str).unwrap_or("");

    let (project_detail, workspace_detail): (Value, Value) = sqlx::query_as(
        "SELECT
            jsonb_build_object(
                'id', p.id,
                'identifier', p.identifier,
                'name', p.name,
                'cover_image', p.cover_image,
                'cover_image_url', p.cover_image,
                'logo_props', p.logo_props,
                'description', p.description
            ),
            jsonb_build_object(
                'name', w.name,
                'slug', w.slug,
                'id', w.id,
                'logo_url', NULLIF(w.logo, '')
            )
         FROM projects p
         JOIN workspaces w ON w.id = p.workspace_id
         WHERE p.id = $1 AND p.workspace_id = $2",
    )
    .bind(project_id)
    .bind(p.workspace_id())
    .fetch_one(&st.db)
    .await?;

    match call_llm(&cfg, task, prompt).await {
        Ok(text) => Ok(Json(json!({
            "response": text,
            "response_html": text.replace('\n', "<br/>"),
            "project_detail": project_detail,
            "workspace_detail": workspace_detail,
        }))),
        Err(e) => {
            tracing::error!("LLM generation failed: {e}");
            Err(ApiError(
                StatusCode::INTERNAL_SERVER_ERROR,
                json!({"error": "An internal error has occurred."}),
            ))
        }
    }
}

// ============================================================================
// 3. Issue Exports
// ============================================================================

const EXPORTER_JSON: &str = "jsonb_build_object(
    'id', e.id,
    'created_at', e.created_at,
    'updated_at', e.updated_at,
    'project', e.project,
    'provider', e.provider,
    'status', e.status,
    'url', e.url,
    'token', e.token,
    'created_by', e.created_by_id,
    'updated_by', e.updated_by_id,
    'initiated_by', e.initiated_by_id,
    'initiated_by_detail', (SELECT jsonb_build_object('id', u.id, 'first_name', u.first_name, 'last_name', u.last_name,
        'avatar', u.avatar, 'avatar_url', CASE WHEN u.avatar_asset_id IS NOT NULL THEN '/api/assets/v2/static/' || u.avatar_asset_id || '/'
                                               ELSE NULLIF(u.avatar, '') END,
        'is_bot', u.is_bot, 'display_name', u.display_name) FROM users u WHERE u.id = e.initiated_by_id)
)";

fn page_of_cursor(cursor: Option<&String>) -> i64 {
    cursor
        .and_then(|c| c.split(':').nth(1))
        .and_then(|p| p.parse::<i64>().ok())
        .unwrap_or(0)
        .max(0)
}

async fn list_exporters(
    State(st): State<AppState>,
    user: CurrentUser,
    Path(slug): Path<String>,
    Query(q): Query<Q>,
) -> ApiResult {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    ws.require(&[ADMIN, MEMBER])?;

    let per_page = match q.get("per_page").and_then(|v| v.parse::<i64>().ok()) {
        Some(p) => p.clamp(1, 100),
        None => return Err(ApiError::bad("per_page and cursor are required")),
    };
    if !q.contains_key("cursor") {
        return Err(ApiError::bad("per_page and cursor are required"));
    }
    let page = page_of_cursor(q.get("cursor"));

    let total: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM exporters e
         WHERE e.workspace_id = $1 AND e.type = 'issue_exports' AND e.initiated_by_id = $2
           AND e.deleted_at IS NULL",
    )
    .bind(ws.workspace_id)
    .bind(user.id)
    .fetch_one(&st.db)
    .await?;

    let mut rows: Vec<Value> = sqlx::query_scalar(&format!(
        "SELECT {EXPORTER_JSON} FROM exporters e
         WHERE e.workspace_id = $1 AND e.type = 'issue_exports' AND e.initiated_by_id = $2
           AND e.deleted_at IS NULL
         ORDER BY e.created_at DESC
         LIMIT $3 OFFSET $4"
    ))
    .bind(ws.workspace_id)
    .bind(user.id)
    .bind(per_page + 1)
    .bind(page * per_page)
    .fetch_all(&st.db)
    .await?;

    let has_next = rows.len() as i64 > per_page;
    rows.truncate(per_page as usize);

    Ok(Json(json!({
        "next_cursor": format!("{per_page}:{}:0", page + 1),
        "prev_cursor": format!("{per_page}:{}:1", (page - 1).max(0)),
        "next_page_results": has_next,
        "prev_page_results": page > 0,
        "count": rows.len(),
        "total_pages": (total + per_page - 1) / per_page,
        "total_results": total,
        "extra_stats": null,
        "results": rows,
    })))
}

async fn create_export(
    State(st): State<AppState>,
    user: CurrentUser,
    Path(slug): Path<String>,
    Json(body): Json<Value>,
) -> ApiResult {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    ws.require(&[ADMIN, MEMBER])?;

    let provider = body.get("provider").and_then(Value::as_str).unwrap_or("");
    if !["csv", "xlsx", "json"].contains(&provider) {
        return Err(ApiError::bad(format!("Provider '{provider}' not found.")));
    }

    // Selected project ids from body, or all active non-archived projects user has access to
    let mut project_ids: Vec<Uuid> = Vec::new();
    if let Some(arr) = body.get("project").and_then(Value::as_array) {
        for v in arr {
            if let Some(s) = v.as_str()
                && let Ok(u) = Uuid::parse_str(s)
            {
                project_ids.push(u);
            }
        }
    }

    if project_ids.is_empty() {
        project_ids = sqlx::query_scalar(
            "SELECT p.id FROM projects p
             JOIN project_members pm ON pm.project_id = p.id
             WHERE p.workspace_id = $1 AND pm.member_id = $2 AND pm.is_active
               AND pm.deleted_at IS NULL AND p.deleted_at IS NULL AND p.archived_at IS NULL",
        )
        .bind(ws.workspace_id)
        .bind(user.id)
        .fetch_all(&st.db)
        .await?;
    }

    let token = Uuid::new_v4().simple().to_string();
    let exporter_id = Uuid::new_v4();

    sqlx::query(
        "INSERT INTO exporters (
            id, created_at, updated_at, workspace_id, initiated_by_id, created_by_id, updated_by_id,
            project, provider, status, reason, key, token, type, filters, rich_filters
         ) VALUES ($1, now(), now(), $2, $3, $3, $3, $4, $5, 'queued', '', '', $6, 'issue_exports', null, '{}')",
    )
    .bind(exporter_id)
    .bind(ws.workspace_id)
    .bind(user.id)
    .bind(&project_ids)
    .bind(provider)
    .bind(&token)
    .execute(&st.db)
    .await?;

    // Background task to perform export
    let st_bg = st.clone();
    let slug_bg = slug.clone();
    let provider_bg = provider.to_string();
    let token_bg = token.clone();
    let ws_id = ws.workspace_id;
    let user_id = user.id;

    tokio::spawn(async move {
        run_issue_export_bg(
            st_bg,
            exporter_id,
            ws_id,
            slug_bg,
            user_id,
            project_ids,
            provider_bg,
            token_bg,
        )
        .await;
    });

    Ok(Json(json!({
        "message": "Once the export is ready you will be able to download it"
    })))
}

#[expect(clippy::too_many_arguments)]
async fn run_issue_export_bg(
    st: AppState,
    exporter_id: Uuid,
    ws_id: Uuid,
    slug: String,
    user_id: Uuid,
    project_ids: Vec<Uuid>,
    provider: String,
    token: String,
) {
    let _ = sqlx::query("UPDATE exporters SET status = 'processing', updated_at = now() WHERE id = $1")
        .bind(exporter_id)
        .execute(&st.db)
        .await;

    let is_json = provider == "json";
    let is_xlsx = provider == "xlsx";
    let ext = if is_json {
        "json"
    } else if is_xlsx {
        "xlsx"
    } else {
        "csv"
    };
    let filename = format!("export-{slug}-{token}.{ext}");
    let key = format!("exports/{token}/{filename}");

    // Fetch issues visible to user
    let issues_query = "
        SELECT
            p.name AS project_name,
            p.identifier AS project_identifier,
            COALESCE(parent_p.identifier || '-' || parent_i.sequence_id::text, '') AS parent_identifier,
            p.identifier || '-' || i.sequence_id::text AS identifier,
            i.sequence_id,
            i.name AS issue_name,
            COALESCE(s.name, '') AS state_name,
            COALESCE(i.priority, 'none') AS priority,
            COALESCE((
                SELECT string_agg(u.first_name || ' ' || u.last_name, ', ')
                FROM issue_assignees ia
                JOIN users u ON u.id = ia.assignee_id
                WHERE ia.issue_id = i.id AND ia.deleted_at IS NULL AND u.is_active
            ), '') AS assignees,
            COALESCE((
                SELECT string_agg(u.first_name || ' ' || u.last_name, ', ')
                FROM issue_subscribers isub
                JOIN users u ON u.id = isub.subscriber_id
                WHERE isub.issue_id = i.id AND isub.deleted_at IS NULL AND u.is_active
            ), '') AS subscribers,
            COALESCE(cb.first_name || ' ' || cb.last_name, '') AS created_by_name,
            COALESCE(i.start_date::text, '') AS start_date,
            COALESCE(i.target_date::text, '') AS target_date,
            COALESCE(to_char(i.completed_at, 'YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"'), '') AS completed_at,
            to_char(i.created_at, 'YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"') AS created_at,
            to_char(i.updated_at, 'YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"') AS updated_at,
            COALESCE(i.archived_at::text, '') AS archived_at,
            COALESCE(ep.value::text, '') AS estimate,
            COALESCE((
                SELECT string_agg(l.name, ', ')
                FROM issue_labels il
                JOIN labels l ON l.id = il.label_id
                WHERE il.issue_id = i.id AND il.deleted_at IS NULL AND l.deleted_at IS NULL
            ), '') AS labels,
            COALESCE((
                SELECT string_agg(c.name, ', ')
                FROM cycle_issues ic
                JOIN cycles c ON c.id = ic.cycle_id
                WHERE ic.issue_id = i.id AND ic.deleted_at IS NULL AND c.deleted_at IS NULL
            ), '') AS cycles,
            COALESCE((
                SELECT string_agg(m.name, ', ')
                FROM module_issues mi
                JOIN modules m ON m.id = mi.module_id
                WHERE mi.issue_id = i.id AND mi.deleted_at IS NULL AND m.deleted_at IS NULL
            ), '') AS modules,
            COALESCE((SELECT count(*)::text FROM issue_links ilnk WHERE ilnk.issue_id = i.id), '0') AS link_count,
            COALESCE((SELECT count(*)::text FROM issue_attachments iatt WHERE iatt.issue_id = i.id), '0') AS attachment_count,
            i.is_draft
        FROM issues i
        JOIN projects p ON p.id = i.project_id
        LEFT JOIN states s ON s.id = i.state_id
        LEFT JOIN users cb ON cb.id = i.created_by_id
        LEFT JOIN estimate_points ep ON ep.id = i.estimate_point_id
        LEFT JOIN issues parent_i ON parent_i.id = i.parent_id
        LEFT JOIN projects parent_p ON parent_p.id = parent_i.project_id
        WHERE i.workspace_id = $1
          AND i.project_id = ANY($2)
          AND i.deleted_at IS NULL
          AND p.deleted_at IS NULL
          AND p.archived_at IS NULL
          AND EXISTS (
              SELECT 1 FROM project_members pm
              WHERE pm.project_id = i.project_id AND pm.member_id = $3
                AND pm.is_active AND pm.deleted_at IS NULL
                AND (pm.role > 5 OR p.guest_view_all_features OR i.created_by_id = $3)
          )
        ORDER BY i.created_at DESC";

    #[derive(sqlx::FromRow)]
    struct IssueRow {
        project_name: String,
        project_identifier: String,
        parent_identifier: String,
        identifier: String,
        sequence_id: i32,
        issue_name: String,
        state_name: String,
        priority: String,
        assignees: String,
        subscribers: String,
        created_by_name: String,
        start_date: String,
        target_date: String,
        completed_at: String,
        created_at: String,
        updated_at: String,
        archived_at: String,
        estimate: String,
        labels: String,
        cycles: String,
        modules: String,
        link_count: String,
        attachment_count: String,
        is_draft: bool,
    }

    let rows: Result<Vec<IssueRow>, _> = sqlx::query_as(issues_query)
        .bind(ws_id)
        .bind(&project_ids)
        .bind(user_id)
        .fetch_all(&st.db)
        .await;

    let rows = match rows {
        Ok(r) => r,
        Err(e) => {
            tracing::error!("Failed to fetch issues for export: {e}");
            let _ =
                sqlx::query("UPDATE exporters SET status = 'failed', reason = $1, updated_at = now() WHERE id = $2")
                    .bind(e.to_string())
                    .bind(exporter_id)
                    .execute(&st.db)
                    .await;
            return;
        }
    };

    let content_bytes: Vec<u8> = if is_json {
        let json_items: Vec<Value> = rows
            .into_iter()
            .map(|r| {
                json!({
                    "project_name": r.project_name,
                    "project_identifier": r.project_identifier,
                    "parent": r.parent_identifier,
                    "identifier": r.identifier,
                    "sequence_id": r.sequence_id,
                    "name": r.issue_name,
                    "state_name": r.state_name,
                    "priority": r.priority,
                    "assignees": r.assignees.split(", ").filter(|s| !s.is_empty()).collect::<Vec<_>>(),
                    "subscribers": r.subscribers.split(", ").filter(|s| !s.is_empty()).collect::<Vec<_>>(),
                    "created_by_name": r.created_by_name,
                    "start_date": r.start_date,
                    "target_date": r.target_date,
                    "completed_at": r.completed_at,
                    "created_at": r.created_at,
                    "updated_at": r.updated_at,
                    "archived_at": r.archived_at,
                    "estimate": r.estimate,
                    "labels": r.labels.split(", ").filter(|s| !s.is_empty()).collect::<Vec<_>>(),
                    "cycles": r.cycles.split(", ").filter(|s| !s.is_empty()).collect::<Vec<_>>(),
                    "modules": r.modules.split(", ").filter(|s| !s.is_empty()).collect::<Vec<_>>(),
                    "link_count": r.link_count,
                    "attachment_count": r.attachment_count,
                    "is_draft": r.is_draft,
                })
            })
            .collect();
        serde_json::to_vec_pretty(&json_items).unwrap_or_default()
    } else {
        let headers = [
            "Project Name",
            "Project Identifier",
            "Parent",
            "Identifier",
            "Sequence ID",
            "Name",
            "State",
            "Priority",
            "Assignees",
            "Subscribers",
            "Created By",
            "Start Date",
            "Target Date",
            "Completed At",
            "Created At",
            "Updated At",
            "Archived At",
            "Estimate",
            "Labels",
            "Cycles",
            "Modules",
            "Link Count",
            "Attachment Count",
            "Is Draft",
        ];
        let table_rows: Vec<[String; 24]> = rows
            .into_iter()
            .map(|r| {
                [
                    r.project_name,
                    r.project_identifier,
                    r.parent_identifier,
                    r.identifier,
                    r.sequence_id.to_string(),
                    r.issue_name,
                    r.state_name,
                    r.priority,
                    r.assignees,
                    r.subscribers,
                    r.created_by_name,
                    r.start_date,
                    r.target_date,
                    r.completed_at,
                    r.created_at,
                    r.updated_at,
                    r.archived_at,
                    r.estimate,
                    r.labels,
                    r.cycles,
                    r.modules,
                    r.link_count,
                    r.attachment_count,
                    r.is_draft.to_string(),
                ]
            })
            .collect();
        if is_xlsx {
            match build_xlsx_bytes(&headers, &table_rows) {
                Ok(bytes) => bytes,
                Err(e) => {
                    tracing::error!("Failed to build xlsx workbook: {e}");
                    let _ = sqlx::query(
                        "UPDATE exporters SET status = 'failed', reason = $1, updated_at = now() WHERE id = $2",
                    )
                    .bind(e.to_string())
                    .bind(exporter_id)
                    .execute(&st.db)
                    .await;
                    return;
                }
            }
        } else {
            let mut csv = String::new();
            append_csv_line(&mut csv, headers.iter().map(|s| s.to_string()));
            for line in table_rows {
                append_csv_line(&mut csv, line);
            }
            csv.into_bytes()
        }
    };

    // Save to STORAGE_DIR
    let export_dir = st.cfg.storage_dir.join("exports").join(&token);
    if let Err(e) = tokio::fs::create_dir_all(&export_dir).await {
        tracing::error!("Failed to create export dir: {e}");
        let _ = sqlx::query("UPDATE exporters SET status = 'failed', reason = $1, updated_at = now() WHERE id = $2")
            .bind(e.to_string())
            .bind(exporter_id)
            .execute(&st.db)
            .await;
        return;
    }

    let file_path = export_dir.join(&filename);
    if let Err(e) = tokio::fs::write(&file_path, &content_bytes).await {
        tracing::error!("Failed to write export file: {e}");
        let _ = sqlx::query("UPDATE exporters SET status = 'failed', reason = $1, updated_at = now() WHERE id = $2")
            .bind(e.to_string())
            .bind(exporter_id)
            .execute(&st.db)
            .await;
        return;
    }

    let download_url = format!(
        "{}/api/workspaces/{slug}/export-issues/{token}/download/",
        st.cfg.web_url
    );
    let _ =
        sqlx::query("UPDATE exporters SET status = 'completed', url = $1, key = $2, updated_at = now() WHERE id = $3")
            .bind(&download_url)
            .bind(&key)
            .bind(exporter_id)
            .execute(&st.db)
            .await;
}

async fn download_export(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, token)): Path<(String, String)>,
) -> ApiResult<Response> {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    ws.require(&[ADMIN, MEMBER])?;

    // Find exporter row
    let row: Option<(String, String, String)> = sqlx::query_as(
        "SELECT status, provider, key FROM exporters
         WHERE workspace_id = $1 AND token = $2 AND deleted_at IS NULL",
    )
    .bind(ws.workspace_id)
    .bind(&token)
    .fetch_optional(&st.db)
    .await?;

    let (status, provider, key) = row.ok_or_else(ApiError::not_found)?;
    if status != "completed" {
        return Err(ApiError::bad("Export is not ready for download"));
    }

    let disk_file = st.cfg.storage_dir.join(&key);
    let bytes = tokio::fs::read(&disk_file).await.map_err(|_| ApiError::not_found())?;

    let content_type = if provider == "json" {
        "application/json"
    } else if provider == "xlsx" {
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    } else {
        "text/csv; charset=utf-8"
    };

    let filename = disk_file.file_name().and_then(|n| n.to_str()).unwrap_or("export.csv");

    let mut res = Body::from(bytes).into_response();
    let h = res.headers_mut();
    h.insert(header::CONTENT_TYPE, HeaderValue::from_str(content_type).unwrap());
    let disp = format!("attachment; filename=\"{filename}\"");
    if let Ok(v) = HeaderValue::from_str(&disp) {
        h.insert(header::CONTENT_DISPOSITION, v);
    }
    Ok(res)
}

fn sanitize_spreadsheet_cell(val: &str) -> String {
    if val.starts_with(['=', '+', '-', '@', '\t', '\r']) {
        format!("'{val}")
    } else {
        val.to_string()
    }
}

fn build_xlsx_bytes<const N: usize>(
    headers: &[&str; N],
    rows: &[[String; N]],
) -> Result<Vec<u8>, rust_xlsxwriter::XlsxError> {
    let mut wb = rust_xlsxwriter::Workbook::new();
    let ws = wb.add_worksheet();
    for (col, h) in headers.iter().enumerate() {
        ws.write_string(0, col as u16, sanitize_spreadsheet_cell(h))?;
    }
    for (r_idx, row) in rows.iter().enumerate() {
        for (col, val) in row.iter().enumerate() {
            ws.write_string((r_idx + 1) as u32, col as u16, sanitize_spreadsheet_cell(val))?;
        }
    }
    wb.save_to_buffer()
}

fn append_csv_line(out: &mut String, fields: impl IntoIterator<Item = String>) {
    let mut first = true;
    for f in fields {
        if !first {
            out.push(',');
        }
        first = false;
        out.push('"');
        for c in f.chars() {
            if c == '"' {
                out.push('"');
                out.push('"');
            } else {
                out.push(c);
            }
        }
        out.push('"');
    }
    out.push('\r');
    out.push('\n');
}

// ============================================================================
// 4. Export Analytics
// ============================================================================

const VALID_ANALYTICS_FIELDS: &[&str] = &[
    "state_id",
    "state__group",
    "labels__id",
    "assignees__id",
    "estimate_point__value",
    "issue_cycle__cycle_id",
    "issue_module__module_id",
    "priority",
    "start_date",
    "target_date",
    "created_at",
    "completed_at",
];

const VALID_YAXIS: &[&str] = &["issue_count", "estimate"];

async fn export_analytics(
    State(st): State<AppState>,
    user: CurrentUser,
    Path(slug): Path<String>,
    Json(body): Json<Value>,
) -> ApiResult {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    ws.require(&[ADMIN, MEMBER])?;

    let x_axis = body.get("x_axis").and_then(Value::as_str).unwrap_or("");
    let y_axis = body.get("y_axis").and_then(Value::as_str).unwrap_or("");
    let segment = body.get("segment").and_then(Value::as_str);

    if !VALID_ANALYTICS_FIELDS.contains(&x_axis) || !VALID_YAXIS.contains(&y_axis) {
        return Err(ApiError::bad_body(json!({
            "error": "x-axis and y-axis dimensions are required and the values should be valid"
        })));
    }

    if let Some(seg) = segment
        && (!VALID_ANALYTICS_FIELDS.contains(&seg) || seg == x_axis)
    {
        return Err(ApiError::bad_body(json!({
            "error": "Both segment and x axis cannot be same and segment should be valid"
        })));
    }

    let mut filters = HashMap::new();
    if let Value::Object(map) = &body {
        for (k, v) in map {
            if !matches!(k.as_str(), "x_axis" | "y_axis" | "segment")
                && let Some(s) = v.as_str()
            {
                filters.insert(k.clone(), s.to_string());
            }
        }
    }

    // Build CSV export content in background and send email
    let st_bg = st.clone();
    let email = user.email.clone();
    let slug_bg = slug.clone();
    let x_axis_s = x_axis.to_string();
    let y_axis_s = y_axis.to_string();
    let segment_s = segment.map(ToString::to_string);
    let ws_id = ws.workspace_id;
    let user_id = user.id;

    tokio::spawn(async move {
        run_analytics_export_bg(
            st_bg, ws_id, slug_bg, email, user_id, x_axis_s, y_axis_s, segment_s, filters,
        )
        .await;
    });

    Ok(Json(json!({
        "message": format!("Once the export is ready it will be emailed to you at {}", user.email)
    })))
}

fn analytics_row_label(key: &str) -> &str {
    match key {
        "state_id" => "State",
        "state__group" => "State Group",
        "labels__id" => "Labels",
        "assignees__id" => "Assignees",
        "estimate_point__value" => "Estimate Point",
        "issue_cycle__cycle_id" => "Cycle",
        "issue_module__module_id" => "Module",
        "priority" => "Priority",
        "start_date" => "Start Date",
        "target_date" => "Target Date",
        "created_at" => "Created Date",
        "completed_at" => "Completed Date",
        "issue_count" => "Work Item Count",
        "estimate" => "Estimate",
        other => other,
    }
}

fn resolve_analytics_dimension_name(field: &str, raw: &str, extras: &Value) -> String {
    let find_in = |detail_key: &str, id_key: &str| -> Option<&serde_json::Map<String, Value>> {
        extras
            .get(detail_key)
            .and_then(Value::as_array)?
            .iter()
            .filter_map(Value::as_object)
            .find(|m| m.get(id_key).and_then(Value::as_str) == Some(raw))
    };
    match field {
        "assignees__id" => find_in("assignee_details", "assignees__id")
            .map(|m| {
                format!(
                    "{} {}",
                    m.get("assignees__first_name").and_then(Value::as_str).unwrap_or(""),
                    m.get("assignees__last_name").and_then(Value::as_str).unwrap_or("")
                )
                .trim()
                .to_string()
            })
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| raw.to_string()),
        "labels__id" => find_in("label_details", "labels__id")
            .and_then(|m| m.get("labels__name").and_then(Value::as_str))
            .unwrap_or(raw)
            .to_string(),
        "state_id" => find_in("state_details", "state_id")
            .and_then(|m| m.get("state__name").and_then(Value::as_str))
            .unwrap_or(raw)
            .to_string(),
        "issue_module__module_id" => find_in("module_details", "issue_module__module_id")
            .and_then(|m| m.get("issue_module__module__name").and_then(Value::as_str))
            .unwrap_or(raw)
            .to_string(),
        "issue_cycle__cycle_id" => find_in("cycle_details", "issue_cycle__cycle_id")
            .and_then(|m| m.get("issue_cycle__cycle__name").and_then(Value::as_str))
            .unwrap_or(raw)
            .to_string(),
        _ => raw.to_string(),
    }
}

fn build_analytics_export_csv(
    x_axis: &str,
    y_axis: &str,
    segment: Option<&str>,
    distribution: &Value,
    extras: &Value,
) -> String {
    let mut csv = String::new();
    let x_label = analytics_row_label(x_axis).to_string();
    let y_label = analytics_row_label(y_axis).to_string();
    let val_key = if y_axis == "estimate" { "estimate" } else { "count" };
    let dist_map = distribution.as_object();

    if let Some(seg) = segment {
        let mut seg_keys: Vec<String> = Vec::new();
        if let Some(map) = dist_map {
            for items in map.values() {
                if let Some(arr) = items.as_array() {
                    for item in arr {
                        if let Some(s) = item.get("segment").and_then(Value::as_str)
                            && !seg_keys.iter().any(|k| k == s)
                        {
                            seg_keys.push(s.to_string());
                        }
                    }
                }
            }
        }
        let mut row_zero = vec![x_label, y_label];
        for sk in &seg_keys {
            row_zero.push(resolve_analytics_dimension_name(seg, sk, extras));
        }
        append_csv_line(&mut csv, row_zero);

        if let Some(map) = dist_map {
            for (x_key, items) in map {
                let mut total = 0f64;
                let mut per_seg: HashMap<&str, &Value> = HashMap::new();
                if let Some(arr) = items.as_array() {
                    for item in arr {
                        if let Some(val) = item.get(val_key) {
                            total += val.as_f64().unwrap_or(0.0);
                            if let Some(s) = item.get("segment").and_then(Value::as_str) {
                                per_seg.insert(s, val);
                            }
                        }
                    }
                }
                let total_str = if y_axis == "estimate" {
                    total.to_string()
                } else {
                    (total as i64).to_string()
                };
                let mut row = vec![resolve_analytics_dimension_name(x_axis, x_key, extras), total_str];
                for sk in &seg_keys {
                    let cell = per_seg
                        .get(sk.as_str())
                        .map(|v| v.as_i64().map(|n| n.to_string()).unwrap_or_else(|| v.to_string()))
                        .unwrap_or_else(|| "0".to_string());
                    row.push(cell);
                }
                append_csv_line(&mut csv, row);
            }
        }
    } else {
        append_csv_line(&mut csv, [x_label, y_label]);
        if let Some(map) = dist_map {
            for (x_key, items) in map {
                let val_str = items
                    .as_array()
                    .and_then(|a| a.first())
                    .and_then(|item| item.get(val_key))
                    .map(|v| v.as_i64().map(|n| n.to_string()).unwrap_or_else(|| v.to_string()))
                    .unwrap_or_else(|| "0".to_string());
                append_csv_line(
                    &mut csv,
                    [resolve_analytics_dimension_name(x_axis, x_key, extras), val_str],
                );
            }
        }
    }
    csv
}

#[expect(clippy::too_many_arguments)]
async fn run_analytics_export_bg(
    st: AppState,
    ws_id: Uuid,
    slug: String,
    email: String,
    user_id: Uuid,
    x_axis: String,
    y_axis: String,
    segment: Option<String>,
    filters: HashMap<String, String>,
) {
    let mut base = crate::analytics::issue_base(ws_id, user_id, &filters, None);
    crate::workitems::apply_filters(&mut base, &filters);
    let csv = match (
        crate::analytics::run_graph_plot(&st.db, &base, &x_axis, &y_axis, segment.as_deref()).await,
        crate::analytics::analytics_details(&st.db, &base, &x_axis, segment.as_deref()).await,
    ) {
        (Ok(distribution), Ok(extras)) => {
            build_analytics_export_csv(&x_axis, &y_axis, segment.as_deref(), &distribution, &extras)
        }
        _ => String::new(),
    };

    let subject = format!("Saturn Analytics Export - {slug}");
    let text = format!("Attached is your analytics export for workspace {slug}.\n\nCSV Data:\n{csv}");
    let html = format!(
        "<p>Your analytics export for workspace <b>{}</b> is ready.</p><pre>{}</pre>",
        html_escape(&slug),
        html_escape(&csv)
    );

    crate::outbound::send_mail_bg(&st, email, subject, html, text);
}

fn html_escape(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}

// ============================================================================
// 5. User Activity CSV Export
// ============================================================================

async fn user_activity_export_get(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, user_id)): Path<(String, Uuid)>,
    Query(q): Query<Q>,
) -> ApiResult<Response> {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    ws.require(&[ADMIN, MEMBER, GUEST])?;

    let date = q.get("date").map(String::as_str);
    serve_user_activity_csv(&st, &ws, &user, user_id, date).await
}

async fn user_activity_export_post(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, user_id)): Path<(String, Uuid)>,
    Json(body): Json<Value>,
) -> ApiResult<Response> {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    ws.require(&[ADMIN, MEMBER, GUEST])?;

    let date_str = body
        .get("date")
        .and_then(Value::as_str)
        .ok_or_else(|| ApiError::bad("Date is required"))?;

    serve_user_activity_csv(&st, &ws, &user, user_id, Some(date_str)).await
}

async fn serve_user_activity_csv(
    st: &AppState,
    ws: &WorkspaceCtx,
    user: &CurrentUser,
    target_user_id: Uuid,
    date_str: Option<&str>,
) -> ApiResult<Response> {
    let parsed_date = if let Some(d) = date_str {
        Some(NaiveDate::parse_from_str(d, "%Y-%m-%d").map_err(|_| ApiError::bad("Enter a valid date."))?)
    } else {
        None
    };

    let base_query = "
        SELECT
            COALESCE(u.display_name, '') AS actor_name,
            p.identifier || ' - ' || COALESCE(i.sequence_id::text, '') AS issue_id,
            p.name AS project_name,
            to_char(a.created_at, 'YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"') AS created_at,
            to_char(a.updated_at, 'YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"') AS updated_at,
            COALESCE(a.verb, '') AS action,
            COALESCE(a.field, '') AS field,
            COALESCE(a.old_value, '') AS old_value,
            COALESCE(a.new_value, '') AS new_value
        FROM issue_activities a
        JOIN users u ON u.id = a.actor_id
        JOIN projects p ON p.id = a.project_id
        LEFT JOIN issues i ON i.id = a.issue_id
        WHERE a.workspace_id = $1
          AND a.actor_id = $2
          AND a.deleted_at IS NULL
          AND a.field NOT IN ('comment', 'vote', 'reaction', 'draft')
          AND ($3::date IS NULL OR a.created_at::date = $3)
          AND EXISTS (
              SELECT 1 FROM project_members pm
              WHERE pm.project_id = a.project_id AND pm.member_id = $4
                AND pm.is_active AND pm.deleted_at IS NULL
                AND (pm.role > 5 OR p.guest_view_all_features OR (i.id IS NOT NULL AND i.created_by_id = $4))
          )
        ORDER BY a.created_at DESC
        LIMIT 10000";

    type ActivityRow = (String, String, String, String, String, String, String, String, String);

    let rows: Vec<ActivityRow> = sqlx::query_as(base_query)
        .bind(ws.workspace_id)
        .bind(target_user_id)
        .bind(parsed_date)
        .bind(user.id)
        .fetch_all(&st.db)
        .await?;

    let headers = [
        "Actor name",
        "Issue ID",
        "Project",
        "Created at",
        "Updated at",
        "Action",
        "Field",
        "Old value",
        "New value",
    ];

    let mut csv = String::new();
    append_csv_line(&mut csv, headers.iter().map(|s| s.to_string()));
    for r in rows {
        let line = [r.0, r.1, r.2, r.3, r.4, r.5, r.6, r.7, r.8];
        append_csv_line(&mut csv, line);
    }

    let mut res = Body::from(csv).into_response();
    let h = res.headers_mut();
    h.insert(
        header::CONTENT_TYPE,
        HeaderValue::from_static("text/csv; charset=utf-8"),
    );
    h.insert(
        header::CONTENT_DISPOSITION,
        HeaderValue::from_static("attachment; filename=\"workspace-user-activity.csv\""),
    );
    Ok(res)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn csv_line_escaping() {
        let mut out = String::new();
        append_csv_line(
            &mut out,
            vec![
                "simple".to_string(),
                "with,comma".to_string(),
                "with \"quotes\"".to_string(),
                "multi\nline".to_string(),
            ],
        );
        assert_eq!(
            out,
            "\"simple\",\"with,comma\",\"with \"\"quotes\"\"\",\"multi\nline\"\r\n"
        );
    }

    #[test]
    fn url_encoding() {
        assert_eq!(urlencoding::encode("hello world"), "hello+world");
        assert_eq!(urlencoding::encode("a=1&b=2"), "a%3D1%26b%3D2");
    }

    #[test]
    fn unsplash_encodes_query_without_param_injection() {
        let (base_url, params) = unsplash_request_parts("cats&client_id=other", "2", "5");
        assert_eq!(base_url, "https://api.unsplash.com/search/photos/");
        let req = unsplash_http().get(base_url).query(&params).build().unwrap();
        let pairs: HashMap<String, String> = req.url().query_pairs().into_owned().collect();
        assert_eq!(pairs.get("query").map(String::as_str), Some("cats&client_id=other"));
        assert_eq!(pairs.get("page").map(String::as_str), Some("2"));
        assert_eq!(pairs.get("per_page").map(String::as_str), Some("5"));
        assert!(!pairs.contains_key("client_id"));
    }

    #[test]
    fn html_escaping() {
        assert_eq!(
            html_escape("<b>\"foo\" & 'bar'</b>"),
            "&lt;b&gt;&quot;foo&quot; &amp; 'bar'&lt;/b&gt;"
        );
    }

    #[test]
    fn cursor_parsing() {
        assert_eq!(page_of_cursor(Some(&"20:2:0".to_string())), 2);
        assert_eq!(page_of_cursor(Some(&"invalid".to_string())), 0);
        assert_eq!(page_of_cursor(None), 0);
    }

    #[test]
    fn analytics_dimensions() {
        for field in VALID_ANALYTICS_FIELDS {
            assert!(!analytics_row_label(field).is_empty());
        }
    }

    #[test]
    fn xlsx_builds_valid_openxml() {
        let headers = ["Name", "Formula"];
        let rows = [["Item 1".to_string(), "=SUM(A1:A2)".to_string()]];
        let bytes = build_xlsx_bytes(&headers, &rows).unwrap();
        assert!(bytes.starts_with(b"PK\x03\x04"), "expected ZIP/XLSX magic header");
        assert!(
            bytes.windows(24).any(|w| w == b"xl/worksheets/sheet1.xml"),
            "missing worksheet XML inside xlsx zip"
        );
    }

    #[test]
    fn analytics_export_uses_module_names_in_segmented_headers() {
        let dist = json!({
            "state-1": [
                {"dimension": "state-1", "segment": "mod-1", "count": 2},
                {"dimension": "state-1", "segment": "mod-2", "count": 1}
            ]
        });
        let extras = json!({
            "state_details": [{"state_id": "state-1", "state__name": "Todo"}],
            "label_details": [],
            "module_details": [
                {"issue_module__module_id": "mod-1", "issue_module__module__name": "Module Alpha"},
                {"issue_module__module_id": "mod-2", "issue_module__module__name": "Module Beta"}
            ]
        });
        let csv = build_analytics_export_csv(
            "state_id",
            "issue_count",
            Some("issue_module__module_id"),
            &dist,
            &extras,
        );
        let first_line = csv.lines().next().unwrap();
        assert_eq!(first_line, r#""State","Work Item Count","Module Alpha","Module Beta""#);
        assert!(csv.contains(r#""Todo","3","2","1""#), "{csv}");
    }
}
