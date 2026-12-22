//! Projects, project members, invites, identifiers, favorites, deploy boards.
use axum::{
    Json, Router,
    extract::{Path, Query, State},
    http::StatusCode,
    routing::{get, post},
};
use serde_json::{Value, json};
use std::collections::HashMap;
use uuid::Uuid;

use crate::common::*;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/project-deploy-boards/",
            get(get_board).post(create_board),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/project-deploy-boards/{board_id}/",
            get(retrieve_board).patch(update_board).delete(delete_board),
        )
        .route(
            "/api/users/me/workspaces/{slug}/projects/invitations/",
            get(my_project_invitations).post(join_projects),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/join/{invite_id}/",
            get(public_project_invite).post(accept_invite),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/invitations/",
            get(invitations_list).post(invitations_create),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/invitations/{pk}/",
            get(invitations_retrieve).delete(invitations_destroy),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/project-estimates/",
            get(project_estimates),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/preferences/member/{member_id}/",
            get(member_preferences_get).patch(member_preferences_patch),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/bulk-create-labels/",
            post(bulk_create_labels),
        )
        .route("/api/workspaces/{slug}/labels/", get(workspace_labels))
        .route("/api/workspaces/{slug}/estimates/", get(workspace_estimates))
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/user-properties/",
            get(get_properties).patch(update_properties),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/estimates/",
            get(estimates).post(create_estimate),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/estimates/{estimate_id}/",
            get(get_estimate).patch(update_estimate).delete(delete_estimate),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/estimates/{estimate_id}/estimate-points/",
            axum::routing::post(create_point),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/estimates/{estimate_id}/estimate-points/{point_id}/",
            axum::routing::patch(update_point).delete(delete_point),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/issue-labels/",
            get(labels).post(create_label),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/issue-labels/{label_id}/",
            get(label).put(update_label).patch(update_label).delete(delete_label),
        )
        .route(
            "/api/workspaces/{slug}/project-identifiers/",
            get(project_identifiers).delete(delete_identifier),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/members/",
            get(members).post(add_members),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/members/{member_id}/",
            get(retrieve_member).patch(update_member).delete(remove_member),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/members/leave/",
            axum::routing::post(leave_project),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/project-members/me/",
            get(my_membership),
        )
        .route(
            "/api/workspaces/{slug}/user-favorite-projects/",
            get(favorites).post(add_favorite),
        )
        .route(
            "/api/workspaces/{slug}/user-favorite-projects/{project_id}/",
            axum::routing::delete(remove_favorite),
        )
        .route("/api/workspaces/{slug}/projects/", get(list_projects).post(create))
        .route("/api/workspaces/{slug}/projects/details/", get(list_project_details))
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/",
            get(retrieve).patch(update).delete(destroy),
        )
        .route(
            "/api/workspaces/{slug}/projects/{project_id}/archive/",
            axum::routing::post(archive).delete(unarchive),
        )
}

const LABEL_JSON: &str = "jsonb_build_object('id', id, 'name', name, 'color', color, 'parent', parent_id, 'project_id', project_id, 'workspace_id', workspace_id, 'sort_order', sort_order)";

const BOARD_JSON: &str = "(to_jsonb(d)-'workspace_id'-'project_id'-'intake_id'-'created_by_id'-'updated_by_id') || jsonb_build_object('workspace',d.workspace_id,'project',d.project_id,'intake',d.intake_id,'created_by',d.created_by_id,'updated_by',d.updated_by_id,'project_details',jsonb_build_object('id',p.id,'name',p.name,'identifier',p.identifier,'description',p.description,'cover_image',p.cover_image,'cover_image_url',p.cover_image,'logo_props',p.logo_props),'workspace_detail',jsonb_build_object('id',w.id,'name',w.name,'slug',w.slug))";

async fn public_project_invite(
    State(st): State<AppState>,
    Path((slug, project, id)): Path<(String, Uuid, Uuid)>,
) -> ApiResult {
    json_row(sqlx::query_scalar("SELECT jsonb_build_object('id',i.id,'role',i.role,'message',i.message,'accepted',i.accepted,'responded_at',i.responded_at,'project',jsonb_build_object('id',p.id,'name',p.name,'identifier',p.identifier,'description',p.description,'logo_props',p.logo_props,'cover_image',p.cover_image,'cover_image_url',p.cover_image),'workspace',jsonb_build_object('id',w.id,'name',w.name,'slug',w.slug,'logo',w.logo)) FROM project_member_invites i JOIN projects p ON p.id=i.project_id AND p.workspace_id=i.workspace_id JOIN workspaces w ON w.id=i.workspace_id WHERE w.slug=$1 AND p.id=$2 AND i.id=$3 AND i.deleted_at IS NULL AND p.deleted_at IS NULL AND w.deleted_at IS NULL")
        .bind(slug).bind(project).bind(id), &st.db).await
}

async fn retrieve_board(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project, id)): Path<(String, Uuid, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project).await?;
    p.require(&[ADMIN])?;
    json_row(sqlx::query_scalar(&format!("SELECT {BOARD_JSON} FROM deploy_boards d JOIN projects p ON p.id=d.project_id AND p.workspace_id=d.workspace_id JOIN workspaces w ON w.id=d.workspace_id WHERE d.workspace_id=$1 AND d.project_id=$2 AND d.id=$3 AND d.entity_name='project' AND d.entity_identifier=$2 AND d.deleted_at IS NULL"))
        .bind(p.workspace_id()).bind(project).bind(id), &st.db).await
}

async fn delete_board(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project, id)): Path<(String, Uuid, Uuid)>,
) -> ApiResult<StatusCode> {
    let p = require_project(&st.db, &user, &slug, project).await?;
    p.require(&[ADMIN])?;
    let r = sqlx::query("UPDATE deploy_boards SET deleted_at=now() WHERE workspace_id=$1 AND project_id=$2 AND id=$3 AND entity_name='project' AND entity_identifier=$2 AND deleted_at IS NULL")
        .bind(p.workspace_id()).bind(project).bind(id).execute(&st.db).await?;
    if r.rows_affected() == 0 {
        return Err(ApiError::not_found());
    }
    no_content()
}

async fn delete_identifier(
    State(st): State<AppState>,
    user: CurrentUser,
    Path(slug): Path<String>,
    Json(b): Json<Value>,
) -> ApiResult<StatusCode> {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    ws.require(&[ADMIN])?;
    let name = s(&b, "name").unwrap_or("").trim().to_uppercase();
    if name.is_empty() {
        return Err(ApiError::bad("Name is required"));
    }
    let used: bool = sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM projects WHERE workspace_id=$1 AND identifier=$2 AND deleted_at IS NULL)",
    )
    .bind(ws.workspace_id)
    .bind(&name)
    .fetch_one(&st.db)
    .await?;
    if used {
        return Err(ApiError::bad("Cannot delete an identifier of an existing project"));
    }
    sqlx::query(
        "UPDATE project_identifiers SET deleted_at=now() WHERE workspace_id=$1 AND name=$2 AND deleted_at IS NULL",
    )
    .bind(ws.workspace_id)
    .bind(name)
    .execute(&st.db)
    .await?;
    no_content()
}

async fn get_board(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project)): Path<(String, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    let sql = format!(
        "SELECT {BOARD_JSON} FROM deploy_boards d JOIN projects p ON p.id=d.project_id AND p.workspace_id=d.workspace_id JOIN workspaces w ON w.id=d.workspace_id WHERE d.workspace_id=$1 AND d.project_id=$2 AND d.entity_name='project' AND d.entity_identifier=$2 AND d.deleted_at IS NULL"
    );
    let row: Option<Value> = sqlx::query_scalar(&sql)
        .bind(p.workspace_id())
        .bind(project)
        .fetch_optional(&st.db)
        .await?;
    Ok(Json(row.unwrap_or_else(|| json!({}))))
}

async fn create_board(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project)): Path<(String, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project).await?;
    p.require(&[ADMIN])?;
    let intake = uuid_of(&b, "intake");
    if b.get("intake").is_some_and(|x| !x.is_null()) && intake.is_none() {
        return Err(ApiError::bad("Invalid intake"));
    }
    if let Some(id) = intake {
        let valid:bool=sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM intakes WHERE id=$1 AND project_id=$2 AND workspace_id=$3 AND deleted_at IS NULL)").bind(id).bind(project).bind(p.workspace_id()).fetch_one(&st.db).await?;
        if !valid {
            return Err(ApiError::bad("Invalid intake"));
        }
    }
    let views = b
        .get("views")
        .cloned()
        .unwrap_or_else(|| json!({"list":true,"kanban":true,"calendar":true,"gantt":true,"spreadsheet":true}));
    sqlx::query("INSERT INTO deploy_boards (workspace_id,project_id,entity_identifier,entity_name,anchor,intake_id,view_props,is_comments_enabled,is_reactions_enabled,is_votes_enabled,created_by_id,updated_by_id) VALUES ($1,$2,$2,'project',replace(gen_random_uuid()::text,'-',''),$3,$4,$5,$6,$7,$8,$8) ON CONFLICT (entity_name,entity_identifier) WHERE deleted_at IS NULL DO UPDATE SET intake_id=EXCLUDED.intake_id,view_props=EXCLUDED.view_props,is_comments_enabled=EXCLUDED.is_comments_enabled,is_reactions_enabled=EXCLUDED.is_reactions_enabled,is_votes_enabled=EXCLUDED.is_votes_enabled,updated_by_id=EXCLUDED.updated_by_id,updated_at=now() WHERE deploy_boards.workspace_id=EXCLUDED.workspace_id AND deploy_boards.project_id=EXCLUDED.project_id").bind(p.workspace_id()).bind(project).bind(intake).bind(views).bind(b.get("is_comments_enabled").and_then(Value::as_bool).unwrap_or(false)).bind(b.get("is_reactions_enabled").and_then(Value::as_bool).unwrap_or(false)).bind(b.get("is_votes_enabled").and_then(Value::as_bool).unwrap_or(false)).bind(user.id).execute(&st.db).await?;
    get_board(State(st), user, Path((slug, project))).await
}

async fn update_board(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project, id)): Path<(String, Uuid, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project).await?;
    p.require(&[ADMIN])?;
    if b.get("intake").is_some() {
        return Err(ApiError::bad("Use board creation to change intake"));
    }
    for key in [
        "is_comments_enabled",
        "is_reactions_enabled",
        "is_votes_enabled",
        "is_activity_enabled",
        "is_disabled",
    ] {
        if b.get(key).is_some_and(|v| !v.is_boolean()) {
            return Err(ApiError::bad(format!("Invalid {key}")));
        }
    }
    let r=sqlx::query("UPDATE deploy_boards SET is_comments_enabled=COALESCE($4,is_comments_enabled),is_reactions_enabled=COALESCE($5,is_reactions_enabled),is_votes_enabled=COALESCE($6,is_votes_enabled),is_activity_enabled=COALESCE($7,is_activity_enabled),is_disabled=COALESCE($8,is_disabled),view_props=COALESCE($9,view_props),updated_by_id=$10,updated_at=now() WHERE workspace_id=$1 AND project_id=$2 AND id=$3 AND entity_name='project' AND entity_identifier=$2 AND deleted_at IS NULL").bind(p.workspace_id()).bind(project).bind(id).bind(b.get("is_comments_enabled").and_then(Value::as_bool)).bind(b.get("is_reactions_enabled").and_then(Value::as_bool)).bind(b.get("is_votes_enabled").and_then(Value::as_bool)).bind(b.get("is_activity_enabled").and_then(Value::as_bool)).bind(b.get("is_disabled").and_then(Value::as_bool)).bind(b.get("view_props")).bind(user.id).execute(&st.db).await?;
    if r.rows_affected() == 0 {
        return Err(ApiError::not_found());
    }
    get_board(State(st), user, Path((slug, project))).await
}

