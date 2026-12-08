# Workspaces (src/workspaces.rs)
# Plane #10001: drafts are per author; an unknown or foreign draft id is not found (never 403/500).
code=$(curl -s -o /dev/null -w '%{http_code}' -b "$jar" "$BASE/api/workspaces/$SLUG/draft-issues/00000000-0000-0000-0000-000000000001/")
[[ "$code" == 404 ]] || { echo "✖ unknown draft -> $code, expected 404" >&2; exit 1; }
call GET /api/users/me/workspaces/
call GET "/api/workspace-slug-check/?slug=smoke-$RANDOM"
call GET "/api/workspaces/$SLUG/"
call PATCH "/api/workspaces/$SLUG/" '{"name":"Acme"}'
call PATCH "/api/workspaces/$SLUG/" '{"timezone":"Asia/Hong_Kong"}'
[[ $(field '.timezone') == Asia/Hong_Kong ]]
call GET "/api/workspaces/$SLUG/"
[[ $(field '.timezone') == Asia/Hong_Kong ]]
code=$(curl -s -o /dev/null -w '%{http_code}' -b "$jar" -X PATCH -H 'content-type: application/json' -d '{"timezone":"not/a-zone"}' "$BASE/api/workspaces/$SLUG/")
[[ "$code" == 400 ]]
call GET "/api/workspaces/$SLUG/members/"
call GET "/api/workspaces/$SLUG/workspace-members/me/"
call GET "/api/workspaces/$SLUG/project-members/"
call GET "/api/users/me/workspaces/$SLUG/project-roles/"
call GET "/api/workspaces/$SLUG/user-properties/"
call PATCH "/api/workspaces/$SLUG/user-properties/" '{"navigation_project_limit":10}'
call GET /api/users/last-visited-workspace/
call GET "/api/workspaces/$SLUG/invitations/"
# Plane #10371: malformed invite payloads return 400
for bad_inv in '{"emails":"a@b.com"}' '{"emails":["a@b.com"]}' '{"emails":[{"email":"a@b.com","role":"²"}]}' '{"emails":[{"email":"a@b.com","role":"bad"}]}'; do
  code=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d "$bad_inv" "$BASE/api/workspaces/$SLUG/invitations/")
  [[ "$code" == 400 ]] || { echo "✖ malformed invite ($bad_inv) -> $code (expected 400)" >&2; exit 1; }
