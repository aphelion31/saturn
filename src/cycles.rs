//! Cycles: CRUD, date check, favorites, archive, cycle issues, transfer, user properties, progress.
//! Port of Plane's `app/urls/cycle.py` and `app/views/cycle/*`.
//!
//! Bind convention for the cycle SELECTs: `$1` project_id, `$2` workspace_id, `$3` user_id.
use std::collections::HashMap;

use axum::{
    Json, Router,
    extract::{Path, Query, State},
    http::StatusCode,
    routing::{get, post},
};
use chrono::{DateTime, NaiveDate, Utc};
use serde_json::{Value, json};
use uuid::Uuid;

use crate::common::*;
use crate::workitems::{self, ACTIVE, Arg, Base, Scope};

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/api/workspaces/{slug}/cycles/", get(workspace_list))
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/cycles/",
            get(list).post(create),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/cycles/date-check/",
            post(date_check),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/cycles/{pk}/",
            get(retrieve).patch(update).put(update).delete(destroy),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/cycles/{pk}/cycle-issues/",
            get(ci_list).post(ci_add),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/cycles/{pk}/cycle-issues/{issue_id}/",
            get(ci_retrieve).delete(ci_destroy),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/cycles/{pk}/transfer-issues/",
            post(transfer),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/user-favorite-cycles/",
            get(fav_list).post(fav_create),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/user-favorite-cycles/{pk}/",
            axum::routing::delete(fav_destroy),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/cycles/{pk}/archive/",
            post(archive).delete(unarchive),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/archived-cycles/",
            get(archived_list),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/archived-cycles/{pk}/",
            get(archived_retrieve),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/cycles/{pk}/user-properties/",
            get(props_get).patch(props_update),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/cycles/{pk}/progress/",
            get(progress),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/cycles/{pk}/analytics/",
            get(analytics),
        )
}

/// Project timezone (`$1` is the project id).
const TZ: &str = "(SELECT p.timezone FROM projects p WHERE p.id = $1)";

/// Start of the `YYYY-MM-DD` day held in bind `p` (NULL stays NULL), in the project timezone.
/// Today's start is `now()`, like Plane's `convert_to_utc`.
fn start_sql(p: &str) -> String {
    format!(
        "(CASE WHEN {p}::text IS NULL THEN NULL
          WHEN {p}::date = (now() AT TIME ZONE {TZ})::date THEN now()
          ELSE ((({p}::date)::timestamp + interval '1 second') AT TIME ZONE {TZ}) END)"
    )
}

/// End of the `YYYY-MM-DD` day held in bind `p`: 23:59 in the project timezone.
fn end_sql(p: &str) -> String {
    format!(
        "(CASE WHEN {p}::text IS NULL THEN NULL
          ELSE ((({p}::date)::timestamp + interval '23 hours 59 minutes') AT TIME ZONE {TZ}) END)"
    )
}

/// Plane's favorite flag for the current user in this project.
const IS_FAVORITE: &str = "EXISTS (SELECT 1 FROM user_favorites f WHERE f.entity_type = 'cycle'
    AND f.entity_identifier = c.id AND f.project_id = $1 AND f.user_id = $3 AND f.deleted_at IS NULL)";

/// Issue counts per state group and the assignee ids. Filters match Plane: not archived, not draft, not deleted.
/// Restricted guests only count work items they created and receive an empty progress_snapshot.
fn cycle_from(restricted_param: &str) -> String {
    format!(
        "FROM cycles c
        LEFT JOIN LATERAL (
            SELECT count(*) AS total,
                count(*) FILTER (WHERE s.group = 'backlog') AS backlog,
                count(*) FILTER (WHERE s.group = 'unstarted') AS unstarted,
                count(*) FILTER (WHERE s.group = 'started') AS started,
                count(*) FILTER (WHERE s.group = 'completed') AS completed,
                count(*) FILTER (WHERE s.group = 'cancelled') AS cancelled
            FROM cycle_issues ci
            JOIN issues i ON i.id = ci.issue_id AND i.deleted_at IS NULL AND i.archived_at IS NULL AND NOT i.is_draft
                AND (NOT {restricted_param} OR i.created_by_id = $3)
            LEFT JOIN states s ON s.id = i.state_id
            WHERE ci.cycle_id = c.id AND ci.deleted_at IS NULL
        ) k ON true
        LEFT JOIN LATERAL (
            SELECT COALESCE(jsonb_agg(DISTINCT a.assignee_id), '[]'::jsonb) AS ids
            FROM cycle_issues ci
            JOIN issues i ON i.id = ci.issue_id AND i.deleted_at IS NULL AND i.archived_at IS NULL AND NOT i.is_draft
                AND (NOT {restricted_param} OR i.created_by_id = $3)
            JOIN issue_assignees a ON a.issue_id = i.id AND a.deleted_at IS NULL
            WHERE ci.cycle_id = c.id AND ci.deleted_at IS NULL
        ) asg ON true"
    )
}

/// CycleSerializer fields plus list extras, and `status` (CURRENT / UPCOMING / COMPLETED / DRAFT).
/// `$4` is `restricted_guest: bool`.
pub(crate) fn cycle_select(where_sql: &str) -> String {
    let from = cycle_from("$4");
    format!(
        "SELECT jsonb_build_object(
            'id', c.id, 'workspace_id', c.workspace_id, 'project_id', c.project_id, 'name', c.name,
            'description', c.description, 'start_date', c.start_date, 'end_date', c.end_date,
            'owned_by_id', c.owned_by_id, 'created_by', c.created_by_id, 'archived_at', c.archived_at,
            'view_props', c.view_props, 'sort_order', c.sort_order, 'external_source', c.external_source,
            'external_id', c.external_id,
            'progress_snapshot', CASE WHEN $4 THEN '{{}}'::jsonb ELSE c.progress_snapshot END,
            'logo_props', c.logo_props,
            'version', c.version, 'is_favorite', {IS_FAVORITE},
            'total_issues', COALESCE(k.total, 0), 'backlog_issues', COALESCE(k.backlog, 0),
            'unstarted_issues', COALESCE(k.unstarted, 0), 'started_issues', COALESCE(k.started, 0),
            'completed_issues', COALESCE(k.completed, 0), 'cancelled_issues', COALESCE(k.cancelled, 0),
            'assignee_ids', asg.ids,
            'status', CASE
                WHEN c.start_date <= now() AND c.end_date >= now() THEN 'CURRENT'
                WHEN c.start_date > now() THEN 'UPCOMING'
                WHEN c.end_date < now() THEN 'COMPLETED'
                ELSE 'DRAFT' END)
         {from}
         WHERE c.project_id = $1 AND c.workspace_id = $2 AND c.deleted_at IS NULL AND {where_sql}"
    )
}

fn cycle_not_found() -> ApiError {
    ApiError(StatusCode::NOT_FOUND, json!({"error": "Cycle not found"}))
}

const DATE_ERR: &str = "Date has wrong format. Use one of these formats instead: YYYY-MM-DD.";

/// Read a `YYYY-MM-DD` day from a body field. A datetime keeps only its date part. Missing or null is None.
fn parse_day(b: &Value, k: &str) -> Result<Option<String>, ApiError> {
    let v = match b.get(k) {
        None | Some(Value::Null) => return Ok(None),
        Some(Value::String(v)) if v.is_empty() => return Ok(None),
        Some(Value::String(v)) => v,
        Some(_) => return Err(ApiError::bad_body(json!({ (k): [DATE_ERR] }))),
    };
    let day = v.get(..10).unwrap_or(v);
    NaiveDate::parse_from_str(day, "%Y-%m-%d").map_err(|_| ApiError::bad_body(json!({ (k): [DATE_ERR] })))?;
    Ok(Some(day.to_string()))
}

/// `start <= end` for two `YYYY-MM-DD` days (lexical order is date order).
fn check_order(start: &Option<String>, end: &Option<String>) -> Result<(), ApiError> {
    if let (Some(s), Some(e)) = (start, end)
        && s > e
    {
        return Err(ApiError::bad_body(
            json!({"non_field_errors": ["Start date cannot exceed end date"]}),
        ));
    }
    Ok(())
}

