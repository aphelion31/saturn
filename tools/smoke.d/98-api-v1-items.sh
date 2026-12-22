# Public API v1 work items (X-Api-Key, src/api_v1_items.rs). Mints a token with the session cookie first.
TOKEN=$(curl -s -b "$jar" -H 'content-type: application/json' -d '{"label":"smoke-v1-items"}' "$BASE/api/users/api-tokens/" | jq -r .token)
[[ -n "$TOKEN" && "$TOKEN" != null ]] || { echo "✖ api token create failed" >&2; exit 1; }
v1() { # v1 METHOD PATH [JSON]: same as call, with X-Api-Key instead of the cookie jar
  local out code
  out=$(curl -s -H "X-Api-Key: $TOKEN" -X "$1" -H 'content-type: application/json' ${3:+-d "$3"} -w '\n%{http_code}' "$BASE$2")
  code=${out##*$'\n'}
  body=${out%$'\n'*}
  if [[ "$code" != 2* ]]; then echo "✖ v1 $1 $2 -> $code $body" >&2; exit 1; fi
  echo "✔ v1 $1 $2 -> $code"
}
V1="/api/v1/workspaces/$SLUG/projects/$PROJECT/work-items"
v1 POST "$V1/" '{"name":"V1 smoke item","priority":"high","description_html":"<p>hi</p>"}'
ITEM=$(field '.id'); IDENT=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "select p.identifier||'-'||i.sequence_id from issues i join projects p on p.id=i.project_id where i.id='$ITEM'")
# 9011: accept completed_at on create
v1 POST "$V1/" '{"name":"V1 completed item","completed_at":"2026-01-02T00:00:00Z"}'
COMP_ITEM=$(field '.id')
jq -e '.completed_at | startswith("2026-01-02")' <<<"$body" >/dev/null
# 9011: accept completed_at on patch
v1 PATCH "$V1/$COMP_ITEM/" '{"completed_at":"2026-01-03T12:00:00Z"}'
jq -e '.completed_at | startswith("2026-01-03")' <<<"$body" >/dev/null
v1 DELETE "$V1/$COMP_ITEM/"
# Plane IssueSerializer.update: labels/assignees replace the set and record activity.
V1_LBL=$(curl -s -H "X-Api-Key: $TOKEN" -H 'content-type: application/json' -d '{"name":"v1-smoke-label-'"$RANDOM"'","color":"#123456"}' "$BASE/api/v1/workspaces/$SLUG/projects/$PROJECT/labels/" | jq -r .id)
V1_ME=$(curl -s -b "$jar" "$BASE/api/users/me/" | jq -r .id)
v1 PATCH "$V1/$ITEM/" '{"labels":["'"$V1_LBL"'"],"assignees":["'"$V1_ME"'"]}'
jq -e --arg l "$V1_LBL" --arg a "$V1_ME" '(.labels|index($l)) != null and (.assignees|index($a)) != null' <<<"$body" >/dev/null
v1 PATCH "$V1/$ITEM/" '{"labels":[]}'
jq -e '.labels == []' <<<"$body" >/dev/null
V1_ACT=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "select string_agg(field||':'||comment, ',' order by created_at) from issue_activities where issue_id='$ITEM' and field in ('labels','assignees')")
[[ "$V1_ACT" == *"labels:added label"* && "$V1_ACT" == *"labels:removed label"* && "$V1_ACT" == *"assignees:added assignee"* ]] || { echo "✖ v1 relation activity missing: $V1_ACT" >&2; exit 1; }
code=$(curl -s -o /dev/null -w '%{http_code}' -H "X-Api-Key: $TOKEN" -H 'content-type: application/json' -X PATCH -d '{"labels":["00000000-0000-0000-0000-000000000009"]}' "$BASE$V1/$ITEM/")
[[ "$code" == 400 ]] || { echo "✖ v1 foreign label should be 400, got $code" >&2; exit 1; }
echo "✔ v1 labels/assignees replace, validate and record activity"
v1 GET "$V1/?per_page=5"
jq -e '.results and .next_cursor and (has("total_results"))' <<<"$body" >/dev/null
# 9765: work-items list honors group_by and returns grouped_by
v1 GET "$V1/?group_by=state"
jq -e '.grouped_by == "state" and (.results | type == "object")' <<<"$body" >/dev/null
v1 GET "$V1/?group_by=priority"
jq -e '.grouped_by == "priority" and (.results | type == "object")' <<<"$body" >/dev/null
# 9429: non-positive or non-numeric per_page rejected with 400
c=$(curl -s -o /dev/null -w '%{http_code}' -H "X-Api-Key: $TOKEN" "$BASE$V1/?per_page=0")
[[ "$c" == "400" ]] || { echo "✖ per_page=0 -> $c" >&2; exit 1; }
c=$(curl -s -o /dev/null -w '%{http_code}' -H "X-Api-Key: $TOKEN" "$BASE$V1/?per_page=-5")
[[ "$c" == "400" ]] || { echo "✖ per_page=-5 -> $c" >&2; exit 1; }
c=$(curl -s -o /dev/null -w '%{http_code}' -H "X-Api-Key: $TOKEN" "$BASE$V1/?per_page=abc")
[[ "$c" == "400" ]] || { echo "✖ per_page=abc -> $c" >&2; exit 1; }
v1 GET "$V1/$ITEM/"
jq -e '.assignees and .labels and (has("description_json") | not)' <<<"$body" >/dev/null
v1 PATCH "$V1/$ITEM/" '{"name":"V1 smoke renamed"}'
# 9947: start_date > target_date rejected with 400
c=$(curl -s -o /dev/null -w '%{http_code}' -X PATCH -H "X-Api-Key: $TOKEN" -H 'content-type: application/json' -d '{"start_date":"2026-05-10","target_date":"2026-05-01"}' "$BASE$V1/$ITEM/")
[[ "$c" == "400" ]] || { echo "✖ start>target -> $c" >&2; exit 1; }
# 9115: PATCH archived_at on non-completed/non-cancelled work item rejected with 400
c=$(curl -s -o /dev/null -w '%{http_code}' -X PATCH -H "X-Api-Key: $TOKEN" -H 'content-type: application/json' -d '{"archived_at":"2026-01-01"}' "$BASE$V1/$ITEM/")
[[ "$c" == "400" ]] || { echo "✖ archive open item -> $c" >&2; exit 1; }
v1 POST "$V1/$ITEM/comments/" '{"comment_html":"<p>smoke</p>"}'
CMT=$(field '.id')
v1 GET "$V1/$ITEM/comments/"
v1 PATCH "$V1/$ITEM/comments/$CMT/" '{"comment_html":"<p>smoke edited</p>"}'
v1 DELETE "$V1/$ITEM/comments/$CMT/"
v1 POST "$V1/$ITEM/links/" '{"url":"https://example.com","title":"Example"}'
LNK=$(field '.id')
v1 GET "$V1/$ITEM/links/"
v1 DELETE "$V1/$ITEM/links/$LNK/"
v1 GET "$V1/$ITEM/activities/"
v1 GET "/api/v1/workspaces/$SLUG/work-items/$IDENT/"
v1 GET "/api/v1/workspaces/$SLUG/work-items/search/?search=V1%20smoke"
jq -e '.issues | length >= 1' <<<"$body" >/dev/null
# relations (Plane IssueRelationListCreateAPIEndpoint) and attachments list/delete
v1 POST "$V1/" '{"name":"V1 relation peer"}'
PEER=$(field '.id')
v1 POST "$V1/$ITEM/relations/" '{"relation_type":"blocking","issues":["'"$PEER"'"]}'
v1 GET "$V1/$ITEM/relations/"
jq -e '.blocking | length == 1' <<<"$body" >/dev/null
v1 GET "$V1/$PEER/relations/"
jq -e '.blocked_by | length == 1' <<<"$body" >/dev/null
# 9585: remove relation endpoint -> 204
c=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H "X-Api-Key: $TOKEN" -H 'content-type: application/json' -d "{\"related_issue\":\"$PEER\"}" "$BASE$V1/$ITEM/relations/remove/")
[[ "$c" == "204" ]] || { echo "✖ relations/remove -> $c" >&2; exit 1; }
v1 GET "$V1/$ITEM/relations/"
jq -e '.blocking | length == 0' <<<"$body" >/dev/null
# 9585: removing non-existent relation -> 404
c=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H "X-Api-Key: $TOKEN" -H 'content-type: application/json' -d "{\"related_issue\":\"$PEER\"}" "$BASE$V1/$ITEM/relations/remove/")
[[ "$c" == "404" ]] || { echo "✖ non-existent relations/remove -> $c" >&2; exit 1; }
v1 GET "$V1/$ITEM/attachments/"
jq -e 'type == "array"' <<<"$body" >/dev/null
v1 DELETE "$V1/$PEER/"
v1 DELETE "$V1/$ITEM/"

