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