/// Validated `name`: required when `Some` in the body, trimmed, 1..=255 chars.
fn name_of(b: &Value) -> Result<Option<String>, ApiError> {
    let required = || ApiError::bad_body(json!({"name": ["This field is required."]}));
    match b.get("name") {
        None => Ok(None),
        Some(Value::String(v)) => {
            let n = v.trim();
            if n.is_empty() {
                Err(required())
            } else if n.chars().count() > 255 {
                Err(ApiError::bad_body(
                    json!({"name": ["Ensure this field has no more than 255 characters."]}),
                ))
            } else {
                Ok(Some(n.to_string()))
            }
        }
        Some(_) => Err(required()),
    }
}

fn localize_cycle_row(row: &mut Value, tz: Option<&str>) {
    let Some(obj) = row.as_object_mut() else {
        return;
    };
    for key in ["start_date", "end_date"] {
        if let Some(ts) = obj.get(key).and_then(Value::as_str).map(str::to_owned) {
            obj.insert(key.into(), Value::String(format_in_tz(&ts, tz)));
        }
    }
}

async fn project_tz(db: &sqlx::PgPool, project_id: Uuid) -> Result<Option<String>, ApiError> {
    Ok(
        sqlx::query_scalar::<_, String>("SELECT timezone FROM projects WHERE id = $1")
            .bind(project_id)
            .fetch_optional(db)
            .await?,
    )
}

/// Fetch one cycle by id in this project. 404 when missing, deleted or archived is false.
async fn fetch_cycle(db: &sqlx::PgPool, ctx: &ProjectCtx, user: &CurrentUser, pk: Uuid) -> ApiResult {
    let mut row: Value = sqlx::query_scalar(&format!("{} AND c.id = $5", cycle_select("TRUE")))
        .bind(ctx.project_id)
        .bind(ctx.workspace_id())
        .bind(user.id)
        .bind(ctx.restricted_guest())
        .bind(pk)
        .fetch_optional(db)
        .await?
        .ok_or_else(cycle_not_found)?;
    let tz = project_tz(db, ctx.project_id).await?;
    localize_cycle_row(&mut row, tz.as_deref());
    Ok(Json(row))
}

async fn list(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id)): Path<(String, Uuid)>,
    Query(q): Query<HashMap<String, String>>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    let tz = project_tz(&st.db, project_id).await?;
    let order = format!("ORDER BY {IS_FAVORITE} DESC, c.created_at DESC");
    let base = "c.archived_at IS NULL";
    if q.get("cycle_view").map(String::as_str) == Some("current") {
        // Plane returns the current cycles, or all cycles when none is current.
        let mut current: Vec<Value> = sqlx::query_scalar(&format!(
            "{} AND {base} AND c.start_date <= now() AND c.end_date >= now() {order}",
            cycle_select("TRUE")
        ))
        .bind(project_id)
        .bind(p.workspace_id())
        .bind(user.id)
        .bind(p.restricted_guest())
        .fetch_all(&st.db)
        .await?;
        if !current.is_empty() {
            for row in &mut current {
                localize_cycle_row(row, tz.as_deref());
            }
            return Ok(Json(Value::Array(current)));
        }
    }
    let mut rows: Vec<Value> = sqlx::query_scalar(&format!("{} AND {base} {order}", cycle_select("TRUE")))
        .bind(project_id)
        .bind(p.workspace_id())
        .bind(user.id)
        .bind(p.restricted_guest())
        .fetch_all(&st.db)
        .await?;
    for row in &mut rows {
        localize_cycle_row(row, tz.as_deref());
    }
    Ok(Json(Value::Array(rows)))
}

async fn retrieve(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, pk)): Path<(String, Uuid, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER])?;
    crate::recent_visits::record(
        &st.db,
        crate::recent_visits::Visit {
            workspace_id: p.workspace_id(),
            user_id: user.id,
            entity_name: "cycle",
            entity_identifier: pk,
            project_id: Some(project_id),
        },
    );
    fetch_cycle(&st.db, &p, &user, pk).await
}

async fn create(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id)): Path<(String, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult<(StatusCode, Json<Value>)> {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER])?;
    let name = name_of(&b)?.ok_or_else(|| ApiError::bad_body(json!({"name": ["This field is required."]})))?;
    let start = parse_day(&b, "start_date")?;
    let end = parse_day(&b, "end_date")?;
    // Plane: a cycle has either both dates or none (draft).
    if start.is_some() != end.is_some() {
        return Err(ApiError::bad(
            "Both start date and end date are either required or are to be null",
        ));
    }
    check_order(&start, &end)?;
    validate_date_range(
        start.as_deref().and_then(|s| NaiveDate::parse_from_str(s, "%Y-%m-%d").ok()),
        end.as_deref().and_then(|s| NaiveDate::parse_from_str(s, "%Y-%m-%d").ok()),
    )?;
    let id: Uuid = sqlx::query_scalar(&format!(
        "INSERT INTO cycles (id, name, description, start_date, end_date, owned_by_id, created_by_id, updated_by_id,
            project_id, workspace_id, timezone, view_props, logo_props, external_source, external_id, sort_order)
         VALUES (gen_random_uuid(), $4, COALESCE($5, ''), {start}, {end}, $3, $3, $3, $1, $2,
            (SELECT p.timezone FROM projects p WHERE p.id = $1),
            COALESCE($6::jsonb, '{{}}'::jsonb), COALESCE($7::jsonb, '{{}}'::jsonb), $8, $9,
            COALESCE($10::float8, (SELECT max(sort_order) + 10000 FROM cycles WHERE project_id = $1), 65535))
         RETURNING id",
        start = start_sql("$11"),
        end = end_sql("$12"),
    ))
    .bind(project_id)
    .bind(p.workspace_id())
    .bind(user.id)
    .bind(name)
    .bind(s(&b, "description"))
    .bind(b.get("view_props").filter(|v| !v.is_null()))
    .bind(b.get("logo_props").filter(|v| !v.is_null()))
    .bind(s(&b, "external_source"))
    .bind(s(&b, "external_id"))
    .bind(b.get("sort_order").and_then(Value::as_f64))
    .bind(start)
    .bind(end)
    .fetch_one(&st.db)
    .await?;
    crate::webhook_out::emit(&st, p.workspace_id(), "cycle", "created", json!({"id": id}), user.id);
    Ok((StatusCode::CREATED, fetch_cycle(&st.db, &p, &user, id).await?))
}

async fn update(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, pk)): Path<(String, Uuid, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER])?;
    let webhook_before = crate::webhook_out::model_data(&st.db, "cycle", pk, p.workspace_id()).await?;
    let cur: (
        Option<chrono::DateTime<chrono::Utc>>,
        Option<chrono::DateTime<chrono::Utc>>,
        Option<chrono::DateTime<chrono::Utc>>,
    ) = sqlx::query_as(
        "SELECT c.archived_at, c.start_date, c.end_date FROM cycles c
         WHERE c.id = $1 AND c.project_id = $2 AND c.workspace_id = $3 AND c.deleted_at IS NULL",
    )
    .bind(pk)
    .bind(project_id)
    .bind(p.workspace_id())
    .fetch_optional(&st.db)
    .await?
    .ok_or_else(cycle_not_found)?;
    if cur.0.is_some() {
        return Err(ApiError::bad("Archived cycle cannot be updated"));
    }
    // A completed cycle only accepts sort_order changes, other fields are dropped like Plane does.
    let completed = cur.2.is_some_and(|e| e < chrono::Utc::now());
    let only_sort = completed && b.get("sort_order").is_some();
    if completed && !only_sort {
        return Err(ApiError::bad(
            "The Cycle has already been completed so it cannot be edited",
        ));
    }
    let b = if only_sort {
        json!({"sort_order": b["sort_order"]})
    } else {
        b
    };
    let sort_order = match b.get("sort_order") {
        None => None,
        Some(v) => {
            let Some(n) = v.as_f64().filter(|n| n.is_finite()) else {
                return Err(ApiError::bad_body(
                    json!({"sort_order": ["A valid number is required."]}),
                ));
            };
            if n.abs() > 1e9 {
                return Err(ApiError::bad_body(
                    json!({"sort_order": ["sort_order is out of range."]}),
                ));
            }
            Some(n)
        }
    };
    let name = name_of(&b)?;
    let has_start = b.get("start_date").is_some();
    let has_end = b.get("end_date").is_some();
    let start = parse_day(&b, "start_date")?;
    let end = parse_day(&b, "end_date")?;
    // Plane checks the order only when both dates are in the request.
    if has_start && has_end {
        check_order(&start, &end)?;
    }
    if has_start || has_end {
        let eff_start = if has_start {
            start.as_deref().and_then(|s| NaiveDate::parse_from_str(s, "%Y-%m-%d").ok())
        } else {
            cur.1.map(|d| d.date_naive())
        };
        let eff_end = if has_end {
            end.as_deref().and_then(|s| NaiveDate::parse_from_str(s, "%Y-%m-%d").ok())
        } else {
            cur.2.map(|d| d.date_naive())
        };
        validate_date_range(eff_start, eff_end)?;
    }
    let v: Option<Uuid> = sqlx::query_scalar(&format!(
        "UPDATE cycles c SET
            name = COALESCE($4, c.name),
            description = COALESCE($5, c.description),
            start_date = CASE WHEN $6 THEN {start} ELSE c.start_date END,
            end_date = CASE WHEN $8 THEN {end} ELSE c.end_date END,
            view_props = COALESCE($10::jsonb, c.view_props),
            logo_props = COALESCE($11::jsonb, c.logo_props),
            external_source = COALESCE($12, c.external_source),
            external_id = COALESCE($13, c.external_id),
            sort_order = COALESCE($14::float8, c.sort_order),
            updated_by_id = $3, updated_at = now()
         WHERE c.id = $15 AND c.project_id = $1 AND c.workspace_id = $2
           AND c.deleted_at IS NULL AND c.archived_at IS NULL
         RETURNING c.id",
        start = start_sql("$7"),
        end = end_sql("$9"),
    ))
    .bind(project_id)
    .bind(p.workspace_id())
    .bind(user.id)
    .bind(name)
    .bind(s(&b, "description"))
    .bind(has_start)
    .bind(start)
    .bind(has_end)
    .bind(end)
    .bind(b.get("view_props").filter(|v| !v.is_null()))
    .bind(b.get("logo_props").filter(|v| !v.is_null()))
    .bind(s(&b, "external_source"))
    .bind(s(&b, "external_id"))
    .bind(sort_order)
    .bind(pk)
    .fetch_optional(&st.db)
    .await?;
    v.ok_or_else(cycle_not_found)?;
    crate::webhook_out::emit_with_changes(
        &st,
        p.workspace_id(),
        "cycle",
        "updated",
        json!({"id": pk}),
        user.id,
        crate::webhook_out::changes(&webhook_before, &b),
    );
    fetch_cycle(&st.db, &p, &user, pk).await
}

