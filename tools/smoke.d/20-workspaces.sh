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
inv_member_ids=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -At -v ON_ERROR_STOP=1 -v email="$inv_member_email" -v admin="$EMAIL" -v slug="$SLUG" <<< "
  WITH u AS (
    INSERT INTO users (email, username, password, display_name, token, is_active, last_login_medium, token_updated_at)
    SELECT :'email', gen_random_uuid()::text, password, 'InvMember', gen_random_uuid()::text, true, 'email', now()
    FROM users WHERE email = :'admin' RETURNING id
  ),
  wm AS (
    INSERT INTO workspace_members (id, workspace_id, member_id, role, is_active, view_props, default_props, issue_props, explored_features, getting_started_checklist, tips)
    SELECT gen_random_uuid(), w.id, u.id, 15, true, '{}', '{}', '{}', '{}', '{}', '{}'
    FROM workspaces w, u WHERE w.slug = :'slug'
  ),
  tok AS (
    INSERT INTO api_tokens (id, token, label, user_type, user_id, workspace_id, is_active, created_at, updated_at)
    SELECT gen_random_uuid(), 'smoke_invm_' || gen_random_uuid()::text, 'invm', 0, u.id, w.id, true, now(), now()
    FROM workspaces w, u WHERE w.slug = :'slug' RETURNING token
  )
  SELECT u.id || ':' || tok.token FROM u, tok
" | head -1)
IFS=':' read -r inv_member_uid inv_member_tok <<<"$inv_member_ids"
inv_admin_email="inv-adm-$RANDOM@example.com"
inv_mem_target="inv-mem-$RANDOM@example.com"
call POST "/api/workspaces/$SLUG/invitations/" '{"emails":[{"email":"'"$inv_admin_email"'","role":20},{"email":"'"$inv_mem_target"'","role":15}]}'
inv_admin_id=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT id FROM workspace_member_invites WHERE email = '$inv_admin_email' AND deleted_at IS NULL LIMIT 1")
inv_mem_id=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT id FROM workspace_member_invites WHERE email = '$inv_mem_target' AND deleted_at IS NULL LIMIT 1")
call GET "/api/workspaces/$SLUG/invitations/$inv_admin_id/"
jq -e '.token and .invite_link' <<<"$body" >/dev/null || { echo "✖ admin invite retrieve missing token/invite_link" >&2; exit 1; }
call GET "/api/workspaces/$SLUG/invitations/"
jq -e --arg id "$inv_admin_id" 'any(.[]; .id == $id and .token and .invite_link)' <<<"$body" >/dev/null || { echo "✖ admin invite list missing token/invite_link" >&2; exit 1; }

m_list=$(curl -fsS -H "X-Api-Key: $inv_member_tok" "$BASE/api/workspaces/$SLUG/invitations/")
jq -e 'length >= 2 and all(.[]; (has("token") | not) and (has("invite_link") | not) and (has("message") | not))' <<<"$m_list" >/dev/null \
  || { echo "✖ Plane #10497/#10514: member invite list leaked token/invite_link/message: $m_list" >&2; exit 1; }
m_get=$(curl -fsS -H "X-Api-Key: $inv_member_tok" "$BASE/api/workspaces/$SLUG/invitations/$inv_admin_id/")
jq -e '(has("token") | not) and (has("invite_link") | not) and (has("message") | not) and .role == 20' <<<"$m_get" >/dev/null \
  || { echo "✖ Plane #10497/#10514: member invite retrieve leaked token/message: $m_get" >&2; exit 1; }
m_patch=$(curl -fsS -H "X-Api-Key: $inv_member_tok" -X PATCH -H 'content-type: application/json' -d '{"role":5}' "$BASE/api/workspaces/$SLUG/invitations/$inv_mem_id/")
jq -e '(has("token") | not) and (has("invite_link") | not) and .role == 5' <<<"$m_patch" >/dev/null \
  || { echo "✖ Plane #10497: member invite patch leaked token: $m_patch" >&2; exit 1; }
