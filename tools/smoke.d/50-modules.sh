# Modules: create, update, issue membership, links, favorites, user properties, archive, soft delete.
call POST "/api/workspaces/$SLUG/projects/$PROJECT/modules/" '{"name":"Smoke module","status":"planned"}'
MOD=$(field '.id')
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"Module count one"}'
MOD_ISSUE1=$(field '.id')
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"Module count two"}'
MOD_ISSUE2=$(field '.id')
call POST "/api/workspaces/$SLUG/projects/$PROJECT/modules/$MOD/issues/" '{"issues":["'$MOD_ISSUE1'","'$MOD_ISSUE2'"]}'
call GET "/api/workspaces/$SLUG/projects/$PROJECT/modules/$MOD/"
[[ "$(field '.total_issues')" == 2 ]]
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$MOD_ISSUE1/"
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$MOD_ISSUE2/"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/modules/"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/modules/$MOD/"
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/modules/$MOD/" '{"name":"Smoke module 2","description_html":"<p style=\"position:fixed;color:#ff0000\">hi</p><script>x()</script>"}'
[[ "$(field '.description_html')" != *"<script"* ]] || { echo "✖ module description_html did not strip script" >&2; exit 1; }
[[ "$(field '.description_html')" != *"position"* ]] || { echo "✖ module description_html kept disallowed style" >&2; exit 1; }
[[ "$(field '.description_html')" == *"color:"* ]] || { echo "✖ module description_html dropped allowed color style" >&2; exit 1; }
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/modules/$MOD/" '{"description_html":{"a":1}}'
jq -e '.description_html == {"a":1}' <<<"$body" >/dev/null || { echo "✖ module non-string description_html mutated" >&2; exit 1; }
echo "✔ Plane #10446/#10447: module description_html sanitized & style filtered"
call POST "/api/workspaces/$SLUG/projects/$PROJECT/user-favorite-modules/" "{\"module\":\"$MOD\"}"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/user-favorite-modules/"
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/user-favorite-modules/$MOD/"
call POST "/api/workspaces/$SLUG/projects/$PROJECT/modules/$MOD/module-links/" '{"url":"example.com/doc","title":"doc"}'
call GET "/api/workspaces/$SLUG/projects/$PROJECT/modules/$MOD/module-links/"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/modules/$MOD/user-properties/"
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/modules/$MOD/user-properties/" '{"display_properties":{"assignee":false}}'
call GET "/api/workspaces/$SLUG/projects/$PROJECT/modules/$MOD/issues/"
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/modules/$MOD/"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/archived-modules/"

# Plane #10560: module date range > 3661 days rejected -> 400
M="/api/workspaces/$SLUG/projects/$PROJECT/modules"
code=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' \
  -d '{"name":"TooLongMod","start_date":"2030-01-01","target_date":"2045-01-01"}' "$BASE$M/")
[[ "$code" == 400 ]] || { echo "✖ Plane #10560: module range >3660d -> $code (expected 400)" >&2; exit 1; }
echo "✔ Plane #10560: module date range cap -> 400"

# Plane #10721: restricted guest sees only own issues in module totals
DB_MOD=${DATABASE_URL:-postgres://localhost/saturn}
ORIG_MOD_GV=$(psql "$DB_MOD" -Atc "SELECT guest_view_all_features FROM projects WHERE id='$PROJECT'")
psql "$DB_MOD" -X -q -c "UPDATE projects SET guest_view_all_features = false WHERE id='$PROJECT'"
MOD_GST_TOK="mod-gst-tok-$RANDOM-$RANDOM"
MOD_GST_UID=$(psql "$DB_MOD" -At -v ON_ERROR_STOP=1 -v admin="$EMAIL" -v slug="$SLUG" -v proj="$PROJECT" -v tok="$MOD_GST_TOK" <<< "
  WITH w AS (SELECT id FROM workspaces WHERE slug=:'slug'),
  u AS (
    INSERT INTO users (id, email, username, password, display_name, token, is_active, last_login_medium, token_updated_at)
    SELECT gen_random_uuid(), 'modgst-'||gen_random_uuid()::text||'@example.com', gen_random_uuid()::text, password, 'ModGst', gen_random_uuid()::text, true, 'email', now()
    FROM users WHERE email=:'admin' RETURNING id
  ),
  wm AS (INSERT INTO workspace_members (id, workspace_id, member_id, role, is_active, view_props, default_props, issue_props, explored_features, getting_started_checklist, tips) SELECT gen_random_uuid(), w.id, u.id, 15, true, '{}', '{}', '{}', '{}', '{}', '{}' FROM w, u),
  pm AS (INSERT INTO project_members (id, workspace_id, project_id, member_id, role, is_active, view_props, default_props, preferences, sort_order) SELECT gen_random_uuid(), w.id, :'proj'::uuid, u.id, 5, true, '{}', '{}', '{}', 65535 FROM w, u),
  at AS (INSERT INTO api_tokens (id, token, label, user_type, user_id, workspace_id, is_active, created_at, updated_at) SELECT gen_random_uuid(), :'tok', 'modgst', 0, u.id, w.id, true, now(), now() FROM w, u)
  SELECT id FROM u
" | head -1)
call POST "$M/" '{"name":"GuestScopeMod","status":"planned"}'
GS_MOD=$(field '.id')
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"AdminOnlyModIssue"}'
GS_MI1=$(field '.id')
GS_MI2=$(curl -fsS -b "$jar" -H 'content-type: application/json' -d '{"name":"GuestOwnModIssue"}' "$BASE/api/workspaces/$SLUG/projects/$PROJECT/issues/" | jq -r '.id')
psql "$DB_MOD" -X -q -c "UPDATE issues SET created_by_id = '$MOD_GST_UID' WHERE id = '$GS_MI2'"
call POST "$M/$GS_MOD/issues/" '{"issues":["'"$GS_MI1"'","'"$GS_MI2"'"]}'
gst_mod=$(curl -fsS -H "X-Api-Key: $MOD_GST_TOK" "$BASE$M/")
jq -e --arg id "$GS_MOD" 'any(.[]; .id == $id and .total_issues == 1)' <<<"$gst_mod" >/dev/null \
  || { echo "✖ Plane #10721: restricted guest module response leaked counts: $gst_mod" >&2; exit 1; }
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$GS_MI1/"
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$GS_MI2/"
call DELETE "$M/$GS_MOD/"
psql "$DB_MOD" -X -q -c "UPDATE projects SET guest_view_all_features = '$ORIG_MOD_GV' WHERE id='$PROJECT'; DELETE FROM api_tokens WHERE user_id='$MOD_GST_UID'; DELETE FROM project_members WHERE member_id='$MOD_GST_UID'; DELETE FROM workspace_members WHERE member_id='$MOD_GST_UID'"
echo "✔ Plane #10721: restricted guest module totals scoped"