async fn destroy(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, pk)): Path<(String, Uuid, Uuid)>,
) -> ApiResult<StatusCode> {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    // allow_permission([ADMIN], creator=True): workspace or project admin, or the cycle creator.
    let creator: Option<Option<Uuid>> = sqlx::query_scalar(
        "SELECT c.created_by_id FROM cycles c WHERE c.id = $1 AND c.project_id = $2 AND c.workspace_id = $3
           AND c.deleted_at IS NULL",
    )
    .bind(pk)
    .bind(project_id)
    .bind(p.workspace_id())
    .fetch_optional(&st.db)
    .await?;
    let creator = creator.ok_or_else(cycle_not_found)?;
    if !(p.is_admin() || creator == Some(user.id)) {
        return Err(ApiError::forbidden());
    }
    let mut tx = st.db.begin().await?;
    sqlx::query("UPDATE cycles SET deleted_at = now(), updated_by_id = $2 WHERE id = $1 AND deleted_at IS NULL")
        .bind(pk)
        .bind(user.id)
        .execute(&mut *tx)
        .await?;
    // Soft delete the bridge rows so the issues are no longer in the cycle.
    sqlx::query("UPDATE cycle_issues SET deleted_at = now() WHERE cycle_id = $1 AND deleted_at IS NULL")
        .bind(pk)
        .execute(&mut *tx)
        .await?;
    sqlx::query(
        "UPDATE user_favorites SET deleted_at = now() WHERE entity_type = 'cycle' AND entity_identifier = $1
           AND project_id = $2 AND deleted_at IS NULL",
    )
    .bind(pk)
    .bind(project_id)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    crate::jobs::spawn_soft_delete_cascade(st.clone(), "cycles", pk);
    crate::webhook_out::emit(&st, p.workspace_id(), "cycle", "deleted", json!({"id": pk}), user.id);
    no_content()
}

/// POST cycles/date-check/: 200 with `{"status": true}`, or `{"error": ..., "status": false}` on overlap.
async fn date_check(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id)): Path<(String, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER])?;
    let (Some(start), Some(end)) = (parse_day(&b, "start_date")?, parse_day(&b, "end_date")?) else {
        return Err(ApiError::bad("Start date and end date both are required"));
    };
    let cycle_id = uuid_of(&b, "cycle_id");
    // Bounds use the same day-to-UTC rule as create/update, then overlap is checked on the stored columns.
    let overlap: bool = sqlx::query_scalar(&format!(
        "WITH r AS (SELECT {s} AS a, {e} AS z)
         SELECT EXISTS (SELECT 1 FROM cycles c, r
           WHERE c.project_id = $1 AND c.workspace_id = $2 AND c.deleted_at IS NULL
             AND c.id IS DISTINCT FROM $5::uuid
             AND ((c.start_date <= r.a AND c.end_date >= r.a)
               OR (c.start_date <= r.z AND c.end_date >= r.z)
               OR (c.start_date >= r.a AND c.end_date <= r.z)))",
        s = start_sql("$3::text"),
        e = end_sql("$4::text"),
    ))
    .bind(project_id)
    .bind(p.workspace_id())
    .bind(start)
    .bind(end)
    .bind(cycle_id)
    .fetch_one(&st.db)
    .await?;
    if overlap {
        return Ok(Json(json!({
            "error": "You have a cycle already on the given dates, if you want to create a draft cycle you can do that by removing dates",
            "status": false,
        })));
    }
    Ok(Json(json!({"status": true})))
}

/// Favorites: the favorite row plus the cycle as `entity_data` (Plane's CycleFavoriteLiteSerializer).
async fn fav_list(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id)): Path<(String, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER])?;
    json_rows(
        sqlx::query_scalar(
            "SELECT jsonb_build_object('id', f.id, 'entity_type', f.entity_type, 'entity_identifier', f.entity_identifier,
                'entity_data', CASE WHEN c.id IS NULL THEN NULL ELSE jsonb_build_object('id', c.id, 'name', c.name,
                    'logo_props', c.logo_props, 'project_id', c.project_id) END,
                'name', f.name, 'is_folder', f.is_folder, 'sequence', f.sequence, 'parent', f.parent_id,
                'workspace_id', f.workspace_id, 'project_id', f.project_id)
             FROM user_favorites f LEFT JOIN cycles c ON c.id = f.entity_identifier AND c.deleted_at IS NULL
             WHERE f.entity_type = 'cycle' AND f.user_id = $1 AND f.project_id = $2 AND f.workspace_id = $3
               AND f.deleted_at IS NULL
             ORDER BY f.sequence",
        )
        .bind(user.id)
        .bind(project_id)
        .bind(p.workspace_id()),
        &st.db,
    )
    .await
}

/// Favorite a cycle. Body: `{"cycle": <id>}`. 404 unless the cycle is in this project.
async fn fav_create(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id)): Path<(String, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult<StatusCode> {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER])?;
    let cycle =
        uuid_of(&b, "cycle").ok_or_else(|| ApiError::bad_body(json!({"cycle": ["This field is required."]})))?;
    cycle_end(&st.db, p.workspace_id(), project_id, cycle).await?;
    sqlx::query(
        "INSERT INTO user_favorites (id, entity_type, entity_identifier, is_folder, sequence, user_id, project_id,
            workspace_id, created_by_id, updated_by_id)
         VALUES (gen_random_uuid(), 'cycle', $1, false, COALESCE((SELECT max(sequence) + 10000 FROM user_favorites
            WHERE user_id = $2 AND workspace_id = $3), 65535), $2, $4, $3, $2, $2)
         ON CONFLICT DO NOTHING",
    )
    .bind(cycle)
    .bind(user.id)
    .bind(p.workspace_id())
    .bind(project_id)
    .execute(&st.db)
    .await?;
    no_content()
}

async fn fav_destroy(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, pk)): Path<(String, Uuid, Uuid)>,
) -> ApiResult<StatusCode> {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER])?;
    let n = sqlx::query(
        "UPDATE user_favorites SET deleted_at = now() WHERE entity_type = 'cycle' AND entity_identifier = $1
           AND user_id = $2 AND project_id = $3 AND workspace_id = $4 AND deleted_at IS NULL",
    )
    .bind(pk)
    .bind(user.id)
    .bind(project_id)
    .bind(p.workspace_id())
    .execute(&st.db)
    .await?
    .rows_affected();
    if n == 0 {
        return Err(cycle_not_found());
    }
    no_content()
}

