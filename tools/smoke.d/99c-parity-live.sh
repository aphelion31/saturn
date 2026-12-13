# Plane parity + live HTTP endpoints (Waves 2-4)

# 1. /robots.txt and /ready
robots=$(curl -sf "$BASE/robots.txt")
[[ "$robots" == *"Disallow: /"* ]] || { echo "✖ /robots.txt mismatch: $robots" >&2; exit 1; }
call GET /ready
[[ "$(field '.status')" == "OK" ]] || { echo "✖ /ready status != OK" >&2; exit 1; }

# 2. Live HTTP endpoints (/live/health, /live/convert-document, /live/pdf-export)
call GET /live/health
[[ "$(field '.status')" == "OK" ]] || { echo "✖ /live/health status != OK" >&2; exit 1; }

LIVE_SECRET=${LIVE_SERVER_SECRET_KEY:-smoke-live-secret}
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d '{"description_html":"<p>Hello</p>","variant":"document"}' "$BASE/live/convert-document")
[[ "$code" == 401 ]] || { echo "✖ unauthenticated convert-document -> $code (expected 401)" >&2; exit 1; }
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -H 'live-server-secret-key: wrong-key' -d '{"description_html":"<p>Hello</p>","variant":"document"}' "$BASE/live/convert-document")
[[ "$code" == 401 ]] || { echo "✖ bad secret convert-document -> $code (expected 401)" >&2; exit 1; }

out=$(curl -s -X POST -H 'content-type: application/json' -H "live-server-secret-key: $LIVE_SECRET" -d '{"description_html":"<p>Hello <strong>live</strong></p>","variant":"document"}' -w '\n%{http_code}' "$BASE/live/convert-document")
code=${out##*$'\n'}; body=${out%$'\n'*}
[[ "$code" == 200 ]] || { echo "✖ convert-document -> $code $body" >&2; exit 1; }
[[ "$(field '.description_json.type')" == "doc" ]] || { echo "✖ convert-document json invalid" >&2; exit 1; }
[[ -n "$(field '.description_binary')" ]] || { echo "✖ convert-document binary empty" >&2; exit 1; }

code=$(curl -s -o /dev/null -w '%{http_code}' -b "$jar" -X POST -H 'content-type: application/json' -H "live-server-secret-key: $LIVE_SECRET" -d '{"description_html":"   ","variant":"document"}' "$BASE/live/convert-document")
[[ "$code" == 400 ]] || { echo "✖ convert-document empty html -> $code (expected 400)" >&2; exit 1; }

code=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d '{"pageId":"00000000-0000-0000-0000-000000000001","workspaceSlug":"'"$SLUG"'"}' "$BASE/live/pdf-export")
[[ "$code" == 401 ]] || { echo "✖ anonymous pdf-export -> $code (expected 401)" >&2; exit 1; }

# Non-member signed-in user receives 403 on pdf-export (Plane #10441)
NONMEM_EMAIL="live-nonmem-$RANDOM-$RANDOM@example.com"
NONMEM_TOK="live-nonmem-tok-$RANDOM-$RANDOM"
NONMEM_UID=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -At -v ON_ERROR_STOP=1 -v email="$NONMEM_EMAIL" -v admin="$EMAIL" -v tok="$NONMEM_TOK" <<< "
  WITH u AS (
    INSERT INTO users (id, email, username, password, display_name, token, is_active, last_login_medium, token_updated_at)
    SELECT gen_random_uuid(), :'email', gen_random_uuid()::text, password, 'NonMember', gen_random_uuid()::text, true, 'email', now()
    FROM users WHERE email = :'admin' RETURNING id
  ),
  at AS (
    INSERT INTO api_tokens (id, token, label, user_type, user_id, is_active, created_at, updated_at)
    SELECT gen_random_uuid(), :'tok', 'live-nonmem', 0, u.id, true, now(), now() FROM u
  )
  SELECT id FROM u
