# Notifications reach assigned and mentioned project members, never their actor.
NT_DB=${DATABASE_URL:-postgres://localhost/saturn}
NT_USER=$(psql "$NT_DB" -X -q -v ON_ERROR_STOP=1 -At -v email="$EMAIL" <<< "INSERT INTO users (email,username,password,display_name) SELECT gen_random_uuid()::text || '@smoke.invalid',gen_random_uuid()::text,password,'Notification member' FROM users WHERE email=:'email' RETURNING id")
NT_EMAIL=$(psql "$NT_DB" -X -q -v ON_ERROR_STOP=1 -At -v id="$NT_USER" <<< "SELECT email FROM users WHERE id=:'id'::uuid")
psql "$NT_DB" -X -q -v ON_ERROR_STOP=1 -v id="$NT_USER" -v slug="$SLUG" <<< "INSERT INTO workspace_members (workspace_id,member_id,role) SELECT id,:'id'::uuid,15 FROM workspaces WHERE slug=:'slug'"
call POST "/api/workspaces/$SLUG/projects/$PROJECT/members/" '{"members":[{"member_id":"'"$NT_USER"'","role":15}]}'
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"Notification smoke","assignee_ids":["'"$NT_USER"'"]}'
NT_ISSUE=$(field '.id')
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/issues/$NT_ISSUE/" '{"priority":"high"}'
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/$NT_ISSUE/comments/" '{"comment_html":"<mention-component entity_identifier=\"'"$NT_USER"'\" entity_name=\"user_mention\"></mention-component>"}'
NT_JAR=$(mktemp)
nt_redirect=$(curl -s -o /dev/null -w '%{redirect_url}' -c "$NT_JAR" -d "email=$NT_EMAIL&password=$PASSWORD" "$BASE/auth/sign-in/")
[[ "$nt_redirect" != *error_code* ]]
for _ in {1..50}; do
  NT_COUNT=$(psql "$NT_DB" -X -q -At -v issue="$NT_ISSUE" -v user="$NT_USER" <<< "SELECT count(*) FROM notifications WHERE entity_identifier=:'issue'::uuid AND receiver_id=:'user'::uuid")
  [[ "$NT_COUNT" -ge 2 ]] && break
  sleep 0.1
done
nt_body=$(curl -fsS -b "$NT_JAR" "$BASE/api/workspaces/$SLUG/users/notifications/?type=assigned")
jq -e --arg id "$NT_ISSUE" 'any(.results[]; .entity_identifier == $id)' <<<"$nt_body" >/dev/null
nt_body=$(curl -fsS -b "$NT_JAR" "$BASE/api/workspaces/$SLUG/users/notifications/?mentioned=true")
jq -e --arg id "$NT_ISSUE" 'any(.results[]; .entity_identifier == $id and (.sender | contains("mentioned")))' <<<"$nt_body" >/dev/null
[[ $(psql "$NT_DB" -X -q -At -v issue="$NT_ISSUE" -v user="$NT_USER" <<< "SELECT count(*) FROM email_notification_logs WHERE entity_identifier=:'issue'::uuid AND receiver_id=:'user'::uuid") -ge 1 ]]
[[ $(psql "$NT_DB" -X -q -At -v issue="$NT_ISSUE" <<< "SELECT count(*) FROM notifications WHERE entity_identifier=:'issue'::uuid AND receiver_id=triggered_by_id") == 0 ]]
# Rules verified against a live Plane worker: issue creation itself does not notify, comment mentions
# name the actor, mention emails use field "mention", in-app data carries no activity_time.
[[ $(psql "$NT_DB" -X -q -At -v issue="$NT_ISSUE" <<< "SELECT count(*) FROM notifications WHERE entity_identifier=:'issue'::uuid AND data->'issue_activity'->>'verb'='created' AND coalesce(data->'issue_activity'->>'field','')=''") == 0 ]] || { echo "✖ issue creation must not notify" >&2; exit 1; }
[[ $(psql "$NT_DB" -X -q -At -v issue="$NT_ISSUE" <<< "SELECT count(*) FROM notifications WHERE entity_identifier=:'issue'::uuid AND sender LIKE '%mentioned' AND message::text LIKE '%has mentioned you in a comment in issue%'") -ge 1 ]] || { echo "✖ comment mention message" >&2; exit 1; }
[[ $(psql "$NT_DB" -X -q -At -v issue="$NT_ISSUE" <<< "SELECT count(*) FROM email_notification_logs WHERE entity_identifier=:'issue'::uuid AND data->'issue_activity'->>'field'='mention'") -ge 1 ]] || { echo "✖ mention email field" >&2; exit 1; }
[[ $(psql "$NT_DB" -X -q -At -v issue="$NT_ISSUE" <<< "SELECT count(*) FROM notifications WHERE entity_identifier=:'issue'::uuid AND data->'issue_activity' ? 'activity_time'") == 0 ]] || { echo "✖ in-app data has activity_time" >&2; exit 1; }
echo "✔ notifications follow Plane rules (no create notice, mention message/email shape)"
rm -f "$NT_JAR"

