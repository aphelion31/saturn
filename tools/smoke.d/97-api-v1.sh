# Public API v1 routes (src/api_v1.rs)
call POST /api/users/api-tokens/ '{"label":"smoke-v1"}'
V1_TOKEN=$(field '.token')

call_v1() {
  local out code
  out=$(curl -s -X "$1" -H "X-Api-Key: $V1_TOKEN" -H 'content-type: application/json' ${3:+-d "$3"} -w '\n%{http_code}' "$BASE$2")
  code=${out##*$'\n'}
  body=${out%$'\n'*}
  if [[ "$code" != 2* ]]; then echo "✖ $1 $2 -> $code $body" >&2; exit 1; fi
  echo "✔ v1 $1 $2 -> $code"
}

# 1. Cycles
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/cycles/?cycle_view=all"
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/cycles/?cycle_view=current"
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/cycles-lite/"
call_v1 POST "/api/v1/workspaces/$SLUG/projects/$PROJECT/cycles/" '{"name":"Smoke V1 Cycle '$RANDOM'"}'
SMOKE_V1_CYCLE=$(field '.id')
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/cycles/$SMOKE_V1_CYCLE/"
call_v1 PATCH "/api/v1/workspaces/$SLUG/projects/$PROJECT/cycles/$SMOKE_V1_CYCLE/" '{"description":"Cycle desc"}'
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"V1 Cycle test issue"}'
V1_C_ISSUE=$(field '.id')
call_v1 POST "/api/v1/workspaces/$SLUG/projects/$PROJECT/cycles/$SMOKE_V1_CYCLE/cycle-issues/" '{"issues":["'"$V1_C_ISSUE"'"]}'
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/cycles/$SMOKE_V1_CYCLE/cycle-issues/"
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/cycles/$SMOKE_V1_CYCLE/cycle-issues/$V1_C_ISSUE/"
call_v1 DELETE "/api/v1/workspaces/$SLUG/projects/$PROJECT/cycles/$SMOKE_V1_CYCLE/cycle-issues/$V1_C_ISSUE/"
call_v1 DELETE "/api/v1/workspaces/$SLUG/projects/$PROJECT/cycles/$SMOKE_V1_CYCLE/"

# 2. Modules
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/modules/"
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/modules-lite/"
call_v1 POST "/api/v1/workspaces/$SLUG/projects/$PROJECT/modules/" '{"name":"Smoke V1 Module '$RANDOM'"}'
SMOKE_V1_MOD=$(field '.id')
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/modules/$SMOKE_V1_MOD/"
call_v1 PATCH "/api/v1/workspaces/$SLUG/projects/$PROJECT/modules/$SMOKE_V1_MOD/" '{"description":"Mod desc","status":"completed"}'
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"V1 Module test issue"}'
V1_M_ISSUE=$(field '.id')
call_v1 POST "/api/v1/workspaces/$SLUG/projects/$PROJECT/modules/$SMOKE_V1_MOD/module-issues/" '{"issues":["'"$V1_M_ISSUE"'"]}'
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/modules/$SMOKE_V1_MOD/module-issues/"
call_v1 DELETE "/api/v1/workspaces/$SLUG/projects/$PROJECT/modules/$SMOKE_V1_MOD/module-issues/$V1_M_ISSUE/"
call_v1 POST "/api/v1/workspaces/$SLUG/projects/$PROJECT/modules/$SMOKE_V1_MOD/archive/"
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/archived-modules/"
call_v1 DELETE "/api/v1/workspaces/$SLUG/projects/$PROJECT/archived-modules/$SMOKE_V1_MOD/unarchive/"
call_v1 DELETE "/api/v1/workspaces/$SLUG/projects/$PROJECT/modules/$SMOKE_V1_MOD/"

# 3. Members & Lite & Summary
call_v1 GET "/api/v1/workspaces/$SLUG/members-lite/"
call_v1 GET "/api/v1/workspaces/$SLUG/projects-lite/"
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/summary/"
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/summary/?fields=issues,cycles"
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/project-members/"
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/project-members-lite/"