" | head -1)
code=$(curl -s -H "X-Api-Key: $NONMEM_TOK" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d '{"pageId":"00000000-0000-0000-0000-000000000001","workspaceSlug":"'"$SLUG"'"}' "$BASE/live/pdf-export")
psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "DELETE FROM api_tokens WHERE user_id = '$NONMEM_UID'; DELETE FROM profiles WHERE user_id = '$NONMEM_UID'; DELETE FROM user_notification_preferences WHERE user_id = '$NONMEM_UID'; DELETE FROM users WHERE id = '$NONMEM_UID'" >/dev/null
[[ "$code" == 403 ]] || { echo "✖ non-member pdf-export -> $code (expected 403)" >&2; exit 1; }

code=$(curl -s -o /dev/null -w '%{http_code}' -b "$jar" -X POST -H 'content-type: application/json' -d '{"pageId":"00000000-0000-0000-0000-000000000001","workspaceSlug":"../evil"}' "$BASE/live/pdf-export")
[[ "$code" == 400 ]] || { echo "✖ invalid workspaceSlug pdf-export -> $code (expected 400)" >&2; exit 1; }

# 3. Page archive descendant propagation, favorite cleanup, live-access & live PDF export
call POST "/api/workspaces/$SLUG/projects/$PROJECT/pages/" '{"name":"Parent Parity Page","description_html":"<p>Parent PDF content</p>"}'
P_PARENT=$(field '.id')
call GET "/api/workspaces/$SLUG/pages/$P_PARENT/live-access/?action=view"
jq -e --arg pid "$PROJECT" '.project_id==$pid and .read_only==false' <<<"$body" >/dev/null \
  || { echo "✖ live-access view mismatch: $body" >&2; exit 1; }
call GET "/api/workspaces/$SLUG/pages/$P_PARENT/live-access/?action=edit"
jq -e --arg pid "$PROJECT" '.project_id==$pid' <<<"$body" >/dev/null \
  || { echo "✖ live-access edit mismatch: $body" >&2; exit 1; }
call POST "/api/workspaces/$SLUG/projects/$PROJECT/favorite-pages/$P_PARENT/"
call POST "/api/workspaces/$SLUG/projects/$PROJECT/pages/" '{"name":"Child Parity Page","parent":"'"$P_PARENT"'"}'
P_CHILD=$(field '.id')

pdf_hdr=$(mktemp)
pdf_body=$(mktemp)
pdf_code=$(curl -s -D "$pdf_hdr" -o "$pdf_body" -w '%{http_code}' -b "$jar" -X POST -H 'content-type: application/json' \
  -d '{"pageId":"'"$P_PARENT"'","workspaceSlug":"'"$SLUG"'","projectId":"'"$PROJECT"'","pageSize":"A4","pageOrientation":"portrait"}' \
  "$BASE/live/pdf-export")
[[ "$pdf_code" == 200 ]] || { echo "✖ pdf-export -> $pdf_code" >&2; rm -f "$pdf_hdr" "$pdf_body"; exit 1; }
grep -qi 'content-type: application/pdf' "$pdf_hdr" || { echo "✖ pdf-export wrong content-type" >&2; rm -f "$pdf_hdr" "$pdf_body"; exit 1; }
[[ "$(head -c 5 "$pdf_body")" == "%PDF-" ]] || { echo "✖ pdf-export missing %PDF- header" >&2; rm -f "$pdf_hdr" "$pdf_body"; exit 1; }
rm -f "$pdf_hdr" "$pdf_body"

call POST "/api/workspaces/$SLUG/projects/$PROJECT/pages/$P_PARENT/archive/"
[[ "$(field '.archived_at')" != "null" ]] || { echo "✖ page archive missing archived_at" >&2; exit 1; }
call GET "/api/workspaces/$SLUG/projects/$PROJECT/pages/$P_PARENT/"
[[ "$(field '.is_favorite')" == "false" ]] || { echo "✖ page archive did not clear favorite" >&2; exit 1; }
call GET "/api/workspaces/$SLUG/projects/$PROJECT/pages/$P_CHILD/"
[[ "$(field '.archived_at')" != "null" ]] || { echo "✖ page archive did not propagate to child" >&2; exit 1; }

