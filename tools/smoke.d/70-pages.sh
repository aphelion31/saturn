# Project pages (src/pages.rs)
call GET "/api/workspaces/$SLUG/projects/$PROJECT/pages/"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/pages-summary/"
call POST "/api/workspaces/$SLUG/projects/$PROJECT/pages/" '{"name":"Smoke page"}'
PAGE=$(field '.id')
call GET "/api/workspaces/$SLUG/projects/$PROJECT/pages/$PAGE/"
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/pages/$PAGE/" '{"name":"Updated smoke page"}'
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/pages/$PAGE/" '{"description_html":"<p>generic update</p>"}'
call GET "/api/workspaces/$SLUG/projects/$PROJECT/pages/$PAGE/versions/"
PATCH_VERSION=$(field '.[0].id')
call GET "/api/workspaces/$SLUG/projects/$PROJECT/pages/$PAGE/versions/$PATCH_VERSION/"
[[ "$(field '.description_html')" == '<p>generic update</p>' ]]
call POST "/api/workspaces/$SLUG/projects/$PROJECT/favorite-pages/$PAGE/"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/pages/$PAGE/"
[[ "$(field '.is_favorite')" == true ]]
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/favorite-pages/$PAGE/"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/pages/$PAGE/versions/"
call POST "/api/workspaces/$SLUG/projects/$PROJECT/pages/$PAGE/duplicate/"
COPY=$(field '.id')
call POST "/api/workspaces/$SLUG/projects/$PROJECT/pages/$COPY/archive/"
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/pages/$COPY/"
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/pages/$PAGE/description/" '{"description_binary":"AQIDBA==","description_html":"<p>safe</p><script>alert(1)</script>"}'
call GET "/api/workspaces/$SLUG/projects/$PROJECT/pages/$PAGE/versions/"
VERSION=$(field '.[0].id')
call GET "/api/workspaces/$SLUG/projects/$PROJECT/pages/$PAGE/versions/$VERSION/"
[[ "$(field '.description_html')" == '<p>safe</p>' ]]
call GET "/api/workspaces/$SLUG/projects/$PROJECT/pages/$PAGE/"
[[ "$(field '.description_html')" == '<p>safe</p>' ]]
call GET "/api/workspaces/$SLUG/projects/$PROJECT/pages/$PAGE/description/"
call POST "/api/workspaces/$SLUG/projects/$PROJECT/pages/$PAGE/archive/"
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/pages/$PAGE/"

# Plane #10566: non-owner member cannot change parent on another user's page
P="/api/workspaces/$SLUG/projects/$PROJECT/pages"
OWNER_PAGE=$(curl -fsS -b "$jar" -H 'content-type: application/json' -d '{"name":"OwnerPage","access":0}' "$BASE$P/" | jq -r '.id')
PAGE_MEM_TOK="page-mem-tok-$RANDOM-$RANDOM"
PAGE_MEM_UID=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -At -v ON_ERROR_STOP=1 -v admin="$EMAIL" -v slug="$SLUG" -v proj="$PROJECT" -v tok="$PAGE_MEM_TOK" <<< "
  WITH w AS (SELECT id FROM workspaces WHERE slug=:'slug'),
  u AS (
    INSERT INTO users (id, email, username, password, display_name, token, is_active, last_login_medium, token_updated_at)
    SELECT gen_random_uuid(), 'pagemem-'||gen_random_uuid()::text||'@example.com', gen_random_uuid()::text, password, 'PageMem', gen_random_uuid()::text, true, 'email', now()
    FROM users WHERE email=:'admin' RETURNING id
  ),
  wm AS (INSERT INTO workspace_members (id, workspace_id, member_id, role, is_active, view_props, default_props, issue_props, explored_features, getting_started_checklist, tips) SELECT gen_random_uuid(), w.id, u.id, 15, true, '{}', '{}', '{}', '{}', '{}', '{}' FROM w, u),
  pm AS (INSERT INTO project_members (id, workspace_id, project_id, member_id, role, is_active, view_props, default_props, preferences, sort_order) SELECT gen_random_uuid(), w.id, :'proj'::uuid, u.id, 15, true, '{}', '{}', '{}', 65535 FROM w, u),
  at AS (INSERT INTO api_tokens (id, token, label, user_type, user_id, workspace_id, is_active, created_at, updated_at) SELECT gen_random_uuid(), :'tok', 'pagemem', 0, u.id, w.id, true, now(), now() FROM w, u)
  SELECT id FROM u