async fn join_projects(
    State(st): State<AppState>,
    user: CurrentUser,
    Path(slug): Path<String>,
    Json(b): Json<Value>,
) -> ApiResult<(StatusCode, Json<Value>)> {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    ws.require(&[ADMIN, MEMBER])?;
    let ids = b
        .get("project_ids")
        .and_then(Value::as_array)
        .ok_or_else(|| ApiError::bad("project_ids is required"))?;
    let mut tx = st.db.begin().await?;
    for v in ids {
        let id = v
            .as_str()
            .and_then(|s| Uuid::parse_str(s).ok())
            .ok_or_else(|| ApiError::bad("Invalid project id"))?;
        let network: i16 =
            sqlx::query_scalar("SELECT network FROM projects WHERE id=$1 AND workspace_id=$2 AND deleted_at IS NULL")
                .bind(id)
                .bind(ws.workspace_id)
                .fetch_one(&mut *tx)
                .await?;
        if network != 2 && !ws.is_admin() {
            return Err(ApiError::forbidden());
        }
        let revoked: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM project_members WHERE workspace_id=$1 AND project_id=$2 AND member_id=$3 AND NOT is_active AND updated_by_id IS DISTINCT FROM member_id AND deleted_at IS NULL)").bind(ws.workspace_id).bind(id).bind(user.id).fetch_one(&mut *tx).await?;
        if revoked {
            return Err(ApiError::forbidden());
        }
        sqlx::query("INSERT INTO project_members (workspace_id,project_id,member_id,role,created_by_id,updated_by_id) VALUES ($1,$2,$3,$4,$3,$3) ON CONFLICT (project_id,member_id) WHERE deleted_at IS NULL DO UPDATE SET is_active=true,role=EXCLUDED.role,updated_at=now(),updated_by_id=EXCLUDED.updated_by_id WHERE NOT project_members.is_active AND project_members.updated_by_id=project_members.member_id").bind(ws.workspace_id).bind(id).bind(user.id).bind(ws.role).execute(&mut *tx).await?;
        sqlx::query("INSERT INTO project_user_properties (workspace_id,project_id,user_id,created_by_id,updated_by_id) VALUES ($1,$2,$3,$3,$3) ON CONFLICT DO NOTHING").bind(ws.workspace_id).bind(id).bind(user.id).execute(&mut *tx).await?;
    }
    tx.commit().await?;
    Ok((
        StatusCode::CREATED,
        Json(json!({"message":"Projects joined successfully"})),
    ))
}

async fn accept_invite(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project, invite)): Path<(String, Uuid, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult {
    let token = s(&b, "token")
        .filter(|v| !v.is_empty())
        .ok_or_else(ApiError::forbidden)?;
    let accepted = b
        .get("accepted")
        .and_then(Value::as_bool)
        .ok_or_else(|| ApiError::bad("`accepted` must be a boolean"))?;
    type InviteAcceptRow = (Uuid, i16, String, String, Option<chrono::DateTime<chrono::Utc>>);
    let mut tx = st.db.begin().await?;
    let row:Option<InviteAcceptRow>=sqlx::query_as("SELECT i.workspace_id,i.role,i.email,i.token,i.responded_at FROM project_member_invites i JOIN workspaces w ON w.id=i.workspace_id AND w.deleted_at IS NULL JOIN projects p ON p.id=i.project_id AND p.workspace_id=i.workspace_id AND p.deleted_at IS NULL WHERE i.id=$1 AND i.project_id=$2 AND w.slug=$3 AND i.deleted_at IS NULL FOR UPDATE OF i").bind(invite).bind(project).bind(&slug).fetch_optional(&mut *tx).await?;
    let (workspace, role, email, expected, responded) = row.ok_or_else(ApiError::not_found)?;
    if token != expected || !email.eq_ignore_ascii_case(&user.email) {
        return Err(ApiError::forbidden());
    }
    if responded.is_some() {
        return Err(ApiError::bad("You have already responded to the invitation request"));
    }
    if ![5, 15, 20].contains(&role) {
        return Err(ApiError::bad("Invalid invitation role"));
    }
    sqlx::query("UPDATE project_member_invites SET accepted=$4,responded_at=now(),updated_at=now(),updated_by_id=$5 WHERE id=$1 AND project_id=$2 AND workspace_id=$3").bind(invite).bind(project).bind(workspace).bind(accepted).bind(user.id).execute(&mut *tx).await?;
    if accepted {
        sqlx::query("INSERT INTO workspace_members (workspace_id,member_id,role,created_by_id,updated_by_id) VALUES ($1,$2,$3,$2,$2) ON CONFLICT (workspace_id,member_id) WHERE deleted_at IS NULL DO UPDATE SET role=CASE WHEN NOT workspace_members.is_active THEN EXCLUDED.role ELSE workspace_members.role END,is_active=true,updated_at=now()").bind(workspace).bind(user.id).bind(if role>=15 {15i16} else {role}).execute(&mut *tx).await?;
        sqlx::query("INSERT INTO project_members (workspace_id,project_id,member_id,role,created_by_id,updated_by_id) VALUES ($1,$2,$3,$4,$3,$3) ON CONFLICT (project_id,member_id) WHERE deleted_at IS NULL DO UPDATE SET is_active=true,role=EXCLUDED.role,updated_at=now()").bind(workspace).bind(project).bind(user.id).bind(role).execute(&mut *tx).await?;
    }
    tx.commit().await?;
    Ok(Json(
        json!({"message":if accepted {"Project Invitation Accepted"} else {"Project Invitation was not accepted"}}),
    ))
}

fn parse_member_additions(members: &[Value]) -> Result<Vec<(Uuid, i16)>, ApiError> {
    let mut seen = std::collections::HashSet::with_capacity(members.len());
    let mut parsed = Vec::with_capacity(members.len());
    for member in members {
        if !member.is_object() {
            return Err(ApiError::bad("Invalid member"));
        }
        let id = uuid_of(member, "member_id").ok_or_else(|| ApiError::bad("Invalid member_id"))?;
        let role = match member.get("role") {
            None => 5,
            Some(v) => v
                .as_i64()
                .filter(|r| [5, 15, 20].contains(r))
                .ok_or_else(|| ApiError::bad("Invalid role"))? as i16,
        };
        if !seen.insert(id) {
            return Err(ApiError::bad("Each member can only be added once"));
        }
        parsed.push((id, role));
    }
    Ok(parsed)
}

async fn add_members(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project)): Path<(String, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult<(StatusCode, Json<Value>)> {
    let p = require_project(&st.db, &user, &slug, project).await?;
    p.require(&[ADMIN])?;
    let ws = require_workspace(&st.db, &user, &slug).await?;
    let requested = b
        .get("members")
        .and_then(Value::as_array)
        .filter(|v| !v.is_empty())
        .ok_or_else(|| ApiError::bad("At least one member is required"))?;
    let parsed = parse_member_additions(requested)?;
    let mut tx = st.db.begin().await?;
    for &(id, role) in &parsed {
        let ws_role: i16 = sqlx::query_scalar(
            "SELECT role FROM workspace_members WHERE workspace_id=$1 AND member_id=$2 AND is_active AND deleted_at IS NULL",
        )
        .bind(p.workspace_id())
        .bind(id)
        .fetch_optional(&mut *tx)
        .await?
        .ok_or_else(|| ApiError::bad("Invalid workspace member"))?;
        if ws_role == 20 && role != 20 {
            return Err(ApiError::bad(
                "You cannot add a user with role lower than the workspace role",
            ));
        }
        if ws_role == 5 && role != 5 {
            return Err(ApiError::bad(
                "You cannot add a user with role higher than the workspace role",
            ));
        }
        if !ws.is_admin() {
            let existing: Option<i16> = sqlx::query_scalar(
                "SELECT role FROM project_members WHERE workspace_id=$1 AND project_id=$2 AND member_id=$3 AND is_active AND deleted_at IS NULL",
            )
            .bind(p.workspace_id())
            .bind(project)
            .bind(id)
            .fetch_optional(&mut *tx)
            .await?;
            if existing.is_some_and(|r| r != role && r >= p.role) {
                return Err(ApiError::bad(
                    "You cannot update the role of a member with a role equal to or higher than your own",
                ));
            }
        }
        sqlx::query("INSERT INTO project_members (workspace_id,project_id,member_id,role,created_by_id,updated_by_id) VALUES ($1,$2,$3,$4,$5,$5) ON CONFLICT (project_id,member_id) WHERE deleted_at IS NULL DO UPDATE SET role=EXCLUDED.role,is_active=true,updated_at=now(),updated_by_id=EXCLUDED.updated_by_id").bind(p.workspace_id()).bind(project).bind(id).bind(role).bind(user.id).execute(&mut *tx).await?;
        sqlx::query("INSERT INTO project_user_properties (workspace_id,project_id,user_id,created_by_id,updated_by_id) VALUES ($1,$2,$3,$4,$4) ON CONFLICT DO NOTHING").bind(p.workspace_id()).bind(project).bind(id).bind(user.id).execute(&mut *tx).await?;
    }
    tx.commit().await?;
    // Plane: project_add_user_email per added member (project_addition.html template).
    let (project_name, workspace_name, inviter): (String, String, String) = sqlx::query_as(
        "SELECT p.name, w.name, COALESCE(NULLIF(u.first_name,''), NULLIF(u.display_name,''), u.email)
         FROM projects p JOIN workspaces w ON w.id = p.workspace_id JOIN users u ON u.id = $3
         WHERE p.id = $1 AND p.workspace_id = $2",
    )
    .bind(project)
    .bind(p.workspace_id())
    .bind(user.id)
    .fetch_one(&st.db)
    .await?;
    for &(id, _) in &parsed {
        let Ok(email) = sqlx::query_scalar::<_, String>("SELECT u.email FROM users u WHERE u.id = $1")
            .bind(id)
            .fetch_one(&st.db)
            .await
        else {
            continue;
        };
        let url = format!(
            "{}/{}/projects/{}/issues",
            st.cfg.web_url.trim_end_matches('/'),
            slug,
            project
        );
        let (html, text) =
            crate::outbound::project_addition_mail(&project_name, &workspace_name, &email, &inviter, &url);
        crate::outbound::send_mail_bg(
            &st,
            email,
            "You have been invited to a Saturn project".into(),
            html,
            text,
        );
    }
    let Json(rows) = members(State(st), user, Path((slug, project))).await?;
    Ok((StatusCode::CREATED, Json(rows)))
}

async fn update_member(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project, id)): Path<(String, Uuid, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project).await?;
    p.require(&[ADMIN])?;
    let ws = require_workspace(&st.db, &user, &slug).await?;
    let (target,target_role,workspace_role):(Uuid,i16,i16)=sqlx::query_as("SELECT pm.member_id,pm.role,wm.role FROM project_members pm JOIN workspace_members wm ON wm.member_id=pm.member_id AND wm.workspace_id=pm.workspace_id AND wm.is_active AND wm.deleted_at IS NULL WHERE pm.id=$1 AND pm.project_id=$2 AND pm.workspace_id=$3 AND pm.is_active AND pm.deleted_at IS NULL").bind(id).bind(project).bind(p.workspace_id()).fetch_one(&st.db).await?;
    if b.get("preferences").is_some() || b.get("view_props").is_some() || b.get("default_props").is_some() {
        if target != user.id {
            return Err(ApiError::forbidden());
        }
        return Err(ApiError::bad("Personal settings are not supported here"));
    }
    if !ws.is_admin() && (target == user.id || target_role >= 20) {
        return Err(ApiError::forbidden());
    }
    let role = if let Some(v) = b.get("role") {
        let r = v
            .as_i64()
            .filter(|r| [5, 15, 20].contains(r))
            .ok_or_else(|| ApiError::bad("Invalid role"))?;
        if (workspace_role == 5 && r != 5) || (!ws.is_admin() && r >= 20) {
            return Err(ApiError::forbidden());
        }
        Some(r as i16)
    } else {
        None
    };
    let active = if let Some(v) = b.get("is_active") {
        Some(v.as_bool().ok_or_else(|| ApiError::bad("Invalid active status"))?)
    } else {
        None
    };
    let sql = "UPDATE project_members SET role=COALESCE($4,role),is_active=COALESCE($5,is_active),updated_by_id=$6,updated_at=now() WHERE id=$1 AND project_id=$2 AND workspace_id=$3 AND deleted_at IS NULL RETURNING to_jsonb(project_members) - 'preferences' - 'view_props' - 'default_props'";
    json_row(
        sqlx::query_scalar(sql)
            .bind(id)
            .bind(project)
            .bind(p.workspace_id())
            .bind(role)
            .bind(active)
            .bind(user.id),
        &st.db,
    )
    .await
}