call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/pages/$P_PARENT/archive/"
call GET "/api/workspaces/$SLUG/projects/$PROJECT/pages/$P_CHILD/"
[[ "$(field '.archived_at')" == "null" ]] || { echo "✖ page unarchive did not propagate to child" >&2; exit 1; }

call POST "/api/workspaces/$SLUG/projects/$PROJECT/pages/$P_PARENT/archive/"
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/pages/$P_CHILD/"
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/pages/$P_PARENT/"

# 4. Cycle analytics, burndown, transfer snapshot & draft 400 check
C_BASE="/api/workspaces/$SLUG/projects/$PROJECT/cycles"
call POST "$C_BASE/" '{"name":"Draft cycle no dates"}'
C_DRAFT=$(field '.id')
code=$(curl -s -o /dev/null -w '%{http_code}' -b "$jar" "$BASE$C_BASE/$C_DRAFT/analytics/")
[[ "$code" == 400 ]] || { echo "✖ draft cycle analytics -> $code (expected 400)" >&2; exit 1; }
call DELETE "$C_BASE/$C_DRAFT/"

call POST "$C_BASE/" '{"name":"Analytics C1","start_date":"2035-01-01","end_date":"2035-01-03"}'
C1=$(field '.id')
call POST "$C_BASE/" '{"name":"Analytics C2","start_date":"2035-02-01","end_date":"2035-02-03"}'
C2=$(field '.id')
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"Analytics issue"}'
A_ISSUE=$(field '.id')
call POST "$C_BASE/$C1/cycle-issues/" '{"issues":["'"$A_ISSUE"'"]}'
call GET "$C_BASE/$C1/analytics/"
jq -e '(.labels|type=="array") and (.assignees|type=="array") and (.completion_chart|type=="object") and (.completion_chart|has("2035-01-01"))' <<<"$body" >/dev/null \
  || { echo "✖ cycle analytics shape mismatch: $body" >&2; exit 1; }
call POST "$C_BASE/$C1/transfer-issues/" '{"new_cycle_id":"'"$C2"'"}'
call GET "$C_BASE/$C1/analytics/"
jq -e '.completion_chart|has("2035-01-01")' <<<"$body" >/dev/null \
  || { echo "✖ transferred cycle analytics missing snapshot chart: $body" >&2; exit 1; }
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$A_ISSUE/"
call DELETE "$C_BASE/$C1/"
call DELETE "$C_BASE/$C2/"

# 5. Workspace user-profile project_data & user-activity non-empty feed
ME_ID=$(curl -s -b "$jar" "$BASE/api/users/me/" | jq -r '.id')
call GET "/api/workspaces/$SLUG/user-profile/$ME_ID/"
jq -e '(.project_data|type=="array") and (.project_data|length>0) and (.user_data.display_name!=null)' <<<"$body" >/dev/null \
  || { echo "✖ user-profile missing project_data or display_name: $body" >&2; exit 1; }
call GET "/api/workspaces/$SLUG/user-activity/$ME_ID/"
jq -e '(.results|type=="array") and (.total_results|type=="number") and (.total_results>0)' <<<"$body" >/dev/null \
  || { echo "✖ user-activity missing real activity results: $body" >&2; exit 1; }

# 6. Intake labels/assignees & snoozed_till project timezone day start
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issue-labels/" '{"name":"IntakeLbl-'$RANDOM'","color":"#112233"}'
IN_LBL=$(field '.id')
call POST "/api/workspaces/$SLUG/projects/$PROJECT/intake-issues/" '{"issue":{"name":"Intake parity '$RANDOM'","label_ids":["'"$IN_LBL"'"],"assignee_ids":["'"$ME_ID"'"]}}'
IN_IID=$(field '.issue.id')
jq -e --arg lid "$IN_LBL" --arg uid "$ME_ID" '(.issue.label_ids|index($lid)!=null) and (.issue.assignee_ids|index($uid)!=null)' <<<"$body" >/dev/null \
  || { echo "✖ intake create did not persist label_ids/assignee_ids: $body" >&2; exit 1; }
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/intake-issues/$IN_IID/" '{"status":0,"snoozed_till":"2035-03-01"}'
[[ "$(field '.snoozed_till')" != "null" ]] || { echo "✖ intake snoozed_till missing" >&2; exit 1; }
code=$(curl -s -o /dev/null -w '%{http_code}' -b "$jar" -X PATCH -H 'content-type: application/json' -d '{"duplicate_to":"00000000-0000-0000-0000-000000000099"}' "$BASE/api/workspaces/$SLUG/projects/$PROJECT/intake-issues/$IN_IID/")
[[ "$code" == 400 ]] || { echo "✖ cross-project duplicate_to -> $code (expected 400)" >&2; exit 1; }
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/intake-issues/$IN_IID/"
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issue-labels/$IN_LBL/"

