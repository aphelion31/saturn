# Public boards (src/public.rs): anonymous reads through a deploy board anchor, sanitized comments.
DB=${DATABASE_URL:-postgres://localhost/saturn}
psql "$DB" -X -q -v project="$PROJECT" <<< "UPDATE deploy_boards SET deleted_at=now() WHERE entity_name='project' AND entity_identifier=:'project'::uuid AND deleted_at IS NULL"
INTAKE_ID=$(psql "$DB" -X -q -Atc "select id from intakes where project_id='$PROJECT' and deleted_at is null limit 1")
if [ -z "$INTAKE_ID" ]; then
  WS_ID=$(psql "$DB" -X -q -Atc "select workspace_id from projects where id='$PROJECT'")
  INTAKE_ID=$(psql "$DB" -X -q -Atc "INSERT INTO intakes (name, project_id, workspace_id) VALUES ('Smoke Intake', '$PROJECT', '$WS_ID') RETURNING id")
fi
ANCHOR=$(psql "$DB" -X -q -v ON_ERROR_STOP=1 -At -v project="$PROJECT" -v intake="$INTAKE_ID" <<< "INSERT INTO deploy_boards (anchor, entity_name, entity_identifier, is_comments_enabled, is_reactions_enabled, is_votes_enabled, is_activity_enabled, is_disabled, view_props, project_id, workspace_id, intake_id) SELECT replace(gen_random_uuid()::text,'-',''), 'project', id, true, true, true, true, false, '{}'::jsonb, id, workspace_id, :'intake'::uuid FROM projects WHERE id=:'project'::uuid RETURNING anchor")
[[ -n "$ANCHOR" ]]
for path in settings meta states labels cycles modules project-members; do
  code=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/api/public/anchor/$ANCHOR/$path/")
  [[ "$code" == 200 ]] || { echo "✖ anonymous GET $path -> $code" >&2; exit 1; }
done
echo "✔ anonymous board reads -> 200"
code=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/api/public/anchor/does-not-exist/settings/")
[[ "$code" == 404 ]] || { echo "✖ unknown anchor -> $code, expected 404" >&2; exit 1; }
echo "✔ unknown anchor -> 404"
call GET "/api/public/anchor/$ANCHOR/issues/"
PUB_ISSUE=$(psql "$DB" -Atc "select id from issues where project_id='$PROJECT' and deleted_at is null and archived_at is null and not is_draft limit 1")
if [[ -n "$PUB_ISSUE" ]]; then
  call POST "/api/public/anchor/$ANCHOR/issues/$PUB_ISSUE/comments/" '{"comment_html":"<p>hi</p><script>alert(1)</script><img src=x onerror=alert(1)>"}'
  html=$(field '.comment_html')
  [[ "$html" != *script* && "$html" != *onerror* ]] || { echo "✖ comment not sanitized: $html" >&2; exit 1; }
  echo "✔ public comment sanitized"
  PUB_COMMENT_ID=$(field '.id')
fi

# Plane #9498/#9441: public comment endpoints only accept comments on issues of that board's project
FOREIGN_ISSUE=$(psql "$DB" -Atc "select id from issues where project_id != '$PROJECT' and deleted_at is null limit 1")
if [[ -z "$FOREIGN_ISSUE" ]]; then
  FOREIGN_ISSUE="00000000-0000-0000-0000-000000000000"
fi
code=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d '{"comment_html":"<p>leak</p>"}' "$BASE/api/public/anchor/$ANCHOR/issues/$FOREIGN_ISSUE/comments/")
[[ "$code" == 404 ]] || { echo "✖ comment on foreign issue -> $code (expected 404)" >&2; exit 1; }
echo "✔ Plane #9498/#9441: public comment on foreign project issue rejected -> 404"