async fn remove_member(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project, id)): Path<(String, Uuid, Uuid)>,
) -> ApiResult<StatusCode> {
    let p = require_project(&st.db, &user, &slug, project).await?;
    p.require(&[ADMIN])?;
    let r=sqlx::query("UPDATE project_members SET is_active=false,updated_at=now(),updated_by_id=$4 WHERE id=$1 AND project_id=$2 AND workspace_id=$3 AND member_id<>$4 AND role<=20 AND is_active AND deleted_at IS NULL").bind(id).bind(project).bind(p.workspace_id()).bind(user.id).execute(&st.db).await?;
    if r.rows_affected() == 0 {
        return Err(ApiError::not_found());
    }
    no_content()
}

async fn leave_project(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project)): Path<(String, Uuid)>,
) -> ApiResult<StatusCode> {
    let p = require_project(&st.db, &user, &slug, project).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    let mut tx = st.db.begin().await?;
    sqlx::query("SELECT id FROM projects WHERE id=$1 AND workspace_id=$2 FOR UPDATE")
        .bind(project)
        .bind(p.workspace_id())
        .fetch_one(&mut *tx)
        .await?;
    let (role,):(i16,)=sqlx::query_as("SELECT role FROM project_members WHERE workspace_id=$1 AND project_id=$2 AND member_id=$3 AND is_active AND deleted_at IS NULL").bind(p.workspace_id()).bind(project).bind(user.id).fetch_one(&mut *tx).await?;
    if role == 20 {
        let count:i64=sqlx::query_scalar("SELECT count(*) FROM project_members WHERE workspace_id=$1 AND project_id=$2 AND role=20 AND is_active AND deleted_at IS NULL").bind(p.workspace_id()).bind(project).fetch_one(&mut *tx).await?;
        if count <= 1 {
            return Err(ApiError::bad("The only project admin cannot leave"));
        }
    }
    sqlx::query("UPDATE project_members SET is_active=false,updated_at=now(),updated_by_id=$3 WHERE workspace_id=$1 AND project_id=$2 AND member_id=$3 AND is_active AND deleted_at IS NULL").bind(p.workspace_id()).bind(project).bind(user.id).execute(&mut *tx).await?;
    tx.commit().await?;
    no_content()
}

async fn get_estimate(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project, estimate)): Path<(String, Uuid, Uuid)>,
) -> ApiResult {
    let Json(rows) = estimates(State(st), user, Path((slug, project))).await?;
    rows.as_array()
        .and_then(|v| v.iter().find(|x| x["id"].as_str() == Some(&estimate.to_string())))
        .cloned()
        .map(Json)
        .ok_or_else(ApiError::not_found)
}

async fn create_estimate(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project)): Path<(String, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project).await?;
    p.require(&[ADMIN, MEMBER])?;
    let e = b
        .get("estimate")
        .and_then(Value::as_object)
        .ok_or_else(|| ApiError::bad("Estimate is required"))?;
    let name = e
        .get("name")
        .and_then(Value::as_str)
        .filter(|v| !v.is_empty() && v.len() <= 255)
        .ok_or_else(|| ApiError::bad("Invalid estimate name"))?;
    let kind = e.get("type").and_then(Value::as_str).unwrap_or("categories");
    if kind.len() > 255 {
        return Err(ApiError::bad("Invalid estimate type"));
    }
    let points = b
        .get("estimate_points")
        .and_then(Value::as_array)
        .ok_or_else(|| ApiError::bad("Estimate points are required"))?;
    for point in points {
        validate_point(point, true, kind)?;
    }
    let mut tx = st.db.begin().await?;
    let id:Uuid=sqlx::query_scalar("INSERT INTO estimates (workspace_id,project_id,name,type,last_used,created_by_id,updated_by_id) VALUES ($1,$2,$3,$4,$5,$6,$6) RETURNING id").bind(p.workspace_id()).bind(project).bind(name).bind(kind).bind(e.get("last_used").and_then(Value::as_bool).unwrap_or(false)).bind(user.id).fetch_one(&mut *tx).await?;
    for point in points {
        sqlx::query("INSERT INTO estimate_points (workspace_id,project_id,estimate_id,key,value,description,created_by_id,updated_by_id) VALUES ($1,$2,$3,$4,$5,$6,$7,$7)").bind(p.workspace_id()).bind(project).bind(id).bind(point["key"].as_i64().unwrap() as i32).bind(s(point,"value").unwrap()).bind(s(point,"description").unwrap_or("")).bind(user.id).execute(&mut *tx).await?;
    }
    tx.commit().await?;
    get_estimate(State(st), user, Path((slug, project, id))).await
}

fn validate_point(b: &Value, required: bool, estimate_type: &str) -> Result<(), ApiError> {
    if required || b.get("key").is_some() {
        let k = b
            .get("key")
            .and_then(Value::as_i64)
            .ok_or_else(|| ApiError::bad("Invalid key"))?;
        if i32::try_from(k).is_err() {
            return Err(ApiError::bad("Invalid key"));
        }
    }
    if required || b.get("value").is_some() {
        let val = s(b, "value")
            .filter(|v| !v.is_empty() && v.chars().count() <= 20)
            .ok_or_else(|| ApiError::bad("Invalid value"))?;
        if estimate_type == "points" && !is_numeric_estimate(val) {
            return Err(ApiError::bad(NON_NUMERIC_ESTIMATE_ERROR));
        }
    }
    Ok(())
}

async fn update_estimate(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project, id)): Path<(String, Uuid, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project).await?;
    p.require(&[ADMIN, MEMBER])?;
    let points = b
        .get("estimate_points")
        .and_then(Value::as_array)
        .filter(|p| !p.is_empty())
        .ok_or_else(|| ApiError::bad("Estimate points are required"))?;
    let e = b.get("estimate").unwrap_or(&Value::Null);
    if s(e, "type").is_some_and(|t| t.len() > 255) {
        return Err(ApiError::bad("Invalid estimate type"));
    }
    let mut tx = st.db.begin().await?;
    let existing_type: Option<String> = sqlx::query_scalar(
        "SELECT type FROM estimates WHERE workspace_id=$1 AND project_id=$2 AND id=$3 AND deleted_at IS NULL FOR UPDATE",
    )
    .bind(p.workspace_id())
    .bind(project)
    .bind(id)
    .fetch_optional(&mut *tx)
    .await?;
    let Some(existing_type) = existing_type else {
        return Err(ApiError::not_found());
    };
    let target_type = s(e, "type").unwrap_or(&existing_type);
    let mut incoming_vals = std::collections::HashMap::new();
    for point in points {
        validate_point(point, false, target_type)?;
        let Some(pid) = uuid_of(point, "id") else {
            return Err(ApiError::bad("Invalid point id"));
        };
        incoming_vals.insert(pid, s(point, "value"));
    }
    if target_type == "points" {
        let existing_pts: Vec<(Uuid, String)> = sqlx::query_as(
            "SELECT id, value FROM estimate_points WHERE workspace_id=$1 AND project_id=$2 AND estimate_id=$3 AND deleted_at IS NULL",
        )
        .bind(p.workspace_id())
        .bind(project)
        .bind(id)
        .fetch_all(&mut *tx)
        .await?;
        for (epid, val) in existing_pts {
            let final_val = incoming_vals.get(&epid).and_then(|v| *v).unwrap_or(&val);
            if !is_numeric_estimate(final_val) {
                return Err(ApiError::bad(NON_NUMERIC_ESTIMATE_ERROR));
            }
        }
    }
    let r=sqlx::query("UPDATE estimates SET name=COALESCE($4,name),type=COALESCE($5,type),updated_at=now(),updated_by_id=$6 WHERE workspace_id=$1 AND project_id=$2 AND id=$3 AND deleted_at IS NULL").bind(p.workspace_id()).bind(project).bind(id).bind(s(e,"name")).bind(s(e,"type")).bind(user.id).execute(&mut *tx).await?;
    if r.rows_affected() == 0 {
        return Err(ApiError::not_found());
    }
    for point in points {
        let r=sqlx::query("UPDATE estimate_points SET key=COALESCE($5,key),value=COALESCE($6,value),updated_at=now(),updated_by_id=$7 WHERE workspace_id=$1 AND project_id=$2 AND estimate_id=$3 AND id=$4 AND deleted_at IS NULL").bind(p.workspace_id()).bind(project).bind(id).bind(uuid_of(point,"id")).bind(point.get("key").and_then(Value::as_i64).map(|n|n as i32)).bind(s(point,"value")).bind(user.id).execute(&mut *tx).await?;
        if r.rows_affected() == 0 {
            return Err(ApiError::not_found());
        }
    }
    tx.commit().await?;
    get_estimate(State(st), user, Path((slug, project, id))).await
}

async fn delete_estimate(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project, id)): Path<(String, Uuid, Uuid)>,
) -> ApiResult<StatusCode> {
    let p = require_project(&st.db, &user, &slug, project).await?;
    p.require(&[ADMIN, MEMBER])?;
    let r=sqlx::query("UPDATE estimates SET deleted_at=now(),updated_by_id=$4 WHERE workspace_id=$1 AND project_id=$2 AND id=$3 AND deleted_at IS NULL").bind(p.workspace_id()).bind(project).bind(id).bind(user.id).execute(&st.db).await?;
    if r.rows_affected() == 0 {
        return Err(ApiError::not_found());
    }
    no_content()
}