# 7. Real OpenXML .xlsx issue export
call POST "/api/workspaces/$SLUG/export-issues/" '{"provider":"xlsx"}'
xlsx_token=""
for _ in {1..30}; do
  call GET "/api/workspaces/$SLUG/export-issues/?cursor=10:0:0&per_page=10"
  xlsx_token=$(jq -r '.results[] | select(.provider=="xlsx" and .status=="completed") | .token' <<<"$body" | head -n1)
  [[ -n "$xlsx_token" ]] && break
  sleep 0.1
done
[[ -n "$xlsx_token" ]] || { echo "✖ xlsx export did not complete" >&2; exit 1; }
xlsx_file=$(mktemp)
xlsx_code=$(curl -s -o "$xlsx_file" -w '%{http_code}' -b "$jar" "$BASE/api/workspaces/$SLUG/export-issues/$xlsx_token/download/")
[[ "$xlsx_code" == 200 ]] || { echo "✖ xlsx download -> $xlsx_code" >&2; rm -f "$xlsx_file"; exit 1; }
[[ "$(head -c 2 "$xlsx_file")" == "PK" ]] || { echo "✖ xlsx download is not PK ZIP OpenXML" >&2; rm -f "$xlsx_file"; exit 1; }
rm -f "$xlsx_file"

# 8. Weak password rejected by zxcvbn
weak_loc=$(curl -s -o /dev/null -w '%{redirect_url}' -d "email=weak-$RANDOM@example.com&password=password123" "$BASE/auth/sign-up/")
[[ "$weak_loc" == *PASSWORD_TOO_WEAK* ]] || { echo "✖ weak password not rejected with PASSWORD_TOO_WEAK: $weak_loc" >&2; exit 1; }

# 9. Plane 1.5.1 parity: OpenAPI schema gating + paths, masked API token PATCH, non-numeric points estimate rejection
if [[ "${ENABLE_DRF_SPECTACULAR:-0}" == "1" ]]; then
  call GET /api/schema/
  jq -e '(.paths | type == "object") and ((.paths | keys | length) > 20)' <<<"$body" >/dev/null \
    || { echo "✖ /api/schema/ missing paths" >&2; exit 1; }
  call GET /api/v1/schema/
  jq -e '(.paths | type == "object") and ((.paths | keys | length) > 10)' <<<"$body" >/dev/null \
    || { echo "✖ /api/v1/schema/ missing paths" >&2; exit 1; }
else
  code=$(curl -s -o /dev/null -w '%{http_code}' -b "$jar" "$BASE/api/schema/")
  [[ "$code" == 404 ]] || { echo "✖ disabled /api/schema/ -> $code (expected 404)" >&2; exit 1; }
fi

call POST /api/users/api-tokens/ '{"label":"parity-smoke-tok"}'
TOK_ID=$(field '.id')
call PATCH "/api/users/api-tokens/$TOK_ID/" '{"label":"parity-smoke-renamed"}'
jq -e 'has("token") | not' <<<"$body" >/dev/null \
  || { echo "✖ PATCH api-tokens leaked plaintext token: $body" >&2; exit 1; }
call DELETE "/api/users/api-tokens/$TOK_ID/"

code=$(curl -s -o /dev/null -w '%{http_code}' -b "$jar" -X POST -H 'content-type: application/json' \
  -d '{"estimate":{"name":"BadPts-'$RANDOM'","type":"points"},"estimate_points":[{"key":0,"value":"abc"}]}' \
  "$BASE/api/workspaces/$SLUG/projects/$PROJECT/estimates/")
