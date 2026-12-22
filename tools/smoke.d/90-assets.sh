# File uploads on local disk (src/assets.rs): presign, multipart upload, mark uploaded, download.
call POST "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/" '{"name":"smoke.txt","type":"text/plain","size":12,"entity_type":"ISSUE_DESCRIPTION"}'
ASSET=$(field '.asset_id')
TOKEN=$(field '.upload_data.fields.token')
code=$(curl -s -o /dev/null -w '%{http_code}' -F "token=$TOKEN" -F "file=@-;filename=smoke.txt" "$BASE/api/assets/v2/upload/$ASSET/" <<< "hello saturn")
[[ "$code" == 204 ]] || { echo "✖ upload -> $code" >&2; exit 1; }
echo "✔ POST /api/assets/v2/upload/{id}/ -> $code"
code=$(curl -s -o /dev/null -w '%{http_code}' -F "token=bad" -F "file=@-;filename=x.txt" "$BASE/api/assets/v2/upload/$ASSET/" <<< "x")
[[ "$code" == 400 || "$code" == 403 ]] || { echo "✖ bad token upload -> $code" >&2; exit 1; }
echo "✔ bad token rejected -> $code"
call PATCH "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/$ASSET/" '{}'
got=$(curl -s -b "$jar" "$BASE/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/$ASSET/")
[[ "$got" == "hello saturn" ]] || { echo "✖ download returned: $got" >&2; exit 1; }
echo "✔ download round trip"
call GET "/api/assets/v2/workspaces/$SLUG/check/$ASSET/"
jq -e '.exists == true' <<<"$body" >/dev/null
for url in "/api/assets/v2/workspaces/$SLUG/download/$ASSET/" "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/download/$ASSET/"; do
  got=$(curl -s -b "$jar" "$BASE$url")
  [[ "$got" == "hello saturn" ]] || { echo "✖ forced download failed" >&2; exit 1; }
done
call POST "/api/assets/v2/workspaces/$SLUG/duplicate-assets/$ASSET/" '{"entity_type":"ISSUE_DESCRIPTION"}'
COPY=$(field '.asset_id')
call POST "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/$PROJECT/bulk/" "{\"asset_ids\":[\"$COPY\"]}"
call DELETE "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/$ASSET/"
call POST "/api/assets/v2/workspaces/$SLUG/restore/$ASSET/" '{}'
call DELETE "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/$ASSET/"