const POINT_JSON: &str = "(to_jsonb(estimate_points)-'workspace_id'-'project_id'-'estimate_id'-'created_by_id'-'updated_by_id') || jsonb_build_object('workspace',workspace_id,'project',project_id,'estimate',estimate_id,'created_by',created_by_id,'updated_by',updated_by_id)";

async fn create_point(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project, estimate)): Path<(String, Uuid, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project).await?;
    p.require(&[ADMIN, MEMBER])?;
    let kind: String = sqlx::query_scalar(
        "SELECT type FROM estimates WHERE id=$1 AND project_id=$2 AND workspace_id=$3 AND deleted_at IS NULL",
    )
    .bind(estimate)
    .bind(project)
    .bind(p.workspace_id())
    .fetch_optional(&st.db)
    .await?
    .ok_or_else(ApiError::not_found)?;
    validate_point(&b, true, &kind)?;
    json_row(sqlx::query_scalar(&format!("INSERT INTO estimate_points (workspace_id,project_id,estimate_id,key,value,description,created_by_id,updated_by_id) SELECT $1,$2,e.id,$4,$5,$6,$7,$7 FROM estimates e WHERE e.id=$3 AND e.project_id=$2 AND e.workspace_id=$1 AND e.deleted_at IS NULL RETURNING {POINT_JSON}")).bind(p.workspace_id()).bind(project).bind(estimate).bind(b["key"].as_i64().unwrap() as i32).bind(s(&b,"value")).bind(s(&b,"description").unwrap_or("")).bind(user.id),&st.db).await
}

async fn update_point(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project, estimate, id)): Path<(String, Uuid, Uuid, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project).await?;
    p.require(&[ADMIN, MEMBER])?;
    let kind: String = sqlx::query_scalar(
        "SELECT type FROM estimates WHERE id=$1 AND project_id=$2 AND workspace_id=$3 AND deleted_at IS NULL",
    )
    .bind(estimate)
    .bind(project)
    .bind(p.workspace_id())
    .fetch_optional(&st.db)
    .await?
    .ok_or_else(ApiError::not_found)?;
    validate_point(&b, false, &kind)?;
    json_row(sqlx::query_scalar(&format!("UPDATE estimate_points SET key=COALESCE($5,key),value=COALESCE($6,value),description=COALESCE($7,description),updated_at=now(),updated_by_id=$8 WHERE workspace_id=$1 AND project_id=$2 AND estimate_id=$3 AND id=$4 AND deleted_at IS NULL RETURNING {POINT_JSON}")).bind(p.workspace_id()).bind(project).bind(estimate).bind(id).bind(b.get("key").and_then(Value::as_i64).map(|v|v as i32)).bind(s(&b,"value")).bind(s(&b,"description")).bind(user.id),&st.db).await
}

async fn delete_point(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project, estimate, id)): Path<(String, Uuid, Uuid, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project).await?;
    p.require(&[ADMIN, MEMBER])?;
    let replacement = uuid_of(&b, "new_estimate_id");
    if b.get("new_estimate_id").is_some_and(|v| !v.is_null()) && replacement.is_none() {
        return Err(ApiError::bad("Invalid new estimate point"));
    }
    let mut tx = st.db.begin().await?;
    let key: i32=sqlx::query_scalar("SELECT key FROM estimate_points WHERE workspace_id=$1 AND project_id=$2 AND estimate_id=$3 AND id=$4 AND deleted_at IS NULL FOR UPDATE").bind(p.workspace_id()).bind(project).bind(estimate).bind(id).fetch_one(&mut *tx).await?;
    if let Some(new_id) = replacement {
        let valid:bool=sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM estimate_points WHERE workspace_id=$1 AND project_id=$2 AND estimate_id=$3 AND id=$4 AND id<>$5 AND deleted_at IS NULL)").bind(p.workspace_id()).bind(project).bind(estimate).bind(new_id).bind(id).fetch_one(&mut *tx).await?;
        if !valid {
            return Err(ApiError::bad("Invalid new estimate point"));
        }
    }
    sqlx::query("UPDATE issues SET estimate_point_id=$4,updated_at=now(),updated_by_id=$5 WHERE workspace_id=$1 AND project_id=$2 AND estimate_point_id=$3 AND deleted_at IS NULL").bind(p.workspace_id()).bind(project).bind(id).bind(replacement).bind(user.id).execute(&mut *tx).await?;
    sqlx::query("UPDATE estimate_points SET deleted_at=now(),updated_by_id=$5 WHERE workspace_id=$1 AND project_id=$2 AND estimate_id=$3 AND id=$4 AND deleted_at IS NULL").bind(p.workspace_id()).bind(project).bind(estimate).bind(id).bind(user.id).execute(&mut *tx).await?;
    let rows:Vec<Value>=sqlx::query_scalar(&format!("UPDATE estimate_points SET key=key-1,updated_at=now() WHERE workspace_id=$1 AND project_id=$2 AND estimate_id=$3 AND key>$4 AND deleted_at IS NULL RETURNING {POINT_JSON}")).bind(p.workspace_id()).bind(project).bind(estimate).bind(key).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    Ok(Json(json!(rows)))
}

async fn workspace_estimates(State(st): State<AppState>, user: CurrentUser, Path(slug): Path<String>) -> ApiResult {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    ws.require(&[ADMIN, MEMBER, GUEST])?;
    json_rows(sqlx::query_scalar("SELECT (to_jsonb(e)-'workspace_id'-'project_id'-'created_by_id'-'updated_by_id') || jsonb_build_object('workspace',e.workspace_id,'project',e.project_id,'created_by',e.created_by_id,'updated_by',e.updated_by_id,'points',COALESCE((SELECT jsonb_agg((to_jsonb(ep)-'workspace_id'-'project_id'-'estimate_id'-'created_by_id'-'updated_by_id') || jsonb_build_object('workspace',ep.workspace_id,'project',ep.project_id,'estimate',ep.estimate_id,'created_by',ep.created_by_id,'updated_by',ep.updated_by_id) ORDER BY ep.key) FROM estimate_points ep WHERE ep.estimate_id=e.id AND ep.project_id=e.project_id AND ep.workspace_id=e.workspace_id AND ep.deleted_at IS NULL),'[]'::jsonb)) FROM estimates e JOIN projects p ON p.id=e.project_id AND p.workspace_id=e.workspace_id AND p.estimate_id=e.id AND p.deleted_at IS NULL WHERE e.workspace_id=$1 AND e.deleted_at IS NULL AND ($3=20 OR ($3=15 AND p.network=2) OR EXISTS(SELECT 1 FROM project_members pm WHERE pm.project_id=p.id AND pm.workspace_id=p.workspace_id AND pm.member_id=$2 AND pm.is_active AND pm.deleted_at IS NULL))").bind(ws.workspace_id).bind(user.id).bind(ws.role), &st.db).await
}

async fn estimates(State(st): State<AppState>, user: CurrentUser, Path((slug, id)): Path<(String, Uuid)>) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, id).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    json_rows(sqlx::query_scalar("SELECT (to_jsonb(e)-'workspace_id'-'project_id'-'created_by_id'-'updated_by_id') || jsonb_build_object('workspace', e.workspace_id, 'project', e.project_id, 'created_by', e.created_by_id, 'updated_by', e.updated_by_id, 'points', COALESCE((SELECT jsonb_agg((to_jsonb(ep)-'workspace_id'-'project_id'-'estimate_id'-'created_by_id'-'updated_by_id') || jsonb_build_object('workspace', ep.workspace_id, 'project', ep.project_id, 'estimate', ep.estimate_id, 'created_by', ep.created_by_id, 'updated_by', ep.updated_by_id) ORDER BY ep.key) FROM estimate_points ep WHERE ep.estimate_id=e.id AND ep.project_id=e.project_id AND ep.workspace_id=e.workspace_id AND ep.deleted_at IS NULL), '[]'::jsonb)) FROM estimates e WHERE e.project_id=$1 AND e.workspace_id=$2 AND e.deleted_at IS NULL").bind(id).bind(p.workspace_id()), &st.db).await
}

async fn ensure_properties(st: &AppState, workspace: Uuid, project: Uuid, user: Uuid) -> Result<(), ApiError> {
    sqlx::query("INSERT INTO project_user_properties (workspace_id,project_id,user_id,created_by_id,updated_by_id) VALUES ($1,$2,$3,$3,$3) ON CONFLICT DO NOTHING").bind(workspace).bind(project).bind(user).execute(&st.db).await?;
    Ok(())
}

async fn get_properties(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, id)): Path<(String, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, id).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    ensure_properties(&st, p.workspace_id(), id, user.id).await?;
    json_row(sqlx::query_scalar("SELECT (to_jsonb(p)-'workspace_id'-'project_id'-'user_id'-'created_by_id'-'updated_by_id') || jsonb_build_object('workspace',workspace_id,'project',project_id,'user',user_id,'created_by',created_by_id,'updated_by',updated_by_id) FROM project_user_properties p WHERE project_id=$1 AND workspace_id=$2 AND user_id=$3 AND deleted_at IS NULL").bind(id).bind(p.workspace_id()).bind(user.id), &st.db).await
}

async fn update_properties(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, id)): Path<(String, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, id).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    for key in [
        "filters",
        "display_filters",
        "display_properties",
        "rich_filters",
        "preferences",
    ] {
        if b.get(key).is_some_and(Value::is_null) {
            return Err(ApiError::bad(format!("{key} may not be null")));
        }
    }
    ensure_properties(&st, p.workspace_id(), id, user.id).await?;
    sqlx::query("UPDATE project_user_properties SET filters=COALESCE($4,filters),display_filters=COALESCE($5,display_filters),display_properties=COALESCE($6,display_properties),rich_filters=COALESCE($7,rich_filters),preferences=COALESCE($8,preferences),updated_at=now(),updated_by_id=$3 WHERE project_id=$1 AND workspace_id=$2 AND user_id=$3 AND deleted_at IS NULL").bind(id).bind(p.workspace_id()).bind(user.id).bind(b.get("filters")).bind(b.get("display_filters")).bind(b.get("display_properties")).bind(b.get("rich_filters")).bind(b.get("preferences")).execute(&st.db).await?;
    get_properties(State(st), user, Path((slug, id))).await
}

async fn labels(State(st): State<AppState>, user: CurrentUser, Path((slug, id)): Path<(String, Uuid)>) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, id).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    json_rows(sqlx::query_scalar(&format!("SELECT {LABEL_JSON} FROM labels WHERE project_id=$1 AND workspace_id=$2 AND deleted_at IS NULL ORDER BY sort_order")).bind(id).bind(p.workspace_id()), &st.db).await
}

async fn label(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, id, label_id)): Path<(String, Uuid, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, id).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    json_row(
        sqlx::query_scalar(&format!(
            "SELECT {LABEL_JSON} FROM labels WHERE project_id=$1 AND workspace_id=$2 AND id=$3 AND deleted_at IS NULL"
        ))
        .bind(id)
        .bind(p.workspace_id())
        .bind(label_id),
        &st.db,
    )
    .await
}