[[ "$code" == 400 ]] || { echo "✖ non-numeric points estimate -> $code (expected 400)" >&2; exit 1; }

# 10. Completed parity shortcuts: cycle TZ, ci_retrieve issue_detail, sticky SQL/binary, v1 comment descriptions, issue-dates activity
DB_PARITY_URL="${DATABASE_URL:-postgres://localhost/saturn}"

TZ_IDENT="TZP$RANDOM"
TZ_IDENT="${TZ_IDENT:0:10}"
call POST "/api/workspaces/$SLUG/projects/" '{"name":"TZ Parity '$RANDOM'","identifier":"'"$TZ_IDENT"'","timezone":"Asia/Kolkata"}'
TZ_PROJ=$(field '.id')
call POST "/api/workspaces/$SLUG/projects/$TZ_PROJ/cycles/" '{"name":"Kolkata Cycle","start_date":"2036-02-01","end_date":"2036-02-05"}'
TZ_CYC=$(field '.id')
call GET "/api/workspaces/$SLUG/projects/$TZ_PROJ/cycles/$TZ_CYC/"
jq -e '(.start_date | endswith("+05:30")) and (.end_date | endswith("+05:30"))' <<<"$body" >/dev/null \
  || { echo "✖ cycle timestamp missing +05:30 offset: $body" >&2; exit 1; }
call DELETE "/api/workspaces/$SLUG/projects/$TZ_PROJ/cycles/$TZ_CYC/"
call DELETE "/api/workspaces/$SLUG/projects/$TZ_PROJ/"

call POST "/api/workspaces/$SLUG/projects/$PROJECT/cycles/" '{"name":"CI Detail Cycle","start_date":"2036-03-01","end_date":"2036-03-10"}'
CI_CYC=$(field '.id')
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"CI Detail Issue"}'
CI_ISSUE=$(field '.id')
call POST "/api/workspaces/$SLUG/projects/$PROJECT/cycles/$CI_CYC/cycle-issues/" '{"issues":["'"$CI_ISSUE"'"]}'
call GET "/api/workspaces/$SLUG/projects/$PROJECT/cycles/$CI_CYC/cycle-issues/$CI_ISSUE/"
jq -e --arg iid "$CI_ISSUE" '(.issue_detail.id == $iid) and ((.issue_detail.state_detail.id | length) > 0) and (.sub_issues_count == 0)' <<<"$body" >/dev/null \
  || { echo "✖ cycle-issue retrieve missing issue_detail: $body" >&2; exit 1; }
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$CI_ISSUE/"
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/cycles/$CI_CYC/"

call POST /api/users/api-tokens/ '{"label":"parity-v1-tok"}'
V1_PARITY_ID=$(field '.id')
V1_PARITY_TOK=$(field '.token')
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H "X-Api-Key: $V1_PARITY_TOK" -H 'content-type: application/json' \
  -d '{"name":"BadBin","description_html":"<p>x</p>","description_binary":"PHNjcmlwdD54PC9zY3JpcHQ+"}' \
  "$BASE/api/v1/workspaces/$SLUG/stickies/")
[[ "$code" == 400 ]] || { echo "✖ suspicious sticky description_binary -> $code (expected 400)" >&2; exit 1; }

out=$(curl -sS -X POST -H "X-Api-Key: $V1_PARITY_TOK" -H 'content-type: application/json' \
  -d '{"name":"Sticky A","description_html":"<p>Alpha</p>","description_binary":"AQIDBA=="}' \
  "$BASE/api/v1/workspaces/$SLUG/stickies/")
ST_A=$(jq -r '.id' <<<"$out")
[[ "$(jq -r '.description_binary' <<<"$out")" == "AQIDBA==" ]] \
  || { echo "✖ sticky description_binary mismatch: $out" >&2; exit 1; }
