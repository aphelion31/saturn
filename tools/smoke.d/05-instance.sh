# God-mode instance admin (src/instance.rs). The seeded user is the instance admin.
curl -s -o /dev/null -b "$jar" -c "$jar" -d "email=$EMAIL&password=$PASSWORD" "$BASE/api/instances/admins/sign-in/"
call GET /api/instances/admins/session/
call GET /api/instances/configurations/
call PATCH /api/instances/configurations/ '{"ENABLE_SIGNUP":"1"}'
call GET /api/instances/admins/
call GET /api/instances/workspaces/
call GET "/api/instances/workspace-slug-check/?slug=smoke-$RANDOM"

# Plane #10538: app session-id and X-Api-Key cannot authenticate /api/instances/*
app_sid=$(awk '$6=="session-id"{print $7}' "$jar")
[[ -n "$app_sid" ]] || { echo "✖ Plane #10538: missing session-id in jar" >&2; exit 1; }
[[ $(curl -s -o /dev/null -w '%{http_code}' -H "Cookie: admin-session-id=$app_sid" "$BASE/api/instances/admins/me/") == 401 ]] \
  || { echo "✖ Plane #10538: app session accepted as admin-session-id on /admins/me/" >&2; exit 1; }
[[ $(curl -s -o /dev/null -w '%{http_code}' -H "Cookie: admin-session-id=$app_sid" "$BASE/api/instances/configurations/") == 401 ]] \
  || { echo "✖ Plane #10538: app session accepted as admin-session-id on /configurations/" >&2; exit 1; }
curl -fsS -H "Cookie: admin-session-id=$app_sid" "$BASE/api/instances/admins/session/" | jq -e '.is_authenticated == false' >/dev/null \
  || { echo "✖ Plane #10538: /admins/session/ authenticated app session" >&2; exit 1; }
inst_tok=$(curl -fsS -b "$jar" -H 'content-type: application/json' -d '{"label":"inst-scope-test"}' "$BASE/api/users/api-tokens/" | jq -r '.token')
[[ $(curl -s -o /dev/null -w '%{http_code}' -H "X-Api-Key: $inst_tok" "$BASE/api/instances/admins/me/") == 401 ]] \
  || { echo "✖ Plane #10538: X-Api-Key accepted on /api/instances/admins/me/" >&2; exit 1; }
psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -c "DELETE FROM api_tokens WHERE label = 'inst-scope-test'"
echo "✔ Plane #10538: admin session scope rejects app session & X-Api-Key"