/// Archive a completed cycle. Plane rejects cycles that have not ended and drops their favorites.
async fn archive(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, pk)): Path<(String, Uuid, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER])?;
    let end = cycle_end(&st.db, p.workspace_id(), project_id, pk).await?;
    if end.is_none_or(|e| e >= Utc::now()) {
        return Err(ApiError::bad("Only completed cycles can be archived"));
    }
    let mut tx = st.db.begin().await?;
    let archived_at: DateTime<Utc> = sqlx::query_scalar(
        "UPDATE cycles SET archived_at = now(), updated_by_id = $2, updated_at = now() WHERE id = $1 RETURNING archived_at",
    )
    .bind(pk)
    .bind(user.id)
    .fetch_one(&mut *tx)
    .await?;
    sqlx::query(
        "UPDATE user_favorites SET deleted_at = now() WHERE entity_type = 'cycle' AND entity_identifier = $1
           AND project_id = $2 AND deleted_at IS NULL",
    )
    .bind(pk)
    .bind(project_id)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(Json(json!({"archived_at": archived_at.to_rfc3339()})))
}

async fn unarchive(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, pk)): Path<(String, Uuid, Uuid)>,
) -> ApiResult<StatusCode> {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER])?;
    sqlx::query(
        "UPDATE cycles SET archived_at = NULL, updated_by_id = $2, updated_at = now()
         WHERE id = $1 AND project_id = $3 AND workspace_id = $4 AND deleted_at IS NULL",
    )
    .bind(pk)
    .bind(user.id)
    .bind(project_id)
    .bind(p.workspace_id())
    .execute(&st.db)
    .await?;
    no_content()
}

async fn archived_list(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id)): Path<(String, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER])?;
    let tz = project_tz(&st.db, project_id).await?;
    let mut rows: Vec<Value> = sqlx::query_scalar(&format!(
        "{} AND c.archived_at IS NOT NULL ORDER BY {IS_FAVORITE} DESC, c.created_at DESC",
        cycle_select("TRUE")
    ))
    .bind(project_id)
    .bind(p.workspace_id())
    .bind(user.id)
    .bind(p.restricted_guest())
    .fetch_all(&st.db)
    .await?;
    for row in &mut rows {
        localize_cycle_row(row, tz.as_deref());
    }
    Ok(Json(Value::Array(rows)))
}

async fn archived_retrieve(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, pk)): Path<(String, Uuid, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER])?;
    let mut row: Value = sqlx::query_scalar(&format!(
        "{} AND c.id = $5 AND c.archived_at IS NOT NULL",
        cycle_select("TRUE")
    ))
    .bind(project_id)
    .bind(p.workspace_id())
    .bind(user.id)
    .bind(p.restricted_guest())
    .bind(pk)
    .fetch_optional(&st.db)
    .await?
    .ok_or_else(cycle_not_found)?;
    let tz = project_tz(&st.db, project_id).await?;
    localize_cycle_row(&mut row, tz.as_deref());
    Ok(Json(row))
}

/// Per-user display filters for one cycle. GET creates the row like Plane's get_or_create.
async fn props_get(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, pk)): Path<(String, Uuid, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    cycle_end(&st.db, p.workspace_id(), project_id, pk).await?;
    sqlx::query(
        "INSERT INTO cycle_user_properties (id, cycle_id, user_id, project_id, workspace_id, created_by_id, updated_by_id,
            filters, display_filters, display_properties, rich_filters)
         VALUES (gen_random_uuid(), $1, $2, $3, $4, $2, $2, DEFAULT, DEFAULT, DEFAULT, DEFAULT)
         ON CONFLICT DO NOTHING",
    )
    .bind(pk)
    .bind(user.id)
    .bind(project_id)
    .bind(p.workspace_id())
    .execute(&st.db)
    .await?;
    json_row(sqlx::query_scalar(PROPS_JSON_SQL).bind(pk).bind(user.id), &st.db).await
}

const PROPS_JSON_SQL: &str =
    "SELECT jsonb_build_object('id', id, 'cycle', cycle_id, 'user', user_id, 'project', project_id,
    'workspace', workspace_id, 'filters', filters, 'display_filters', display_filters,
    'display_properties', display_properties, 'rich_filters', rich_filters)
    FROM cycle_user_properties WHERE cycle_id = $1 AND user_id = $2 AND deleted_at IS NULL";

async fn props_update(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, pk)): Path<(String, Uuid, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult<StatusCode> {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    let n = sqlx::query(
        "UPDATE cycle_user_properties SET
            filters = COALESCE($4::jsonb, filters),
            rich_filters = COALESCE($5::jsonb, rich_filters),
            display_filters = COALESCE($6::jsonb, display_filters),
            display_properties = COALESCE($7::jsonb, display_properties),
            updated_by_id = $3, updated_at = now()
         WHERE cycle_id = $1 AND user_id = $3 AND project_id = $2 AND deleted_at IS NULL",
    )
    .bind(pk)
    .bind(project_id)
    .bind(user.id)
    .bind(b.get("filters"))
    .bind(b.get("rich_filters"))
    .bind(b.get("display_filters"))
    .bind(b.get("display_properties"))
    .execute(&st.db)
    .await?
    .rows_affected();
    if n == 0 {
        return Err(cycle_not_found());
    }
    Ok(StatusCode::CREATED)
}

/// Issue and estimate-point counts per state group. Estimate points only count when the project uses points.
async fn progress(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, pk)): Path<(String, Uuid, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    cycle_end(&st.db, p.workspace_id(), project_id, pk).await?;
    let v: Value = sqlx::query_scalar(
        "SELECT jsonb_build_object(
            'backlog_estimate_points', COALESCE(sum(pt.v) FILTER (WHERE s.group = 'backlog'), 0),
            'unstarted_estimate_points', COALESCE(sum(pt.v) FILTER (WHERE s.group = 'unstarted'), 0),
            'started_estimate_points', COALESCE(sum(pt.v) FILTER (WHERE s.group = 'started'), 0),
            'cancelled_estimate_points', COALESCE(sum(pt.v) FILTER (WHERE s.group = 'cancelled'), 0),
            'completed_estimate_points', COALESCE(sum(pt.v) FILTER (WHERE s.group = 'completed'), 0),
            'total_estimate_points', COALESCE(sum(pt.v), 0),
            'backlog_issues', count(*) FILTER (WHERE s.group = 'backlog'),
            'unstarted_issues', count(*) FILTER (WHERE s.group = 'unstarted'),
            'started_issues', count(*) FILTER (WHERE s.group = 'started'),
            'cancelled_issues', count(*) FILTER (WHERE s.group = 'cancelled'),
            'completed_issues', count(*) FILTER (WHERE s.group = 'completed'),
            'total_issues', count(*))
         FROM cycle_issues ci
         JOIN issues i ON i.id = ci.issue_id AND i.project_id = $2 AND i.workspace_id = $3 AND i.deleted_at IS NULL AND i.archived_at IS NULL AND NOT i.is_draft
             AND (NOT $4 OR i.created_by_id = $5)
         LEFT JOIN states s ON s.id = i.state_id AND s.project_id = $2 AND s.workspace_id = $3 AND s.deleted_at IS NULL
         LEFT JOIN LATERAL (SELECT CASE WHEN e.type = 'points' AND ep.value ~ '^ *([0-9]+\\.?[0-9]*|\\.[0-9]+) *$' THEN ep.value::float8 END AS v
            FROM estimate_points ep JOIN estimates e ON e.id = ep.estimate_id
            WHERE ep.id = i.estimate_point_id AND ep.project_id = $2 AND ep.workspace_id = $3 AND ep.deleted_at IS NULL AND e.project_id = $2 AND e.workspace_id = $3 AND e.deleted_at IS NULL) pt ON true
         WHERE ci.cycle_id = $1 AND ci.project_id = $2 AND ci.workspace_id = $3 AND ci.deleted_at IS NULL",
    )
    .bind(pk)
    .bind(project_id)
    .bind(p.workspace_id())
    .bind(p.restricted_guest())
    .bind(user.id)
    .fetch_one(&st.db)
    .await?;
    Ok(Json(v))
}