ST_B=$(curl -sS -X POST -H "X-Api-Key: $V1_PARITY_TOK" -H 'content-type: application/json' \
  -d '{"name":"Sticky B","description_html":"<p>Beta</p>","description_binary":"BQYHCA=="}' \
  "$BASE/api/v1/workspaces/$SLUG/stickies/" | jq -r '.id')
ST_PAGE=$(curl -sS -H "X-Api-Key: $V1_PARITY_TOK" "$BASE/api/v1/workspaces/$SLUG/stickies/?per_page=1&cursor=1:0:0")
jq -e '(.count == 1) and (.next_page_results == true) and (.total_count >= 2)' <<<"$ST_PAGE" >/dev/null \
  || { echo "✖ sticky SQL pagination mismatch: $ST_PAGE" >&2; exit 1; }
curl -sf -X DELETE -H "X-Api-Key: $V1_PARITY_TOK" "$BASE/api/v1/workspaces/$SLUG/stickies/$ST_A/" >/dev/null
curl -sf -X DELETE -H "X-Api-Key: $V1_PARITY_TOK" "$BASE/api/v1/workspaces/$SLUG/stickies/$ST_B/" >/dev/null

call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"V1 Comment Desc Issue"}'
CM_ISSUE=$(field '.id')
CM_ID=$(curl -sS -X POST -H "X-Api-Key: $V1_PARITY_TOK" -H 'content-type: application/json' \
  -d '{"comment_html":"<p>Hello parity comment</p>"}' \
  "$BASE/api/v1/workspaces/$SLUG/projects/$PROJECT/work-items/$CM_ISSUE/comments/" | jq -r '.id')
DESC_OK=$(psql "$DB_PARITY_URL" -Atc "SELECT (c.description_id IS NOT NULL AND d.description_html = '<p>Hello parity comment</p>' AND jsonb_typeof(c.comment_json) = 'object' AND c.comment_json != '{}'::jsonb) FROM issue_comments c JOIN descriptions d ON d.id = c.description_id WHERE c.id = '$CM_ID'")
[[ "$DESC_OK" == "t" ]] || { echo "✖ v1 comment missing descriptions row or comment_json ($DESC_OK)" >&2; exit 1; }
curl -sf -X PATCH -H "X-Api-Key: $V1_PARITY_TOK" -H 'content-type: application/json' \
  -d '{"comment_html":"<p>Updated parity comment</p>"}' \
  "$BASE/api/v1/workspaces/$SLUG/projects/$PROJECT/work-items/$CM_ISSUE/comments/$CM_ID/" >/dev/null
DESC_UPD=$(psql "$DB_PARITY_URL" -Atc "SELECT d.description_html = '<p>Updated parity comment</p>' FROM issue_comments c JOIN descriptions d ON d.id = c.description_id WHERE c.id = '$CM_ID'")
[[ "$DESC_UPD" == "t" ]] || { echo "✖ v1 comment patch did not update descriptions row ($DESC_UPD)" >&2; exit 1; }
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$CM_ISSUE/"
call DELETE "/api/users/api-tokens/$V1_PARITY_ID/"

call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"Bulk Dates Activity Issue"}'
DT_ISSUE=$(field '.id')
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issue-dates/" '{"updates":[{"id":"'"$DT_ISSUE"'","start_date":"2036-04-01","target_date":"2036-04-10"}]}'
DT_CNT=$(psql "$DB_PARITY_URL" -Atc "SELECT count(*) FROM issue_activities WHERE issue_id = '$DT_ISSUE' AND field IN ('start_date','target_date')")
[[ "$DT_CNT" == "2" ]] || { echo "✖ expected 2 issue_activities from issue-dates, got $DT_CNT" >&2; exit 1; }
call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$DT_ISSUE/"

# 11. Argon2id password storage & transparent legacy pbkdf2_sha256 upgrade on login
SEEDED_PW=$(psql "$DB_PARITY_URL" -Atc "SELECT password FROM users WHERE email = '$EMAIL'")
[[ "$SEEDED_PW" == argon2\$argon2id\$v=19\$m=19456,t=2,p=1\$* ]] \
  || { echo "✖ seeded password is not Argon2id: $SEEDED_PW" >&2; exit 1; }