# Plane #9506: public board voting respects is_votes_enabled
if [[ -n "${PUB_ISSUE:-}" ]]; then
  psql "$DB" -X -q -c "UPDATE deploy_boards SET is_votes_enabled=false WHERE anchor='$ANCHOR'"
  code=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d '{"vote":1}' "$BASE/api/public/anchor/$ANCHOR/issues/$PUB_ISSUE/votes/")
  [[ "$code" == 400 ]] || { echo "✖ vote on votes-disabled board -> $code (expected 400)" >&2; exit 1; }
  psql "$DB" -X -q -c "UPDATE deploy_boards SET is_votes_enabled=true WHERE anchor='$ANCHOR'"
  call POST "/api/public/anchor/$ANCHOR/issues/$PUB_ISSUE/votes/" '{"vote":1}'
  call GET "/api/public/anchor/$ANCHOR/issues/$PUB_ISSUE/votes/"
  jq -e 'length > 0 and all(.[]; has("actor_details") and (.actor_details | has("id")))' <<<"$body" >/dev/null \
    || { echo "✖ Plane #10449: public vote list missing actor_details: $body" >&2; exit 1; }
  call DELETE "/api/public/anchor/$ANCHOR/issues/$PUB_ISSUE/votes/"
  # Draft issue votes stay hidden even when queried by public anchor
  call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"Public Draft Vote"}'
  DRAFT_VOTE_ISSUE=$(field '.id')
  call POST "/api/public/anchor/$ANCHOR/issues/$DRAFT_VOTE_ISSUE/votes/" '{"vote":1}'
  psql "$DB" -X -q -c "UPDATE issues SET is_draft = true WHERE id = '$DRAFT_VOTE_ISSUE'"
  call GET "/api/public/anchor/$ANCHOR/issues/$DRAFT_VOTE_ISSUE/votes/"
  [[ "$body" == "[]" ]] || { echo "✖ Plane #10449: draft issue votes leaked: $body" >&2; exit 1; }
  psql "$DB" -X -q -c "UPDATE issues SET deleted_at = now() WHERE id = '$DRAFT_VOTE_ISSUE'"
  echo "✔ Plane #9506/#10449: public board voting respects is_votes_enabled, scope, and actor_details"
fi

# Plane #10449/#10428: non-project deploy boards do not expose project members, votes, or assets
PAGE_ANCHOR=$(psql "$DB" -X -q -Atc "INSERT INTO deploy_boards (anchor, entity_name, entity_identifier, is_comments_enabled, is_reactions_enabled, is_votes_enabled, is_activity_enabled, is_disabled, view_props, project_id, workspace_id) SELECT replace(gen_random_uuid()::text,'-',''), 'page', gen_random_uuid(), true, true, true, true, false, '{}'::jsonb, id, workspace_id FROM projects WHERE id='$PROJECT' RETURNING anchor")
for ppath in "project-members/" "settings/"; do
  code=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/api/public/anchor/$PAGE_ANCHOR/$ppath")
  [[ "$code" == 404 ]] || { echo "✖ non-project board $ppath -> $code (expected 404)" >&2; exit 1; }
done
psql "$DB" -X -q -c "DELETE FROM deploy_boards WHERE anchor='$PAGE_ANCHOR'"

# Published project boards
call GET "/api/public/workspaces/$SLUG/project-boards/"
jq -e --arg pid "$PROJECT" 'any(.[]; .id == $pid)' <<<"$body" >/dev/null
echo "✔ workspace published project boards listed"

# Public assets: upload slot, upload, mark uploaded, download requires published EXTERNAL comment/issue binding (Plane #10428)
call POST "/api/public/assets/v2/anchor/$ANCHOR/" '{"name":"comment_pub.png","type":"image/png","size":100,"entity_type":"COMMENT_DESCRIPTION"}'
PUB_ASSET_ID=$(field '.asset_id')
PUB_TOKEN=$(field '.upload_data.fields.token')
code=$(curl -s -o /dev/null -w '%{http_code}' -F "token=$PUB_TOKEN" -F "file=@-;filename=comment_pub.png" "$BASE/api/assets/v2/upload/$PUB_ASSET_ID/" <<< "public image data")
[[ "$code" == 204 ]] || { echo "✖ public upload -> $code" >&2; exit 1; }
call PATCH "/api/public/assets/v2/anchor/$ANCHOR/$PUB_ASSET_ID/" '{}'
unbound_code=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/api/public/assets/v2/anchor/$ANCHOR/$PUB_ASSET_ID/")
[[ "$unbound_code" == 404 ]] || { echo "✖ unbound public asset download -> $unbound_code (expected 404)" >&2; exit 1; }
echo "✔ Plane #10428: unbound public COMMENT_DESCRIPTION asset rejected -> 404"
# Plane #10681: signed-in uploader can fetch their own unbound COMMENT_DESCRIPTION asset
uploader_code=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' "$BASE/api/public/assets/v2/anchor/$ANCHOR/$PUB_ASSET_ID/")
[[ "$uploader_code" == 200 ]] || { echo "✖ Plane #10681: uploader GET unbound comment asset -> $uploader_code (expected 200)" >&2; exit 1; }
echo "✔ Plane #10681: uploader GET unbound COMMENT_DESCRIPTION asset -> 200"