# Plane #10128 & #9551: empty MIME (.txt) and .md attachment files accepted
WS_ID=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "select id from workspaces where slug='$SLUG'")
ISSUE_ID=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "select id from issues where workspace_id='$WS_ID' and project_id='$PROJECT' and deleted_at is null limit 1")
if [ -n "$ISSUE_ID" ]; then
  # Empty MIME type
  call POST "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE_ID/attachments/" '{"name":"notes.txt","type":"","size":5}'
  TXT_ASSET=$(field '.asset_id')
  TXT_TOKEN=$(field '.upload_data.fields.token')
  curl -s -o /dev/null -F "token=$TXT_TOKEN" -F "file=@-;filename=notes.txt" "$BASE/api/assets/v2/upload/$TXT_ASSET/" <<< "notes"
  call PATCH "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE_ID/attachments/$TXT_ASSET/" '{}'
  hdr=$(curl -s -I -b "$jar" "$BASE/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE_ID/attachments/$TXT_ASSET/")
  [[ "$hdr" =~ "attachment" ]] || { echo "✖ expected attachment Content-Disposition" >&2; exit 1; }
  [[ "$hdr" =~ "nosniff" ]] || { echo "✖ expected nosniff header" >&2; exit 1; }
  echo "✔ empty MIME attachment served as attachment + nosniff"
  call DELETE "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE_ID/attachments/$TXT_ASSET/"

  # .md file
  call POST "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE_ID/attachments/" '{"name":"README.md","type":"text/markdown","size":6}'
  MD_ASSET=$(field '.asset_id')
  MD_TOKEN=$(field '.upload_data.fields.token')
  curl -s -o /dev/null -F "token=$MD_TOKEN" -F "file=@-;filename=README.md" "$BASE/api/assets/v2/upload/$MD_ASSET/" <<< "# test"
  call PATCH "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE_ID/attachments/$MD_ASSET/" '{}'
  call DELETE "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE_ID/attachments/$MD_ASSET/"
  echo "✔ .md attachment accepted and deleted"

  # Plane #9564: description image assets must not get asset_url with project None and must set project_id
  call POST "/api/assets/v2/workspaces/$SLUG/" "{\"entity_type\":\"ISSUE_DESCRIPTION\",\"entity_identifier\":\"$ISSUE_ID\",\"name\":\"desc.png\",\"type\":\"image/png\",\"size\":10}"
  DESC_ASSET=$(field '.asset_id')
  DESC_URL=$(field '.asset_url')
  [[ "$DESC_URL" != *"None"* ]] || { echo "✖ description asset_url contains None: $DESC_URL" >&2; exit 1; }
  db_pid=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "select project_id from file_assets where id='$DESC_ASSET'")
  [[ -n "$db_pid" && "$db_pid" != "" ]] || { echo "✖ description asset project_id is empty" >&2; exit 1; }
  echo "✔ description asset has valid project_id ($db_pid) and no None in asset_url"
  call DELETE "/api/assets/v2/workspaces/$SLUG/$DESC_ASSET/"
fi

# --- Legacy file-assets endpoints ---
# User file-assets: upload multipart
code=$(curl -s -b "$jar" -o /tmp/legacy_user_upload.json -w '%{http_code}' \
  -F "entity_type=USER_AVATAR" -F "asset=@-;filename=avatar.png" "$BASE/api/users/file-assets/" <<< "user avatar data")
[[ "$code" == 201 ]] || { echo "✖ POST /api/users/file-assets/ -> $code" >&2; exit 1; }
echo "✔ POST /api/users/file-assets/ -> $code"
U_ASSET=$(jq -r '.id' /tmp/legacy_user_upload.json)
U_KEY=$(jq -r '.asset' /tmp/legacy_user_upload.json)

# User file-assets: list
call GET "/api/users/file-assets/"
jq -e --arg id "$U_ASSET" 'any(.[]; .id == $id)' <<<"$body" >/dev/null
echo "✔ GET /api/users/file-assets/ lists created asset"

# User file-assets: retrieve (Plane shape: 200 {data:[...], status})
call GET "/api/users/file-assets/$U_ASSET/"
[[ "$(field '.data[0].id')" == "$U_ASSET" && "$(field '.status')" == "true" ]] || { echo "✖ GET /api/users/file-assets/{pk}/ failed" >&2; exit 1; }
call GET "/api/users/file-assets/no-such-key/"
[[ "$(field '.status')" == "false" ]] || { echo "✖ GET unknown user asset should be status=false" >&2; exit 1; }
echo "✔ GET /api/users/file-assets/{pk}/ -> 200"

# Workspace file-assets: POST upload
code=$(curl -s -b "$jar" -o /tmp/legacy_ws_upload.json -w '%{http_code}' \
  -F "entity_type=ISSUE_ATTACHMENT" -F "project_id=$PROJECT" -F "asset=@-;filename=legacy_doc.pdf" \
  "$BASE/api/workspaces/$SLUG/file-assets/" <<< "workspace pdf data")
[[ "$code" == 201 ]] || { echo "✖ POST /api/workspaces/{slug}/file-assets/ -> $code" >&2; exit 1; }
echo "✔ POST /api/workspaces/{slug}/file-assets/ -> $code"
WS_ASSET=$(jq -r '.id' /tmp/legacy_ws_upload.json)
WS_FULL_KEY=$(jq -r '.asset' /tmp/legacy_ws_upload.json)
# Extract asset_key part (after workspace_id/)
WS_ASSET_KEY="${WS_FULL_KEY#*/}"