code=$(curl -s -o /dev/null -w '%{http_code}' -H "X-Api-Key: $inv_member_tok" -X PATCH -H 'content-type: application/json' -d '{"role":15}' "$BASE/api/workspaces/$SLUG/invitations/$inv_admin_id/")
[[ "$code" == 400 ]] || { echo "✖ member patched admin invite -> $code (expected 400)" >&2; exit 1; }
code=$(curl -s -o /dev/null -w '%{http_code}' -H "X-Api-Key: $inv_member_tok" -X DELETE "$BASE/api/workspaces/$SLUG/invitations/$inv_admin_id/")
[[ "$code" == 400 ]] || { echo "✖ member deleted admin invite -> $code (expected 400)" >&2; exit 1; }
code=$(curl -s -o /dev/null -w '%{http_code}' -H "X-Api-Key: $inv_member_tok" -X DELETE "$BASE/api/workspaces/$SLUG/invitations/$inv_mem_id/")
[[ "$code" == 204 ]] || { echo "✖ member deleted member invite -> $code (expected 204)" >&2; exit 1; }
code=$(curl -s -o /dev/null -w '%{http_code}' -H "X-Api-Key: $inv_member_tok" -X POST -H 'content-type: application/json' -d '{"emails":[{"email":"inv-hi-'$RANDOM'@example.com","role":20}]}' "$BASE/api/workspaces/$SLUG/invitations/")
[[ "$code" == 400 ]] || { echo "✖ member invited role 20 -> $code (expected 400)" >&2; exit 1; }
code=$(curl -s -o /dev/null -w '%{http_code}' -H "X-Api-Key: $inv_member_tok" -X POST -H 'content-type: application/json' -d '{"emails":[{"email":"inv-ok-'$RANDOM'@example.com","role":15}]}' "$BASE/api/workspaces/$SLUG/invitations/")
[[ "$code" == 200 ]] || { echo "✖ member invited role 15 -> $code (expected 200)" >&2; exit 1; }
psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -c "DELETE FROM workspace_member_invites WHERE email LIKE 'inv-%@example.com'; DELETE FROM api_tokens WHERE user_id = '$inv_member_uid'; DELETE FROM workspace_members WHERE member_id = '$inv_member_uid'; DELETE FROM profiles WHERE user_id = '$inv_member_uid'; DELETE FROM user_notification_preferences WHERE user_id = '$inv_member_uid'; DELETE FROM users WHERE id = '$inv_member_uid';"
echo "✔ Plane #10497: member invite tokens hidden and higher-role updates/deletes blocked"

# Plane #10518 (part 1): unverified accounts cannot list, auto-join, or accept invites without token even when EMAIL_HOST is empty
unv_email="unv-claim-$RANDOM@example.com"
unv_acc_email="unv-acc-$RANDOM@example.com"
ver_email="ver-claim-$RANDOM@example.com"
unv_tok="tok-unv-$RANDOM"
ver_tok="tok-ver-$RANDOM"
unv_ids=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -At -v ON_ERROR_STOP=1 -v admin="$EMAIL" -v slug="$SLUG" \
  -v unv="$unv_email" -v uacc="$unv_acc_email" -v ver="$ver_email" -v utok="$unv_tok" -v vtok="$ver_tok" <<< "
  WITH ws AS (SELECT id FROM workspaces WHERE slug = :'slug'),
  uu AS (
    INSERT INTO users (email, username, password, display_name, token, is_active, is_email_verified, last_login_medium, token_updated_at)
    SELECT :'unv', gen_random_uuid()::text, password, 'UnverifiedInvitee', gen_random_uuid()::text, true, false, 'email', now()
    FROM users WHERE email = :'admin' RETURNING id
  ),
  ua AS (
    INSERT INTO users (email, username, password, display_name, token, is_active, is_email_verified, last_login_medium, token_updated_at)
    SELECT :'uacc', gen_random_uuid()::text, password, 'UnverifiedAccepted', gen_random_uuid()::text, true, false, 'email', now()
    FROM users WHERE email = :'admin' RETURNING id
  ),
  vu AS (
    INSERT INTO users (email, username, password, display_name, token, is_active, is_email_verified, last_login_medium, token_updated_at)
    SELECT :'ver', gen_random_uuid()::text, password, 'VerifiedInvitee', gen_random_uuid()::text, true, true, 'email', now()
    FROM users WHERE email = :'admin' RETURNING id
  ),
  i_unv_pend AS (
    INSERT INTO workspace_member_invites (id, email, token, role, accepted, workspace_id)
    SELECT gen_random_uuid(), :'unv', :'utok', 15, false, ws.id FROM ws RETURNING id
  ),
  i_unv_acc AS (
    INSERT INTO workspace_member_invites (id, email, token, role, accepted, responded_at, workspace_id)
    SELECT gen_random_uuid(), :'uacc', :'utok' || '-acc', 15, true, now(), ws.id FROM ws RETURNING id
  ),
  i_ver AS (
    INSERT INTO workspace_member_invites (id, email, token, role, accepted, workspace_id)
    SELECT gen_random_uuid(), :'ver', :'vtok', 15, false, ws.id FROM ws RETURNING id
  ),
  tok_unv AS (
    INSERT INTO api_tokens (id, token, label, user_type, user_id, workspace_id, is_active, created_at, updated_at)
    SELECT gen_random_uuid(), 'smoke_unv_' || gen_random_uuid()::text, 'unv', 0, uu.id, ws.id, true, now(), now() FROM ws, uu RETURNING token
  ),
  tok_ver AS (
    INSERT INTO api_tokens (id, token, label, user_type, user_id, workspace_id, is_active, created_at, updated_at)
    SELECT gen_random_uuid(), 'smoke_ver_' || gen_random_uuid()::text, 'ver', 0, vu.id, ws.id, true, now(), now() FROM ws, vu RETURNING token
  )
  SELECT uu.id || ':' || ua.id || ':' || vu.id || ':' || i_unv_pend.id || ':' || i_ver.id || ':' || tok_unv.token || ':' || tok_ver.token
  FROM uu, ua, vu, i_unv_pend, i_ver, tok_unv, tok_ver
