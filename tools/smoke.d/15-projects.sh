# Project list and details
FOREIGN_USER=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -v ON_ERROR_STOP=1 -At -v slug="$SLUG" <<< "SELECT u.id FROM users u WHERE NOT EXISTS (SELECT 1 FROM workspace_members wm JOIN workspaces w ON w.id=wm.workspace_id WHERE w.slug=:'slug' AND wm.member_id=u.id AND wm.is_active AND wm.deleted_at IS NULL) LIMIT 1")
if [[ -n "$FOREIGN_USER" ]]; then
  for assignment in project_lead default_assignee; do
    for method in PATCH POST; do
      url="$BASE/api/workspaces/$SLUG/projects/"
      [[ "$method" == PATCH ]] && url+="$PROJECT/"
      code=$(curl -s -o /dev/null -w '%{http_code}' -b "$jar" -X "$method" -H 'content-type: application/json' -d '{"name":"Invalid member","identifier":"INVALID","'"$assignment"'":"'"$FOREIGN_USER"'"}' "$url")
      [[ "$code" == 400 ]] || { echo "✖ $method $assignment foreign user -> $code" >&2; exit 1; }
    done
  done
fi
call GET "/api/workspaces/$SLUG/projects/"
call GET "/api/workspaces/$SLUG/projects/details/"
call GET "/api/workspaces/$SLUG/project-identifiers/?name=GS"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/user-properties/"
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/user-properties/" '{"filters":{"priority":["high"]}}'
[[ $(field '.filters.priority[0]') == high ]]
call GET "/api/workspaces/$SLUG/projects/$PROJECT/estimates/"
call GET "/api/workspaces/$SLUG/estimates/"
call POST "/api/workspaces/$SLUG/projects/$PROJECT/estimates/" '{"estimate":{"name":"Smoke","type":"categories"},"estimate_points":[{"key":1,"value":"1"}]}'
ESTIMATE=$(field '.id')
POINT=$(field '.points[0].id')
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/estimates/$ESTIMATE/" '{"estimate_points":[{"id":"'"$POINT"'","value":"2"}]}'
call POST "/api/workspaces/$SLUG/projects/$PROJECT/estimates/$ESTIMATE/estimate-points/" '{"key":2,"value":"3"}'
POINT2=$(field '.id')
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/estimates/$ESTIMATE/estimate-points/$POINT2/" '{"value":"5"}'
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/estimates/$ESTIMATE/estimate-points/$POINT2/" '{}'
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/estimates/$ESTIMATE/"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/issue-labels/"
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issue-labels/" '{"name":"Smoke '$RANDOM'","color":"#123456"}'
LABEL=$(field '.id')
call GET "/api/workspaces/$SLUG/projects/$PROJECT/issue-labels/$LABEL/"
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/issue-labels/$LABEL/" '{"color":"#654321"}'
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issue-labels/$LABEL/"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/members/"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/project-members/me/"
call GET "/api/workspaces/$SLUG/user-favorite-projects/"
call POST "/api/workspaces/$SLUG/user-favorite-projects/" '{"project":"'"$PROJECT"'"}'
call DELETE "/api/workspaces/$SLUG/user-favorite-projects/$PROJECT/"
code=$(curl -s -o /dev/null -w '%{http_code}' -b "$jar" -X POST -H 'content-type: application/json' -d '{"name":"Invalid project","identifier":""}' "$BASE/api/workspaces/$SLUG/projects/")
[[ "$code" == 400 ]] || { echo "✖ invalid project identifier -> $code" >&2; exit 1; }
call POST "/api/workspaces/$SLUG/projects/" '{"name":"Smoke & project '$RANDOM'","identifier":"S'$RANDOM'"}'
SMOKE_PROJECT=$(field '.id')
# Use a unique disposable workspace member with the seed user's password hash.
SMOKE_USER=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -v ON_ERROR_STOP=1 -At -v email="$EMAIL" <<< "INSERT INTO users (email, username, password, display_name) SELECT gen_random_uuid()::text || '@smoke.invalid', gen_random_uuid()::text, password, 'Smoke member' FROM users WHERE email=:'email' RETURNING id")
[[ -n "$SMOKE_USER" ]]
SMOKE_EMAIL=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -v ON_ERROR_STOP=1 -At -v id="$SMOKE_USER" <<< "SELECT email FROM users WHERE id=:'id'::uuid")
psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -v ON_ERROR_STOP=1 -q -v id="$SMOKE_USER" -v slug="$SLUG" <<< "INSERT INTO workspace_members (workspace_id, member_id, role) SELECT id, :'id'::uuid, 15 FROM workspaces WHERE slug=:'slug'"
MEMBER_JAR=$(mktemp)
member_redirect=$(curl -s -o /dev/null -w '%{redirect_url}' -c "$MEMBER_JAR" -d "email=$SMOKE_EMAIL&password=$PASSWORD" "$BASE/auth/sign-in/")
[[ "$member_redirect" != *error_code* ]]
call POST "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/members/" '{"members":[{"member_id":"'"$SMOKE_USER"'","role":15}]}'
MEMBERSHIP=$(field "[.[] | select(.member.id==\"$SMOKE_USER\")][0].id")
call POST "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/issues/" '{"name":"Visible relation source"}'
REL_SOURCE=$(field '.id')
REL_SOURCE_SEQ=$(field '.sequence_id')
REL_SOURCE_IDENT=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT identifier FROM projects WHERE id = '$SMOKE_PROJECT'")
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"Hidden related issue"}'
REL_HIDDEN=$(field '.id')
call POST "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/issues/$REL_SOURCE/issue-relation/" '{"relation_type":"relates_to","issues":["'"$REL_HIDDEN"'"]}'
# Plane #10507: relation list/remove/expand hide cross-project items the caller cannot view, and create drops hidden targets
call POST "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/issues/" '{"name":"Visible peer issue"}'
REL_VISIBLE=$(field '.id')
rel_m_create=$(curl -s -b "$MEMBER_JAR" -w '\n%{http_code}' -X POST -H 'content-type: application/json' \
  -d '{"relation_type":"relates_to","issues":["'"$REL_HIDDEN"'","'"$REL_VISIBLE"'"]}' \
  "$BASE/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/issues/$REL_SOURCE/issue-relation/")