# Workspace file-assets: GET list by slug
call GET "/api/workspaces/$SLUG/file-assets/"
jq -e --arg id "$WS_ASSET" 'any(.[]; .id == $id)' <<<"$body" >/dev/null
echo "✔ GET /api/workspaces/{slug}/file-assets/ lists created asset"

# Workspace file-assets: GET by workspace_id and asset_key
call GET "/api/workspaces/file-assets/$WS_ID/$WS_ASSET_KEY/"
jq -e --arg id "$WS_ASSET" '.data | any(.[]; .id == $id)' <<<"$body" >/dev/null
echo "✔ GET /api/workspaces/file-assets/{workspace_id}/{asset_key}/ -> 200"

# Workspace file-assets: DELETE and restore
call DELETE "/api/workspaces/file-assets/$WS_ID/$WS_ASSET_KEY/"
call POST "/api/workspaces/file-assets/$WS_ID/$WS_ASSET_KEY/restore/"

# Plane #10216: asset id with query string stripped
call GET "/api/workspaces/file-assets/$WS_ID/$WS_ASSET_KEY?size=medium/"
jq -e --arg id "$WS_ASSET" '.data | any(.[]; .id == $id)' <<<"$body" >/dev/null
echo "✔ Plane #10216: asset key with query string resolves correctly"

call DELETE "/api/workspaces/file-assets/$WS_ID/$WS_ASSET_KEY/"
echo "✔ DELETE and restore /api/workspaces/file-assets/{workspace_id}/{asset_key}/ -> ok"

# User file-assets: DELETE own
call DELETE "/api/users/file-assets/$U_ASSET/"
echo "✔ DELETE /api/users/file-assets/{pk}/ -> 204"

# Plane #10216: POST on /api/workspaces/file-assets/{workspace_id}/{asset_key}/ is 405 Method Not Allowed
code=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' -X POST "$BASE/api/workspaces/file-assets/$WS_ID/$WS_ASSET_KEY/")
[[ "$code" == 405 ]] || { echo "✖ POST on workspace_id/asset_key route -> $code (expected 405)" >&2; exit 1; }
echo "✔ Plane #10216: POST on workspace_id/asset_key route -> 405"

# Plane #10212: legacy file-asset POST fields are read-only (forged project/issue/is_uploaded ignored)
code=$(curl -s -b "$jar" -o /tmp/forged_upload.json -w '%{http_code}' \
  -F "project_id=$PROJECT" -F "is_uploaded=true" -F "asset=@-;filename=forged.png" \
  "$BASE/api/workspaces/$SLUG/file-assets/" <<< "forged file")
[[ "$code" == 201 ]] || { echo "✖ POST forged upload -> $code" >&2; exit 1; }
FORGED_ID=$(jq -r '.id' /tmp/forged_upload.json)
forged_pid=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "select project_id from file_assets where id='$FORGED_ID'")
[[ -z "$forged_pid" ]] || { echo "✖ forged project_id was not ignored: $forged_pid" >&2; exit 1; }
FORGED_KEY=$(jq -r '.asset' /tmp/forged_upload.json)
call DELETE "/api/workspaces/file-assets/$WS_ID/${FORGED_KEY#*/}/"
echo "✔ Plane #10212: legacy file-asset POST forged identity fields ignored"