# 4. Intake issues & Estimates
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/intake-issues/"
# 9940: over-length intake name rejected with 400
LONG_NAME=$(printf 'a%.0s' {1..300})
c=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H "X-Api-Key: $V1_TOKEN" -H 'content-type: application/json' -d "{\"issue\":{\"name\":\"$LONG_NAME\"}}" "$BASE/api/v1/workspaces/$SLUG/projects/$PROJECT/intake-issues/")
[[ "$c" == "400" ]] || { echo "✖ long intake name -> $c" >&2; exit 1; }
call_v1 POST "/api/v1/workspaces/$SLUG/projects/$PROJECT/intake-issues/" '{"issue":{"name":"Smoke V1 Intake '$RANDOM'"}}'
V1_II=$(field '.issue')
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/intake-issues/$V1_II/"
call_v1 PATCH "/api/v1/workspaces/$SLUG/projects/$PROJECT/intake-issues/$V1_II/" '{"status":1}'
call_v1 DELETE "/api/v1/workspaces/$SLUG/projects/$PROJECT/intake-issues/$V1_II/"

call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/estimates/"
V1_EST=$(field '.id')
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/estimates/$V1_EST/estimate-points/"

# 5. Workspace detail & project members alias (Plane urls/member.py)
call_v1 GET "/api/v1/workspaces/$SLUG/"
# 10214: project PATCH/POST with foreign project_lead rejected with 400
c=$(curl -s -o /dev/null -w '%{http_code}' -X PATCH -H "X-Api-Key: $V1_TOKEN" -H 'content-type: application/json' -d '{"project_lead":"00000000-0000-0000-0000-000000000000"}' "$BASE/api/v1/workspaces/$SLUG/projects/$PROJECT/")
[[ "$c" == "400" ]] || { echo "✖ foreign lead patch -> $c" >&2; exit 1; }
c=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H "X-Api-Key: $V1_TOKEN" -H 'content-type: application/json' -d '{"name":"Bad Lead Proj","identifier":"BLP","project_lead":"00000000-0000-0000-0000-000000000000"}' "$BASE/api/v1/workspaces/$SLUG/projects/")
[[ "$c" == "400" ]] || { echo "✖ foreign lead post -> $c" >&2; exit 1; }
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/members/"
MEMBER_PK=$(field '.[0].id')
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$PROJECT/members/$MEMBER_PK/"