" | head -1)
IFS=':' read -r unv_uid uacc_uid ver_uid unv_inv_id ver_inv_id unv_api ver_api <<<"$unv_ids"
uacc_jar=$(mktemp)
loc_uacc=$(curl -s -o /dev/null -w '%{redirect_url}' -c "$uacc_jar" -d "email=$unv_acc_email&password=$PASSWORD" "$BASE/auth/sign-in/")
[[ "$loc_uacc" != *error_code* ]] || { echo "✖ unverified accepted sign-in failed: $loc_uacc" >&2; exit 1; }
[[ $(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT count(*) FROM workspace_members WHERE member_id = '$uacc_uid'") == 0 ]] \
  || { echo "✖ Plane #10518: unverified account auto-joined accepted invite without SMTP" >&2; exit 1; }
rm -f "$uacc_jar"
[[ $(curl -fsS -H "X-Api-Key: $unv_api" "$BASE/api/users/me/workspaces/invitations/") == "[]" ]] \
  || { echo "✖ Plane #10518: unverified account listed invites without SMTP" >&2; exit 1; }
code=$(curl -s -H "X-Api-Key: $unv_api" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d '{"invitations":["'"$unv_inv_id"'"]}' "$BASE/api/users/me/workspaces/invitations/")
[[ "$code" == 403 ]] || { echo "✖ Plane #10518: unverified accept without token -> $code (expected 403)" >&2; exit 1; }
code=$(curl -s -H "X-Api-Key: $unv_api" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d '{"accepted":true,"token":"'"$unv_tok"'"}' "$BASE/api/workspaces/$SLUG/invitations/$unv_inv_id/join/")
[[ "$code" == 200 ]] || { echo "✖ Plane #10518: unverified join with invite token -> $code (expected 200)" >&2; exit 1; }
[[ $(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT count(*) FROM workspace_members WHERE member_id = '$unv_uid' AND is_active") == 1 ]] \
  || { echo "✖ Plane #10518: token join did not add workspace membership" >&2; exit 1; }

ver_list=$(curl -fsS -H "X-Api-Key: $ver_api" "$BASE/api/users/me/workspaces/invitations/")
jq -e --arg id "$ver_inv_id" 'any(.[]; .id == $id)' <<<"$ver_list" >/dev/null \
  || { echo "✖ Plane #10518: verified account missed invitation: $ver_list" >&2; exit 1; }
code=$(curl -s -H "X-Api-Key: $ver_api" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d '{"invitations":["'"$ver_inv_id"'"]}' "$BASE/api/users/me/workspaces/invitations/")
[[ "$code" == 204 ]] || { echo "✖ Plane #10518: verified accept -> $code (expected 204)" >&2; exit 1; }

# Plane #10518 (part 2): with ENABLE_SIGNUP=0, password sign-up requires matching invite token in next_path; magic sign-up requires invite
psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -c "UPDATE instance_configurations SET value = '0' WHERE key = 'ENABLE_SIGNUP';"
inv_su_email="su-inv-$RANDOM@example.com"
inv_su_tok="su-tok-$RANDOM"
inv_su_id=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -At -v ON_ERROR_STOP=1 -v slug="$SLUG" -v em="$inv_su_email" -v tk="$inv_su_tok" <<< "
  INSERT INTO workspace_member_invites (id, email, token, role, accepted, workspace_id)
  SELECT gen_random_uuid(), :'em', :'tk', 15, false, id FROM workspaces WHERE slug = :'slug' RETURNING id
" | head -1)
su_link="/workspace-invitations/?invitation_id=$inv_su_id&slug=$SLUG&token=$inv_su_tok"
su_bad_link="/workspace-invitations/?invitation_id=$inv_su_id&slug=$SLUG&token=wrong-token"
su_empty_link="/workspace-invitations/?invitation_id=$inv_su_id&slug=$SLUG&token="

loc=$(curl -s -o /dev/null -w '%{redirect_url}' --data-urlencode "email=$inv_su_email" --data-urlencode "password=$PASSWORD" "$BASE/auth/sign-up/")
[[ "$loc" == *error_code=5015* ]] || { echo "✖ Plane #10518: signup w/o next_path -> $loc" >&2; exit 1; }
loc=$(curl -s -o /dev/null -w '%{redirect_url}' --data-urlencode "email=$inv_su_email" --data-urlencode "password=$PASSWORD" --data-urlencode "next_path=$su_empty_link" "$BASE/auth/sign-up/")
[[ "$loc" == *error_code=5015* ]] || { echo "✖ Plane #10518: signup empty token -> $loc" >&2; exit 1; }
loc=$(curl -s -o /dev/null -w '%{redirect_url}' --data-urlencode "email=$inv_su_email" --data-urlencode "password=$PASSWORD" --data-urlencode "next_path=$su_bad_link" "$BASE/auth/sign-up/")
[[ "$loc" == *error_code=5015* ]] || { echo "✖ Plane #10518: signup wrong token -> $loc" >&2; exit 1; }
squatter_email="squatter-$RANDOM@example.com"
loc=$(curl -s -o /dev/null -w '%{redirect_url}' --data-urlencode "email=$squatter_email" --data-urlencode "password=$PASSWORD" --data-urlencode "next_path=$su_link" "$BASE/auth/sign-up/")
[[ "$loc" == *error_code=5015* ]] || { echo "✖ Plane #10518: squatter with other invite token -> $loc" >&2; exit 1; }
nobody_email="nobody-$RANDOM@example.com"
loc=$(curl -s -o /dev/null -w '%{redirect_url}' --data-urlencode "email=$nobody_email" --data-urlencode "password=$PASSWORD" "$BASE/auth/sign-up/")
[[ "$loc" == *error_code=5015* ]] || { echo "✖ Plane #10518: uninvited signup -> $loc" >&2; exit 1; }
[[ $(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT count(*) FROM users WHERE email IN ('$inv_su_email','$squatter_email','$nobody_email')") == 0 ]] \
  || { echo "✖ Plane #10518: rejected sign-ups created user rows" >&2; exit 1; }

loc=$(curl -s -o /dev/null -w '%{redirect_url}' --data-urlencode "email=$inv_su_email" --data-urlencode "password=$PASSWORD" --data-urlencode "next_path=$su_link" "$BASE/auth/sign-up/")
[[ "$loc" != *error_code=* ]] || { echo "✖ Plane #10518: invitee signup with valid token failed -> $loc" >&2; exit 1; }
[[ $(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT count(*) FROM users WHERE email = '$inv_su_email'") == 1 ]] \
  || { echo "✖ Plane #10518: invitee user row missing after valid signup" >&2; exit 1; }

m_uninv_email="m-noinv-$RANDOM@example.com"
curl -s -o /dev/null -H 'content-type: application/json' -d '{"email":"'"$m_uninv_email"'"}' "$BASE/auth/magic-generate/"
m_uninv_code=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT token FROM saturn_magic_codes WHERE key = 'magic_$m_uninv_email'")
loc=$(curl -s -o /dev/null -w '%{redirect_url}' -d "email=$m_uninv_email&code=$m_uninv_code" "$BASE/auth/magic-sign-up/")
[[ "$loc" == *error_code=5015* ]] || { echo "✖ Plane #10518: uninvited magic signup -> $loc" >&2; exit 1; }

m_inv_email="m-inv-$RANDOM@example.com"
psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -v ON_ERROR_STOP=1 -v slug="$SLUG" -v em="$m_inv_email" <<< "
  INSERT INTO workspace_member_invites (id, email, token, role, accepted, workspace_id)
  SELECT gen_random_uuid(), :'em', 'm-tok-' || gen_random_uuid()::text, 15, false, id FROM workspaces WHERE slug = :'slug'
"
curl -s -o /dev/null -H 'content-type: application/json' -d '{"email":"'"$m_inv_email"'"}' "$BASE/auth/magic-generate/"
m_inv_code=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT token FROM saturn_magic_codes WHERE key = 'magic_$m_inv_email'")
loc=$(curl -s -o /dev/null -w '%{redirect_url}' -d "email=$m_inv_email&code=$m_inv_code" "$BASE/auth/magic-sign-up/")
[[ "$loc" != *error_code=* ]] || { echo "✖ Plane #10518: invited magic signup failed -> $loc" >&2; exit 1; }
[[ $(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT is_email_verified FROM users WHERE email = '$m_inv_email'") == t ]] \
  || { echo "✖ Plane #10518: magic invitee not marked email verified" >&2; exit 1; }

psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -c "UPDATE instance_configurations SET value = '1' WHERE key = 'ENABLE_SIGNUP'; DELETE FROM api_tokens WHERE user_id IN ('$unv_uid','$ver_uid'); DELETE FROM workspace_member_invites WHERE email IN ('$unv_email','$unv_acc_email','$ver_email','$inv_su_email','$m_inv_email'); DELETE FROM workspace_members WHERE member_id IN ('$unv_uid','$uacc_uid','$ver_uid');"
echo "✔ Plane #10518: invite claim & ENABLE_SIGNUP=0 proof rules verified"

# Plane #10529: workspace logo_asset scoping
bad_logo=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' -X PATCH -H 'content-type: application/json' \
  -d '{"logo_asset":"00000000-0000-0000-0000-000000000099"}' "$BASE/api/workspaces/$SLUG/")
[[ "$bad_logo" == 400 ]] || { echo "✖ Plane #10529: unknown logo_asset -> $bad_logo (expected 400)" >&2; exit 1; }
WS_ID_20=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT id FROM workspaces WHERE slug='$SLUG'")
call POST "/api/assets/v2/workspaces/$SLUG/" "{\"entity_type\":\"WORKSPACE_LOGO\",\"entity_identifier\":\"$WS_ID_20\",\"name\":\"wslogo.png\",\"type\":\"image/png\",\"size\":10}"
LOGO_ASSET=$(field '.asset_id')
LOGO_TOK=$(field '.upload_data.fields.token')
curl -s -o /dev/null -F "token=$LOGO_TOK" -F "file=@-;filename=wslogo.png" "$BASE/api/assets/v2/upload/$LOGO_ASSET/" <<< "logo"
call PATCH "/api/assets/v2/workspaces/$SLUG/$LOGO_ASSET/" '{}'
call PATCH "/api/workspaces/$SLUG/" '{"logo_asset":"'"$LOGO_ASSET"'"}'
call PATCH "/api/workspaces/$SLUG/" '{"logo_asset":null}'
call DELETE "/api/assets/v2/workspaces/$SLUG/$LOGO_ASSET/"
echo "✔ Plane #10529: workspace logo_asset scoping verified"
