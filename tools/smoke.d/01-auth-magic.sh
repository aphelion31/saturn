# Magic credentials and password reset against the isolated smoke database.
psql "$DATABASE_URL" -q -c "UPDATE instance_configurations SET value='1' WHERE key='ENABLE_MAGIC_LINK_LOGIN'" >/dev/null
magic_email="magic-$RANDOM@example.com"
call POST /auth/magic-generate/ "{\"email\":\"$magic_email\"}"
magic_key=$(field '.key')
magic_code=$(psql "$DATABASE_URL" -Atc "SELECT token FROM saturn_magic_codes WHERE key = 'magic_$magic_email'")
loc=$(curl -s -o /dev/null -w '%{redirect_url}' -d "email=$magic_email&code=000000" "$BASE/auth/magic-sign-up/")
[[ "$loc" == *error_code=* ]] || { echo 'wrong code accepted' >&2; exit 1; }
loc=$(curl -s -o /dev/null -w '%{redirect_url}' -d "email=$magic_email&code=$magic_code" "$BASE/auth/magic-sign-up/")
[[ "$loc" != *error_code=* ]] || { echo "magic signup failed: $loc" >&2; exit 1; }
call POST /auth/magic-generate/ "{\"email\":\"$magic_email\"}"
magic_code=$(psql "$DATABASE_URL" -Atc "SELECT token FROM saturn_magic_codes WHERE key = 'magic_$magic_email'")
loc=$(curl -s -o /dev/null -w '%{redirect_url}' -d "email=$magic_email&code=$magic_code" "$BASE/auth/magic-sign-in/")
[[ "$loc" != *error_code=* ]] || { echo "magic signin failed: $loc" >&2; exit 1; }
call POST /auth/forgot-password/ "{\"email\":\"$magic_email\"}"
known=$body
call POST /auth/forgot-password/ '{"email":"absent@example.com"}'
[[ "$known" == "$body" ]] || { echo 'forgot password responses differ' >&2; exit 1; }
uid=$(psql "$DATABASE_URL" -Atc "SELECT id FROM users WHERE email = '$magic_email'")
reset_token=$(psql "$DATABASE_URL" -Atc "SELECT token FROM saturn_magic_codes WHERE key = 'reset:$uid'")
uidb64=$(printf %s "$uid" | base64 | tr '+/' '-_' | tr -d '=\n')
loc=$(curl -s -o /dev/null -w '%{redirect_url}' -d 'password=Saturn-rocks-2027&confirm_password=Saturn-rocks-2027' "$BASE/auth/reset-password/$uidb64/$reset_token/")
[[ "$loc" == *success=True* ]] || { echo "reset failed: $loc" >&2; exit 1; }
status=$(curl -s -o /dev/null -w '%{http_code}' -b "$jar" -H 'content-type: application/json' -d '{"old_password":"wrong","new_password":"Saturn-rocks-2027"}' "$BASE/auth/change-password/")
[[ "$status" == 400 ]] || { echo "wrong password returned $status" >&2; exit 1; }