miss_loc=$(curl -s -o /dev/null -w '%{redirect_url}' -d "email=missing-$RANDOM@example.com&password=WrongPassword99!" "$BASE/auth/sign-in/")
[[ "$miss_loc" == *AUTHENTICATION_FAILED_SIGN_IN* ]] \
  || { echo "✖ unknown-email sign-in mismatch: $miss_loc" >&2; exit 1; }

A2_EMAIL="argon2-$RANDOM@example.com"
a2_jar=$(mktemp)
trap 'rm -f "$a2_jar"' RETURN
a2_up=$(curl -s -o /dev/null -w '%{redirect_url}' -c "$a2_jar" -d "email=$A2_EMAIL&password=$PASSWORD" "$BASE/auth/sign-up/")
[[ "$a2_up" != *error_code=* ]] || { echo "✖ argon2 sign-up failed: $a2_up" >&2; exit 1; }
A2_HASH=$(psql "$DB_PARITY_URL" -Atc "SELECT password FROM users WHERE email = '$A2_EMAIL'")
[[ "$A2_HASH" == argon2\$argon2id\$v=19\$m=19456,t=2,p=1\$* ]] \
  || { echo "✖ signed-up password is not Argon2id: $A2_HASH" >&2; exit 1; }

# Overwrite with Django 5.2 pbkdf2_sha256("hunter2", salt="abc", 1000) and log in to verify auto-upgrade
LEGACY_PBKDF2='pbkdf2_sha256$1000$abc$d2O18KKBjiNyWKxf7lHXttSlasKRO44Zytmt9CqZ21c='
psql "$DB_PARITY_URL" -Atc "UPDATE users SET password = '$LEGACY_PBKDF2' WHERE email = '$A2_EMAIL'" >/dev/null
rm -f "$a2_jar"; a2_jar=$(mktemp)
a2_res=$(curl -s -o /dev/null -w '%{http_code}\n%{redirect_url}' -c "$a2_jar" -d "email=$A2_EMAIL&password=hunter2" "$BASE/auth/sign-in/")
a2_code=${a2_res%%$'\n'*}; a2_in=${a2_res#*$'\n'}
if [[ "$a2_code" == 429 ]]; then
  sleep 6
  a2_res=$(curl -s -o /dev/null -w '%{http_code}\n%{redirect_url}' -c "$a2_jar" -d "email=$A2_EMAIL&password=hunter2" "$BASE/auth/sign-in/")
  a2_code=${a2_res%%$'\n'*}; a2_in=${a2_res#*$'\n'}
fi
[[ "$a2_code" == 302 && "$a2_in" != *error_code=* ]] || { echo "✖ legacy pbkdf2 sign-in failed: $a2_code $a2_in" >&2; exit 1; }
UPGRADED_HASH=$(psql "$DB_PARITY_URL" -Atc "SELECT password FROM users WHERE email = '$A2_EMAIL'")
[[ "$UPGRADED_HASH" == argon2\$argon2id\$v=19\$m=19456,t=2,p=1\$* ]] \
  || { echo "✖ legacy password did not upgrade to Argon2id: $UPGRADED_HASH" >&2; exit 1; }
me_resp=$(curl -sf -b "$a2_jar" "$BASE/api/users/me/")
[[ "$(jq -r '.email' <<<"$me_resp")" == "$A2_EMAIL" ]] \
  || { echo "✖ session invalidated after transparent Argon2id rehash: $me_resp" >&2; exit 1; }
psql "$DB_PARITY_URL" -Atc "DELETE FROM sessions WHERE user_id IN (SELECT id::text FROM users WHERE email = '$A2_EMAIL'); DELETE FROM profiles WHERE user_id IN (SELECT id FROM users WHERE email = '$A2_EMAIL'); DELETE FROM user_notification_preferences WHERE user_id IN (SELECT id FROM users WHERE email = '$A2_EMAIL'); DELETE FROM users WHERE email = '$A2_EMAIL'" >/dev/null
rm -f "$a2_jar"
trap - RETURN

echo "✔ parity and live smoke checks passed"