" | head -1)
MEM_OWN_PAGE=$(curl -fsS -H "X-Api-Key: $PAGE_MEM_TOK" -H 'content-type: application/json' -d '{"name":"MemOwnPage","access":0}' "$BASE$P/" | jq -r '.id')
code=$(curl -s -o /dev/null -w '%{http_code}' -X PATCH -H "X-Api-Key: $PAGE_MEM_TOK" -H 'content-type: application/json' -d '{"parent":"'"$MEM_OWN_PAGE"'"}' "$BASE$P/$OWNER_PAGE/")
[[ "$code" == 400 ]] || { echo "✖ Plane #10566: non-owner parent change -> $code (expected 400)" >&2; exit 1; }
[[ $(curl -s -o /dev/null -w '%{http_code}' -X PATCH -H "X-Api-Key: $PAGE_MEM_TOK" -H 'content-type: application/json' -d '{"name":"OwnerPageEdited"}' "$BASE$P/$OWNER_PAGE/") == 200 ]] \
  || { echo "✖ Plane #10566: non-owner rename failed" >&2; exit 1; }
[[ $(curl -s -o /dev/null -w '%{http_code}' -X PATCH -H "X-Api-Key: $PAGE_MEM_TOK" -H 'content-type: application/json' -d '{"parent":null}' "$BASE$P/$OWNER_PAGE/") == 200 ]] \
  || { echo "✖ Plane #10566: non-owner same null parent failed" >&2; exit 1; }

# Plane #10562: only page owner or project/workspace admin can lock/unlock a page
[[ $(curl -s -o /dev/null -w '%{http_code}' -X POST -H "X-Api-Key: $PAGE_MEM_TOK" "$BASE$P/$OWNER_PAGE/lock/") == 400 ]] \
  || { echo "✖ Plane #10562: non-owner locked someone else's page" >&2; exit 1; }
[[ $(curl -fsS -b "$jar" "$BASE$P/$OWNER_PAGE/" | jq -r '.is_locked') == "false" ]] \
  || { echo "✖ Plane #10562: page was locked after 400" >&2; exit 1; }
[[ $(curl -s -o /dev/null -w '%{http_code}' -X POST -H "X-Api-Key: $PAGE_MEM_TOK" "$BASE$P/$MEM_OWN_PAGE/lock/") == 204 ]] \
  || { echo "✖ Plane #10562: owner failed to lock own page" >&2; exit 1; }
[[ $(curl -fsS -H "X-Api-Key: $PAGE_MEM_TOK" "$BASE$P/$MEM_OWN_PAGE/" | jq -r '.is_locked') == "true" ]] \
  || { echo "✖ Plane #10562: owner lock did not persist" >&2; exit 1; }
[[ $(curl -s -o /dev/null -w '%{http_code}' -X POST -H "X-Api-Key: $PAGE_MEM_TOK" "$BASE$P/$MEM_OWN_PAGE/unlock/") == 204 ]] \
  || { echo "✖ Plane #10562: owner failed to unlock own page" >&2; exit 1; }
call POST "$P/$MEM_OWN_PAGE/lock/"
call POST "$P/$MEM_OWN_PAGE/unlock/"
echo "✔ Plane #10562: page lock/unlock restricted to owner or admin"

call POST "$P/$MEM_OWN_PAGE/archive/"
call DELETE "$P/$MEM_OWN_PAGE/"
call POST "$P/$OWNER_PAGE/archive/"
call DELETE "$P/$OWNER_PAGE/"
psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -c "DELETE FROM api_tokens WHERE user_id='$PAGE_MEM_UID'; DELETE FROM project_members WHERE member_id='$PAGE_MEM_UID'; DELETE FROM workspace_members WHERE member_id='$PAGE_MEM_UID'"
echo "✔ Plane #10566: non-owner page parent change rejected"
