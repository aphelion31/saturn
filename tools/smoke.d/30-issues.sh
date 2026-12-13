# Work item lifecycle against the real API.
call GET "/api/workspaces/$SLUG/projects/$PROJECT/issues/?per_page=10"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/issues/?group_by=state_id&sub_group_by=priority"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/issues/list/"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/v2/issues/"
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"Smoke issue"}'
ISSUE=$(field '.id')
SEQ=$(field '.sequence_id')
IDENT=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "select identifier from projects where id='$PROJECT'")
call GET "/api/workspaces/$SLUG/work-items/$IDENT-$SEQ/?expand=issue_reactions,issue_attachments,issue_link,parent"
jq -e 'keys == (["id","name","state_id","sort_order","completed_at","estimate_point","priority","start_date","target_date","sequence_id","project_id","parent_id","cycle_id","module_ids","label_ids","assignee_ids","sub_issues_count","created_at","updated_at","created_by","updated_by","attachment_count","link_count","is_draft","archived_at","description_html","is_subscribed","is_intake","parent","issue_reactions","issue_link","issue_attachments"] | sort)' <<<"$body" >/dev/null
call GET "/api/workspaces/$SLUG/work-items/$IDENT-$SEQ/"
jq -e 'has("is_intake") and has("is_subscribed") and (has("parent")|not) and (has("issue_link")|not)' <<<"$body" >/dev/null
# Exact body Plane's create modal sends (read-only project_id, empty state_id, null module_ids).
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"project_id":"'"$PROJECT"'","type_id":null,"name":"Modal issue","description_html":"<p></p>","estimate_point":null,"state_id":"","parent_id":null,"priority":"none","assignee_ids":[],"label_ids":[],"cycle_id":null,"module_ids":null,"start_date":null,"target_date":null}'
[[ "$(field '.state_id')" != "null" && "$(field '.state_id')" != "" ]] || { echo "✖ modal create did not get default state" >&2; exit 1; }
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE/" '{"start_date":"2030-01-01","target_date":"2030-01-20"}'
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE/" '{"target_date":"2030-01-10"}'
[[ "$(field '.target_date')" == '2030-01-10' ]]
call GET "/api/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE/"
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"Smoke related issue"}'
RELATED=$(field '.id')
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE/" '{"name":"Smoke issue updated"}'
call GET "/api/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE/history/?activity_type=issue-property"
jq -e 'any(.[]; .actor_detail and .issue_detail and .project_detail and .workspace_detail)' <<<"$body" >/dev/null
call GET "/api/workspaces/$SLUG/search/?search=Smoke"
jq -e '.results | (has("issue") and has("page") and has("issue_view") and has("intake")) and .issue' <<<"$body" >/dev/null
call GET "/api/workspaces/$SLUG/projects/$PROJECT/search-issues/?search=Smoke"
jq -e . <<<"$body" >/dev/null
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE/comments/" '{"comment_html":"<p>Smoke comment</p>"}'
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE/issue-links/" '{"url":"https://example.com","title":"Example"}'
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE/issue-relation/" "{\"relation_type\":\"relates_to\",\"issues\":[\"$RELATED\"]}"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE/issue-relation/"
STATE=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "select id from states where project_id='$PROJECT' and \"group\"='completed' and deleted_at is null limit 1")
[[ -n "$STATE" ]] || { echo 'No completed state for issue smoke test' >&2; exit 1; }
call POST "/api/workspaces/$SLUG/projects/$PROJECT/bulk-operation-issues/" "{\"issue_ids\":[\"$ISSUE\"],\"properties\":{\"state_id\":\"$STATE\",\"priority\":\"high\"}}"
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE/archive/" '{}'
call GET "/api/workspaces/$SLUG/projects/$PROJECT/archived-issues/"
jq -e --arg id "$ISSUE" 'any(.results[]; .id == $id)' <<<"$body" >/dev/null
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE/archive/"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE/"
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE/"
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/bulk-delete-issues/" "{\"issue_ids\":[\"$RELATED\"]}"

# Plane #10429: restricted guest gets 403 on list/create/delete reactions for foreign issues
DB_ISSUES=${DATABASE_URL:-postgres://localhost/saturn}
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"Guest reaction target"}'
REACT_ISSUE=$(field '.id')
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/$REACT_ISSUE/reactions/" '{"reaction":"128077"}'
GUEST_REACT_EMAIL="guest-react-$RANDOM-$RANDOM@example.com"
WS_REACT_ID=$(psql "$DB_ISSUES" -Atc "SELECT workspace_id FROM projects WHERE id='$PROJECT'")
GUEST_REACT_TOK="guest-react-tok-$RANDOM-$RANDOM"
GUEST_REACT_UID=$(psql "$DB_ISSUES" -At -v ON_ERROR_STOP=1 -v email="$GUEST_REACT_EMAIL" -v admin="$EMAIL" -v ws="$WS_REACT_ID" -v pid="$PROJECT" -v tok="$GUEST_REACT_TOK" <<< "
  WITH u AS (
    INSERT INTO users (id, email, username, password, display_name, token, is_active, last_login_medium, token_updated_at)
    SELECT gen_random_uuid(), :'email', gen_random_uuid()::text, password, 'GuestReact', gen_random_uuid()::text, true, 'email', now()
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
    SELECT gen_random_uuid(), :'tok', 'guest-react', 0, u.id, :'ws', true, now(), now() FROM u
  )
  SELECT id FROM u
" | head -1)
psql "$DB_ISSUES" -X -q -c "UPDATE projects SET guest_view_all_features = false WHERE id = '$PROJECT'"
code=$(curl -s -H "X-Api-Key: $GUEST_REACT_TOK" -o /dev/null -w '%{http_code}' "$BASE/api/workspaces/$SLUG/projects/$PROJECT/issues/$REACT_ISSUE/reactions/")
[[ "$code" == 403 ]] || { echo "✖ guest GET foreign reaction -> $code (expected 403)" >&2; exit 1; }
code=$(curl -s -H "X-Api-Key: $GUEST_REACT_TOK" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d '{"reaction":"128077"}' "$BASE/api/workspaces/$SLUG/projects/$PROJECT/issues/$REACT_ISSUE/reactions/")
[[ "$code" == 403 ]] || { echo "✖ guest POST foreign reaction -> $code (expected 403)" >&2; exit 1; }
code=$(curl -s -H "X-Api-Key: $GUEST_REACT_TOK" -o /dev/null -w '%{http_code}' -X DELETE "$BASE/api/workspaces/$SLUG/projects/$PROJECT/issues/$REACT_ISSUE/reactions/128077/")
[[ "$code" == 403 ]] || { echo "✖ guest DELETE foreign reaction -> $code (expected 403)" >&2; exit 1; }
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$REACT_ISSUE/"
psql "$DB_ISSUES" -Atc "DELETE FROM api_tokens WHERE user_id='$GUEST_REACT_UID'; DELETE FROM project_members WHERE member_id='$GUEST_REACT_UID'; DELETE FROM workspace_members WHERE member_id='$GUEST_REACT_UID'; DELETE FROM profiles WHERE user_id='$GUEST_REACT_UID'; DELETE FROM user_notification_preferences WHERE user_id='$GUEST_REACT_UID'; DELETE FROM users WHERE id='$GUEST_REACT_UID'" >/dev/null
echo "✔ Plane #10429: restricted guest issue reactions return 403 on list/create/delete"

# Plane #10574: reject non-decimal / prototype-key reactions
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"Reaction allowlist check"}'
RCHK_ISSUE=$(field '.id')
for bad_react in constructor __proto__ 1f44d; do
  code=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d "{\"reaction\":\"$bad_react\"}" "$BASE/api/workspaces/$SLUG/projects/$PROJECT/issues/$RCHK_ISSUE/reactions/")
  [[ "$code" == 400 ]] || { echo "✖ Plane #10574: bad reaction '$bad_react' -> $code (expected 400)" >&2; exit 1; }