# Plane #10099: public Space asset writes scoped to the uploader. A second user (same password hash as the
# smoke admin) is created here so the check does not depend on how the database was seeded.
other_email="pub-other-$RANDOM-$RANDOM@example.com"
echo "INSERT INTO users (id, email, username, password, display_name, token, is_active, last_login_medium, token_updated_at) SELECT gen_random_uuid(), :'email', gen_random_uuid()::text, password, 'Other', gen_random_uuid()::text, true, 'email', now() FROM users WHERE email = :'admin'" | psql "$DB" -X -q -v ON_ERROR_STOP=1 -v email="$other_email" -v admin="$EMAIL"
other_jar=$(mktemp)
curl -s -c "$other_jar" -d "email=$other_email&password=$PASSWORD" "$BASE/auth/sign-in/" >/dev/null
code=$(curl -s -b "$other_jar" -o /dev/null -w '%{http_code}' -X PATCH "$BASE/api/public/assets/v2/anchor/$ANCHOR/$PUB_ASSET_ID/")
[[ "$code" == 404 ]] || { echo "✖ other user PATCH public asset -> $code (expected 404)" >&2; exit 1; }
code=$(curl -s -b "$other_jar" -o /dev/null -w '%{http_code}' -X DELETE "$BASE/api/public/assets/v2/anchor/$ANCHOR/$PUB_ASSET_ID/")
[[ "$code" == 404 ]] || { echo "✖ other user DELETE public asset -> $code (expected 404)" >&2; exit 1; }
code=$(curl -s -b "$other_jar" -o /dev/null -w '%{http_code}' "$BASE/api/public/assets/v2/anchor/$ANCHOR/$PUB_ASSET_ID/")
[[ "$code" == 404 ]] || { echo "✖ Plane #10681: other user GET unbound comment asset -> $code (expected 404)" >&2; exit 1; }
code=$(curl -s -b "$other_jar" -o /dev/null -w '%{http_code}' -X POST "$BASE/api/public/assets/v2/anchor/$ANCHOR/restore/$PUB_ASSET_ID/")
[[ "$code" == 404 ]] || { echo "✖ other user restore public asset -> $code (expected 404)" >&2; exit 1; }