async fn create_label(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, id)): Path<(String, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult<(StatusCode, Json<Value>)> {
    let p = require_project(&st.db, &user, &slug, id).await?;
    p.require(&[ADMIN])?;
    let name = s(&b, "name")
        .map(str::trim)
        .filter(|s| !s.is_empty() && s.len() <= 255)
        .ok_or_else(|| ApiError::bad("Invalid name"))?;
    let color = s(&b, "color")
        .filter(|s| !s.is_empty() && s.len() <= 255)
        .ok_or_else(|| ApiError::bad("Invalid color"))?;
    let exists: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM labels WHERE project_id=$1 AND workspace_id=$2 AND lower(name)=lower($3) AND deleted_at IS NULL)").bind(id).bind(p.workspace_id()).bind(name).fetch_one(&st.db).await?;
    if exists {
        return Err(ApiError::bad_body(json!({"name":["LABEL_NAME_ALREADY_EXISTS"]})));
    }
    let parent = uuid_of(&b, "parent");
    if b.get("parent").is_some_and(|v| !v.is_null()) {
        let parent = parent.ok_or_else(|| ApiError::bad("Invalid parent"))?;
        let valid: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM labels WHERE id=$1 AND project_id=$2 AND workspace_id=$3 AND deleted_at IS NULL)").bind(parent).bind(id).bind(p.workspace_id()).fetch_one(&st.db).await?;
        if !valid {
            return Err(ApiError::bad("Invalid parent"));
        }
    }
    let value: Value = sqlx::query_scalar(&format!("INSERT INTO labels (project_id,workspace_id,name,color,parent_id,created_by_id,updated_by_id) VALUES ($1,$2,$3,$4,$5,$6,$6) RETURNING {LABEL_JSON}")).bind(id).bind(p.workspace_id()).bind(name).bind(color).bind(parent).bind(user.id).fetch_one(&st.db).await?;
    created(value)
}

async fn update_label(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, id, label_id)): Path<(String, Uuid, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, id).await?;
    p.require(&[ADMIN])?;
    if b.get("parent").is_some() {
        return Err(ApiError::bad("Updating parent is not supported"));
    }
    if let Some(name) = s(&b, "name") {
        if name.trim().is_empty() || name.len() > 255 {
            return Err(ApiError::bad("Invalid name"));
        }
        let exists: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM labels WHERE project_id=$1 AND workspace_id=$2 AND id<>$3 AND lower(name)=lower($4) AND deleted_at IS NULL)").bind(id).bind(p.workspace_id()).bind(label_id).bind(name).fetch_one(&st.db).await?;
        if exists {
            return Err(ApiError::bad_body(json!({"name":["LABEL_NAME_ALREADY_EXISTS"]})));
        }
    }
    json_row(sqlx::query_scalar(&format!("UPDATE labels SET name=COALESCE($4,name),color=COALESCE($5,color),sort_order=COALESCE($6,sort_order),updated_by_id=$7,updated_at=now() WHERE project_id=$1 AND workspace_id=$2 AND id=$3 AND deleted_at IS NULL RETURNING {LABEL_JSON}")).bind(id).bind(p.workspace_id()).bind(label_id).bind(s(&b,"name")).bind(s(&b,"color")).bind(b.get("sort_order").and_then(Value::as_f64)).bind(user.id), &st.db).await
}

async fn delete_label(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, id, label_id)): Path<(String, Uuid, Uuid)>,
) -> ApiResult<StatusCode> {
    let p = require_project(&st.db, &user, &slug, id).await?;
    p.require(&[ADMIN])?;
    let r=sqlx::query("UPDATE labels SET deleted_at=now(),updated_by_id=$4 WHERE project_id=$1 AND workspace_id=$2 AND id=$3 AND deleted_at IS NULL").bind(id).bind(p.workspace_id()).bind(label_id).bind(user.id).execute(&st.db).await?;
    if r.rows_affected() == 0 {
        return Err(ApiError::not_found());
    }
    no_content()
}

async fn retrieve_member(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project, id)): Path<(String, Uuid, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    let sql = if p.role <= GUEST {
        format!(
            "SELECT jsonb_build_object('id', pm.id, 'member', {}, 'role', pm.role, 'original_role', pm.role, 'created_at', pm.created_at)
             FROM project_members pm JOIN users u ON u.id=pm.member_id
             WHERE pm.workspace_id=$1 AND pm.project_id=$2 AND pm.id=$3 AND pm.deleted_at IS NULL AND NOT u.is_bot",
            crate::users::USER_LITE_JSON
        )
    } else {
        format!(
            "SELECT (CASE WHEN pm.member_id=$4 THEN to_jsonb(pm) ELSE to_jsonb(pm)-'preferences'-'view_props'-'default_props' END - 'member_id' - 'project_id' - 'workspace_id') || jsonb_build_object('original_role', pm.role, 'member',{},'project',jsonb_build_object('id',p.id,'name',p.name,'identifier',p.identifier,'description',p.description,'logo_props',p.logo_props,'cover_image',p.cover_image,'cover_image_url',p.cover_image),'workspace',jsonb_build_object('id',w.id,'name',w.name,'slug',w.slug,'logo_url',NULLIF(w.logo,''))) FROM project_members pm JOIN users u ON u.id=pm.member_id JOIN projects p ON p.id=pm.project_id AND p.workspace_id=pm.workspace_id JOIN workspaces w ON w.id=pm.workspace_id WHERE pm.workspace_id=$1 AND pm.project_id=$2 AND pm.id=$3 AND pm.deleted_at IS NULL AND NOT u.is_bot",
            crate::users::USER_LITE_JSON
        )
    };
    let mut q = sqlx::query_scalar::<_, Value>(&sql)
        .bind(p.workspace_id())
        .bind(project)
        .bind(id);
    if p.role > GUEST {
        q = q.bind(user.id);
    }
    json_row(q, &st.db).await
}

async fn members(State(st): State<AppState>, user: CurrentUser, Path((slug, id)): Path<(String, Uuid)>) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, id).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    let sql = format!(
        "SELECT jsonb_build_object('id', pm.id, 'member', {}, 'role', pm.role, 'original_role', pm.role, 'created_at', pm.created_at) FROM project_members pm JOIN users u ON u.id=pm.member_id JOIN workspace_members wm ON wm.member_id=u.id AND wm.workspace_id=pm.workspace_id AND wm.is_active AND wm.deleted_at IS NULL WHERE pm.project_id=$1 AND pm.workspace_id=$2 AND pm.is_active AND pm.deleted_at IS NULL AND NOT u.is_bot",
        crate::users::USER_LITE_JSON
    );
    json_rows(sqlx::query_scalar(&sql).bind(id).bind(p.workspace_id()), &st.db).await
}

async fn my_membership(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, id)): Path<(String, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, id).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    let sql = format!(
        "SELECT (to_jsonb(pm) - 'member_id' - 'project_id' - 'workspace_id') || jsonb_build_object('member', {}, 'project', jsonb_build_object('id', p.id, 'name', p.name, 'identifier', p.identifier, 'description', p.description, 'logo_props', p.logo_props, 'cover_image', p.cover_image, 'cover_image_url', p.cover_image), 'workspace', jsonb_build_object('id', w.id, 'name', w.name, 'slug', w.slug)) FROM project_members pm JOIN users u ON u.id=pm.member_id JOIN projects p ON p.id=pm.project_id AND p.workspace_id=pm.workspace_id JOIN workspaces w ON w.id=pm.workspace_id WHERE pm.project_id=$1 AND pm.workspace_id=$2 AND pm.member_id=$3 AND pm.is_active AND pm.deleted_at IS NULL",
        crate::users::USER_LITE_JSON
    );
    json_row(
        sqlx::query_scalar(&sql).bind(id).bind(p.workspace_id()).bind(user.id),
        &st.db,
    )
    .await
}

async fn favorites(State(st): State<AppState>, user: CurrentUser, Path(slug): Path<String>) -> ApiResult {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    ws.require(&[ADMIN, MEMBER, GUEST])?;
    json_rows(sqlx::query_scalar("SELECT to_jsonb(f) FROM user_favorites f JOIN projects p ON p.id=f.project_id AND p.workspace_id=f.workspace_id AND p.deleted_at IS NULL WHERE f.workspace_id=$1 AND f.user_id=$2 AND f.entity_type='project' AND f.deleted_at IS NULL AND (EXISTS(SELECT 1 FROM project_members pm WHERE pm.project_id=p.id AND pm.workspace_id=p.workspace_id AND pm.member_id=$2 AND pm.is_active AND pm.deleted_at IS NULL) OR $3=20 OR ($3=15 AND p.network=2))").bind(ws.workspace_id).bind(user.id).bind(ws.role), &st.db).await
}

async fn add_favorite(
    State(st): State<AppState>,
    user: CurrentUser,
    Path(slug): Path<String>,
    Json(b): Json<Value>,
) -> ApiResult<StatusCode> {
    let id = uuid_of(&b, "project").ok_or_else(|| ApiError::bad("Project is required"))?;
    let p = require_project(&st.db, &user, &slug, id).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    sqlx::query("INSERT INTO user_favorites (workspace_id, project_id, user_id, entity_type, entity_identifier, created_by_id) VALUES ($1,$2,$3,'project',$2,$3) ON CONFLICT DO NOTHING").bind(p.workspace_id()).bind(id).bind(user.id).execute(&st.db).await?;
    no_content()
}

async fn remove_favorite(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, id)): Path<(String, Uuid)>,
) -> ApiResult<StatusCode> {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    ws.require(&[ADMIN, MEMBER, GUEST])?;
    let result = sqlx::query("UPDATE user_favorites SET deleted_at=now() WHERE workspace_id=$1 AND project_id=$2 AND entity_identifier=$2 AND user_id=$3 AND entity_type='project' AND deleted_at IS NULL").bind(ws.workspace_id).bind(id).bind(user.id).execute(&st.db).await?;
    if result.rows_affected() == 0 {
        return Err(ApiError::not_found());
    }
    no_content()
}

async fn project_identifiers(
    State(st): State<AppState>,
    user: CurrentUser,
    Path(slug): Path<String>,
    Query(query): Query<HashMap<String, String>>,
) -> ApiResult {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    ws.require(&[ADMIN, MEMBER])?;
    let name = query.get("name").map(|s| s.trim().to_uppercase()).unwrap_or_default();
    if name.is_empty() {
        return Err(ApiError::bad("Name is required"));
    }
    let identifiers: Vec<Value> = sqlx::query_scalar(
        "SELECT jsonb_build_object('id', id, 'name', name, 'project', project_id) FROM project_identifiers WHERE workspace_id=$1 AND name=$2 AND deleted_at IS NULL",
    )
    .bind(ws.workspace_id)
    .bind(name)
    .fetch_all(&st.db)
    .await?;
    Ok(Json(json!({"exists": identifiers.len(), "identifiers": identifiers})))
}

async fn validate_project_members(db: &sqlx::PgPool, workspace: Uuid, body: &Value) -> Result<(), ApiError> {
    for field in ["project_lead", "default_assignee"] {
        if let Some(value) = body.get(field).filter(|v| !v.is_null()) {
            let id = value.as_str().and_then(|s| Uuid::parse_str(s).ok());
            let valid: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM workspace_members WHERE workspace_id=$1 AND member_id=$2 AND is_active AND deleted_at IS NULL)")
                .bind(workspace).bind(id).fetch_one(db).await?;
            if !valid {
                return Err(ApiError::bad_body(json!({field: ["Invalid workspace member."]})));
            }
        }
    }
    Ok(())
}