done
echo "✔ Plane #10574: invalid reactions rejected with 400"

# Plane #10487: bad cursors return 400 on v2/issues, versions, description-versions
for cur_url in \
  "/api/workspaces/$SLUG/projects/$PROJECT/v2/issues/" \
  "/api/workspaces/$SLUG/projects/$PROJECT/issues/$RCHK_ISSUE/versions/" \
  "/api/workspaces/$SLUG/projects/$PROJECT/work-items/$RCHK_ISSUE/description-versions/"; do
  for bad_cur in abc 10:0 x:0:0 0:0:0 -5:0:0 10:-1:0; do
    code=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' "$BASE${cur_url}?cursor=$bad_cur")
    [[ "$code" == 400 ]] || { echo "✖ Plane #10487: $cur_url?cursor=$bad_cur -> $code (expected 400)" >&2; exit 1; }
  done
  call GET "${cur_url}?cursor=10:0:0"
done
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$RCHK_ISSUE/"
echo "✔ Plane #10487: bad cursors return 400"

# Plane #10554: non-admin deleting parent work item detaches other user's sub-issue instead of deleting it
SUB_MEM_EMAIL="sub-mem-$RANDOM-$RANDOM@example.com"
SUB_MEM_TOK="sub-mem-tok-$RANDOM-$RANDOM"
SUB_MEM_UID=$(psql "$DB_ISSUES" -At -v ON_ERROR_STOP=1 -v email="$SUB_MEM_EMAIL" -v admin="$EMAIL" -v ws="$WS_REACT_ID" -v pid="$PROJECT" -v tok="$SUB_MEM_TOK" <<< "
  WITH u AS (
    INSERT INTO users (id, email, username, password, display_name, token, is_active, last_login_medium, token_updated_at)
    SELECT gen_random_uuid(), :'email', gen_random_uuid()::text, password, 'SubMem', gen_random_uuid()::text, true, 'email', now()
    FROM users WHERE email = :'admin' RETURNING id
  ),
  wm AS (
    INSERT INTO workspace_members (id, workspace_id, member_id, role, is_active, created_at, updated_at)
    SELECT gen_random_uuid(), :'ws', u.id, 15, true, now(), now() FROM u
  ),
  pm AS (
    INSERT INTO project_members (id, workspace_id, project_id, member_id, role, is_active, sort_order, created_at, updated_at)
    SELECT gen_random_uuid(), :'ws', :'pid', u.id, 15, true, 65535, now(), now() FROM u
  ),
  at AS (
    INSERT INTO api_tokens (id, token, label, user_type, user_id, workspace_id, is_active, created_at, updated_at)
    SELECT gen_random_uuid(), :'tok', 'sub-mem', 0, u.id, :'ws', true, now(), now() FROM u
  )
  SELECT id FROM u
" | head -1)
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"Admin victim sub-issue"}'
VICTIM_SUB=$(field '.id')
MEM_PARENT=$(curl -fsS -H "X-Api-Key: $SUB_MEM_TOK" -X POST -H 'content-type: application/json' -d '{"name":"Member parent issue"}' "$BASE/api/workspaces/$SLUG/projects/$PROJECT/issues/" | jq -r '.id')
curl -fsS -H "X-Api-Key: $SUB_MEM_TOK" -X PATCH -H 'content-type: application/json' -d "{\"parent_id\":\"$MEM_PARENT\"}" "$BASE/api/workspaces/$SLUG/projects/$PROJECT/issues/$VICTIM_SUB/" >/dev/null
code=$(curl -s -H "X-Api-Key: $SUB_MEM_TOK" -o /dev/null -w '%{http_code}' -X DELETE "$BASE/api/workspaces/$SLUG/projects/$PROJECT/issues/$MEM_PARENT/")
[[ "$code" == 204 ]] || { echo "✖ Plane #10554: member delete own parent -> $code" >&2; exit 1; }
call GET "/api/workspaces/$SLUG/projects/$PROJECT/issues/$VICTIM_SUB/"
[[ "$(field '.parent_id')" == "null" ]] || { echo "✖ Plane #10554: victim sub-issue still parented: $body" >&2; exit 1; }
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$VICTIM_SUB/"