[[ "${rel_m_create##*$'\n'}" == 201 ]] || { echo "✖ Plane #10507: create w/ hidden target -> ${rel_m_create##*$'\n'}" >&2; exit 1; }
jq -e --arg vis "$REL_VISIBLE" --arg hid "$REL_HIDDEN" 'length == 1 and any(.[]; .related_issue == $vis) and all(.[]; .related_issue != $hid)' <<<"${rel_m_create%$'\n'*}" >/dev/null \
  || { echo "✖ Plane #10507: create did not filter hidden target: $rel_m_create" >&2; exit 1; }
rel_body=$(curl -fsS -b "$MEMBER_JAR" "$BASE/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/issues/$REL_SOURCE/issue-relation/")
jq -e --arg hid "$REL_HIDDEN" --arg vis "$REL_VISIBLE" 'all(.relates_to[]; .id != $hid) and any(.relates_to[]; .id == $vis)' <<<"$rel_body" >/dev/null \
  || { echo "✖ Plane #10507: relation list leaked hidden target" >&2; exit 1; }
rel_m_rm=$(curl -s -b "$MEMBER_JAR" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' \
  -d '{"related_issue":"'"$REL_HIDDEN"'"}' \
  "$BASE/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/issues/$REL_SOURCE/remove-relation/")
[[ "$rel_m_rm" == 404 ]] || { echo "✖ Plane #10507: remove hidden relation -> $rel_m_rm (expected 404)" >&2; exit 1; }
for ep in \
  "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/issues/$REL_SOURCE/?expand=issue_relation,issue_related" \
  "/api/workspaces/$SLUG/work-items/$REL_SOURCE_IDENT-$REL_SOURCE_SEQ/?expand=issue_relation,issue_related" \
  "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/issues-detail/?expand=issue_relation,issue_related"; do
  exp_body=$(curl -fsS -b "$MEMBER_JAR" "$BASE$ep")
  if [[ "$ep" == *issues-detail* ]]; then
    jq -e --arg src "$REL_SOURCE" --arg vis "$REL_VISIBLE" --arg hid "$REL_HIDDEN" '[.results[] | select(.id == $src)][0] | any(.issue_relation[]; .id == $vis) and all(.issue_relation[]; .id != $hid)' <<<"$exp_body" >/dev/null \
      || { echo "✖ Plane #10507: $ep leaked hidden relation" >&2; exit 1; }
  else
    jq -e --arg vis "$REL_VISIBLE" --arg hid "$REL_HIDDEN" 'any(.issue_relation[]; .id == $vis) and all(.issue_relation[]; .id != $hid)' <<<"$exp_body" >/dev/null \
      || { echo "✖ Plane #10507: $ep leaked hidden relation" >&2; exit 1; }
  fi
done
echo "✔ Plane #10507: cross-project relation create/list/remove/expand honor visibility"
COMPLETE_STATE=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -v ON_ERROR_STOP=1 -At -v project="$SMOKE_PROJECT" <<< "SELECT id FROM states WHERE project_id=:'project'::uuid AND \"group\"='completed' AND deleted_at IS NULL LIMIT 1")
call PATCH "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/issues/$REL_SOURCE/" '{"state_id":"'"$COMPLETE_STATE"'"}'
call POST "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/issues/" '{"name":"Child","parent_id":"'"$REL_SOURCE"'"}'
CHILD=$(field '.id')
child_body=$(curl -fsS -b "$MEMBER_JAR" "$BASE/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/issues/$CHILD/")
[[ "$(jq -r '.parent_id' <<<"$child_body")" == "$REL_SOURCE" ]]
curl -fsS -b "$MEMBER_JAR" "$BASE/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/issues/$REL_SOURCE/" >/dev/null
member_draft=$(curl -fsS -b "$MEMBER_JAR" -X POST -H 'content-type: application/json' -d '{"name":"Private draft"}' "$BASE/api/workspaces/$SLUG/draft-issues/")
MEMBER_DRAFT=$(jq -r '.id' <<<"$member_draft")
curl -fsS -b "$MEMBER_JAR" -X PATCH -H 'content-type: application/json' -d '{"name":"Private draft updated"}' "$BASE/api/workspaces/$SLUG/draft-issues/$MEMBER_DRAFT/" >/dev/null
curl -fsS -b "$MEMBER_JAR" "$BASE/api/workspaces/$SLUG/draft-issues/$MEMBER_DRAFT/" >/dev/null
for method in GET PATCH DELETE; do
  code=$(curl -s -o /dev/null -w '%{http_code}' -b "$jar" -X "$method" -H 'content-type: application/json' -d '{}' "$BASE/api/workspaces/$SLUG/draft-issues/$MEMBER_DRAFT/")
  [[ "$code" == 404 ]] || { echo "✖ non-owner draft $method -> $code" >&2; exit 1; }