async fn compute_cycle_distribution(
    conn: &mut sqlx::PgConnection,
    ws: Uuid,
    project_id: Uuid,
    cycle_id: Uuid,
    start_date: Option<DateTime<Utc>>,
    end_date: Option<DateTime<Utc>>,
    analytic_type: &str,
    visible_user: Option<Uuid>,
) -> ApiResult<Value> {
    let estimate_points: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM projects p JOIN estimates e ON e.id = p.estimate_id
         WHERE p.id = $1 AND p.workspace_id = $2 AND p.deleted_at IS NULL AND e.deleted_at IS NULL AND e.type = 'points')",
    )
    .bind(project_id)
    .bind(ws)
    .fetch_one(&mut *conn)
    .await?;

    let use_points = analytic_type == "points";
    if use_points && !estimate_points {
        return Ok(json!({
            "labels": [],
            "assignees": [],
            "completion_chart": {},
        }));
    }

    let assignees: Value = if use_points {
        sqlx::query_scalar(&format!(
            "SELECT COALESCE(jsonb_agg(jsonb_build_object(
                'display_name', display_name, 'assignee_id', assignee_id, 'avatar_url', avatar_url,
                'total_estimates', total_estimates, 'completed_estimates', completed_estimates,
                'pending_estimates', pending_estimates) ORDER BY display_name NULLS LAST), '[]'::jsonb)
             FROM (
                SELECT u.display_name AS display_name, u.id AS assignee_id,
                    CASE WHEN u.avatar_asset_id IS NOT NULL THEN '/api/assets/v2/static/' || u.avatar_asset_id || '/'
                         ELSE NULLIF(u.avatar, '') END AS avatar_url,
                    SUM(CASE WHEN ep.value ~ '^ *([0-9]+\\.?[0-9]*|\\.[0-9]+) *$' THEN ep.value::float8 END) AS total_estimates,
                    SUM(CASE WHEN ep.value ~ '^ *([0-9]+\\.?[0-9]*|\\.[0-9]+) *$' THEN ep.value::float8 END) FILTER (WHERE i.completed_at IS NOT NULL) AS completed_estimates,
                    SUM(CASE WHEN ep.value ~ '^ *([0-9]+\\.?[0-9]*|\\.[0-9]+) *$' THEN ep.value::float8 END) FILTER (WHERE i.completed_at IS NULL) AS pending_estimates
                FROM cycle_issues ci
                JOIN issues i ON i.id = ci.issue_id AND {ACTIVE} AND ($4::uuid IS NULL OR i.created_by_id = $4)
                LEFT JOIN estimate_points ep ON ep.id = i.estimate_point_id AND ep.deleted_at IS NULL
                LEFT JOIN issue_assignees ia ON ia.issue_id = i.id AND ia.deleted_at IS NULL
                LEFT JOIN users u ON u.id = ia.assignee_id
                WHERE ci.cycle_id = $1 AND ci.project_id = $2 AND ci.workspace_id = $3 AND ci.deleted_at IS NULL
                GROUP BY u.display_name, u.id, u.avatar_asset_id, u.avatar
             ) sub"
        ))
        .bind(cycle_id)
        .bind(project_id)
        .bind(ws)
        .bind(visible_user)
        .fetch_one(&mut *conn)
        .await?
    } else {
        sqlx::query_scalar(&format!(
            "SELECT COALESCE(jsonb_agg(jsonb_build_object(
                'display_name', display_name, 'assignee_id', assignee_id, 'avatar_url', avatar_url,
                'total_issues', total_issues, 'completed_issues', completed_issues,
                'pending_issues', pending_issues) ORDER BY display_name NULLS LAST), '[]'::jsonb)
             FROM (
                SELECT u.display_name AS display_name, u.id AS assignee_id,
                    CASE WHEN u.avatar_asset_id IS NOT NULL THEN '/api/assets/v2/static/' || u.avatar_asset_id || '/'
                         ELSE NULLIF(u.avatar, '') END AS avatar_url,
                    COUNT(ia.assignee_id) AS total_issues,
                    COUNT(ia.assignee_id) FILTER (WHERE i.completed_at IS NOT NULL) AS completed_issues,
                    COUNT(ia.assignee_id) FILTER (WHERE i.completed_at IS NULL) AS pending_issues
                FROM cycle_issues ci
                JOIN issues i ON i.id = ci.issue_id AND {ACTIVE} AND ($4::uuid IS NULL OR i.created_by_id = $4)
                LEFT JOIN issue_assignees ia ON ia.issue_id = i.id AND ia.deleted_at IS NULL
                LEFT JOIN users u ON u.id = ia.assignee_id
                WHERE ci.cycle_id = $1 AND ci.project_id = $2 AND ci.workspace_id = $3 AND ci.deleted_at IS NULL
                GROUP BY u.display_name, u.id, u.avatar_asset_id, u.avatar
             ) sub"
        ))
        .bind(cycle_id)
        .bind(project_id)
        .bind(ws)
        .bind(visible_user)
        .fetch_one(&mut *conn)
        .await?
    };

    let labels: Value = if use_points {
        sqlx::query_scalar(&format!(
            "SELECT COALESCE(jsonb_agg(jsonb_build_object(
                'label_name', label_name, 'color', color, 'label_id', label_id,
                'total_estimates', total_estimates, 'completed_estimates', completed_estimates,
                'pending_estimates', pending_estimates) ORDER BY label_name NULLS LAST), '[]'::jsonb)
             FROM (
                SELECT l.name AS label_name, l.color AS color, l.id AS label_id,
                    SUM(CASE WHEN ep.value ~ '^ *([0-9]+\\.?[0-9]*|\\.[0-9]+) *$' THEN ep.value::float8 END) AS total_estimates,
                    SUM(CASE WHEN ep.value ~ '^ *([0-9]+\\.?[0-9]*|\\.[0-9]+) *$' THEN ep.value::float8 END) FILTER (WHERE i.completed_at IS NOT NULL) AS completed_estimates,
                    SUM(CASE WHEN ep.value ~ '^ *([0-9]+\\.?[0-9]*|\\.[0-9]+) *$' THEN ep.value::float8 END) FILTER (WHERE i.completed_at IS NULL) AS pending_estimates
                FROM cycle_issues ci
                JOIN issues i ON i.id = ci.issue_id AND {ACTIVE} AND ($4::uuid IS NULL OR i.created_by_id = $4)
                LEFT JOIN estimate_points ep ON ep.id = i.estimate_point_id AND ep.deleted_at IS NULL
                LEFT JOIN issue_labels il ON il.issue_id = i.id AND il.deleted_at IS NULL
                LEFT JOIN labels l ON l.id = il.label_id AND l.deleted_at IS NULL
                WHERE ci.cycle_id = $1 AND ci.project_id = $2 AND ci.workspace_id = $3 AND ci.deleted_at IS NULL
                GROUP BY l.name, l.color, l.id
             ) sub"
        ))
        .bind(cycle_id)
        .bind(project_id)
        .bind(ws)
        .bind(visible_user)
        .fetch_one(&mut *conn)
        .await?
    } else {
        sqlx::query_scalar(&format!(
            "SELECT COALESCE(jsonb_agg(jsonb_build_object(
                'label_name', label_name, 'color', color, 'label_id', label_id,
                'total_issues', total_issues, 'completed_issues', completed_issues,
                'pending_issues', pending_issues) ORDER BY label_name NULLS LAST), '[]'::jsonb)
             FROM (
                SELECT l.name AS label_name, l.color AS color, l.id AS label_id,
                    COUNT(il.label_id) AS total_issues,
                    COUNT(il.label_id) FILTER (WHERE i.completed_at IS NOT NULL) AS completed_issues,
                    COUNT(il.label_id) FILTER (WHERE i.completed_at IS NULL) AS pending_issues
                FROM cycle_issues ci
                JOIN issues i ON i.id = ci.issue_id AND {ACTIVE} AND ($4::uuid IS NULL OR i.created_by_id = $4)
                LEFT JOIN issue_labels il ON il.issue_id = i.id AND il.deleted_at IS NULL
                LEFT JOIN labels l ON l.id = il.label_id AND l.deleted_at IS NULL
                WHERE ci.cycle_id = $1 AND ci.project_id = $2 AND ci.workspace_id = $3 AND ci.deleted_at IS NULL
                GROUP BY l.name, l.color, l.id
             ) sub"
        ))
        .bind(cycle_id)
        .bind(project_id)
        .bind(ws)
        .bind(visible_user)
        .fetch_one(&mut *conn)
        .await?
    };

    let mut completion_chart = serde_json::Map::new();
    if let (Some(sd), Some(ed)) = (start_date, end_date) {
        let start_d = sd.date_naive();
        let end_d = ed.date_naive();
        let today = Utc::now().date_naive();
        let total_days = (end_d - start_d).num_days().clamp(-1, 3660);

        if use_points {
            let total_pts: f64 = sqlx::query_scalar(&format!(
                "SELECT COALESCE(SUM(CASE WHEN ep.value ~ '^ *([0-9]+\\.?[0-9]*|\\.[0-9]+) *$' THEN ep.value::float8 END), 0)::float8
                 FROM cycle_issues ci
                 JOIN issues i ON i.id = ci.issue_id AND {ACTIVE} AND ($4::uuid IS NULL OR i.created_by_id = $4)
                 JOIN estimate_points ep ON ep.id = i.estimate_point_id AND ep.deleted_at IS NULL
                 WHERE ci.cycle_id = $1 AND ci.project_id = $2 AND ci.workspace_id = $3 AND ci.deleted_at IS NULL"
            ))
            .bind(cycle_id)
            .bind(project_id)
            .bind(ws)
            .bind(visible_user)
            .fetch_one(&mut *conn)
            .await?;

            let completed: Vec<(NaiveDate, f64)> = sqlx::query_as(&format!(
                "SELECT (i.completed_at AT TIME ZONE 'UTC')::date AS d, COALESCE(SUM(CASE WHEN ep.value ~ '^ *([0-9]+\\.?[0-9]*|\\.[0-9]+) *$' THEN ep.value::float8 END), 0)::float8
                 FROM cycle_issues ci
                 JOIN issues i ON i.id = ci.issue_id AND {ACTIVE} AND ($4::uuid IS NULL OR i.created_by_id = $4)
                 JOIN estimate_points ep ON ep.id = i.estimate_point_id AND ep.deleted_at IS NULL
                 WHERE ci.cycle_id = $1 AND ci.project_id = $2 AND ci.workspace_id = $3 AND ci.deleted_at IS NULL
                   AND i.completed_at IS NOT NULL
                 GROUP BY 1 ORDER BY 1"
            ))
            .bind(cycle_id)
            .bind(project_id)
            .bind(ws)
            .bind(visible_user)
            .fetch_all(&mut *conn)
            .await?;

            for offset in 0..=total_days {
                let d = start_d + chrono::Duration::days(offset);
                let val = if d > today {
                    Value::Null
                } else {
                    let done: f64 = completed.iter().filter(|(cd, _)| *cd <= d).map(|(_, v)| *v).sum();
                    json!(total_pts - done)
                };
                completion_chart.insert(d.to_string(), val);
            }
        } else {
            let total_issues: i64 = sqlx::query_scalar(&format!(
                "SELECT COUNT(*) FROM cycle_issues ci
                 JOIN issues i ON i.id = ci.issue_id AND {ACTIVE} AND ($4::uuid IS NULL OR i.created_by_id = $4)
                 WHERE ci.cycle_id = $1 AND ci.project_id = $2 AND ci.workspace_id = $3 AND ci.deleted_at IS NULL"
            ))
            .bind(cycle_id)
            .bind(project_id)
            .bind(ws)
            .bind(visible_user)
            .fetch_one(&mut *conn)
            .await?;

            let completed: Vec<(NaiveDate, i64)> = sqlx::query_as(&format!(
                "SELECT (i.completed_at AT TIME ZONE 'UTC')::date AS d, COUNT(*)
                 FROM cycle_issues ci
                 JOIN issues i ON i.id = ci.issue_id AND {ACTIVE} AND ($4::uuid IS NULL OR i.created_by_id = $4)
                 WHERE ci.cycle_id = $1 AND ci.project_id = $2 AND ci.workspace_id = $3 AND ci.deleted_at IS NULL
                   AND i.completed_at IS NOT NULL
                 GROUP BY 1 ORDER BY 1"
            ))
            .bind(cycle_id)
            .bind(project_id)
            .bind(ws)
            .bind(visible_user)
            .fetch_all(&mut *conn)
            .await?;

            for offset in 0..=total_days {
                let d = start_d + chrono::Duration::days(offset);
                let val = if d > today {
                    Value::Null
                } else {
                    let done: i64 = completed.iter().filter(|(cd, _)| *cd <= d).map(|(_, v)| *v).sum();
                    json!(total_issues - done)
                };
                completion_chart.insert(d.to_string(), val);
            }
        }
    }

    Ok(json!({
        "assignees": assignees,
        "labels": labels,
        "completion_chart": Value::Object(completion_chart),
    }))
}