# Plane #10507 & #10508 (v1): cross-project relation visibility + workspace guest project_lead role
V1_IDS=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -At -v ON_ERROR_STOP=1 -v email="$EMAIL" -v slug="$SLUG" -v pid="$PROJECT" <<< "
  WITH u AS (
    INSERT INTO users (email, username, password, display_name, token, is_active, last_login_medium, token_updated_at)
    SELECT 'v1-rel-' || gen_random_uuid()::text || '@example.com', gen_random_uuid()::text, password, 'V1Rel', gen_random_uuid()::text, true, 'email', now()
    FROM users WHERE email = :'email' RETURNING id
  ),
  ws AS (SELECT id FROM workspaces WHERE slug = :'slug'),
  wm AS (INSERT INTO workspace_members (id, workspace_id, member_id, role, is_active, view_props, default_props, issue_props, explored_features, getting_started_checklist, tips) SELECT gen_random_uuid(), ws.id, u.id, 15, true, '{}', '{}', '{}', '{}', '{}', '{}' FROM ws, u),
  pm AS (INSERT INTO project_members (id, workspace_id, project_id, member_id, role, is_active, sort_order, created_at, updated_at) SELECT gen_random_uuid(), ws.id, :'pid'::uuid, u.id, 15, true, 65535, now(), now() FROM ws, u),
  tok AS (INSERT INTO api_tokens (id, token, label, user_type, user_id, workspace_id, is_active, created_at, updated_at) SELECT gen_random_uuid(), 'v1_rel_tok_' || gen_random_uuid()::text, 'v1-rel', 0, u.id, ws.id, true, now(), now() FROM ws, u RETURNING token),
  gst AS (
    INSERT INTO users (email, username, password, display_name, token, is_active, last_login_medium, token_updated_at)
    SELECT 'v1-gst-' || gen_random_uuid()::text || '@example.com', gen_random_uuid()::text, password, 'V1Guest', gen_random_uuid()::text, true, 'email', now()
    FROM users WHERE email = :'email' RETURNING id
  ),
  gwm AS (INSERT INTO workspace_members (id, workspace_id, member_id, role, is_active, view_props, default_props, issue_props, explored_features, getting_started_checklist, tips) SELECT gen_random_uuid(), ws.id, gst.id, 5, true, '{}', '{}', '{}', '{}', '{}', '{}' FROM ws, gst)
  SELECT u.id || ':' || tok.token || ':' || gst.id FROM u, tok, gst