done
curl -fsS -b "$MEMBER_JAR" -X DELETE "$BASE/api/workspaces/$SLUG/draft-issues/$MEMBER_DRAFT/" >/dev/null
call PATCH "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/members/$MEMBERSHIP/" '{"role":5}'
call PATCH "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/members/$MEMBERSHIP/" '{"role":15}'
code=$(curl -s -o /dev/null -w '%{http_code}' -b "$MEMBER_JAR" -X PATCH -H 'content-type: application/json' -d '{"role":20}' "$BASE/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/members/$MEMBERSHIP/")
[[ "$code" == 403 ]] || { echo "✖ member promotion -> $code, expected 403" >&2; exit 1; }
echo "✔ member promotion rejected -> 403"
INVITE=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -v ON_ERROR_STOP=1 -At -v project="$SMOKE_PROJECT" -v email="$SMOKE_EMAIL" <<< "INSERT INTO project_member_invites (workspace_id,project_id,email,token,role) SELECT workspace_id,id,:'email','smoke-valid-token',15 FROM projects WHERE id=:'project'::uuid RETURNING id")
code=$(curl -s -o /dev/null -w '%{http_code}' -b "$MEMBER_JAR" -X POST -H 'content-type: application/json' -d '{"token":"wrong-token","accepted":true}' "$BASE/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/join/$INVITE/")
[[ "$code" == 403 ]] || { echo "✖ invalid invite token -> $code, expected 403" >&2; exit 1; }
echo "✔ invalid invite token rejected -> 403"
code=$(curl -s -o /dev/null -w '%{http_code}' -b "$MEMBER_JAR" -X POST "$BASE/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/members/leave/")
[[ "$code" == 204 ]] || { echo "✖ member leave -> $code, expected 204" >&2; exit 1; }
echo "✔ member leave -> 204"
call POST "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/members/" '{"members":[{"member_id":"'"$SMOKE_USER"'","role":15}]}'
call DELETE "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/members/$MEMBERSHIP/"
psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -v ON_ERROR_STOP=1 -v project="$SMOKE_PROJECT" <<< "UPDATE projects SET network=2 WHERE id=:'project'::uuid"
code=$(curl -s -o /dev/null -w '%{http_code}' -b "$MEMBER_JAR" -X POST -H 'content-type: application/json' -d '{"project_ids":["'"$SMOKE_PROJECT"'"]}' "$BASE/api/users/me/workspaces/$SLUG/projects/invitations/")
[[ "$code" == 403 ]] || { echo "✖ removed member rejoin -> $code" >&2; exit 1; }
rm -f "$MEMBER_JAR"
call GET "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/project-deploy-boards/"
call POST "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/project-deploy-boards/" '{"is_comments_enabled":true}'
BOARD=$(field '.id')
call PATCH "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/project-deploy-boards/$BOARD/" '{"is_votes_enabled":true}'
call PATCH "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/" '{"description":"Smoke test"}'
call POST "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/archive/"
call DELETE "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/archive/"
call DELETE "/api/workspaces/$SLUG/projects/$SMOKE_PROJECT/"