type CycleWindowRow = (Option<DateTime<Utc>>, Option<DateTime<Utc>>, Value);
type CycleDatesRow = (Option<DateTime<Utc>>, Option<DateTime<Utc>>);

/// Cycle analytics (`GET .../cycles/{pk}/analytics/?type=issues|points`): returns `progress_snapshot`
/// distribution when present (transferred cycles) or live assignee/label distributions and burndown chart.
async fn analytics(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, pk)): Path<(String, Uuid, Uuid)>,
    Query(q): Query<HashMap<String, String>>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    let row: Option<CycleWindowRow> = sqlx::query_as(
        "SELECT c.start_date, c.end_date, COALESCE(c.progress_snapshot, '{}'::jsonb)
         FROM cycles c
         WHERE c.id = $1 AND c.project_id = $2 AND c.workspace_id = $3 AND c.deleted_at IS NULL",
    )
    .bind(pk)
    .bind(project_id)
    .bind(p.workspace_id())
    .fetch_optional(&st.db)
    .await?;
    let (start_date, end_date, snapshot) = row.ok_or_else(cycle_not_found)?;
    if start_date.is_none() || end_date.is_none() {
        return Err(ApiError::bad("Cycle has no start or end date"));
    }
    if !p.restricted_guest() && snapshot.as_object().is_some_and(|m| !m.is_empty()) {
        let dist = snapshot.get("distribution").cloned().unwrap_or_else(|| json!({}));
        return Ok(Json(json!({
            "labels": dist.get("labels").cloned().unwrap_or_else(|| json!([])),
            "assignees": dist.get("assignees").cloned().unwrap_or_else(|| json!([])),
            "completion_chart": dist.get("completion_chart").cloned().unwrap_or_else(|| json!({})),
        })));
    }
    let analytic_type = q.get("type").map(String::as_str).unwrap_or("issues");
    let mut conn = st.db.acquire().await?;
    let dist = compute_cycle_distribution(
        &mut conn,
        p.workspace_id(),
        project_id,
        pk,
        start_date,
        end_date,
        analytic_type,
        p.restricted_guest().then_some(user.id),
    )
    .await?;
    Ok(Json(dist))
}

/// Cycle must exist, not be deleted, in this project. Returns its end date.
async fn cycle_end(db: &sqlx::PgPool, ws: Uuid, project_id: Uuid, cycle_id: Uuid) -> ApiResult<Option<DateTime<Utc>>> {
    sqlx::query_scalar(
        "SELECT c.end_date FROM cycles c WHERE c.id = $1 AND c.project_id = $2 AND c.workspace_id = $3 AND c.deleted_at IS NULL",
    )
    .bind(cycle_id)
    .bind(project_id)
    .bind(ws)
    .fetch_optional(db)
    .await?
    .ok_or_else(cycle_not_found)
}

/// Work items in a cycle, with Plane's filters, ordering, grouping and pagination.
async fn ci_list(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, cycle_id)): Path<(String, Uuid, Uuid)>,
    Query(q): Query<HashMap<String, String>>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER])?;
    let base = Base::new(
        format!(
            "i.project_id = $1 AND i.workspace_id = $2 AND {ACTIVE}
             AND EXISTS (SELECT 1 FROM cycle_issues ci WHERE ci.issue_id = i.id AND ci.cycle_id = $3 AND ci.deleted_at IS NULL)"
        ),
        vec![Arg::Uuid(project_id), Arg::Uuid(p.workspace_id()), Arg::Uuid(cycle_id)],
    );
    workitems::list(&st.db, base, &q, Scope::Project(project_id)).await
}