done
echo "✔ Plane #10371: malformed invite payloads return 400"
call POST "/api/workspaces/$SLUG/invitations/" '{"emails":[{"email":"smoke-'$RANDOM'@example.com","role":5}]}'
# Plane #9660: another account cannot accept the invitation.
INVITE=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "select i.id || ':' || i.token from workspace_member_invites i join workspaces w on w.id=i.workspace_id where w.slug='$SLUG' and i.deleted_at is null order by i.created_at desc limit 1")
code=$(curl -s -o /dev/null -w '%{http_code}' -b "$jar" -H 'content-type: application/json' -d "{\"token\":\"${INVITE#*:}\",\"accepted\":true}" "$BASE/api/workspaces/$SLUG/invitations/${INVITE%%:*}/join/")
[[ "$code" == 403 ]] || { echo "wrong-email invite returned $code" >&2; exit 1; }
# Plane #9662: removing a member revokes an unconsumed invitation.
test_email="removed-$RANDOM-$RANDOM@example.com"
test_user=$(echo "INSERT INTO users (email, username, password, display_name, token, is_active, last_login_medium, token_updated_at) SELECT :'email', gen_random_uuid()::text, password, 'Removed', gen_random_uuid()::text, true, 'email', now() FROM users WHERE email = :'admin' RETURNING id" | psql "${DATABASE_URL:-postgres://localhost/saturn}" -At -v ON_ERROR_STOP=1 -v email="$test_email" -v admin="$EMAIL" | head -1)
member=$(echo "INSERT INTO workspace_members (id, workspace_id, member_id, role, is_active, view_props, default_props, issue_props, explored_features, getting_started_checklist, tips) SELECT gen_random_uuid(), id, :'uid'::uuid, 15, true, '{}', '{}', '{}', '{}', '{}', '{}' FROM workspaces WHERE slug = :'slug' RETURNING id" | psql "${DATABASE_URL:-postgres://localhost/saturn}" -At -v ON_ERROR_STOP=1 -v uid="$test_user" -v slug="$SLUG" | head -1)
echo "INSERT INTO workspace_member_invites (id,email,token,role,accepted,workspace_id) SELECT gen_random_uuid(), :'email', 'stale-token', 15, false, id FROM workspaces WHERE slug = :'slug'" | psql "${DATABASE_URL:-postgres://localhost/saturn}" -q -v ON_ERROR_STOP=1 -v email="$test_email" -v slug="$SLUG"
stale=$(echo "SELECT id FROM workspace_member_invites WHERE email = :'email' AND deleted_at IS NULL" | psql "${DATABASE_URL:-postgres://localhost/saturn}" -At -v email="$test_email")
call DELETE "/api/workspaces/$SLUG/members/$member/"
testjar=$(mktemp)
curl -s -o /dev/null -c "$testjar" -d "email=$test_email&password=$PASSWORD" "$BASE/auth/sign-in/"
code=$(curl -s -o /dev/null -w '%{http_code}' -b "$testjar" -H 'content-type: application/json' -d '{"token":"stale-token","accepted":true}' "$BASE/api/workspaces/$SLUG/invitations/$stale/join/")
[[ "$code" != 2* ]]
curl -s -o /dev/null -b "$testjar" -H 'content-type: application/json' -d "{\"invitations\":[\"$stale\"]}" "$BASE/api/users/me/workspaces/invitations/"
[[ $(echo "SELECT is_active FROM workspace_members m JOIN workspaces w ON w.id=m.workspace_id WHERE m.member_id=:'uid'::uuid AND w.slug=:'slug'" | psql "${DATABASE_URL:-postgres://localhost/saturn}" -At -v uid="$test_user" -v slug="$SLUG") == f ]]
rm -f "$testjar"
call GET "/api/workspaces/$SLUG/user-favorites/"
call POST "/api/workspaces/$SLUG/user-favorites/" '{"entity_type":"folder","name":"Smoke","is_folder":true}'
UID_SELF=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "select u.id from users u where u.email='$EMAIL'" 2>/dev/null || true)
[[ -n "$UID_SELF" ]] && call GET "/api/workspaces/$SLUG/user-stats/$UID_SELF/" && call GET "/api/workspaces/$SLUG/user-profile/$UID_SELF/" && call GET "/api/workspaces/$SLUG/user-activity/$UID_SELF/"
if [[ -n "$UID_SELF" ]]; then
  # The profile overview page maps over these arrays; a missing key crashes it.
  call GET "/api/workspaces/$SLUG/user-stats/$UID_SELF/"
  jq -e '(.state_distribution|type=="array") and (.priority_distribution|type=="array") and (.present_cycles|type=="array") and (.upcoming_cycles|type=="array")' <<<"$body" >/dev/null \
    || { echo "✖ user-stats is missing distribution or cycle arrays" >&2; exit 1; }
fi

# Plane #10497: non-admin workspace members omit invitation token/invite_link and cannot update/delete higher-role invites
inv_member_email="inv-member-$RANDOM-$RANDOM@example.com"
inv_member_uid=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -At -v ON_ERROR_STOP=1 -v email="$inv_member_email" -v admin="$EMAIL" -v slug="$SLUG" <<< "
  WITH u AS (
    INSERT INTO users (email, username, password, display_name, token, is_active, last_login_medium, token_updated_at)
    SELECT :'email', gen_random_uuid()::text, password, 'InvMember', gen_random_uuid()::text, true, 'email', now()
    FROM users WHERE email = :'admin' RETURNING id
  ),
  wm AS (
    INSERT INTO workspace_members (id, workspace_id, member_id, role, is_active, view_props, default_props, issue_props, explored_features, getting_started_checklist, tips)
    SELECT gen_random_uuid(), w.id, u.id, 15, true, '{}', '{}', '{}', '{}', '{}', '{}'
    FROM workspaces w, u WHERE w.slug = :'slug'
  )
  SELECT id FROM u