# Plane #10508: workspace guest named project_lead stays role=5, deactivated workspace member rejected
LEAD_GUEST_ID=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -At -v ON_ERROR_STOP=1 -v email="$EMAIL" -v slug="$SLUG" <<< "
  WITH u AS (
    INSERT INTO users (email, username, password, display_name, token, is_active, last_login_medium, token_updated_at)
    SELECT 'lead-guest-' || gen_random_uuid()::text || '@example.com', gen_random_uuid()::text, password, 'LeadGuest', gen_random_uuid()::text, true, 'email', now()
    FROM users WHERE email = :'email' RETURNING id
  ),
  wm AS (
    INSERT INTO workspace_members (id, workspace_id, member_id, role, is_active, view_props, default_props, issue_props, explored_features, getting_started_checklist, tips)
    SELECT gen_random_uuid(), w.id, u.id, 5, true, '{}', '{}', '{}', '{}', '{}', '{}'
    FROM workspaces w, u WHERE w.slug = :'slug'
  )
  SELECT id FROM u
" | head -1)
call POST "/api/workspaces/$SLUG/projects/" '{"name":"GuestLeadProj '"$RANDOM"'","identifier":"GLP'"$RANDOM"'","project_lead":"'"$LEAD_GUEST_ID"'"}'
GLP_ID=$(field '.id')
GLP_ROLE=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT role FROM project_members WHERE project_id = '$GLP_ID' AND member_id = '$LEAD_GUEST_ID' AND deleted_at IS NULL")
[[ "$GLP_ROLE" == "5" ]] || { echo "✖ Plane #10508: workspace guest project_lead got role $GLP_ROLE (expected 5)" >&2; exit 1; }
call DELETE "/api/workspaces/$SLUG/projects/$GLP_ID/"
psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -c "UPDATE workspace_members SET is_active = false WHERE member_id = '$LEAD_GUEST_ID';"
deact_out=$(curl -s -b "$jar" -w '\n%{http_code}' -X POST -H 'content-type: application/json' -d '{"name":"DeactLead '"$RANDOM"'","identifier":"DLP'"$RANDOM"'","project_lead":"'"$LEAD_GUEST_ID"'"}' "$BASE/api/workspaces/$SLUG/projects/")
[[ "${deact_out##*$'\n'}" == 400 && "${deact_out%$'\n'*}" == *project_lead* ]] \
  || { echo "✖ Plane #10508: deactivated project_lead -> $deact_out" >&2; exit 1; }
psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -c "UPDATE projects SET project_lead_id = NULL WHERE project_lead_id = '$LEAD_GUEST_ID'; DELETE FROM project_members WHERE member_id = '$LEAD_GUEST_ID'; DELETE FROM project_user_properties WHERE user_id = '$LEAD_GUEST_ID'; DELETE FROM workspace_members WHERE member_id = '$LEAD_GUEST_ID'; DELETE FROM profiles WHERE user_id = '$LEAD_GUEST_ID'; DELETE FROM user_notification_preferences WHERE user_id = '$LEAD_GUEST_ID'; DELETE FROM users WHERE id = '$LEAD_GUEST_ID';"
echo "✔ Plane #10508: guest project_lead stays role 5 and deactivated member rejected"

# Plane #10529/#10547/#10580: project cover_image_asset & estimate cross-workspace/project scoping
bad_cov=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' -X PATCH -H 'content-type: application/json' \
  -d '{"cover_image_asset":"00000000-0000-0000-0000-000000000099"}' "$BASE/api/workspaces/$SLUG/projects/$PROJECT/")