/// Add work items to a cycle. Issues in another cycle move here (one active cycle per issue).
async fn ci_add(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, cycle_id)): Path<(String, Uuid, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult<(StatusCode, Json<Value>)> {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER])?;
    let issues: Vec<Uuid> = b
        .get("issues")
        .and_then(Value::as_array)
        .map(|a| {
            a.iter()
                .filter_map(|v| v.as_str().and_then(|x| Uuid::parse_str(x).ok()))
                .collect()
        })
        .unwrap_or_default();
    if issues.is_empty() {
        return Err(ApiError::bad("Issues are required"));
    }
    let end = cycle_end(&st.db, p.workspace_id(), project_id, cycle_id).await?;
    if end.is_some_and(|e| e < Utc::now()) {
        return Err(ApiError::bad(
            "The Cycle has already been completed so no new issues can be added",
        ));
    }
    let mut tx = st.db.begin().await?;
    let cycle_name: String = sqlx::query_scalar(
        "SELECT name FROM cycles WHERE id=$1 AND project_id=$2 AND workspace_id=$3 AND deleted_at IS NULL",
    )
    .bind(cycle_id)
    .bind(project_id)
    .bind(p.workspace_id())
    .fetch_one(&mut *tx)
    .await?;
    let previous: Vec<(Uuid, Uuid, String)> = sqlx::query_as("SELECT ci.issue_id,ci.cycle_id,c.name FROM cycle_issues ci JOIN cycles c ON c.id=ci.cycle_id AND c.project_id=ci.project_id AND c.workspace_id=ci.workspace_id WHERE ci.issue_id=ANY($1) AND ci.project_id=$2 AND ci.workspace_id=$3 AND ci.deleted_at IS NULL AND ci.cycle_id<>$4")
        .bind(&issues).bind(project_id).bind(p.workspace_id()).bind(cycle_id).fetch_all(&mut *tx).await?;
    sqlx::query(
        "UPDATE cycle_issues SET cycle_id = $1, updated_by_id = $2, updated_at = now()
         WHERE issue_id = ANY($3) AND project_id = $4 AND workspace_id = $5 AND deleted_at IS NULL AND cycle_id <> $1",
    )
    .bind(cycle_id)
    .bind(user.id)
    .bind(&issues)
    .bind(project_id)
    .bind(p.workspace_id())
    .execute(&mut *tx)
    .await?;
    let inserted: Vec<Uuid> = sqlx::query_scalar(&format!(
        "INSERT INTO cycle_issues (id, cycle_id, issue_id, project_id, workspace_id, created_by_id, updated_by_id)
         SELECT gen_random_uuid(), $1, i.id, i.project_id, i.workspace_id, $2, $2 FROM issues i
         WHERE i.id = ANY($3) AND i.project_id = $4 AND i.workspace_id = $5 AND {ACTIVE}
           AND NOT EXISTS (SELECT 1 FROM cycle_issues ci
                           WHERE ci.issue_id = i.id AND ci.cycle_id = $1 AND ci.deleted_at IS NULL)
         ON CONFLICT DO NOTHING RETURNING issue_id"
    ))
    .bind(cycle_id)
    .bind(user.id)
    .bind(&issues)
    .bind(project_id)
    .bind(p.workspace_id())
    .fetch_all(&mut *tx)
    .await?;
    for issue in inserted {
        crate::activity::grouping(
            &mut tx,
            issue,
            project_id,
            p.workspace_id(),
            user.id,
            "cycles",
            cycle_id,
            &cycle_name,
            true,
        )
        .await?;
    }
    for (issue, old_id, old_name) in previous {
        let comment = format!("updated cycle from {old_name}\n                to {cycle_name}");
        let mut event =
            crate::activity::ActivityEvent::new(issue, project_id, p.workspace_id(), user.id, "updated", &comment);
        event.field = Some("cycles");
        event.old_value = Some(&old_name);
        event.new_value = Some(&cycle_name);
        event.old_identifier = Some(old_id);
        event.new_identifier = Some(cycle_id);
        crate::activity::record(&mut *tx, event).await?;
    }
    tx.commit().await?;
    Ok((StatusCode::CREATED, Json(json!({"message": "success"}))))
}

/// One cycle-issue bridge row as Plane's CycleIssueSerializer fields including `issue_detail` and `sub_issues_count`.
async fn ci_retrieve(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, cycle_id, issue_id)): Path<(String, Uuid, Uuid, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER])?;
    json_row(
        sqlx::query_scalar(
            "SELECT jsonb_build_object(
                'id', ci.id, 'cycle', ci.cycle_id, 'issue', ci.issue_id, 'project', ci.project_id,
                'workspace', ci.workspace_id, 'created_by', ci.created_by_id, 'updated_by', ci.updated_by_id,
                'created_at', ci.created_at, 'updated_at', ci.updated_at,
                'sub_issues_count', (SELECT count(*) FROM issues sub WHERE sub.parent_id = i.id AND sub.deleted_at IS NULL),
                'issue_detail', (
                    (to_jsonb(i) - 'workspace_id' - 'project_id' - 'state_id' - 'parent_id' - 'estimate_point_id' - 'type_id' - 'created_by_id' - 'updated_by_id')
                    || jsonb_build_object(
                        'workspace', i.workspace_id,
                        'project', i.project_id,
                        'state', i.state_id,
                        'parent', i.parent_id,
                        'estimate_point', i.estimate_point_id,
                        'type', i.type_id,
                        'created_by', i.created_by_id,
                        'updated_by', i.updated_by_id,
                        'state_detail', (SELECT jsonb_build_object('id', s.id, 'name', s.name, 'color', s.color, 'group', s.\"group\") FROM states s WHERE s.id = i.state_id),
                        'project_detail', (SELECT jsonb_build_object('id', pr.id, 'identifier', pr.identifier, 'name', pr.name, 'cover_image', pr.cover_image, 'icon_prop', pr.icon_prop, 'emoji', pr.emoji, 'description', pr.description, 'logo_props', pr.logo_props) FROM projects pr WHERE pr.id = i.project_id),
                        'label_details', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', l.id, 'name', l.name, 'color', l.color)) FROM issue_labels il JOIN labels l ON l.id = il.label_id AND l.deleted_at IS NULL WHERE il.issue_id = i.id AND il.deleted_at IS NULL), '[]'::jsonb),
                        'assignee_details', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', u.id, 'first_name', u.first_name, 'last_name', u.last_name, 'email', u.email, 'avatar', u.avatar, 'avatar_url', COALESCE(NULLIF(u.avatar, ''), CASE WHEN u.avatar_asset_id IS NOT NULL THEN '/api/assets/v2/static/' || u.avatar_asset_id || '/' ELSE NULL END), 'display_name', u.display_name)) FROM issue_assignees ia JOIN users u ON u.id = ia.assignee_id AND u.is_active WHERE ia.issue_id = i.id AND ia.deleted_at IS NULL), '[]'::jsonb),
                        'sub_issues_count', (SELECT count(*) FROM issues sub WHERE sub.parent_id = i.id AND sub.deleted_at IS NULL),
                        'attachment_count', (SELECT count(*) FROM file_assets fa WHERE fa.issue_id = i.id AND fa.entity_type = 'ISSUE_ATTACHMENT' AND fa.deleted_at IS NULL),
                        'link_count', (SELECT count(*) FROM issue_links il WHERE il.issue_id = i.id AND il.deleted_at IS NULL)
                    )
                )
            )
            FROM cycle_issues ci
            JOIN issues i ON i.id = ci.issue_id AND i.workspace_id = ci.workspace_id AND i.deleted_at IS NULL
            WHERE ci.issue_id = $1 AND ci.cycle_id = $2 AND ci.project_id = $3 AND ci.workspace_id = $4
              AND ci.deleted_at IS NULL",
        )
        .bind(issue_id)
        .bind(cycle_id)
        .bind(project_id)
        .bind(p.workspace_id()),
        &st.db,
    )
    .await
}

/// Remove one work item from a cycle (soft delete of the bridge row). Plane returns 204 even when absent.
async fn ci_destroy(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, cycle_id, issue_id)): Path<(String, Uuid, Uuid, Uuid)>,
) -> ApiResult<StatusCode> {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER])?;
    let mut tx = st.db.begin().await?;
    let result = sqlx::query(
        "UPDATE cycle_issues SET deleted_at = now(), updated_by_id = $5
         WHERE issue_id = $1 AND cycle_id = $2 AND project_id = $3 AND workspace_id = $4 AND deleted_at IS NULL",
    )
    .bind(issue_id)
    .bind(cycle_id)
    .bind(project_id)
    .bind(p.workspace_id())
    .bind(user.id)
    .execute(&mut *tx)
    .await?;
    if result.rows_affected() > 0 {
        let name: String =
            sqlx::query_scalar("SELECT name FROM cycles WHERE id=$1 AND project_id=$2 AND workspace_id=$3")
                .bind(cycle_id)
                .bind(project_id)
                .bind(p.workspace_id())
                .fetch_one(&mut *tx)
                .await?;
        crate::activity::grouping(
            &mut tx,
            issue_id,
            project_id,
            p.workspace_id(),
            user.id,
            "cycles",
            cycle_id,
            &name,
            false,
        )
        .await?;
    }
    tx.commit().await?;
    no_content()
}