" | head -1)
IFS=':' read -r V1_MEM_UID V1_MEM_TOK V1_GST_UID <<<"$V1_IDS"
v1 POST "/api/v1/workspaces/$SLUG/projects/" '{"name":"V1 Sec '"$RANDOM"'","identifier":"V1S'"$RANDOM"'","network":0}'
V1_SEC_PID=$(field '.id')
v1 POST "$V1/" '{"name":"V1 home for rel"}'
V1_HOME=$(field '.id')
v1 POST "$V1/" '{"name":"V1 visible rel target"}'
V1_VIS=$(field '.id')
v1 POST "/api/v1/workspaces/$SLUG/projects/$V1_SEC_PID/work-items/" '{"name":"V1 secret rel target"}'
V1_SEC=$(field '.id')
c_v1_create=$(curl -s -H "X-Api-Key: $V1_MEM_TOK" -H 'content-type: application/json' -w '\n%{http_code}' \
  -d '{"relation_type":"relates_to","issues":["'"$V1_SEC"'","'"$V1_VIS"'"]}' "$BASE$V1/$V1_HOME/relations/")
[[ "${c_v1_create##*$'\n'}" == 201 ]] || { echo "✖ v1 relation create -> ${c_v1_create##*$'\n'}" >&2; exit 1; }
jq -e --arg v "$V1_VIS" --arg s "$V1_SEC" 'length == 1 and any(.[]; .related_issue_id == $v) and all(.[]; .related_issue_id != $s)' <<<"${c_v1_create%$'\n'*}" >/dev/null \
  || { echo "✖ Plane #10507 v1 create leaked/failed: $c_v1_create" >&2; exit 1; }