# Plane #10424: workspace guests see own email only, never other members' emails in v1 endpoints
DB_V1=${DATABASE_URL:-postgres://localhost/saturn}
V1_WS_ID=$(psql "$DB_V1" -Atc "SELECT id FROM workspaces WHERE slug='$SLUG'")
V1_GUEST_EMAIL="v1-guest-$RANDOM-$RANDOM@example.com"
V1_GUEST_TOK="v1-guest-tok-$RANDOM-$RANDOM"
V1_GUEST_UID=$(psql "$DB_V1" -At -v ON_ERROR_STOP=1 -v email="$V1_GUEST_EMAIL" -v admin="$EMAIL" -v ws="$V1_WS_ID" -v pid="$PROJECT" -v tok="$V1_GUEST_TOK" <<< "
  WITH u AS (
    INSERT INTO users (id, email, username, password, display_name, token, is_active, last_login_medium, token_updated_at)
    SELECT gen_random_uuid(), :'email', gen_random_uuid()::text, password, 'V1Guest', gen_random_uuid()::text, true, 'email', now()
    FROM users WHERE email = :'admin' RETURNING id
  ),
  wm AS (
    INSERT INTO workspace_members (id, workspace_id, member_id, role, is_active, created_at, updated_at)
    SELECT gen_random_uuid(), :'ws', u.id, 5, true, now(), now() FROM u
  ),
  pm AS (
    INSERT INTO project_members (id, workspace_id, project_id, member_id, role, is_active, sort_order, created_at, updated_at)
    SELECT gen_random_uuid(), :'ws', :'pid', u.id, 5, true, 65535, now(), now() FROM u
  ),
  at AS (
    INSERT INTO api_tokens (id, token, label, user_type, user_id, workspace_id, is_active, created_at, updated_at)
    SELECT gen_random_uuid(), :'tok', 'guest-v1', 0, u.id, :'ws', true, now(), now() FROM u
  )
  SELECT id FROM u
" | head -1)
v1_ml=$(curl -sf -H "X-Api-Key: $V1_GUEST_TOK" "$BASE/api/v1/workspaces/$SLUG/members-lite/")
jq -e --arg ge "$V1_GUEST_EMAIL" --arg gid "$V1_GUEST_UID" '
  (.results | map(select(.id == $gid)) | .[0].email == $ge)
  and (.results | map(select(.id != $gid)) | all(.[]; has("email") | not))
' <<<"$v1_ml" >/dev/null || { echo "✖ Plane #10424: v1 members-lite leaked email to guest: $v1_ml" >&2; exit 1; }
v1_pm=$(curl -sf -H "X-Api-Key: $V1_GUEST_TOK" "$BASE/api/v1/workspaces/$SLUG/projects/$PROJECT/members/")
jq -e --arg ge "$V1_GUEST_EMAIL" --arg gid "$V1_GUEST_UID" '
  (map(select(.id == $gid)) | .[0].email == $ge)
  and (map(select(.id != $gid)) | all(.[]; has("email") | not))
' <<<"$v1_pm" >/dev/null || { echo "✖ Plane #10424: v1 project members leaked email to guest: $v1_pm" >&2; exit 1; }
psql "$DB_V1" -Atc "DELETE FROM api_tokens WHERE user_id='$V1_GUEST_UID'; DELETE FROM project_members WHERE member_id='$V1_GUEST_UID'; DELETE FROM workspace_members WHERE member_id='$V1_GUEST_UID'; DELETE FROM profiles WHERE user_id='$V1_GUEST_UID'; DELETE FROM user_notification_preferences WHERE user_id='$V1_GUEST_UID'; DELETE FROM users WHERE id='$V1_GUEST_UID'" >/dev/null
echo "✔ Plane #10424: v1 member endpoints hide other users' emails from workspace guests"

# Plane #10537/#10553/#10391/#9958/#10352/#10353: v1 cycle owner/completed/transfer, module sort_order & activity, project intake_view
bad_cy_own=$(curl -s -H "X-Api-Key: $V1_TOKEN" -H 'content-type: application/json' -w '\n%{http_code}' \
  -d '{"name":"BadOwnerCy","owned_by":"00000000-0000-0000-0000-000000000099","project_id":"'"$PROJECT"'"}' \
  "$BASE/api/v1/workspaces/$SLUG/projects/$PROJECT/cycles/")
[[ "${bad_cy_own##*$'\n'}" == 400 ]] || { echo "✖ Plane #10537: bad owned_by -> ${bad_cy_own##*$'\n'}" >&2; exit 1; }
call_v1 POST "/api/v1/workspaces/$SLUG/projects/$PROJECT/cycles/" '{"name":"V1OwnerNull","project_id":"'"$PROJECT"'"}'
V1_CY=$(field '.id')
[[ -n "$(field '.owned_by')" && "$(field '.owned_by')" != "null" ]] || { echo "✖ Plane #10537: null owned_by not defaulted" >&2; exit 1; }
v1_miss=$(curl -s -H "X-Api-Key: $V1_TOKEN" -H 'content-type: application/json' -w '\n%{http_code}' \
  -d '{"new_cycle_id":"00000000-0000-0000-0000-000000000099"}' "$BASE/api/v1/workspaces/$SLUG/projects/$PROJECT/cycles/$V1_CY/transfer-issues/")
[[ "${v1_miss##*$'\n'}" == 400 && "${v1_miss%$'\n'*}" == *"Target cycle not found"* ]] \
  || { echo "✖ Plane #10391: v1 missing target cycle -> $v1_miss" >&2; exit 1; }
psql "$DB_V1" -X -q -c "UPDATE cycles SET start_date='2020-01-01', end_date='2020-01-07' WHERE id='$V1_CY'"
[[ $(curl -s -H "X-Api-Key: $V1_TOKEN" -H 'content-type: application/json' -o /dev/null -w '%{http_code}' -X PATCH -d '{"name":"Hijacked"}' "$BASE/api/v1/workspaces/$SLUG/projects/$PROJECT/cycles/$V1_CY/") == 400 ]] \
  || { echo "✖ Plane #10556: completed cycle PATCH without sort_order did not 400" >&2; exit 1; }
[[ $(curl -s -H "X-Api-Key: $V1_TOKEN" -H 'content-type: application/json' -o /dev/null -w '%{http_code}' -X PATCH -d '{"sort_order":-1e30}' "$BASE/api/v1/workspaces/$SLUG/projects/$PROJECT/cycles/$V1_CY/") == 400 ]] \
  || { echo "✖ Plane #10556: out-of-range sort_order did not 400" >&2; exit 1; }
call_v1 PATCH "/api/v1/workspaces/$SLUG/projects/$PROJECT/cycles/$V1_CY/" '{"name":"ShouldBeIgnored","sort_order":12345}'
[[ "$(field '.name')" == "V1OwnerNull" && "$(field '.sort_order')" == "12345" ]] || { echo "✖ Plane #10553/#10556: completed cycle patch mismatch" >&2; exit 1; }
call_v1 DELETE "/api/v1/workspaces/$SLUG/projects/$PROJECT/cycles/$V1_CY/"

call_v1 POST "/api/v1/workspaces/$SLUG/projects/$PROJECT/modules/" '{"name":"V1ModSortA"}'
V1_MA=$(field '.id')
call_v1 POST "/api/v1/workspaces/$SLUG/projects/$PROJECT/modules/" '{"name":"V1ModSortB"}'
V1_MB=$(field '.id')
call_v1 PATCH "/api/v1/workspaces/$SLUG/projects/$PROJECT/modules/$V1_MB/" '{"sort_order":1}'
call_v1 PATCH "/api/v1/workspaces/$SLUG/projects/$PROJECT/modules/$V1_MA/" '{"sort_order":2}'
curl -fsS -H "X-Api-Key: $V1_TOKEN" "$BASE/api/v1/workspaces/$SLUG/projects/$PROJECT/modules/?order_by=sort_order" \
  | jq -e --arg mb "$V1_MB" --arg ma "$V1_MA" '[.results[].id] | index($mb) < index($ma)' >/dev/null \
  || { echo "✖ Plane #9958: v1 modules sort_order ordering failed" >&2; exit 1; }
call_v1 POST "/api/v1/workspaces/$SLUG/projects/$PROJECT/work-items/" '{"name":"V1ModActItem"}'
V1_MOD_ISS=$(field '.id')
call_v1 POST "/api/v1/workspaces/$SLUG/projects/$PROJECT/modules/$V1_MA/module-issues/" '{"issues":["'"$V1_MOD_ISS"'"]}'
curl -fsS -b "$jar" "$BASE/api/workspaces/$SLUG/projects/$PROJECT/issues/$V1_MOD_ISS/history/" \
  | jq -e 'any(.[]; .field == "modules")' >/dev/null \
  || { echo "✖ Plane #10353: v1 module-issues did not record modules activity" >&2; exit 1; }
call_v1 DELETE "/api/v1/workspaces/$SLUG/projects/$PROJECT/work-items/$V1_MOD_ISS/"
call_v1 DELETE "/api/v1/workspaces/$SLUG/projects/$PROJECT/modules/$V1_MA/"
call_v1 DELETE "/api/v1/workspaces/$SLUG/projects/$PROJECT/modules/$V1_MB/"

call_v1 POST "/api/v1/workspaces/$SLUG/projects/" '{"name":"V1IntakeProj '"$RANDOM"'","identifier":"INT'"$RANDOM"'","intake_view":true}'
V1_INT_P=$(field '.id')
[[ "$(field '.intake_view')" == "true" ]] || { echo "✖ Plane #10352: v1 project intake_view not persisted" >&2; exit 1; }
call_v1 GET "/api/v1/workspaces/$SLUG/projects/$V1_INT_P/intake-issues/"
call_v1 DELETE "/api/v1/workspaces/$SLUG/projects/$V1_INT_P/"
echo "✔ Plane #10537/#10553/#10391/#9958/#10352/#10353: v1 cycle/module/intake parity verified"