async fn validate_project_cover_asset(
    db: &sqlx::PgPool,
    workspace_id: Uuid,
    project_id: Option<Uuid>,
    body: &Value,
) -> Result<(bool, Option<Uuid>), ApiError> {
    let Some(val) = body.get("cover_image_asset") else {
        return Ok((false, None));
    };
    if val.is_null() {
        return Ok((true, None));
    }
    let Some(pid) = project_id else {
        return Err(ApiError::bad_body(json!({"cover_image_asset": ["Invalid asset."]})));
    };
    let Some(asset_id) = val.as_str().and_then(|s| Uuid::parse_str(s).ok()) else {
        return Err(ApiError::bad_body(json!({"cover_image_asset": ["Invalid asset."]})));
    };
    let valid: bool = sqlx::query_scalar(
        "SELECT EXISTS(
            SELECT 1 FROM file_assets
            WHERE id = $1 AND workspace_id = $2 AND project_id = $3
              AND entity_type = 'PROJECT_COVER' AND deleted_at IS NULL AND NOT is_deleted
        )",
    )
    .bind(asset_id)
    .bind(workspace_id)
    .bind(pid)
    .fetch_one(db)
    .await?;
    if !valid {
        return Err(ApiError::bad_body(json!({"cover_image_asset": ["Invalid asset."]})));
    }
    Ok((true, Some(asset_id)))
}

async fn validate_project_estimate(
    db: &sqlx::PgPool,
    workspace_id: Uuid,
    project_id: Option<Uuid>,
    body: &Value,
) -> Result<(bool, Option<Uuid>), ApiError> {
    let Some(val) = body.get("estimate") else {
        return Ok((false, None));
    };
    if val.is_null() {
        return Ok((true, None));
    }
    let Some(pid) = project_id else {
        return Err(ApiError::bad_body(json!({"estimate": ["Invalid estimate."]})));
    };
    let Some(est_id) = val.as_str().and_then(|s| Uuid::parse_str(s).ok()) else {
        return Err(ApiError::bad_body(json!({"estimate": ["Invalid estimate."]})));
    };
    let valid: bool = sqlx::query_scalar(
        "SELECT EXISTS(
            SELECT 1 FROM estimates
            WHERE id = $1 AND project_id = $2 AND workspace_id = $3 AND deleted_at IS NULL
        )",
    )
    .bind(est_id)
    .bind(pid)
    .bind(workspace_id)
    .fetch_one(db)
    .await?;
    if !valid {
        return Err(ApiError::bad_body(json!({"estimate": ["Invalid estimate."]})));
    }
    Ok((true, Some(est_id)))
}

async fn update(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, id)): Path<(String, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    if !ws.is_admin() {
        require_project(&st.db, &user, &slug, id).await?.require(&[ADMIN])?;
    }
    validate_project_members(&st.db, ws.workspace_id, &b).await?;
    let (has_estimate, estimate_id) = validate_project_estimate(&st.db, ws.workspace_id, Some(id), &b).await?;
    let (has_cover, cover_id) = validate_project_cover_asset(&st.db, ws.workspace_id, Some(id), &b).await?;
    let intake_view = b
        .get("intake_view")
        .or_else(|| b.get("inbox_view"))
        .and_then(Value::as_bool);
    let webhook_before = crate::webhook_out::model_data(&st.db, "project", id, ws.workspace_id).await?;
    let mut tx = st.db.begin().await?;
    let proj_name: Option<String> = sqlx::query_scalar(
        "UPDATE projects SET name=COALESCE($3,name), description=COALESCE($4,description), network=COALESCE($5,network),
            estimate_id=CASE WHEN $7 THEN $8 ELSE estimate_id END,
            project_lead_id=CASE WHEN $9 THEN $10 ELSE project_lead_id END,
            default_assignee_id=CASE WHEN $11 THEN $12 ELSE default_assignee_id END,
            cover_image_asset_id=CASE WHEN $13 THEN $14 ELSE cover_image_asset_id END,
            cover_image=CASE WHEN $13 AND $14 IS NULL THEN '' ELSE cover_image END,
            intake_view=COALESCE($15, intake_view),
            updated_by_id=$6, updated_at=now()
         WHERE id=$1 AND workspace_id=$2 AND deleted_at IS NULL AND archived_at IS NULL
         RETURNING name",
    )
    .bind(id)
    .bind(ws.workspace_id)
    .bind(s(&b, "name"))
    .bind(s(&b, "description"))
    .bind(b.get("network").and_then(Value::as_i64).map(|n| n as i16))
    .bind(user.id)
    .bind(has_estimate)
    .bind(estimate_id)
    .bind(b.get("project_lead").is_some())
    .bind(uuid_of(&b, "project_lead"))
    .bind(b.get("default_assignee").is_some())
    .bind(uuid_of(&b, "default_assignee"))
    .bind(has_cover)
    .bind(cover_id)
    .bind(intake_view)
    .fetch_optional(&mut *tx)
    .await?;
    let Some(proj_name) = proj_name else {
        return Err(ApiError::not_found());
    };
    if intake_view == Some(true) {
        sqlx::query(
            "INSERT INTO intakes (id, name, description, is_default, view_props, logo_props, project_id, workspace_id, created_by_id, updated_by_id)
             SELECT gen_random_uuid(), $1 || ' Intake', '', true, '{}'::jsonb, '{}'::jsonb, $2, $3, $4, $4
             WHERE NOT EXISTS (SELECT 1 FROM intakes WHERE project_id = $2 AND is_default AND deleted_at IS NULL)",
        )
        .bind(&proj_name)
        .bind(id)
        .bind(ws.workspace_id)
        .bind(user.id)
        .execute(&mut *tx)
        .await?;
    }
    tx.commit().await?;
    crate::webhook_out::emit_with_changes(
        &st,
        ws.workspace_id,
        "project",
        "updated",
        json!({"id": id}),
        user.id,
        crate::webhook_out::changes(&webhook_before, &b),
    );
    retrieve(State(st), user, Path((slug, id))).await
}

async fn archive(State(st): State<AppState>, user: CurrentUser, Path((slug, id)): Path<(String, Uuid)>) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, id).await?;
    p.require(&[ADMIN, MEMBER])?;
    json_row(sqlx::query_scalar("UPDATE projects SET archived_at=now() WHERE id=$1 AND workspace_id=$2 AND deleted_at IS NULL RETURNING jsonb_build_object('archived_at',archived_at)").bind(id).bind(p.workspace_id()), &st.db).await
}

async fn unarchive(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, id)): Path<(String, Uuid)>,
) -> ApiResult<StatusCode> {
    let p = require_project(&st.db, &user, &slug, id).await?;
    p.require(&[ADMIN, MEMBER])?;
    sqlx::query("UPDATE projects SET archived_at=NULL WHERE id=$1 AND workspace_id=$2 AND deleted_at IS NULL")
        .bind(id)
        .bind(p.workspace_id())
        .execute(&st.db)
        .await?;
    no_content()
}

async fn create(
    State(st): State<AppState>,
    user: CurrentUser,
    Path(slug): Path<String>,
    Json(b): Json<Value>,
) -> ApiResult<(StatusCode, Json<Value>)> {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    ws.require(&[ADMIN, MEMBER])?;
    validate_project_members(&st.db, ws.workspace_id, &b).await?;
    validate_project_estimate(&st.db, ws.workspace_id, None, &b).await?;
    validate_project_cover_asset(&st.db, ws.workspace_id, None, &b).await?;
    let name = s(&b, "name")
        .map(str::trim)
        .filter(|x| !x.is_empty())
        .ok_or_else(|| ApiError::bad_body(json!({"name": ["This field is required."]})))?;
    let identifier = s(&b, "identifier")
        .map(str::trim)
        .filter(|x| !x.is_empty() && x.len() <= 12)
        .ok_or_else(|| ApiError::bad_body(json!({"identifier": ["Invalid identifier."]})))?;
    for (field, value) in [("name", name), ("identifier", identifier)] {
        let taken: bool = if field == "name" {
            sqlx::query_scalar(
                "SELECT EXISTS(SELECT 1 FROM projects WHERE workspace_id=$1 AND name=$2 AND deleted_at IS NULL)",
            )
            .bind(ws.workspace_id)
            .bind(value)
            .fetch_one(&st.db)
            .await?
        } else {
            sqlx::query_scalar(
                "SELECT EXISTS(SELECT 1 FROM projects WHERE workspace_id=$1 AND identifier=$2 AND deleted_at IS NULL)",
            )
            .bind(ws.workspace_id)
            .bind(value.to_uppercase())
            .fetch_one(&st.db)
            .await?
        };
        if taken {
            return Err(ApiError::bad_body(
                json!({field: [if field == "name" {"PROJECT_NAME_ALREADY_EXIST"} else {"PROJECT_IDENTIFIER_ALREADY_EXIST"}]}),
            ));
        }
    }
    let mut tx = st.db.begin().await?;
    let id = create_project(&mut tx, ws.workspace_id, user.id, name, identifier, &b).await?;
    tx.commit().await?;
    crate::webhook_out::emit(&st, ws.workspace_id, "project", "created", json!({"id": id}), user.id);
    let Json(project) = retrieve(State(st), user, Path((slug, id))).await?;
    Ok((StatusCode::CREATED, Json(project)))
}

async fn retrieve(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id)): Path<(String, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    crate::recent_visits::record(
        &st.db,
        crate::recent_visits::Visit {
            workspace_id: p.workspace_id(),
            user_id: user.id,
            entity_name: "project",
            entity_identifier: project_id,
            project_id: Some(project_id),
        },
    );
    let Json(projects) = list_projects(State(st), user, Path(slug)).await?;
    projects
        .as_array()
        .and_then(|rows| rows.iter().find(|v| v["id"].as_str() == Some(&project_id.to_string())))
        .cloned()
        .map(Json)
        .ok_or_else(ApiError::not_found)
}

async fn destroy(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id)): Path<(String, Uuid)>,
) -> ApiResult<StatusCode> {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    if !ws.is_admin() {
        let p = require_project(&st.db, &user, &slug, project_id).await?;
        p.require(&[ADMIN])?;
    }
    let r = sqlx::query(
        "UPDATE projects SET deleted_at=now(), updated_by_id=$3 WHERE id=$1 AND workspace_id=$2 AND deleted_at IS NULL",
    )
    .bind(project_id)
    .bind(ws.workspace_id)
    .bind(user.id)
    .execute(&st.db)
    .await?;
    if r.rows_affected() == 0 {
        return Err(ApiError::not_found());
    }
    crate::jobs::spawn_soft_delete_cascade(st.clone(), "projects", project_id);
    crate::webhook_out::emit(
        &st,
        ws.workspace_id,
        "project",
        "deleted",
        json!({"id": project_id}),
        user.id,
    );
    no_content()
}