v1 POST "$V1/$V1_HOME/relations/" '{"relation_type":"relates_to","issues":["'"$V1_SEC"'"]}'
v1_list_mem=$(curl -fsS -H "X-Api-Key: $V1_MEM_TOK" "$BASE$V1/$V1_HOME/relations/")
jq -e --arg v "$V1_VIS" --arg s "$V1_SEC" 'any(.relates_to[]; .issue_id == $v) and all(.relates_to[]; .issue_id != $s)' <<<"$v1_list_mem" >/dev/null \
  || { echo "✖ Plane #10507 v1 list leaked hidden issue" >&2; exit 1; }
c_v1_rm=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H "X-Api-Key: $V1_MEM_TOK" -H 'content-type: application/json' -d '{"related_issue":"'"$V1_SEC"'"}' "$BASE$V1/$V1_HOME/relations/remove/")
[[ "$c_v1_rm" == 404 ]] || { echo "✖ Plane #10507 v1 remove hidden -> $c_v1_rm (expected 404)" >&2; exit 1; }

v1 POST "/api/v1/workspaces/$SLUG/projects/" '{"name":"V1 GuestLead '"$RANDOM"'","identifier":"VGL'"$RANDOM"'","project_lead":"'"$V1_GST_UID"'"}'
V1_GLP=$(field '.id')
[[ $(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT role FROM project_members WHERE project_id='$V1_GLP' AND member_id='$V1_GST_UID' AND deleted_at IS NULL") == 5 ]] \
  || { echo "✖ Plane #10508 v1 workspace guest project_lead not role 5" >&2; exit 1; }
v1 DELETE "/api/v1/workspaces/$SLUG/projects/$V1_GLP/"
v1 DELETE "/api/v1/workspaces/$SLUG/projects/$V1_SEC_PID/"
v1 DELETE "$V1/$V1_HOME/"
v1 DELETE "$V1/$V1_VIS/"
psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -c "DELETE FROM api_tokens WHERE user_id='$V1_MEM_UID'; DELETE FROM project_members WHERE member_id IN ('$V1_MEM_UID','$V1_GST_UID'); DELETE FROM workspace_members WHERE member_id IN ('$V1_MEM_UID','$V1_GST_UID');"
echo "✔ Plane #10507/#10508 v1 relations visibility & guest project_lead verified"

# Plane #10542/#10554: v1 comment XSS sanitize & non-admin delete detaches foreign sub-issue
v1 POST "$V1/" '{"name":"V1XSSAndSubParent"}'
V1_PAR=$(field '.id')
v1 POST "$V1/$V1_PAR/comments/" '{"comment_html":"<p>v1safe</p><script>alert(1)</script>"}'
V1_CMT=$(field '.id')
[[ "$(field '.comment_html')" == "<p>v1safe</p>" ]] || { echo "✖ Plane #10542: v1 comment_html not sanitized -> $body" >&2; exit 1; }
v1 DELETE "$V1/$V1_PAR/comments/$V1_CMT/"

V1_SUB_TOK="v1-sub-tok-$RANDOM-$RANDOM"
V1_SUB_UID=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -At -v ON_ERROR_STOP=1 -v admin="$EMAIL" -v slug="$SLUG" -v proj="$PROJECT" -v tok="$V1_SUB_TOK" <<< "
  WITH w AS (SELECT id FROM workspaces WHERE slug=:'slug'),
  u AS (
    INSERT INTO users (id, email, username, password, display_name, token, is_active, last_login_medium, token_updated_at)
    SELECT gen_random_uuid(), 'v1sub-'||gen_random_uuid()::text||'@example.com', gen_random_uuid()::text, password, 'V1Sub', gen_random_uuid()::text, true, 'email', now()
    FROM users WHERE email=:'admin' RETURNING id
  ),
  wm AS (INSERT INTO workspace_members (id, workspace_id, member_id, role, is_active, view_props, default_props, issue_props, explored_features, getting_started_checklist, tips) SELECT gen_random_uuid(), w.id, u.id, 15, true, '{}', '{}', '{}', '{}', '{}', '{}' FROM w, u),
  pm AS (INSERT INTO project_members (id, workspace_id, project_id, member_id, role, is_active, view_props, default_props, preferences, sort_order) SELECT gen_random_uuid(), w.id, :'proj'::uuid, u.id, 15, true, '{}', '{}', '{}', 65535 FROM w, u),
  at AS (INSERT INTO api_tokens (id, token, label, user_type, user_id, workspace_id, is_active, created_at, updated_at) SELECT gen_random_uuid(), :'tok', 'v1sub', 0, u.id, w.id, true, now(), now() FROM w, u)
  SELECT id FROM u
" | head -1)
V1_MEM_PAR=$(curl -fsS -H "X-Api-Key: $V1_SUB_TOK" -H 'content-type: application/json' -d '{"name":"V1MemPar"}' "$BASE$V1/" | jq -r '.id')
V1_FOR_SUB=$(curl -fsS -H "X-Api-Key: $TOKEN" -H 'content-type: application/json' -d '{"name":"V1AdminSub","parent_id":"'"$V1_MEM_PAR"'"}' "$BASE$V1/" | jq -r '.id')
curl -fsS -H "X-Api-Key: $TOKEN" "$BASE$V1/$V1_FOR_SUB/" | jq -e --arg p "$V1_MEM_PAR" '.parent == $p' >/dev/null \
  || { echo "✖ Plane #10554: v1 foreign sub-issue parent not attached" >&2; exit 1; }
[[ $(curl -s -X DELETE -H "X-Api-Key: $V1_SUB_TOK" -o /dev/null -w '%{http_code}' "$BASE$V1/$V1_MEM_PAR/") == 204 ]] \
  || { echo "✖ Plane #10554: v1 non-admin parent delete failed" >&2; exit 1; }
curl -fsS -H "X-Api-Key: $TOKEN" "$BASE$V1/$V1_FOR_SUB/" | jq -e '.parent == null' >/dev/null \
  || { echo "✖ Plane #10554: v1 foreign sub-issue not detached" >&2; exit 1; }
v1 DELETE "$V1/$V1_FOR_SUB/"
v1 DELETE "$V1/$V1_PAR/"
psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -c "DELETE FROM api_tokens WHERE user_id='$V1_SUB_UID'; DELETE FROM project_members WHERE member_id='$V1_SUB_UID'; DELETE FROM workspace_members WHERE member_id='$V1_SUB_UID'"
echo "✔ Plane #10542/#10554: v1 comment sanitize & foreign sub-issue detach verified"

# Plane #10771: v1 PATCH on archived work item returns 404
v1 POST "$V1/" '{"name":"V1ArchTarget"}'
V1_ARCH_ID=$(field '.id')
psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -c "UPDATE issues SET archived_at = now() WHERE id = '$V1_ARCH_ID'"
code=$(curl -s -H "X-Api-Key: $TOKEN" -o /dev/null -w '%{http_code}' -X PATCH -H 'content-type: application/json' -d '{"name":"ShouldFail"}' "$BASE$V1/$V1_ARCH_ID/")
[[ "$code" == 404 ]] || { echo "✖ Plane #10771: v1 PATCH archived work item -> $code (expected 404)" >&2; exit 1; }
psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -c "UPDATE issues SET deleted_at = now() WHERE id = '$V1_ARCH_ID'"
echo "✔ Plane #10771: v1 PATCH archived work item -> 404"

# Plane #10489: user-stats filters subscribed_issues cleanly without 500
ST_UID=$(curl -fsS -b "$jar" "$BASE/api/users/me/" | jq -r '.id')
call GET "/api/workspaces/$SLUG/user-stats/$ST_UID/?priority=high"
jq -e 'has("subscribed_issues") and (.subscribed_issues | type == "number")' <<<"$body" >/dev/null \
  || { echo "✖ Plane #10489: user-stats ?priority=high missing subscribed_issues: $body" >&2; exit 1; }
echo "✔ Plane #10489: user-stats applies work item filters to subscribed_issues"