# Plane #10427: legacy asset (project_id IS NULL) bound to an issue derives owning project & enforces guest/member isolation
if [ -n "${ISSUE_ID:-}" ]; then
  DB_ASSETS=${DATABASE_URL:-postgres://localhost/saturn}
  call POST "/api/assets/v2/workspaces/$SLUG/" "{\"entity_type\":\"ISSUE_DESCRIPTION\",\"entity_identifier\":\"$ISSUE_ID\",\"name\":\"legacy_null.png\",\"type\":\"image/png\",\"size\":10}"
  DERIVED_ASSET=$(field '.asset_id')
  D_TOK=$(field '.upload_data.fields.token')
  curl -s -o /dev/null -F "token=$D_TOK" -F "file=@-;filename=legacy_null.png" "$BASE/api/assets/v2/upload/$DERIVED_ASSET/" <<< "legacy body"
  call PATCH "/api/assets/v2/workspaces/$SLUG/$DERIVED_ASSET/" '{}'
  psql "$DB_ASSETS" -X -q -c "UPDATE file_assets SET project_id = NULL WHERE id = '$DERIVED_ASSET'; UPDATE projects SET guest_view_all_features = false WHERE id = '$PROJECT'"
  OUTSIDER_EMAIL="asset-outsider-$RANDOM-$RANDOM@example.com"
  OUTSIDER_TOK="asset-outsider-tok-$RANDOM-$RANDOM"
  OUTSIDER_UID=$(psql "$DB_ASSETS" -At -v ON_ERROR_STOP=1 -v email="$OUTSIDER_EMAIL" -v admin="$EMAIL" -v ws="$WS_ID" -v tok="$OUTSIDER_TOK" <<< "
    WITH u AS (
      INSERT INTO users (id, email, username, password, display_name, token, is_active, last_login_medium, token_updated_at)
      SELECT gen_random_uuid(), :'email', gen_random_uuid()::text, password, 'Outsider', gen_random_uuid()::text, true, 'email', now()
      FROM users WHERE email = :'admin' RETURNING id
    ),
    wm AS (
      INSERT INTO workspace_members (id, workspace_id, member_id, role, is_active, created_at, updated_at)
      SELECT gen_random_uuid(), :'ws', u.id, 15, true, now(), now() FROM u
    ),
    at AS (
      INSERT INTO api_tokens (id, token, label, user_type, user_id, workspace_id, is_active, created_at, updated_at)
      SELECT gen_random_uuid(), :'tok', 'outsider', 0, u.id, :'ws', true, now(), now() FROM u
    )
    SELECT id FROM u
  " | head -1)
  code=$(curl -s -H "X-Api-Key: $OUTSIDER_TOK" -o /dev/null -w '%{http_code}' "$BASE/api/assets/v2/workspaces/$SLUG/$DERIVED_ASSET/")
  [[ "$code" == 403 ]] || { echo "✖ non-member GET legacy issue asset -> $code (expected 403)" >&2; exit 1; }
  psql "$DB_ASSETS" -Atc "DELETE FROM api_tokens WHERE user_id='$OUTSIDER_UID'; DELETE FROM workspace_members WHERE member_id='$OUTSIDER_UID'; DELETE FROM profiles WHERE user_id='$OUTSIDER_UID'; DELETE FROM user_notification_preferences WHERE user_id='$OUTSIDER_UID'; DELETE FROM users WHERE id='$OUTSIDER_UID'" >/dev/null
  call DELETE "/api/assets/v2/workspaces/$SLUG/$DERIVED_ASSET/"
  echo "✔ Plane #10427: legacy asset with NULL project_id enforces derived project membership"

  # Plane #10585: legacy asset project guest denied, non-creator member restore allowed, foreign draft asset denied
  LEGACY_TOK="asset-leg-tok-$RANDOM-$RANDOM"
  LEGACY_UID=$(psql "$DB_ASSETS" -At -v ON_ERROR_STOP=1 -v admin="$EMAIL" -v ws="$WS_ID" -v proj="$PROJECT" -v tok="$LEGACY_TOK" <<< "
    WITH u AS (
      INSERT INTO users (id, email, username, password, display_name, token, is_active, last_login_medium, token_updated_at)
      SELECT gen_random_uuid(), 'legmem-'||gen_random_uuid()::text||'@example.com', gen_random_uuid()::text, password, 'LegMem', gen_random_uuid()::text, true, 'email', now()
      FROM users WHERE email=:'admin' RETURNING id
    ),
    wm AS (INSERT INTO workspace_members (id, workspace_id, member_id, role, is_active, created_at, updated_at) SELECT gen_random_uuid(), :'ws', u.id, 15, true, now(), now() FROM u),
    pm AS (INSERT INTO project_members (id, workspace_id, project_id, member_id, role, is_active, view_props, default_props, preferences, sort_order) SELECT gen_random_uuid(), :'ws', :'proj'::uuid, u.id, 5, true, '{}', '{}', '{}', 65535 FROM u),
    at AS (INSERT INTO api_tokens (id, token, label, user_type, user_id, workspace_id, is_active, created_at, updated_at) SELECT gen_random_uuid(), :'tok', 'legmem', 0, u.id, :'ws', true, now(), now() FROM u)
    SELECT id FROM u
  " | head -1)
  call POST "/api/assets/v2/workspaces/$SLUG/" "{\"entity_type\":\"ISSUE_DESCRIPTION\",\"entity_identifier\":\"$ISSUE_ID\",\"name\":\"legacy_10585.png\",\"type\":\"image/png\",\"size\":10}"
  LEG_ASSET=$(field '.asset_id')
  L_TOK=$(field '.upload_data.fields.token')
  curl -s -o /dev/null -F "token=$L_TOK" -F "file=@-;filename=legacy_10585.png" "$BASE/api/assets/v2/upload/$LEG_ASSET/" <<< "leg"
  call PATCH "/api/assets/v2/workspaces/$SLUG/$LEG_ASSET/" '{}'
  psql "$DB_ASSETS" -X -q -c "UPDATE file_assets SET project_id = NULL WHERE id = '$LEG_ASSET'"
  [[ $(curl -s -H "X-Api-Key: $LEGACY_TOK" -o /dev/null -w '%{http_code}' "$BASE/api/assets/v2/workspaces/$SLUG/$LEG_ASSET/") == 403 ]] \
    || { echo "✖ Plane #10585: project guest accessed legacy issue asset" >&2; exit 1; }
  psql "$DB_ASSETS" -X -q -c "UPDATE project_members SET role = 15 WHERE member_id = '$LEGACY_UID'"
  call DELETE "/api/assets/v2/workspaces/$SLUG/$LEG_ASSET/"
  [[ $(curl -s -X POST -H "X-Api-Key: $LEGACY_TOK" -o /dev/null -w '%{http_code}' "$BASE/api/assets/v2/workspaces/$SLUG/restore/$LEG_ASSET/") == 204 ]] \
    || { echo "✖ Plane #10585: non-creator project member restore failed" >&2; exit 1; }
  call DELETE "/api/assets/v2/workspaces/$SLUG/$LEG_ASSET/"
  DRAFT_ID=$(psql "$DB_ASSETS" -At -v ON_ERROR_STOP=1 -v ws="$WS_ID" -v proj="$PROJECT" -v admin="$EMAIL" <<< "
    INSERT INTO draft_issues (id, workspace_id, project_id, name, description_json, description_html, priority, sort_order, created_by_id, created_at, updated_at)
    SELECT gen_random_uuid(), :'ws', :'proj'::uuid, 'DraftAssetScope', '{}'::jsonb, '<p></p>', 'none', 65535, u.id, now(), now()
    FROM users u WHERE u.email=:'admin' RETURNING id
  " | head -1)
  call POST "/api/assets/v2/workspaces/$SLUG/" "{\"entity_type\":\"DRAFT_ISSUE_DESCRIPTION\",\"entity_identifier\":\"$DRAFT_ID\",\"name\":\"draft.png\",\"type\":\"image/png\",\"size\":10}"
  DR_ASSET=$(field '.asset_id')
  DR_TOK=$(field '.upload_data.fields.token')
  curl -s -o /dev/null -F "token=$DR_TOK" -F "file=@-;filename=draft.png" "$BASE/api/assets/v2/upload/$DR_ASSET/" <<< "dr"
  call PATCH "/api/assets/v2/workspaces/$SLUG/$DR_ASSET/" '{}'
  [[ $(curl -s -X DELETE -H "X-Api-Key: $LEGACY_TOK" -o /dev/null -w '%{http_code}' "$BASE/api/assets/v2/workspaces/$SLUG/$DR_ASSET/") == 403 ]] \
    || { echo "✖ Plane #10585: non-creator deleted foreign draft asset" >&2; exit 1; }
  call DELETE "/api/assets/v2/workspaces/$SLUG/$DR_ASSET/"
  [[ $(curl -s -X POST -H "X-Api-Key: $LEGACY_TOK" -o /dev/null -w '%{http_code}' "$BASE/api/assets/v2/workspaces/$SLUG/restore/$DR_ASSET/") == 403 ]] \
    || { echo "✖ Plane #10585: non-creator restored foreign draft asset" >&2; exit 1; }
  psql "$DB_ASSETS" -Atc "DELETE FROM file_assets WHERE id IN ('$LEG_ASSET','$DR_ASSET'); DELETE FROM draft_issues WHERE id='$DRAFT_ID'; DELETE FROM api_tokens WHERE user_id='$LEGACY_UID'; DELETE FROM project_members WHERE member_id='$LEGACY_UID'; DELETE FROM workspace_members WHERE member_id='$LEGACY_UID'" >/dev/null
  echo "✔ Plane #10585: legacy & draft asset creator/member/guest isolation verified"

  # Plane #10582: script-capable attachment MIME types rejected -> 400
  for bad_mime in "image/svg+xml" "text/javascript"; do
    code=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' \
      -d '{"name":"bad.txt","type":"'"$bad_mime"'","size":10}' \
      "$BASE/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/issues/$ISSUE_ID/attachments/")
    [[ "$code" == 400 ]] || { echo "✖ Plane #10582: MIME $bad_mime -> $code (expected 400)" >&2; exit 1; }
  done
  echo "✔ Plane #10582: script-capable attachment MIME types rejected -> 400"

  # Plane #10572: 6th duplicate-assets call for same (user, asset) -> 429
  DUP_TOK="asset-dup-tok-$RANDOM-$RANDOM"
  DUP_UID=$(psql "$DB_ASSETS" -At -v ON_ERROR_STOP=1 -v admin="$EMAIL" -v ws="$WS_ID" -v proj="$PROJECT" -v tok="$DUP_TOK" <<< "
    WITH u AS (
      INSERT INTO users (id, email, username, password, display_name, token, is_active, last_login_medium, token_updated_at)
      SELECT gen_random_uuid(), 'dupmem-'||gen_random_uuid()::text||'@example.com', gen_random_uuid()::text, password, 'DupMem', gen_random_uuid()::text, true, 'email', now()
      FROM users WHERE email=:'admin' RETURNING id
    ),
    wm AS (INSERT INTO workspace_members (id, workspace_id, member_id, role, is_active, created_at, updated_at) SELECT gen_random_uuid(), :'ws', u.id, 15, true, now(), now() FROM u),
    pm AS (INSERT INTO project_members (id, workspace_id, project_id, member_id, role, is_active, view_props, default_props, preferences, sort_order) SELECT gen_random_uuid(), :'ws', :'proj'::uuid, u.id, 15, true, '{}', '{}', '{}', 65535 FROM u),
    at AS (INSERT INTO api_tokens (id, token, label, user_type, user_id, workspace_id, is_active, created_at, updated_at) SELECT gen_random_uuid(), :'tok', 'dupmem', 0, u.id, :'ws', true, now(), now() FROM u)
    SELECT id FROM u
  " | head -1)
  DUP_JSON=$(curl -fsS -H "X-Api-Key: $DUP_TOK" -H 'content-type: application/json' \
    -d '{"name":"dup.txt","type":"text/plain","size":4,"entity_type":"ISSUE_DESCRIPTION"}' \
    "$BASE/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/")
  DUP_SRC=$(jq -r '.asset_id' <<<"$DUP_JSON")
  DUP_UP_TOK=$(jq -r '.upload_data.fields.token' <<<"$DUP_JSON")
  curl -fsS -o /dev/null -F "token=$DUP_UP_TOK" -F "file=@-;filename=dup.txt" "$BASE/api/assets/v2/upload/$DUP_SRC/" <<< "dup"
  curl -fsS -o /dev/null -X PATCH -H "X-Api-Key: $DUP_TOK" -H 'content-type: application/json' -d '{}' \
    "$BASE/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/$DUP_SRC/"
  for i in 1 2 3 4 5; do
    dcode=$(curl -s -H "X-Api-Key: $DUP_TOK" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' \
      -d '{"entity_type":"ISSUE_DESCRIPTION"}' "$BASE/api/assets/v2/workspaces/$SLUG/duplicate-assets/$DUP_SRC/")
    [[ "$dcode" == 2* ]] || { echo "✖ Plane #10572: duplicate #$i -> $dcode (expected 2xx)" >&2; exit 1; }
  done
  dcode=$(curl -s -H "X-Api-Key: $DUP_TOK" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' \
    -d '{"entity_type":"ISSUE_DESCRIPTION"}' "$BASE/api/assets/v2/workspaces/$SLUG/duplicate-assets/$DUP_SRC/")
  [[ "$dcode" == 429 ]] || { echo "✖ Plane #10572: 6th duplicate -> $dcode (expected 429)" >&2; exit 1; }
  echo "✔ Plane #10572: 6th duplicate-assets call throttled -> 429"

  # Plane #10770/#10775: private page asset returns 403 to another project member
  call POST "/api/workspaces/$SLUG/projects/$PROJECT/pages/" '{"name":"PrivAssetPage","access":1}'
  PRIV_PAGE=$(field '.id')
  call POST "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/" "{\"name\":\"priv.png\",\"type\":\"image/png\",\"size\":4,\"entity_type\":\"PAGE_DESCRIPTION\",\"entity_identifier\":\"$PRIV_PAGE\"}"
  PRIV_ASSET=$(field '.asset_id')
  PRIV_TOK=$(field '.upload_data.fields.token')
  curl -s -o /dev/null -F "token=$PRIV_TOK" -F "file=@-;filename=priv.png" "$BASE/api/assets/v2/upload/$PRIV_ASSET/" <<< "priv"
  call PATCH "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/$PRIV_ASSET/" '{}'
  pcode=$(curl -s -H "X-Api-Key: $DUP_TOK" -o /dev/null -w '%{http_code}' "$BASE/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/$PRIV_ASSET/")
  [[ "$pcode" == 403 ]] || { echo "✖ Plane #10770/#10775: member read private page asset -> $pcode (expected 403)" >&2; exit 1; }
  call DELETE "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/$PRIV_ASSET/"
  call POST "/api/workspaces/$SLUG/projects/$PROJECT/pages/$PRIV_PAGE/archive/"
  call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/pages/$PRIV_PAGE/"
  psql "$DB_ASSETS" -Atc "DELETE FROM file_assets WHERE created_by_id='$DUP_UID'; DELETE FROM api_tokens WHERE user_id='$DUP_UID'; DELETE FROM project_members WHERE member_id='$DUP_UID'; DELETE FROM workspace_members WHERE member_id='$DUP_UID'" >/dev/null
  echo "✔ Plane #10770/#10775: private page asset denied -> 403 to other project member"
fi

