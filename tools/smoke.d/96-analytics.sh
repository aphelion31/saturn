# Analytics (src/analytics.rs)
for relation in cycle module; do
  case "$relation" in
    cycle) table=cycles ;;
    module) table=modules ;;
  esac
  foreign_id=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -v ON_ERROR_STOP=1 -At -v slug="$SLUG" <<< "SELECT t.id FROM $table t JOIN workspaces w ON w.id=t.workspace_id WHERE w.slug <> :'slug' AND t.deleted_at IS NULL LIMIT 1")
  if [[ -n "$foreign_id" ]]; then
    call GET "/api/workspaces/$SLUG/projects/$PROJECT/advance-analytics-charts/?type=work-items&${relation}_id=$foreign_id"
    jq -e '.data == []' <<<"$body" >/dev/null
  fi
done
A="/api/workspaces/$SLUG/advance-analytics"
call GET "$A/?tab=overview"
jq -e 'has("total_users") and has("total_work_items")' <<<"$body" >/dev/null
call GET "$A/?tab=work-items"
call GET "$A-stats/?type=work-items"
call GET "$A-charts/?type=projects"
call GET "$A-charts/?type=work-items"
call GET "$A-charts/?type=custom-work-items&x_axis=PRIORITY"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/advance-analytics/"
jq -e 'has("total_work_items")' <<<"$body" >/dev/null
call GET "/api/workspaces/$SLUG/projects/$PROJECT/advance-analytics-stats/?type=work-items"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/advance-analytics-charts/?type=work-items"
call GET "/api/workspaces/$SLUG/project-stats/"
call GET "/api/workspaces/$SLUG/analytics/?x_axis=priority&y_axis=issue_count"
call GET "/api/workspaces/$SLUG/default-analytics/"
call POST "/api/workspaces/$SLUG/analytic-view/" '{"name":"Smoke '$RANDOM'","description":"","query_dict":{"x_axis":"priority","y_axis":"issue_count"}}'
AV=$(field '.id')
call GET "/api/workspaces/$SLUG/analytic-view/"
call GET "/api/workspaces/$SLUG/analytic-view/$AV/"
call PATCH "/api/workspaces/$SLUG/analytic-view/$AV/" '{"name":"Smoke renamed"}'
call GET "/api/workspaces/$SLUG/saved-analytic-view/$AV/?segment=state_id"
call DELETE "/api/workspaces/$SLUG/analytic-view/$AV/"