" | head -1)
inv_admin_email="inv-adm-$RANDOM@example.com"
inv_mem_target="inv-mem-$RANDOM@example.com"
call POST "/api/workspaces/$SLUG/invitations/" '{"emails":[{"email":"'"$inv_admin_email"'","role":20},{"email":"'"$inv_mem_target"'","role":15}]}'
inv_admin_id=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT id FROM workspace_member_invites WHERE email = '$inv_admin_email' AND deleted_at IS NULL LIMIT 1")
inv_mem_id=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT id FROM workspace_member_invites WHERE email = '$inv_mem_target' AND deleted_at IS NULL LIMIT 1")
call GET "/api/workspaces/$SLUG/invitations/$inv_admin_id/"
jq -e '.token and .invite_link' <<<"$body" >/dev/null || { echo "✖ admin invite retrieve missing token/invite_link" >&2; exit 1; }
call GET "/api/workspaces/$SLUG/invitations/"
jq -e --arg id "$inv_admin_id" 'any(.[]; .id == $id and .token and .invite_link)' <<<"$body" >/dev/null || { echo "✖ admin invite list missing token/invite_link" >&2; exit 1; }

inv_member_jar=$(mktemp)
curl -s -o /dev/null -c "$inv_member_jar" -d "email=$inv_member_email&password=$PASSWORD" "$BASE/auth/sign-in/"
m_list=$(curl -fsS -b "$inv_member_jar" "$BASE/api/workspaces/$SLUG/invitations/")
jq -e 'length >= 2 and all(.[]; (has("token") | not) and (has("invite_link") | not))' <<<"$m_list" >/dev/null \
  || { echo "✖ Plane #10497: member invite list leaked token/invite_link: $m_list" >&2; exit 1; }
m_get=$(curl -fsS -b "$inv_member_jar" "$BASE/api/workspaces/$SLUG/invitations/$inv_admin_id/")
jq -e '(has("token") | not) and (has("invite_link") | not) and .role == 20' <<<"$m_get" >/dev/null \
  || { echo "✖ Plane #10497: member invite retrieve leaked token: $m_get" >&2; exit 1; }
m_patch=$(curl -fsS -b "$inv_member_jar" -X PATCH -H 'content-type: application/json' -d '{"role":5}' "$BASE/api/workspaces/$SLUG/invitations/$inv_mem_id/")
jq -e '(has("token") | not) and (has("invite_link") | not) and .role == 5' <<<"$m_patch" >/dev/null \
  || { echo "✖ Plane #10497: member invite patch leaked token: $m_patch" >&2; exit 1; }
code=$(curl -s -o /dev/null -w '%{http_code}' -b "$inv_member_jar" -X PATCH -H 'content-type: application/json' -d '{"role":15}' "$BASE/api/workspaces/$SLUG/invitations/$inv_admin_id/")
[[ "$code" == 400 ]] || { echo "✖ member patched admin invite -> $code (expected 400)" >&2; exit 1; }
code=$(curl -s -o /dev/null -w '%{http_code}' -b "$inv_member_jar" -X DELETE "$BASE/api/workspaces/$SLUG/invitations/$inv_admin_id/")
[[ "$code" == 400 ]] || { echo "✖ member deleted admin invite -> $code (expected 400)" >&2; exit 1; }
code=$(curl -s -o /dev/null -w '%{http_code}' -b "$inv_member_jar" -X DELETE "$BASE/api/workspaces/$SLUG/invitations/$inv_mem_id/")
[[ "$code" == 204 ]] || { echo "✖ member deleted member invite -> $code (expected 204)" >&2; exit 1; }
code=$(curl -s -o /dev/null -w '%{http_code}' -b "$inv_member_jar" -X POST -H 'content-type: application/json' -d '{"emails":[{"email":"inv-hi-'$RANDOM'@example.com","role":20}]}' "$BASE/api/workspaces/$SLUG/invitations/")
[[ "$code" == 400 ]] || { echo "✖ member invited role 20 -> $code (expected 400)" >&2; exit 1; }
code=$(curl -s -o /dev/null -w '%{http_code}' -b "$inv_member_jar" -X POST -H 'content-type: application/json' -d '{"emails":[{"email":"inv-ok-'$RANDOM'@example.com","role":15}]}' "$BASE/api/workspaces/$SLUG/invitations/")
[[ "$code" == 200 ]] || { echo "✖ member invited role 15 -> $code (expected 200)" >&2; exit 1; }
rm -f "$inv_member_jar"
psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -c "DELETE FROM workspace_member_invites WHERE email LIKE 'inv-%@example.com'; DELETE FROM workspace_members WHERE member_id = '$inv_member_uid'; DELETE FROM profiles WHERE user_id = '$inv_member_uid'; DELETE FROM user_notification_preferences WHERE user_id = '$inv_member_uid'; DELETE FROM users WHERE id = '$inv_member_uid';"
echo "✔ Plane #10497: member invite tokens hidden and higher-role updates/deletes blocked"