/// Move incomplete work items (backlog, unstarted, started) to another cycle.
/// Stores the source cycle counts and distribution in `progress_snapshot` first, like Plane.
async fn transfer(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, cycle_id)): Path<(String, Uuid, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER])?;
    let Some(new_id) = uuid_of(&b, "new_cycle_id") else {
        return Err(ApiError::bad("New Cycle Id is required"));
    };
    let new_cycle: Option<(Option<DateTime<Utc>>,)> = sqlx::query_as(
        "SELECT end_date FROM cycles WHERE id = $1 AND project_id = $2 AND workspace_id = $3 AND deleted_at IS NULL",
    )
    .bind(new_id)
    .bind(project_id)
    .bind(p.workspace_id())
    .fetch_optional(&st.db)
    .await?;
    let (new_end,) = new_cycle.ok_or_else(|| ApiError::bad("Target cycle not found"))?;
    if new_end.is_some_and(|e| e < Utc::now()) {
        return Err(ApiError::bad(
            "The cycle where the issues are transferred is already completed",
        ));
    }
    let src_dates: Option<CycleDatesRow> = sqlx::query_as(
        "SELECT start_date, end_date FROM cycles WHERE id = $1 AND project_id = $2 AND workspace_id = $3 AND deleted_at IS NULL",
    )
    .bind(cycle_id)
    .bind(project_id)
    .bind(p.workspace_id())
    .fetch_optional(&st.db)
    .await?;
    let Some((src_start, src_end)) = src_dates else {
        return Err(ApiError::bad("Source cycle not found"));
    };
    let mut tx = st.db.begin().await?;
    // (total, completed, cancelled, started, unstarted, backlog)
    let c: (i64, i64, i64, i64, i64, i64) = sqlx::query_as(&format!(
        "SELECT count(*), count(*) FILTER (WHERE s.group = 'completed'), count(*) FILTER (WHERE s.group = 'cancelled'),
            count(*) FILTER (WHERE s.group = 'started'), count(*) FILTER (WHERE s.group = 'unstarted'),
            count(*) FILTER (WHERE s.group = 'backlog')
         FROM cycle_issues ci JOIN issues i ON i.id = ci.issue_id AND {ACTIVE}
         LEFT JOIN states s ON s.id = i.state_id
         WHERE ci.cycle_id = $1 AND ci.project_id = $2 AND ci.workspace_id = $3 AND ci.deleted_at IS NULL"
    ))
    .bind(cycle_id)
    .bind(project_id)
    .bind(p.workspace_id())
    .fetch_one(&mut *tx)
    .await?;
    let distribution = compute_cycle_distribution(
        &mut tx,
        p.workspace_id(),
        project_id,
        cycle_id,
        src_start,
        src_end,
        "issues",
        None,
    )
    .await?;
    let has_points: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM projects p JOIN estimates e ON e.id = p.estimate_id
         WHERE p.id = $1 AND p.workspace_id = $2 AND p.deleted_at IS NULL AND e.deleted_at IS NULL AND e.type = 'points')",
    )
    .bind(project_id)
    .bind(p.workspace_id())
    .fetch_one(&mut *tx)
    .await?;
    let estimate_distribution = if has_points {
        compute_cycle_distribution(
            &mut tx,
            p.workspace_id(),
            project_id,
            cycle_id,
            src_start,
            src_end,
            "points",
            None,
        )
        .await?
    } else {
        json!({})
    };
    let snapshot = json!({
        "total_issues": c.0,
        "completed_issues": c.1,
        "cancelled_issues": c.2,
        "started_issues": c.3,
        "unstarted_issues": c.4,
        "backlog_issues": c.5,
        "distribution": distribution,
        "estimate_distribution": estimate_distribution,
    });
    sqlx::query("UPDATE cycles SET progress_snapshot = $2 WHERE id = $1")
        .bind(cycle_id)
        .bind(snapshot)
        .execute(&mut *tx)
        .await?;
    let moved: Vec<Uuid> = sqlx::query_scalar(&format!(
        "UPDATE cycle_issues ci SET cycle_id = $1, updated_by_id = $2, updated_at = now()
         WHERE ci.cycle_id = $3 AND ci.project_id = $4 AND ci.workspace_id = $5 AND ci.deleted_at IS NULL
           AND ci.issue_id IN (SELECT i.id FROM issues i JOIN states s ON s.id = i.state_id
               WHERE s.group = ANY($6) AND {ACTIVE}) RETURNING ci.issue_id"
    ))
    .bind(new_id)
    .bind(user.id)
    .bind(cycle_id)
    .bind(project_id)
    .bind(p.workspace_id())
    .bind(vec!["backlog", "unstarted", "started"])
    .fetch_all(&mut *tx)
    .await?;
    let names: Vec<(Uuid, String)> = sqlx::query_as(
        "SELECT id,name FROM cycles WHERE id=ANY($1) AND project_id=$2 AND workspace_id=$3 AND deleted_at IS NULL",
    )
    .bind(vec![cycle_id, new_id])
    .bind(project_id)
    .bind(p.workspace_id())
    .fetch_all(&mut *tx)
    .await?;
    let old_name = names
        .iter()
        .find(|(id, _)| *id == cycle_id)
        .map(|(_, name)| name.as_str())
        .unwrap_or("");
    let new_name = names
        .iter()
        .find(|(id, _)| *id == new_id)
        .map(|(_, name)| name.as_str())
        .unwrap_or("");
    for issue in moved {
        let comment = format!("updated cycle from {old_name}\n                to {new_name}");
        let mut event =
            crate::activity::ActivityEvent::new(issue, project_id, p.workspace_id(), user.id, "updated", &comment);
        event.field = Some("cycles");
        event.old_value = Some(old_name);
        event.new_value = Some(new_name);
        event.old_identifier = Some(cycle_id);
        event.new_identifier = Some(new_id);
        crate::activity::record(&mut *tx, event).await?;
    }
    tx.commit().await?;
    Ok(Json(json!({"message": "Success"})))
}

/// `GET /api/workspaces/{slug}/cycles/`: non-archived cycles of every project the user is an active
/// member of (Plane's `WorkspaceCyclesEndpoint`). Reuses the per-project shape.
async fn workspace_list(State(st): State<AppState>, user: CurrentUser, Path(slug): Path<String>) -> ApiResult {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    let projects: Vec<(Uuid, String, bool)> = sqlx::query_as(
        "SELECT pm.project_id, p.timezone, (pm.role = 5 AND NOT COALESCE(p.guest_view_all_features, false))
         FROM project_members pm JOIN projects p ON p.id = pm.project_id
         WHERE pm.workspace_id = $1 AND pm.member_id = $2 AND pm.is_active AND pm.deleted_at IS NULL
           AND p.deleted_at IS NULL AND p.archived_at IS NULL",
    )
    .bind(ws.workspace_id)
    .bind(user.id)
    .fetch_all(&st.db)
    .await?;
    let sql = format!(
        "{} AND c.archived_at IS NULL ORDER BY c.created_at DESC",
        cycle_select("TRUE")
    );
    let mut out = Vec::new();
    for (project_id, tz, restricted) in projects {
        let rows: Vec<Value> = sqlx::query_scalar(&sql)
            .bind(project_id)
            .bind(ws.workspace_id)
            .bind(user.id)
            .bind(restricted)
            .fetch_all(&st.db)
            .await?;
        out.extend(rows.into_iter().map(|mut row| {
            localize_cycle_row(&mut row, Some(&tz));
            if let Some(obj) = row.as_object_mut() {
                for key in [
                    "archived_at",
                    "assignee_ids",
                    "created_by",
                    "is_favorite",
                    "status",
                    "version",
                ] {
                    obj.remove(key);
                }
            }
            row
        }));
    }
    Ok(Json(Value::Array(out)))
}