[[ "$bad_cov" == 400 ]] || { echo "✖ Plane #10529: unknown cover_image_asset -> $bad_cov (expected 400)" >&2; exit 1; }
call POST "/api/assets/v2/workspaces/$SLUG/" '{"entity_type":"PROJECT_COVER","entity_identifier":"'"$PROJECT"'","name":"cov.png","type":"image/png","size":10}'
COV_ASSET=$(field '.asset_id')
COV_TOK=$(field '.upload_data.fields.token')
curl -s -o /dev/null -F "token=$COV_TOK" -F "file=@-;filename=cov.png" "$BASE/api/assets/v2/upload/$COV_ASSET/" <<< "cov"
call PATCH "/api/assets/v2/workspaces/$SLUG/$COV_ASSET/" '{}'
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/" '{"cover_image_asset":"'"$COV_ASSET"'"}'
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/" '{"cover_image_asset":null}'
call DELETE "/api/assets/v2/workspaces/$SLUG/$COV_ASSET/"
bad_est=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' -X PATCH -H 'content-type: application/json' \
  -d '{"estimate":"00000000-0000-0000-0000-000000000099"}' "$BASE/api/workspaces/$SLUG/projects/$PROJECT/")
[[ "$bad_est" == 400 ]] || { echo "✖ Plane #10580: foreign estimate -> $bad_est (expected 400)" >&2; exit 1; }
call POST "/api/workspaces/$SLUG/projects/$PROJECT/estimates/" '{"estimate":{"name":"SmokeEst","type":"categories"},"estimate_points":[{"key":1,"value":"1"}]}'
OWN_EST=$(field '.id')
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/" '{"estimate":"'"$OWN_EST"'"}'
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/" '{"estimate":null}'
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/estimates/$OWN_EST/"
echo "✔ Plane #10529/#10547/#10580: project cover_image_asset & estimate scoping verified"

