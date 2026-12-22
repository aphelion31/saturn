# Cycles (src/cycles.rs)
C="/api/workspaces/$SLUG/projects/$PROJECT/cycles"
call POST "$C/" '{"name":"Completed cycle","start_date":"2000-01-01","end_date":"2000-01-10"}'
OLD_CYCLE=$(field '.id')
call PATCH "$C/$OLD_CYCLE/" '{"sort_order":42,"name":"Smuggled"}'
call GET "$C/$OLD_CYCLE/"
[[ "$(field '.name')" == 'Completed cycle' ]]
call DELETE "$C/$OLD_CYCLE/"
call POST "$C/" '{"name":"Smoke cycle '$RANDOM'","start_date":"2030-01-01","end_date":"2030-01-10"}'
CYCLE=$(field '.id')
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"Cycle issue"}'
CYCLE_ISSUE=$(field '.id')
call POST "$C/$CYCLE/cycle-issues/" '{"issues":["'$CYCLE_ISSUE'"]}'
call POST "$C/$CYCLE/cycle-issues/" '{"issues":["'$CYCLE_ISSUE'"]}'
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$CYCLE_ISSUE/"
call GET "$C/"
call GET "$C/$CYCLE/"
call PATCH "$C/$CYCLE/" '{"name":"Smoke renamed"}'
call POST "$C/date-check/" '{"start_date":"2040-01-01","end_date":"2040-01-05"}'
call GET "$C/$CYCLE/progress/"
call GET "$C/$CYCLE/user-properties/"
call PATCH "$C/$CYCLE/user-properties/" '{"display_properties":{"state":false}}'
call GET "$C/$CYCLE/analytics/"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/issues/?updated_at__exact=1900-01-01"
[[ "$(field '.total_count')" == 0 ]]
call GET "/api/workspaces/$SLUG/projects/$PROJECT/issues/?per_page=0"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/issues/?per_page=-1"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/search-issues/?search=2147483648"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/issues/?start_date=1900-01-01%3Bbefore"
[[ "$(field '.total_count')" == 0 ]]
call POST "/api/workspaces/$SLUG/projects/$PROJECT/user-favorite-cycles/" '{"cycle":"'$CYCLE'"}'
call GET "/api/workspaces/$SLUG/projects/$PROJECT/user-favorite-cycles/"
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/user-favorite-cycles/$CYCLE/"
call DELETE "$C/$CYCLE/"

# Plane #10391: transferring issues to missing target cycle returns 400
miss_out=$(curl -s -b "$jar" -w '\n%{http_code}' -X POST -H 'content-type: application/json' \
  -d '{"new_cycle_id":"00000000-0000-0000-0000-000000000099"}' "$BASE$C/$OLD_CYCLE/transfer-issues/")
[[ "${miss_out##*$'\n'}" == 400 && "${miss_out%$'\n'*}" == *"Target cycle not found"* ]] \
  || { echo "✖ Plane #10391: missing target cycle -> $miss_out" >&2; exit 1; }
echo "✔ Plane #10391: transfer-issues to missing cycle -> 400"

# Plane #10560: cycle date range > 3661 days rejected -> 400
code=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' \
  -d '{"name":"TooLongCycle","start_date":"2030-01-01","end_date":"2045-01-01"}' "$BASE$C/")
[[ "$code" == 400 ]] || { echo "✖ Plane #10560: cycle range >3660d -> $code (expected 400)" >&2; exit 1; }
echo "✔ Plane #10560: cycle date range cap -> 400"

# Plane #10721: restricted guest sees only own issues in cycle totals and empty progress_snapshot
DB_CYC=${DATABASE_URL:-postgres://localhost/saturn}
ORIG_GUEST_VIEW=$(psql "$DB_CYC" -Atc "SELECT guest_view_all_features FROM projects WHERE id='$PROJECT'")
psql "$DB_CYC" -X -q -c "UPDATE projects SET guest_view_all_features = false WHERE id='$PROJECT'"
CYC_GST_TOK="cyc-gst-tok-$RANDOM-$RANDOM"
CYC_GST_UID=$(psql "$DB_CYC" -At -v ON_ERROR_STOP=1 -v admin="$EMAIL" -v slug="$SLUG" -v proj="$PROJECT" -v tok="$CYC_GST_TOK" <<< "
  WITH w AS (SELECT id FROM workspaces WHERE slug=:'slug'),
  u AS (
    INSERT INTO users (id, email, username, password, display_name, token, is_active, last_login_medium, token_updated_at)
    SELECT gen_random_uuid(), 'cycgst-'||gen_random_uuid()::text||'@example.com', gen_random_uuid()::text, password, 'CycGst', gen_random_uuid()::text, true, 'email', now()
    FROM users WHERE email=:'admin' RETURNING id
  ),
  wm AS (INSERT INTO workspace_members (id, workspace_id, member_id, role, is_active, view_props, default_props, issue_props, explored_features, getting_started_checklist, tips) SELECT gen_random_uuid(), w.id, u.id, 15, true, '{}', '{}', '{}', '{}', '{}', '{}' FROM w, u),
  pm AS (INSERT INTO project_members (id, workspace_id, project_id, member_id, role, is_active, view_props, default_props, preferences, sort_order) SELECT gen_random_uuid(), w.id, :'proj'::uuid, u.id, 5, true, '{}', '{}', '{}', 65535 FROM w, u),
  at AS (INSERT INTO api_tokens (id, token, label, user_type, user_id, workspace_id, is_active, created_at, updated_at) SELECT gen_random_uuid(), :'tok', 'cycgst', 0, u.id, w.id, true, now(), now() FROM w, u)
  SELECT id FROM u
" | head -1)
call POST "$C/" '{"name":"GuestScopeCycle","start_date":"2033-01-01","end_date":"2033-01-10"}'
GS_CYC=$(field '.id')
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"AdminOnlyCycleIssue"}'
GS_I1=$(field '.id')
GS_I2=$(curl -fsS -b "$jar" -H 'content-type: application/json' -d '{"name":"GuestOwnCycleIssue"}' "$BASE/api/workspaces/$SLUG/projects/$PROJECT/issues/" | jq -r '.id')
psql "$DB_CYC" -X -q -c "UPDATE issues SET created_by_id = '$CYC_GST_UID' WHERE id = '$GS_I2'"
call POST "$C/$GS_CYC/cycle-issues/" '{"issues":["'"$GS_I1"'","'"$GS_I2"'"]}'
gst_cyc=$(curl -fsS -H "X-Api-Key: $CYC_GST_TOK" "$BASE$C/")
jq -e --arg id "$GS_CYC" 'any(.[]; .id == $id and .total_issues == 1 and .progress_snapshot == {})' <<<"$gst_cyc" >/dev/null \
  || { echo "✖ Plane #10721: restricted guest cycle response leaked counts/snapshot: $gst_cyc" >&2; exit 1; }
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$GS_I1/"
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$GS_I2/"
call DELETE "$C/$GS_CYC/"
psql "$DB_CYC" -X -q -c "UPDATE projects SET guest_view_all_features = '$ORIG_GUEST_VIEW' WHERE id='$PROJECT'; DELETE FROM api_tokens WHERE user_id='$CYC_GST_UID'; DELETE FROM project_members WHERE member_id='$CYC_GST_UID'; DELETE FROM workspace_members WHERE member_id='$CYC_GST_UID'"
echo "✔ Plane #10721: restricted guest cycle totals and progress_snapshot scoped"