# Plane #10533: claiming unverified password account via magic sign-in or password reset revokes old password, sessions & API tokens
claim_email="claim-$RANDOM-$RANDOM@example.com"
claim_jar=$(mktemp)
curl -fsS -H 'content-type: application/json' -d '{"email":"'"$claim_email"'"}' "$BASE/auth/magic-generate/" >/dev/null
claim_init_code=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT token FROM saturn_magic_codes WHERE key = 'magic_$claim_email'")
curl -s -o /dev/null -c "$claim_jar" -d "email=$claim_email&code=$claim_init_code" "$BASE/auth/magic-sign-up/"
claim_uid=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT id FROM users WHERE email = '$claim_email'")
[[ -n "$claim_uid" ]] || { echo "✖ Plane #10533: sign-up user not created" >&2; exit 1; }
psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -c "UPDATE users SET is_email_verified = false, is_password_autoset = false WHERE id = '$claim_uid'"
claim_tok=$(curl -fsS -b "$claim_jar" -H 'content-type: application/json' -d '{"label":"unverified-tok"}' "$BASE/api/users/api-tokens/" | jq -r '.token')
[[ -n "$claim_tok" && "$claim_tok" != "null" ]] || { echo "✖ Plane #10533: token create failed" >&2; exit 1; }
curl -fsS -H 'content-type: application/json' -d '{"email":"'"$claim_email"'"}' "$BASE/auth/magic-generate/" >/dev/null
claim_code=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT token FROM saturn_magic_codes WHERE key = 'magic_$claim_email'")
claim_magic_jar=$(mktemp)
claim_pw_before=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT password FROM users WHERE id = '$claim_uid'")
loc=$(curl -s -o /dev/null -w '%{redirect_url}' -c "$claim_magic_jar" -d "email=$claim_email&code=$claim_code" "$BASE/auth/magic-sign-in/")
[[ "$loc" != *error_code* ]] || { echo "✖ Plane #10533: magic claim failed -> $loc" >&2; exit 1; }
claim_pw_after=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT password FROM users WHERE id = '$claim_uid'")
[[ -n "$claim_pw_after" && "$claim_pw_after" != "$claim_pw_before" ]] || { echo "✖ Plane #10533: password hash was not rotated" >&2; exit 1; }
[[ "$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT is_password_autoset::text || ',' || is_email_verified::text FROM users WHERE id = '$claim_uid'")" == "true,true" ]] \
  || { echo "✖ Plane #10533: expected is_password_autoset=true,is_email_verified=true" >&2; exit 1; }
[[ $(curl -s -o /dev/null -w '%{http_code}' -b "$claim_jar" "$BASE/api/users/me/") == 401 ]] || { echo "✖ Plane #10533: old session not revoked" >&2; exit 1; }
[[ $(curl -s -o /dev/null -w '%{http_code}' -H "X-Api-Key: $claim_tok" "$BASE/api/users/me/") == 401 ]] || { echo "✖ Plane #10533: old API token not revoked" >&2; exit 1; }
curl -fsS -b "$claim_magic_jar" "$BASE/api/users/api-tokens/" | jq -e 'any(.[]; .label=="unverified-tok" and .is_active==false)' >/dev/null \
  || { echo "✖ Plane #10533: API token not marked inactive" >&2; exit 1; }
psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -c "UPDATE users SET is_email_verified = false WHERE id = '$claim_uid'"
claim_tok2=$(curl -fsS -b "$claim_magic_jar" -H 'content-type: application/json' -d '{"label":"unverified-reset-tok"}' "$BASE/api/users/api-tokens/" | jq -r '.token')
curl -fsS -H 'content-type: application/json' -d '{"email":"'"$claim_email"'"}' "$BASE/auth/forgot-password/" >/dev/null
rtok=$(psql "${DATABASE_URL:-postgres://localhost/saturn}" -Atc "SELECT token FROM saturn_magic_codes WHERE key = 'reset:$claim_uid'")
uidb64=$(printf '%s' "$claim_uid" | base64 | tr -d '=\n' | tr '+/' '-_')
reset_loc=$(curl -s -o /dev/null -w '%{redirect_url}' -d "password=ResetPass-2026!&confirm_password=ResetPass-2026!" "$BASE/auth/reset-password/$uidb64/$rtok/")
[[ "$reset_loc" == *success=True* ]] || { echo "✖ Plane #10533: reset failed -> $reset_loc" >&2; exit 1; }
[[ $(curl -s -o /dev/null -w '%{http_code}' -b "$claim_magic_jar" "$BASE/api/users/me/") == 401 ]] || { echo "✖ Plane #10533: reset did not revoke session" >&2; exit 1; }
[[ $(curl -s -o /dev/null -w '%{http_code}' -H "X-Api-Key: $claim_tok2" "$BASE/api/users/me/") == 401 ]] || { echo "✖ Plane #10533: reset did not revoke API token" >&2; exit 1; }
rm -f "$claim_jar" "$claim_magic_jar"
psql "${DATABASE_URL:-postgres://localhost/saturn}" -X -q -c "DELETE FROM api_tokens WHERE user_id='$claim_uid'; DELETE FROM profiles WHERE user_id='$claim_uid'; DELETE FROM user_notification_preferences WHERE user_id='$claim_uid'; DELETE FROM users WHERE id='$claim_uid'"
echo '✔ Plane #10533: unverified account claim revokes password, sessions & API tokens'

# Plane #10448: invalid uid/token + reset-password redirect throttling across app and space
for reset_path in /auth/reset-password/ /auth/spaces/reset-password/; do
  res=$(curl -s -o /dev/null -w '%{http_code}\n%{redirect_url}' -d 'password=a-Much-Stronger-Pass-2024!' "$BASE${reset_path}MQ/invalid-token/")
  code=${res%%$'\n'*}
  loc=${res#*$'\n'}
  [[ "$code" == 302 ]] || { echo "reset-password $reset_path expected 302, got $code" >&2; exit 1; }
  [[ "$loc" != *RATE_LIMIT_EXCEEDED* ]] || { echo "reset-password $reset_path unexpectedly rate limited on first hit: $loc" >&2; exit 1; }
  if [[ "$reset_path" == /auth/spaces/* ]]; then
    [[ "$loc" == *EXPIRED_PASSWORD_TOKEN* ]] || { echo "space invalid uid expected EXPIRED_PASSWORD_TOKEN, got: $loc" >&2; exit 1; }
  else
    [[ "$loc" == *INVALID_PASSWORD_TOKEN* ]] || { echo "app invalid uid expected INVALID_PASSWORD_TOKEN, got: $loc" >&2; exit 1; }
  fi
done

if [[ "${SATURN_RATE_LIMIT:-1}" != "0" ]]; then
  rl_loc=""
  for i in $(seq 1 12); do
    res=$(curl -s -o /dev/null -w '%{http_code}\n%{redirect_url}' -d 'password=a-Much-Stronger-Pass-2024!' "$BASE/auth/reset-password/MQ/invalid-token/")
    code=${res%%$'\n'*}
    loc=${res#*$'\n'}
    if [[ "$loc" == *RATE_LIMIT_EXCEEDED* ]]; then
      [[ "$code" == 302 ]] || { echo "reset-password rate limit expected 302, got $code" >&2; exit 1; }
      rl_loc="$loc"
      break
    fi
  done
  [[ -n "$rl_loc" ]] || { echo 'reset-password did not trigger RATE_LIMIT_EXCEEDED redirect' >&2; exit 1; }
  space_res=$(curl -s -o /dev/null -w '%{http_code}\n%{redirect_url}' -d 'password=a-Much-Stronger-Pass-2024!' "$BASE/auth/spaces/reset-password/MQ/invalid-token/")
  space_code=${space_res%%$'\n'*}
  space_loc=${space_res#*$'\n'}
  [[ "$space_code" == 302 && "$space_loc" == *RATE_LIMIT_EXCEEDED* && "$space_loc" == *error_code=5900* ]] || {
    echo "space reset-password shared throttle check failed: $space_code $space_loc" >&2
    exit 1
  }
fi

echo '✔ magic authentication and password reset'