# Plane #10541: restricted guest (role=5, guest_view_all_features=false) sees only own items in default/custom analytics & 0 in advance-analytics
DB_AN=${DATABASE_URL:-postgres://localhost/saturn}
AN_TOK="an-guest-tok-$RANDOM-$RANDOM"
AN_UID=$(psql "$DB_AN" -At -v ON_ERROR_STOP=1 -v admin="$EMAIL" -v slug="$SLUG" -v proj="$PROJECT" -v tok="$AN_TOK" <<< "
  WITH w AS (SELECT id FROM workspaces WHERE slug=:'slug'),
  u AS (
    INSERT INTO users (id, email, username, password, display_name, token, is_active, last_login_medium, token_updated_at)
    SELECT gen_random_uuid(), 'anguest-'||gen_random_uuid()::text||'@example.com', gen_random_uuid()::text, password, 'AnGuest', gen_random_uuid()::text, true, 'email', now()
    FROM users WHERE email=:'admin' RETURNING id
  ),
  wm AS (INSERT INTO workspace_members (id, workspace_id, member_id, role, is_active, view_props, default_props, issue_props, explored_features, getting_started_checklist, tips) SELECT gen_random_uuid(), w.id, u.id, 15, true, '{}', '{}', '{}', '{}', '{}', '{}' FROM w, u),
  pm AS (INSERT INTO project_members (id, workspace_id, project_id, member_id, role, is_active, view_props, default_props, preferences, sort_order) SELECT gen_random_uuid(), w.id, :'proj'::uuid, u.id, 5, true, '{}', '{}', '{}', 65535 FROM w, u),
  at AS (INSERT INTO api_tokens (id, token, label, user_type, user_id, workspace_id, is_active, created_at, updated_at) SELECT gen_random_uuid(), :'tok', 'anguest', 0, u.id, w.id, true, now(), now() FROM w, u)
  SELECT id FROM u
" | head -1)
psql "$DB_AN" -X -q -c "UPDATE projects SET guest_view_all_features = false WHERE id = '$PROJECT'"
AN_ADMIN_ISS=$(curl -fsS -b "$jar" -H 'content-type: application/json' -d '{"name":"AnAdminIss"}' "$BASE/api/workspaces/$SLUG/projects/$PROJECT/issues/" | jq -r '.id')
AN_GUEST_ISS=$(curl -fsS -b "$jar" -H 'content-type: application/json' -d '{"name":"AnGuestIss"}' "$BASE/api/workspaces/$SLUG/projects/$PROJECT/issues/" | jq -r '.id')
psql "$DB_AN" -X -q -c "UPDATE issues SET created_by_id = '$AN_UID' WHERE id = '$AN_GUEST_ISS'"
AN_AV=$(curl -fsS -b "$jar" -H 'content-type: application/json' -d '{"name":"AnGuestView","description":"","query_dict":{"x_axis":"priority","y_axis":"issue_count"}}' "$BASE/api/workspaces/$SLUG/analytic-view/" | jq -r '.id')
curl -fsS -H "X-Api-Key: $AN_TOK" "$BASE/api/workspaces/$SLUG/default-analytics/" | jq -e '.total_issues == 1' >/dev/null \
  || { echo "✖ Plane #10541: restricted guest default-analytics leaked other issues" >&2; exit 1; }
curl -fsS -H "X-Api-Key: $AN_TOK" "$BASE/api/workspaces/$SLUG/default-analytics/?name=AnAdmin" | jq -e '.total_issues == 0' >/dev/null \
  || { echo "✖ Plane #10541: restricted guest default-analytics?name leaked other issue title" >&2; exit 1; }
curl -fsS -H "X-Api-Key: $AN_TOK" "$BASE/api/workspaces/$SLUG/analytics/?x_axis=priority&y_axis=issue_count" | jq -e '.total == 1' >/dev/null \
  || { echo "✖ Plane #10541: restricted guest analytics leaked other issues" >&2; exit 1; }
curl -fsS -H "X-Api-Key: $AN_TOK" "$BASE/api/workspaces/$SLUG/saved-analytic-view/$AN_AV/?segment=state_id" | jq -e '.total == 1' >/dev/null \
  || { echo "✖ Plane #10541: restricted guest saved-analytic-view leaked other issues" >&2; exit 1; }
curl -fsS -H "X-Api-Key: $AN_TOK" "$BASE/api/workspaces/$SLUG/project-stats/?fields=total_issues" | jq -e --arg pid "$PROJECT" 'map(select(.id == $pid)) | .[0].total_issues == 1' >/dev/null \
  || { echo "✖ Plane #10541: restricted guest project-stats leaked other issues" >&2; exit 1; }
curl -fsS -H "X-Api-Key: $AN_TOK" "$BASE/api/workspaces/$SLUG/advance-analytics/" | jq -e '.total_work_items.count == 0' >/dev/null \
  || { echo "✖ Plane #10541: restricted guest advance-analytics leaked restricted project" >&2; exit 1; }
psql "$DB_AN" -X -q -c "UPDATE projects SET guest_view_all_features = true WHERE id = '$PROJECT'"
curl -fsS -H "X-Api-Key: $AN_TOK" "$BASE/api/workspaces/$SLUG/advance-analytics/" | jq -e '.total_work_items.count >= 2' >/dev/null \
  || { echo "✖ Plane #10541: guest_view_all_features=true did not restore advance-analytics" >&2; exit 1; }
call DELETE "/api/workspaces/$SLUG/analytic-view/$AN_AV/"
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$AN_ADMIN_ISS/"
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$AN_GUEST_ISS/"
psql "$DB_AN" -X -q -c "DELETE FROM api_tokens WHERE user_id='$AN_UID'; DELETE FROM project_members WHERE member_id='$AN_UID'; DELETE FROM workspace_members WHERE member_id='$AN_UID'"
echo "✔ Plane #10541: restricted guest analytics isolation verified"