# Plane #10577 & #10573: non-member project identifier -> 404; hidden anchor ignored in search-issues
NONMEM_PROJ=$(curl -fsS -b "$jar" -X POST -H 'content-type: application/json' -d "{\"name\":\"Secret Id Proj $RANDOM\",\"identifier\":\"SID$RANDOM\",\"network\":0}" "$BASE/api/workspaces/$SLUG/projects/" | jq -r '.id')
NONMEM_ID=$(curl -fsS -b "$jar" -X POST -H 'content-type: application/json' -d '{"name":"Secret Anchor"}' "$BASE/api/workspaces/$SLUG/projects/$NONMEM_PROJ/issues/" | jq -r '.id')
NONMEM_PID_IDENT=$(psql "$DB_ISSUES" -Atc "SELECT identifier || '-' || sequence_id FROM issues i JOIN projects p ON p.id=i.project_id WHERE i.id='$NONMEM_ID'")
code=$(curl -s -H "X-Api-Key: $SUB_MEM_TOK" -o /dev/null -w '%{http_code}' "$BASE/api/workspaces/$SLUG/issues/$NONMEM_PID_IDENT/")
[[ "$code" == 404 ]] || { echo "✖ Plane #10577: non-member identifier -> $code (expected 404)" >&2; exit 1; }
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"Visible search candidate"}'
VIS_CAND=$(field '.id')
srch=$(curl -fsS -H "X-Api-Key: $SUB_MEM_TOK" "$BASE/api/workspaces/$SLUG/projects/$PROJECT/search-issues/?issue_id=$NONMEM_ID&parent=true&search=Visible")
jq -e --arg id "$VIS_CAND" 'any(.[]; .id == $id)' <<<"$srch" >/dev/null || { echo "✖ Plane #10573: search failed with hidden anchor" >&2; exit 1; }
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$VIS_CAND/"
call DELETE "/api/workspaces/$SLUG/projects/$NONMEM_PROJ/"
psql "$DB_ISSUES" -Atc "DELETE FROM api_tokens WHERE user_id='$SUB_MEM_UID'; DELETE FROM project_members WHERE member_id='$SUB_MEM_UID'; DELETE FROM workspace_members WHERE member_id='$SUB_MEM_UID'" >/dev/null
echo "✔ Plane #10554, #10573, #10577 verified"