async fn list_projects(State(st): State<AppState>, user: CurrentUser, Path(slug): Path<String>) -> ApiResult {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    ws.require(&[ADMIN, MEMBER, GUEST])?;
    json_rows(sqlx::query_scalar("SELECT jsonb_build_object(
        'id', p.id, 'name', p.name, 'identifier', p.identifier, 'sort_order', COALESCE(pup.sort_order, pm.sort_order),
        'logo_props', p.logo_props, 'member_role', pm.role, 'intake_count',
        (SELECT count(*) FROM intake_issues ii WHERE ii.workspace_id=p.workspace_id AND ii.project_id=p.id AND ii.status=-2 AND ii.deleted_at IS NULL),
        'archived_at', p.archived_at, 'workspace', p.workspace_id, 'cycle_view', p.cycle_view,
        'issue_views_view', p.issue_views_view, 'module_view', p.module_view, 'page_view', p.page_view,
        'inbox_view', p.intake_view, 'guest_view_all_features', p.guest_view_all_features,
        'project_lead', p.project_lead_id, 'network', p.network, 'created_at', p.created_at,
        'updated_at', p.updated_at, 'created_by', p.created_by_id, 'updated_by', p.updated_by_id)
        FROM projects p LEFT JOIN project_members pm ON pm.project_id=p.id AND pm.workspace_id=p.workspace_id AND pm.member_id=$2 AND pm.is_active AND pm.deleted_at IS NULL
        LEFT JOIN project_user_properties pup ON pup.project_id=p.id AND pup.workspace_id=p.workspace_id AND pup.user_id=$2 AND pup.deleted_at IS NULL
        WHERE p.workspace_id=$1 AND p.deleted_at IS NULL AND (pm.id IS NOT NULL OR $3 = 20 OR ($3 = 15 AND p.network=2)) ORDER BY pup.sort_order, p.name")
        .bind(ws.workspace_id).bind(user.id).bind(ws.role), &st.db).await
}

async fn list_project_details(State(st): State<AppState>, user: CurrentUser, Path(slug): Path<String>) -> ApiResult {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    ws.require(&[ADMIN, MEMBER, GUEST])?;
    json_rows(sqlx::query_scalar(
        "SELECT (to_jsonb(p) - 'workspace_id' - 'created_by_id' - 'updated_by_id' - 'default_assignee_id' - 'project_lead_id' - 'estimate_id' - 'default_state_id' - 'cover_image_asset_id') ||
         jsonb_build_object('workspace', p.workspace_id, 'created_by', p.created_by_id, 'updated_by', p.updated_by_id,
         'default_assignee', p.default_assignee_id, 'project_lead', p.project_lead_id, 'estimate', p.estimate_id,
         'default_state', p.default_state_id, 'cover_image_asset', p.cover_image_asset_id, 'inbox_view', p.intake_view,
         'cover_image_url', p.cover_image, 'member_role', pm.role,
         'anchor', (SELECT d.anchor FROM deploy_boards d WHERE d.workspace_id=p.workspace_id AND d.project_id=p.id AND d.entity_name='project' AND d.entity_identifier=p.id AND d.deleted_at IS NULL LIMIT 1),
         'sort_order', COALESCE(pup.sort_order, pm.sort_order),
         'members', COALESCE((SELECT jsonb_agg(m.member_id) FROM project_members m JOIN users u ON u.id=m.member_id
             WHERE m.project_id=p.id AND m.workspace_id=p.workspace_id AND m.deleted_at IS NULL AND m.is_active AND NOT u.is_bot), '[]'::jsonb),
         'is_favorite', EXISTS (SELECT 1 FROM user_favorites f WHERE f.workspace_id=p.workspace_id AND f.project_id=p.id AND f.user_id=$2 AND f.entity_type='project' AND f.deleted_at IS NULL),
         'next_work_item_sequence', COALESCE((SELECT MAX(seq.sequence) + 1 FROM issue_sequences seq WHERE seq.project_id=p.id AND seq.workspace_id=p.workspace_id AND seq.deleted_at IS NULL), 1))
         FROM projects p LEFT JOIN project_members pm ON pm.project_id=p.id AND pm.workspace_id=p.workspace_id AND pm.member_id=$2 AND pm.is_active AND pm.deleted_at IS NULL
         LEFT JOIN project_user_properties pup ON pup.project_id=p.id AND pup.workspace_id=p.workspace_id AND pup.user_id=$2 AND pup.deleted_at IS NULL
         WHERE p.workspace_id=$1 AND p.deleted_at IS NULL AND (pm.id IS NOT NULL OR $3 = 20 OR ($3 = 15 AND p.network=2))
         ORDER BY pup.sort_order, p.name")
        .bind(ws.workspace_id).bind(user.id).bind(ws.role), &st.db).await
}

/// Insert a project with its creator as admin member, default states and identifier row.
/// Shared by the create endpoint and `saturn seed`. `extra` may carry optional fields
/// (`description`, `network`, `project_lead`, `logo_props`, `timezone`).
pub async fn create_project(
    tx: &mut sqlx::PgConnection,
    workspace_id: Uuid,
    user_id: Uuid,
    name: &str,
    identifier: &str,
    extra: &Value,
) -> Result<Uuid, ApiError> {
    let identifier = identifier.trim().to_uppercase();
    let intake_view = extra
        .get("intake_view")
        .or_else(|| extra.get("inbox_view"))
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let (id,): (Uuid,) = sqlx::query_as(
        "INSERT INTO projects (name, identifier, workspace_id, created_by_id, updated_by_id, description, network,
                               project_lead_id, logo_props, timezone, default_assignee_id, intake_view)
         VALUES ($1, $2, $3, $4, $4, COALESCE($5, ''), COALESCE($6, 2), $7, COALESCE($8, '{}'::jsonb), COALESCE($9, 'UTC'), $10, $11)
         RETURNING id",
    )
    .bind(name)
    .bind(&identifier)
    .bind(workspace_id)
    .bind(user_id)
    .bind(s(extra, "description"))
    .bind(extra.get("network").and_then(Value::as_i64).map(|n| n as i16))
    .bind(uuid_of(extra, "project_lead"))
    .bind(extra.get("logo_props"))
    .bind(s(extra, "timezone"))
    .bind(uuid_of(extra, "default_assignee"))
    .bind(intake_view)
    .fetch_one(&mut *tx)
    .await?;
    sqlx::query("INSERT INTO project_identifiers (name, project_id, workspace_id, created_by_id, updated_by_id) VALUES ($1, $2, $3, $4, $4)")
        .bind(&identifier)
        .bind(id)
        .bind(workspace_id)
        .bind(user_id)
        .execute(&mut *tx)
        .await?;
    sqlx::query(
        "INSERT INTO project_members (workspace_id, project_id, member_id, role, created_by_id) VALUES ($1, $2, $3, 20, $3)",
    )
    .bind(workspace_id)
    .bind(id)
    .bind(user_id)
    .execute(&mut *tx)
    .await?;
    sqlx::query(
        "INSERT INTO project_user_properties (workspace_id, project_id, user_id, created_by_id, updated_by_id)
         VALUES ($1, $2, $3, $4, $4) ON CONFLICT DO NOTHING",
    )
    .bind(workspace_id)
    .bind(id)
    .bind(user_id)
    .bind(user_id)
    .execute(&mut *tx)
    .await?;
    if let Some(lead) = uuid_of(extra, "project_lead")
        && lead != user_id
    {
        // A workspace guest named project_lead stays at the guest role, matching member add.
        let is_guest: bool = sqlx::query_scalar(
            "SELECT EXISTS(SELECT 1 FROM workspace_members WHERE workspace_id=$1 AND member_id=$2 AND role=$3 AND is_active AND deleted_at IS NULL)",
        )
        .bind(workspace_id)
        .bind(lead)
        .bind(GUEST)
        .fetch_one(&mut *tx)
        .await?;
        let lead_role = if is_guest { GUEST } else { ADMIN };
        sqlx::query(
            "INSERT INTO project_members (workspace_id, project_id, member_id, role, created_by_id) VALUES ($1, $2, $3, $4, $5)",
        )
        .bind(workspace_id)
        .bind(id)
        .bind(lead)
        .bind(lead_role)
        .bind(user_id)
        .execute(&mut *tx)
        .await?;
        sqlx::query(
            "INSERT INTO project_user_properties (workspace_id, project_id, user_id, created_by_id, updated_by_id)
             VALUES ($1, $2, $3, $4, $4) ON CONFLICT DO NOTHING",
        )
        .bind(workspace_id)
        .bind(id)
        .bind(lead)
        .bind(user_id)
        .execute(&mut *tx)
        .await?;
    }
    crate::states::create_defaults(tx, workspace_id, id, user_id).await?;
    if intake_view {
        sqlx::query(
            "INSERT INTO intakes (id, name, description, is_default, view_props, logo_props, project_id, workspace_id, created_by_id, updated_by_id)
             VALUES (gen_random_uuid(), $1 || ' Intake', '', true, '{}'::jsonb, '{}'::jsonb, $2, $3, $4, $4)",
        )
        .bind(name)
        .bind(id)
        .bind(workspace_id)
        .bind(user_id)
        .execute(&mut *tx)
        .await?;
    }
    Ok(id)
}

const PROJECT_INVITE_JSON: &str = "jsonb_build_object(
    'id', i.id,
    'email', i.email,
    'role', i.role,
    'accepted', i.accepted,
    'token', i.token,
    'message', i.message,
    'responded_at', i.responded_at,
    'created_at', i.created_at,
    'updated_at', i.updated_at,
    'created_by', i.created_by_id,
    'updated_by', i.updated_by_id,
    'project', jsonb_build_object('id', p.id, 'name', p.name, 'identifier', p.identifier, 'description', p.description, 'cover_image', p.cover_image, 'cover_image_url', p.cover_image, 'logo_props', p.logo_props),
    'workspace', jsonb_build_object('id', w.id, 'name', w.name, 'slug', w.slug, 'logo', w.logo, 'owner', w.owner_id, 'logo_url', NULLIF(w.logo, ''))
)";

fn invite_token() -> String {
    use rand::Rng;
    const B62: &[u8] = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
    let mut r = rand::thread_rng();
    (0..32).map(|_| B62[r.gen_range(0..62)] as char).collect()
}

fn valid_email(e: &str) -> bool {
    let Some((local, domain)) = e.split_once('@') else {
        return false;
    };
    !local.is_empty()
        && domain.contains('.')
        && !domain.starts_with('.')
        && !domain.ends_with('.')
        && !e.contains(char::is_whitespace)
}

async fn invitations_list(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id)): Path<(String, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN])?;
    json_rows(
        sqlx::query_scalar(&format!(
            "SELECT {PROJECT_INVITE_JSON} FROM project_member_invites i
             JOIN projects p ON p.id = i.project_id
             JOIN workspaces w ON w.id = i.workspace_id
             WHERE i.project_id = $1 AND i.workspace_id = $2 AND i.deleted_at IS NULL
             ORDER BY i.created_at"
        ))
        .bind(project_id)
        .bind(p.workspace_id()),
        &st.db,
    )
    .await
}

async fn my_project_invitations(State(st): State<AppState>, user: CurrentUser, Path(slug): Path<String>) -> ApiResult {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    json_rows(sqlx::query_scalar(&format!("SELECT {PROJECT_INVITE_JSON} FROM project_member_invites i JOIN projects p ON p.id=i.project_id AND p.workspace_id=i.workspace_id JOIN workspaces w ON w.id=i.workspace_id JOIN users u ON lower(u.email)=lower(i.email) WHERE i.workspace_id=$1 AND u.id=$2 AND i.deleted_at IS NULL AND p.deleted_at IS NULL ORDER BY i.created_at"))
        .bind(ws.workspace_id).bind(user.id), &st.db).await
}