# Plane #10498: restricted guest gets no notifications, emails, or mention auto-subscriptions on another member's issue
psql "$NT_DB" -X -q -c "UPDATE projects SET guest_view_all_features = false WHERE id = '$PROJECT'"
NT_GUEST=$(psql "$NT_DB" -X -q -v ON_ERROR_STOP=1 -At -v email="$EMAIL" -v slug="$SLUG" -v pid="$PROJECT" <<< "
  WITH u AS (
    INSERT INTO users (email, username, password, display_name)
    SELECT gen_random_uuid()::text || '@smoke.invalid', gen_random_uuid()::text, password, 'RestrictedGuest'
    FROM users WHERE email = :'email' RETURNING id
  ),
  wm AS (
    INSERT INTO workspace_members (workspace_id, member_id, role)
    SELECT w.id, u.id, 15 FROM workspaces w, u WHERE w.slug = :'slug'
  ),
  pm AS (
    INSERT INTO project_members (workspace_id, project_id, member_id, role, is_active)
    SELECT w.id, :'pid'::uuid, u.id, 5, true FROM workspaces w, u WHERE w.slug = :'slug'
  )
  SELECT id FROM u
" | head -1)
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"Restricted guest hidden issue"}'
NT_HIDDEN_ISSUE=$(field '.id')
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/$NT_HIDDEN_ISSUE/comments/" '{"comment_html":"<p><mention-component entity_identifier=\"'"$NT_GUEST"'\" entity_name=\"user_mention\"></mention-component></p>"}'
call PATCH "/api/workspaces/$SLUG/projects/$PROJECT/issues/$NT_HIDDEN_ISSUE/" '{"description_html":"<p><mention-component entity_identifier=\"'"$NT_GUEST"'\" entity_name=\"user_mention\"></mention-component></p>"}'
# Pre-subscribe guest manually, then update -> still no notifications/emails
psql "$NT_DB" -X -q -c "INSERT INTO issue_subscribers (issue_id, project_id, workspace_id, subscriber_id) SELECT '$NT_HIDDEN_ISSUE', project_id, workspace_id, '$NT_GUEST' FROM issues WHERE id = '$NT_HIDDEN_ISSUE' ON CONFLICT DO NOTHING"
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/$NT_HIDDEN_ISSUE/comments/" '{"comment_html":"<p>Update while pre-subscribed</p>"}'
# Allow async notification dispatch to run (confirming member notification also exists on another issue/mention)
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/$NT_HIDDEN_ISSUE/comments/" '{"comment_html":"<p><mention-component entity_identifier=\"'"$NT_USER"'\" entity_name=\"user_mention\"></mention-component></p>"}'
for _ in {1..50}; do
  M_CNT=$(psql "$NT_DB" -X -q -At -v issue="$NT_HIDDEN_ISSUE" -v user="$NT_USER" <<< "SELECT count(*) FROM notifications WHERE entity_identifier = :'issue'::uuid AND receiver_id = :'user'::uuid")
  [[ "$M_CNT" -ge 1 ]] && break
  sleep 0.1
done
[[ "$M_CNT" -ge 1 ]] || { echo "✖ member notification did not arrive" >&2; exit 1; }
[[ $(psql "$NT_DB" -X -q -At -v issue="$NT_HIDDEN_ISSUE" -v g="$NT_GUEST" <<< "SELECT count(*) FROM notifications WHERE entity_identifier = :'issue'::uuid AND receiver_id = :'g'::uuid") == 0 ]] \
  || { echo "✖ Plane #10498: restricted guest received notification" >&2; exit 1; }
[[ $(psql "$NT_DB" -X -q -At -v issue="$NT_HIDDEN_ISSUE" -v g="$NT_GUEST" <<< "SELECT count(*) FROM email_notification_logs WHERE entity_identifier = :'issue'::uuid AND receiver_id = :'g'::uuid") == 0 ]] \
  || { echo "✖ Plane #10498: restricted guest received email log" >&2; exit 1; }
# Guest IS notified on a work item they created
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/" '{"name":"Guest own item"}'
NT_OWN_ISSUE=$(field '.id')
psql "$NT_DB" -X -q -c "UPDATE issues SET created_by_id = '$NT_GUEST' WHERE id = '$NT_OWN_ISSUE'"
call POST "/api/workspaces/$SLUG/projects/$PROJECT/issues/$NT_OWN_ISSUE/comments/" '{"comment_html":"<p><mention-component entity_identifier=\"'"$NT_GUEST"'\" entity_name=\"user_mention\"></mention-component></p>"}'
for _ in {1..50}; do
  G_OWN_CNT=$(psql "$NT_DB" -X -q -At -v issue="$NT_OWN_ISSUE" -v g="$NT_GUEST" <<< "SELECT count(*) FROM notifications WHERE entity_identifier = :'issue'::uuid AND receiver_id = :'g'::uuid")
  [[ "$G_OWN_CNT" -ge 1 ]] && break
  sleep 0.1
done
[[ "$G_OWN_CNT" -ge 1 ]] || { echo "✖ Plane #10498: guest missed notification on own work item" >&2; exit 1; }
psql "$NT_DB" -X -q -c "DELETE FROM notifications WHERE entity_identifier IN ('$NT_HIDDEN_ISSUE', '$NT_OWN_ISSUE'); DELETE FROM email_notification_logs WHERE entity_identifier IN ('$NT_HIDDEN_ISSUE', '$NT_OWN_ISSUE'); DELETE FROM issue_subscribers WHERE issue_id IN ('$NT_HIDDEN_ISSUE', '$NT_OWN_ISSUE'); DELETE FROM project_members WHERE member_id = '$NT_GUEST'; DELETE FROM workspace_members WHERE member_id = '$NT_GUEST';"
echo "✔ Plane #10498: restricted guest notification/email/subscription scoping verified"