# Plane #10544: project member add integer role, duplicate check, and equal/higher role protection
DB_PM=${DATABASE_URL:-postgres://localhost/saturn}
PM_ADMIN_TOK="pm-adm-tok-$RANDOM-$RANDOM"
read -r PM_ADMIN_UID PM_PEER_UID PM_GUEST_UID PM_MEM_UID < <(psql "$DB_PM" -At -v ON_ERROR_STOP=1 -v admin="$EMAIL" -v slug="$SLUG" -v proj="$PROJECT" -v tok="$PM_ADMIN_TOK" <<< "
  WITH w AS (SELECT id FROM workspaces WHERE slug=:'slug'),
  u_adm AS (INSERT INTO users (id, email, username, password, display_name, token, is_active, last_login_medium, token_updated_at) SELECT gen_random_uuid(), 'pmadm-'||gen_random_uuid()::text||'@example.com', gen_random_uuid()::text, password, 'PmAdm', gen_random_uuid()::text, true, 'email', now() FROM users WHERE email=:'admin' RETURNING id),
  u_peer AS (INSERT INTO users (id, email, username, password, display_name, token, is_active, last_login_medium, token_updated_at) SELECT gen_random_uuid(), 'pmpeer-'||gen_random_uuid()::text||'@example.com', gen_random_uuid()::text, password, 'PmPeer', gen_random_uuid()::text, true, 'email', now() FROM users WHERE email=:'admin' RETURNING id),
  u_gst AS (INSERT INTO users (id, email, username, password, display_name, token, is_active, last_login_medium, token_updated_at) SELECT gen_random_uuid(), 'pmgst-'||gen_random_uuid()::text||'@example.com', gen_random_uuid()::text, password, 'PmGst', gen_random_uuid()::text, true, 'email', now() FROM users WHERE email=:'admin' RETURNING id),
  u_mem AS (INSERT INTO users (id, email, username, password, display_name, token, is_active, last_login_medium, token_updated_at) SELECT gen_random_uuid(), 'pmmem-'||gen_random_uuid()::text||'@example.com', gen_random_uuid()::text, password, 'PmMem', gen_random_uuid()::text, true, 'email', now() FROM users WHERE email=:'admin' RETURNING id),
  wm AS (
    INSERT INTO workspace_members (id, workspace_id, member_id, role, is_active, view_props, default_props, issue_props, explored_features, getting_started_checklist, tips)
    SELECT gen_random_uuid(), w.id, x.id, x.r, true, '{}', '{}', '{}', '{}', '{}', '{}'
    FROM w, (
      SELECT id, 15 AS r FROM u_adm UNION ALL
      SELECT id, 15 AS r FROM u_peer UNION ALL
      SELECT id, 5 AS r FROM u_gst UNION ALL
      SELECT id, 15 AS r FROM u_mem
    ) x
  ),
  pm AS (
    INSERT INTO project_members (id, workspace_id, project_id, member_id, role, is_active, view_props, default_props, preferences, sort_order)
    SELECT gen_random_uuid(), w.id, :'proj'::uuid, x.id, 20, true, '{}', '{}', '{}', 65535
    FROM w, (SELECT id FROM u_adm UNION ALL SELECT id FROM u_peer) x
  ),
  at AS (
    INSERT INTO api_tokens (id, token, label, user_type, user_id, workspace_id, is_active, created_at, updated_at)
    SELECT gen_random_uuid(), :'tok', 'pmadm', 0, u_adm.id, w.id, true, now(), now() FROM w, u_adm
  )
  SELECT u_adm.id::text || ' ' || u_peer.id::text || ' ' || u_gst.id::text || ' ' || u_mem.id::text FROM u_adm, u_peer, u_gst, u_mem
" | head -1)
PM_URL="$BASE/api/workspaces/$SLUG/projects/$PROJECT/members/"
for bad_role in 20 '"20"' 20.0 true 7; do
  code=$(curl -s -H "X-Api-Key: $PM_ADMIN_TOK" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' \
    -d '{"members":[{"member_id":"'"$PM_GUEST_UID"'","role":'"$bad_role"'}]}' "$PM_URL")
  [[ "$code" == 400 ]] || { echo "✖ Plane #10544: guest add role $bad_role -> $code (expected 400)" >&2; exit 1; }
done
code=$(curl -s -H "X-Api-Key: $PM_ADMIN_TOK" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' \
  -d '{"members":[{"member_id":"'"$PM_GUEST_UID"'","role":20},{"member_id":"'"$PM_GUEST_UID"'","role":5}]}' "$PM_URL")
[[ "$code" == 400 ]] || { echo "✖ Plane #10544: duplicate member_id -> $code (expected 400)" >&2; exit 1; }
code=$(curl -s -H "X-Api-Key: $PM_ADMIN_TOK" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' \
  -d '{"members":[{"member_id":"'"$PM_PEER_UID"'","role":5}]}' "$PM_URL")
[[ "$code" == 400 ]] || { echo "✖ Plane #10544: peer admin demote -> $code (expected 400)" >&2; exit 1; }
[[ $(psql "$DB_PM" -Atc "SELECT role FROM project_members WHERE project_id='$PROJECT' AND member_id='$PM_PEER_UID' AND deleted_at IS NULL") == 20 ]] \
  || { echo "✖ Plane #10544: peer admin role changed" >&2; exit 1; }
code=$(curl -s -H "X-Api-Key: $PM_ADMIN_TOK" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' \
  -d '{"members":[{"member_id":"'"$PM_GUEST_UID"'","role":5},{"member_id":"'"$PM_MEM_UID"'"}]}' "$PM_URL")
[[ "$code" == 201 ]] || { echo "✖ Plane #10544: valid add -> $code (expected 201)" >&2; exit 1; }
[[ $(psql "$DB_PM" -Atc "SELECT count(*) FROM project_members WHERE project_id='$PROJECT' AND member_id IN ('$PM_GUEST_UID','$PM_MEM_UID') AND role=5 AND deleted_at IS NULL") == 2 ]] \
  || { echo "✖ Plane #10544: valid added roles != 5" >&2; exit 1; }
psql "$DB_PM" -X -q -c "DELETE FROM api_tokens WHERE user_id='$PM_ADMIN_UID'; DELETE FROM project_members WHERE member_id IN ('$PM_ADMIN_UID','$PM_PEER_UID','$PM_GUEST_UID','$PM_MEM_UID'); DELETE FROM project_user_properties WHERE user_id IN ('$PM_ADMIN_UID','$PM_PEER_UID','$PM_GUEST_UID','$PM_MEM_UID'); DELETE FROM workspace_members WHERE member_id IN ('$PM_ADMIN_UID','$PM_PEER_UID','$PM_GUEST_UID','$PM_MEM_UID')"
echo "✔ Plane #10544: project member add integer role, duplicate, and peer protection verified"