async fn invitations_retrieve(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, pk)): Path<(String, Uuid, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN])?;
    json_row(
        sqlx::query_scalar(&format!(
            "SELECT {PROJECT_INVITE_JSON} FROM project_member_invites i
             JOIN projects p ON p.id = i.project_id
             JOIN workspaces w ON w.id = i.workspace_id
             WHERE i.id = $1 AND i.project_id = $2 AND i.workspace_id = $3 AND i.deleted_at IS NULL"
        ))
        .bind(pk)
        .bind(project_id)
        .bind(p.workspace_id()),
        &st.db,
    )
    .await
}

async fn invitations_destroy(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, pk)): Path<(String, Uuid, Uuid)>,
) -> ApiResult<StatusCode> {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN])?;
    let r = sqlx::query(
        "UPDATE project_member_invites SET deleted_at = now(), updated_at = now(), updated_by_id = $4
         WHERE id = $1 AND project_id = $2 AND workspace_id = $3 AND deleted_at IS NULL",
    )
    .bind(pk)
    .bind(project_id)
    .bind(p.workspace_id())
    .bind(user.id)
    .execute(&st.db)
    .await?;
    if r.rows_affected() == 0 {
        return Err(ApiError::not_found());
    }
    no_content()
}

async fn invitations_create(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id)): Path<(String, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN])?;
    let emails = b.get("emails").and_then(Value::as_array).cloned().unwrap_or_default();
    if emails.is_empty() {
        return Err(ApiError::bad("Emails are required"));
    }
    let mut rows: Vec<(String, i16)> = Vec::new();
    for e in &emails {
        let addr = s(e, "email").unwrap_or("").trim().to_lowercase();
        if !valid_email(&addr) {
            return Err(ApiError::bad(format!(
                "Invalid email - {addr} provided a valid email address is required to send the invite"
            )));
        }
        let role = e.get("role").and_then(Value::as_i64).unwrap_or(5) as i16;
        let ws_role: Option<i16> = sqlx::query_scalar(
            "SELECT m.role FROM workspace_members m
             JOIN users u ON u.id = m.member_id
             WHERE m.workspace_id = $1 AND lower(u.email) = $2 AND m.is_active AND m.deleted_at IS NULL",
        )
        .bind(p.workspace_id())
        .bind(&addr)
        .fetch_optional(&st.db)
        .await?;
        if let Some(wr) = ws_role
            && (wr == 5 || wr == 20)
            && wr != role
        {
            return Err(ApiError::bad(
                "You cannot invite a user with different role than workspace role",
            ));
        }
        rows.push((addr, role));
    }
    let mut tx = st.db.begin().await?;
    let mut sent_invites = Vec::new();
    for (addr, role) in &rows {
        let token = invite_token();
        let id: Uuid = sqlx::query_scalar(
            "INSERT INTO project_member_invites (id, email, token, role, accepted, project_id, workspace_id, created_by_id, updated_by_id)
             VALUES (gen_random_uuid(), $1, $2, $3, false, $4, $5, $6, $6) RETURNING id",
        )
        .bind(addr)
        .bind(token)
        .bind(role)
        .bind(project_id)
        .bind(p.workspace_id())
        .bind(user.id)
        .fetch_one(&mut *tx)
        .await?;
        sent_invites.push((addr.clone(), id));
    }
    tx.commit().await?;
    let names: Result<(String, String), _> = sqlx::query_as("SELECT p.name, COALESCE(NULLIF(u.first_name,''), NULLIF(u.display_name,''), u.email) FROM projects p JOIN users u ON u.id=$3 WHERE p.id=$1 AND p.workspace_id=$2 AND p.deleted_at IS NULL").bind(project_id).bind(p.workspace_id()).bind(user.id).fetch_one(&st.db).await;
    if let Ok((project_name, inviter)) = names {
        for (email, id) in sent_invites {
            if let Ok(mut link) = url::Url::parse(&format!(
                "{}/project-invitations/",
                st.cfg.web_url.trim_end_matches('/')
            )) {
                link.query_pairs_mut()
                    .append_pair("invitation_id", &id.to_string())
                    .append_pair("email", &email)
                    .append_pair("slug", &slug)
                    .append_pair("project_id", &project_id.to_string());
                let text = format!("{inviter} invited you to join {project_name} on Saturn. Visit {link}");
                crate::outbound::send_mail_bg(
                    &st,
                    email,
                    format!("{inviter} invited you to join {project_name} on Saturn"),
                    ammonia::clean(&text),
                    text,
                );
            }
        }
    }
    Ok(Json(json!({"message": "Email sent successfully"})))
}

async fn project_estimates(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id)): Path<(String, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER])?;
    let est_id: Option<Uuid> = sqlx::query_scalar(
        "SELECT estimate_id FROM projects WHERE id = $1 AND workspace_id = $2 AND deleted_at IS NULL",
    )
    .bind(project_id)
    .bind(p.workspace_id())
    .fetch_optional(&st.db)
    .await?
    .flatten();
    let Some(estimate_id) = est_id else {
        return Ok(Json(json!([])));
    };
    json_rows(
        sqlx::query_scalar(&format!(
            "SELECT {POINT_JSON} FROM estimate_points WHERE estimate_id = $1 AND project_id = $2 AND workspace_id = $3 AND deleted_at IS NULL ORDER BY key"
        ))
        .bind(estimate_id)
        .bind(project_id)
        .bind(p.workspace_id()),
        &st.db,
    )
    .await
}

async fn member_preferences_get(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, member_id)): Path<(String, Uuid, Uuid)>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    if member_id != user.id {
        return Err(ApiError(
            StatusCode::FORBIDDEN,
            json!({"error": "You cannot access another member's preferences."}),
        ));
    }
    json_row(
        sqlx::query_scalar(
            "SELECT jsonb_build_object('preferences', preferences, 'project_id', project_id, 'member_id', member_id, 'workspace_id', workspace_id)
             FROM project_members
             WHERE project_id = $1 AND member_id = $2 AND workspace_id = $3 AND is_active AND deleted_at IS NULL",
        )
        .bind(project_id)
        .bind(member_id)
        .bind(p.workspace_id()),
        &st.db,
    )
    .await
}

async fn member_preferences_patch(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id, member_id)): Path<(String, Uuid, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN, MEMBER, GUEST])?;
    if member_id != user.id {
        return Err(ApiError(
            StatusCode::FORBIDDEN,
            json!({"error": "You cannot access another member's preferences."}),
        ));
    }
    let prefs = if let Some(p) = b.get("preferences").filter(|v| v.is_object()) {
        p.clone()
    } else {
        b
    };
    let row: Value = sqlx::query_scalar(
        "UPDATE project_members
         SET preferences = COALESCE(preferences, '{}'::jsonb) || $4::jsonb,
             updated_at = now(),
             updated_by_id = $2
         WHERE project_id = $1 AND member_id = $2 AND workspace_id = $3 AND is_active AND deleted_at IS NULL
         RETURNING preferences",
    )
    .bind(project_id)
    .bind(member_id)
    .bind(p.workspace_id())
    .bind(prefs)
    .fetch_one(&st.db)
    .await?;

    Ok(Json(json!({"preferences": row})))
}

async fn bulk_create_labels(
    State(st): State<AppState>,
    user: CurrentUser,
    Path((slug, project_id)): Path<(String, Uuid)>,
    Json(b): Json<Value>,
) -> ApiResult<(StatusCode, Json<Value>)> {
    let p = require_project(&st.db, &user, &slug, project_id).await?;
    p.require(&[ADMIN])?;
    let label_data = b
        .get("label_data")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    let mut created_labels: Vec<Value> = Vec::new();
    let mut tx = st.db.begin().await?;
    for item in &label_data {
        let name = s(item, "name")
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or("Migrated");
        let desc = s(item, "description").unwrap_or("Migrated Issue");
        let color = s(item, "color")
            .filter(|s| !s.is_empty())
            .map(ToString::to_string)
            .unwrap_or_else(|| {
                use rand::Rng;
                format!("#{:06X}", rand::thread_rng().gen_range(0..=0xFFFFFF))
            });
        let exists: bool = sqlx::query_scalar(
            "SELECT EXISTS(SELECT 1 FROM labels WHERE project_id = $1 AND workspace_id = $2 AND lower(name) = lower($3) AND deleted_at IS NULL)",
        )
        .bind(project_id)
        .bind(p.workspace_id())
        .bind(name)
        .fetch_one(&mut *tx)
        .await?;
        if exists {
            continue;
        }
        let val: Value = sqlx::query_scalar(&format!(
            "INSERT INTO labels (project_id, workspace_id, name, description, color, created_by_id, updated_by_id)
             VALUES ($1, $2, $3, $4, $5, $6, $6)
             RETURNING {LABEL_JSON}"
        ))
        .bind(project_id)
        .bind(p.workspace_id())
        .bind(name)
        .bind(desc)
        .bind(color)
        .bind(user.id)
        .fetch_one(&mut *tx)
        .await?;
        created_labels.push(val);
    }
    tx.commit().await?;
    created(json!({"labels": created_labels}))
}

async fn workspace_labels(State(st): State<AppState>, user: CurrentUser, Path(slug): Path<String>) -> ApiResult {
    let ws = require_workspace(&st.db, &user, &slug).await?;
    ws.require(&[ADMIN, MEMBER, GUEST])?;
    json_rows(
        sqlx::query_scalar(
            "SELECT jsonb_build_object('id', l.id, 'name', l.name, 'color', l.color, 'parent', l.parent_id,
                 'project_id', l.project_id, 'workspace_id', l.workspace_id, 'sort_order', l.sort_order)
             FROM labels l
             WHERE l.workspace_id = $1 AND l.deleted_at IS NULL
               AND EXISTS (
                   SELECT 1 FROM projects p
                   JOIN project_members pm ON pm.project_id = p.id
                   WHERE p.id = l.project_id AND p.deleted_at IS NULL AND p.archived_at IS NULL
                     AND pm.member_id = $2 AND pm.is_active AND pm.deleted_at IS NULL
               )
             ORDER BY l.sort_order",
        )
        .bind(ws.workspace_id)
        .bind(user.id),
        &st.db,
    )
    .await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_member_additions_validates_roles_and_duplicates() {
        let u1 = Uuid::new_v4();
        let u2 = Uuid::new_v4();

        let ok = parse_member_additions(&[
            json!({"member_id": u1.to_string(), "role": 15}),
            json!({"member_id": u2.to_string()}),
        ])
        .unwrap();
        assert_eq!(ok, vec![(u1, 15), (u2, 5)]);

        for bad_role in [json!("20"), json!(20.0), json!(true), json!(null), json!(7)] {
            assert!(parse_member_additions(&[json!({"member_id": u1.to_string(), "role": bad_role})]).is_err());
        }

        assert!(parse_member_additions(&[json!("not-an-object")]).is_err());
        assert!(parse_member_additions(&[json!({"member_id": "bad-uuid", "role": 5})]).is_err());
        assert!(
            parse_member_additions(&[
                json!({"member_id": u1.to_string(), "role": 20}),
                json!({"member_id": u1.to_string(), "role": 5}),
            ])
            .is_err()
        );
    }
}