# Plane #10731 (reverts #10402): anonymous anchor lookup allowed for published boards; unpublished -> 404
call GET "/api/public/workspaces/$SLUG/projects/$PROJECT/anchor/"
[[ "$(field '.anchor')" == "$ANCHOR" ]] || { echo "✖ member anchor lookup mismatch" >&2; exit 1; }
anon_out=$(curl -s -w '\n%{http_code}' "$BASE/api/public/workspaces/$SLUG/projects/$PROJECT/anchor/")
anon_code=${anon_out##*$'\n'}
anon_body=${anon_out%$'\n'*}
[[ "$anon_code" == 200 ]] && jq -e --arg a "$ANCHOR" '.anchor == $a' <<<"$anon_body" >/dev/null \
  || { echo "✖ Plane #10731: anonymous anchor lookup -> $anon_code $anon_body" >&2; exit 1; }
ANCHOR_WS_ID=$(psql "$DB" -X -q -Atc "SELECT workspace_id FROM projects WHERE id='$PROJECT'")
UNPUB_PROJ=$(psql "$DB" -X -q -Atc "
  WITH u AS (SELECT id FROM users WHERE email='$other_email'),
  wm AS (INSERT INTO workspace_members (id, workspace_id, member_id, role, is_active, created_at, updated_at) SELECT gen_random_uuid(), '$ANCHOR_WS_ID', u.id, 15, true, now(), now() FROM u ON CONFLICT DO NOTHING),
  p AS (INSERT INTO projects (id, name, identifier, workspace_id, network, created_at, updated_at) VALUES (gen_random_uuid(), 'Unpublished Smoke', 'UNPSMK', '$ANCHOR_WS_ID', 0, now(), now()) RETURNING id),
  pm AS (INSERT INTO project_members (id, workspace_id, project_id, member_id, role, is_active, sort_order, created_at, updated_at) SELECT gen_random_uuid(), '$ANCHOR_WS_ID', p.id, u.id, 15, true, 65535, now(), now() FROM p, u)
  SELECT id FROM p
")
unpub_code=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/api/public/workspaces/$SLUG/projects/$UNPUB_PROJ/anchor/")
[[ "$unpub_code" == 404 ]] || { echo "✖ Plane #10731: unpublished anon anchor lookup -> $unpub_code (expected 404)" >&2; exit 1; }
unpub_mem_code=$(curl -s -b "$other_jar" -o /dev/null -w '%{http_code}' "$BASE/api/public/workspaces/$SLUG/projects/$UNPUB_PROJ/anchor/")
[[ "$unpub_mem_code" == 404 ]] || { echo "✖ Plane #10731: unpublished member anchor lookup -> $unpub_mem_code (expected 404)" >&2; exit 1; }
psql "$DB" -X -q -c "DELETE FROM project_members WHERE project_id = '$UNPUB_PROJ'; DELETE FROM workspace_members WHERE workspace_id='$ANCHOR_WS_ID' AND member_id=(SELECT id FROM users WHERE email='$other_email'); DELETE FROM projects WHERE id='$UNPUB_PROJ';"
echo "✔ Plane #10731: anonymous anchor lookup allowed for published boards, 404 for unpublished"

# Plane #10584/#10785: public DELETE and bulk bind reject ISSUE_DESCRIPTION assets -> 404
if [[ -n "${PUB_ISSUE:-}" ]]; then
  call POST "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/" "{\"name\":\"idesc.png\",\"type\":\"image/png\",\"size\":5,\"entity_type\":\"ISSUE_DESCRIPTION\",\"entity_identifier\":\"$PUB_ISSUE\"}"
  IDESC_ASSET=$(field '.asset_id')
  IDESC_TOK=$(field '.upload_data.fields.token')
  curl -s -o /dev/null -F "token=$IDESC_TOK" -F "file=@-;filename=idesc.png" "$BASE/api/assets/v2/upload/$IDESC_ASSET/" <<< "idesc"
  call PATCH "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/$IDESC_ASSET/" '{}'
  code=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' -X DELETE "$BASE/api/public/assets/v2/anchor/$ANCHOR/$IDESC_ASSET/")
  [[ "$code" == 404 ]] || { echo "✖ Plane #10584: public DELETE ISSUE_DESCRIPTION asset -> $code (expected 404)" >&2; exit 1; }
  if [[ -n "${PUB_COMMENT_ID:-}" ]]; then
    code=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d "{\"asset_ids\":[\"$IDESC_ASSET\"]}" "$BASE/api/public/assets/v2/anchor/$ANCHOR/$PUB_COMMENT_ID/bulk/")
    [[ "$code" == 404 ]] || { echo "✖ Plane #10785: public bulk bind ISSUE_DESCRIPTION asset -> $code (expected 404)" >&2; exit 1; }
  fi
  call DELETE "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/$IDESC_ASSET/"
  echo "✔ Plane #10584/#10785: public DELETE/bulk reject ISSUE_DESCRIPTION assets -> 404"
fi

# Plane #10593: ?subscriber=<uuid> ignored on public issues list
pub_all=$(curl -fsS "$BASE/api/public/anchor/$ANCHOR/issues/" | jq -c '.results | length')
pub_sub=$(curl -fsS "$BASE/api/public/anchor/$ANCHOR/issues/?subscriber=00000000-0000-0000-0000-000000000099" | jq -c '.results | length')
[[ "$pub_all" == "$pub_sub" ]] || { echo "✖ Plane #10593: ?subscriber filtered public issues ($pub_all vs $pub_sub)" >&2; exit 1; }
echo "✔ Plane #10593: subscriber filter ignored on public issues list"

echo "✔ Plane #10099: public Space asset writes scoped to uploader"

if [[ -n "${PUB_COMMENT_ID:-}" ]]; then
  call POST "/api/public/assets/v2/anchor/$ANCHOR/$PUB_COMMENT_ID/bulk/" "{\"asset_ids\":[\"$PUB_ASSET_ID\"]}"
  echo "✔ public asset bulk bind -> 204"
  got=$(curl -s "$BASE/api/public/assets/v2/anchor/$ANCHOR/$PUB_ASSET_ID/")
  [[ "$got" == "public image data" ]] || { echo "✖ bound public asset download returned: $got" >&2; exit 1; }
  echo "✔ public asset download roundtrip -> 200"
  # INTERNAL comment asset stays hidden (404) through the public anchor endpoint
  call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/$PUB_ISSUE/comments/" '{"comment_html":"<p>internal</p>","access":"INTERNAL"}'
  INT_COMMENT_ID=$(field '.id')
  call POST "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/" "{\"name\":\"int.png\",\"type\":\"image/png\",\"size\":5,\"entity_type\":\"COMMENT_DESCRIPTION\",\"entity_identifier\":\"$INT_COMMENT_ID\"}"
  INT_ASSET_ID=$(field '.asset_id')
  INT_TOK=$(field '.upload_data.fields.token')
  curl -s -o /dev/null -F "token=$INT_TOK" -F "file=@-;filename=int.png" "$BASE/api/assets/v2/upload/$INT_ASSET_ID/" <<< "int"
  call PATCH "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/$INT_ASSET_ID/" '{}'
  int_code=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/api/public/assets/v2/anchor/$ANCHOR/$INT_ASSET_ID/")
  [[ "$int_code" == 404 ]] || { echo "✖ INTERNAL comment asset leaked on public anchor -> $int_code" >&2; exit 1; }
  call DELETE "/api/assets/v2/workspaces/$SLUG/projects/$PROJECT/$INT_ASSET_ID/"
  call DELETE "/api/workspaces/$SLUG/projects/$PROJECT/issues/$PUB_ISSUE/comments/$INT_COMMENT_ID/"
  echo "✔ Plane #10428: INTERNAL comment asset hidden -> 404"
fi

call DELETE "/api/public/assets/v2/anchor/$ANCHOR/$PUB_ASSET_ID/"
call POST "/api/public/assets/v2/anchor/$ANCHOR/restore/$PUB_ASSET_ID/"
call DELETE "/api/public/assets/v2/anchor/$ANCHOR/$PUB_ASSET_ID/"
echo "✔ public asset delete & restore -> ok"

# Public intake issues: create, retrieve, patch, delete
call POST "/api/public/anchor/$ANCHOR/intakes/$INTAKE_ID/intake-issues/" '{"issue":{"name":"Public intake report","priority":"medium"}}'
PUB_INTAKE_PK=$(field '.bridge_id')

# Plane #10512: intake reads require auth and are limited to author & board intake_id; comments/reactions require board-visible issue
code=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/api/public/anchor/$ANCHOR/intakes/$INTAKE_ID/intake-issues/")
[[ "$code" == 401 ]] || { echo "✖ Plane #10512: anon intake list -> $code (expected 401)" >&2; exit 1; }
code=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' "$BASE/api/public/anchor/$ANCHOR/intakes/00000000-0000-0000-0000-000000000000/intake-issues/")
[[ "$code" == 404 ]] || { echo "✖ Plane #10512: foreign intake list -> $code (expected 404)" >&2; exit 1; }
code=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' "$BASE/api/public/anchor/$ANCHOR/intakes/00000000-0000-0000-0000-000000000000/intake-issues/$PUB_INTAKE_PK/")
[[ "$code" == 404 ]] || { echo "✖ Plane #10512: foreign intake retrieve -> $code (expected 404)" >&2; exit 1; }
other_intake_list=$(curl -fsS -b "$other_jar" "$BASE/api/public/anchor/$ANCHOR/intakes/$INTAKE_ID/intake-issues/")
[[ "$other_intake_list" == "[]" ]] || { echo "✖ Plane #10512: other user saw intake list: $other_intake_list" >&2; exit 1; }
code=$(curl -s -b "$other_jar" -o /dev/null -w '%{http_code}' "$BASE/api/public/anchor/$ANCHOR/intakes/$INTAKE_ID/intake-issues/$PUB_INTAKE_PK/")
[[ "$code" == 404 ]] || { echo "✖ Plane #10512: other user retrieve intake -> $code (expected 404)" >&2; exit 1; }

if [[ -n "${PUB_ISSUE:-}" && -n "${PUB_COMMENT_ID:-}" ]]; then
  # Plane #10542: public-board comment HTML is sanitized on create & update
  pub_xss=$(curl -fsS -b "$jar" -X POST -H 'content-type: application/json' \
    -d '{"comment_html":"<p>safe</p><script>alert(1)</script><img src=\"x\" onerror=\"alert(2)\">"}' \
    "$BASE/api/public/anchor/$ANCHOR/issues/$PUB_ISSUE/comments/")
  pub_xss_id=$(jq -r '.id' <<<"$pub_xss")
  pub_xss_html=$(jq -r '.comment_html' <<<"$pub_xss")
  [[ "$pub_xss_html" != *"<script"* && "$pub_xss_html" != *"onerror"* && "$pub_xss_html" == *"safe"* ]] \
    || { echo "✖ Plane #10542: public comment XSS leaked: $pub_xss_html" >&2; exit 1; }
  pub_xss_upd=$(curl -fsS -b "$jar" -X PATCH -H 'content-type: application/json' \
    -d '{"comment_html":"<p>updated</p><a href=\"javascript:alert(3)\">x</a>"}' \
    "$BASE/api/public/anchor/$ANCHOR/issues/$PUB_ISSUE/comments/$pub_xss_id/" | jq -r '.comment_html')
  [[ "$pub_xss_upd" != *"javascript:"* && "$pub_xss_upd" == *"updated"* ]] \
    || { echo "✖ Plane #10542: public comment patch XSS leaked: $pub_xss_upd" >&2; exit 1; }

  # Plane #10574: public reactions require decimal emoji code points
  code=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d '{"reaction":"constructor"}' "$BASE/api/public/anchor/$ANCHOR/comments/$PUB_COMMENT_ID/reactions/")
  [[ "$code" == 400 ]] || { echo "✖ Plane #10574: public comment bad reaction -> $code (expected 400)" >&2; exit 1; }
  code=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d '{"reaction":"__proto__"}' "$BASE/api/public/anchor/$ANCHOR/issues/$PUB_ISSUE/reactions/")
  [[ "$code" == 400 ]] || { echo "✖ Plane #10574: public issue bad reaction -> $code (expected 400)" >&2; exit 1; }

  call POST "/api/public/anchor/$ANCHOR/comments/$PUB_COMMENT_ID/reactions/" '{"reaction":"128077"}'
  psql "$DB" -X -q -c "UPDATE issues SET is_draft = true WHERE id = '$PUB_ISSUE'"
  [[ $(curl -fsS "$BASE/api/public/anchor/$ANCHOR/issues/$PUB_ISSUE/comments/") == "[]" ]] \
    || { echo "✖ Plane #10512: draft issue comments leaked on board" >&2; exit 1; }
  [[ $(curl -fsS "$BASE/api/public/anchor/$ANCHOR/comments/$PUB_COMMENT_ID/reactions/") == "[]" ]] \
    || { echo "✖ Plane #10512: draft issue comment reactions leaked on board" >&2; exit 1; }
  code=$(curl -s -b "$jar" -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d '{"reaction":"128512"}' "$BASE/api/public/anchor/$ANCHOR/comments/$PUB_COMMENT_ID/reactions/")
  [[ "$code" == 404 ]] || { echo "✖ Plane #10512: react to draft comment -> $code (expected 404)" >&2; exit 1; }
  psql "$DB" -X -q -c "UPDATE issues SET is_draft = false WHERE id = '$PUB_ISSUE'"
  call DELETE "/api/public/anchor/$ANCHOR/comments/$PUB_COMMENT_ID/reactions/128077/"
fi
rm -f "$other_jar"
echo "✔ Plane #10512: public intake ownership & board-visible comment/reaction scope verified"

call GET "/api/public/anchor/$ANCHOR/intakes/$INTAKE_ID/intake-issues/$PUB_INTAKE_PK/"
[[ "$(field '.bridge_id')" == "$PUB_INTAKE_PK" ]]
call PATCH "/api/public/anchor/$ANCHOR/intakes/$INTAKE_ID/intake-issues/$PUB_INTAKE_PK/" '{"issue":{"name":"Updated intake report"}}'
[[ "$(field '.name')" == "Updated intake report" ]]
call DELETE "/api/public/anchor/$ANCHOR/intakes/$INTAKE_ID/intake-issues/$PUB_INTAKE_PK/"
echo "✔ public intake-issue CRUD -> ok"

psql "$DB" -X -q -c "UPDATE deploy_boards SET deleted_at=now() WHERE anchor='$ANCHOR'"
