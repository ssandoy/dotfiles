# Tripletex CLI: swap the refresh token in ~/.config/tripletex/env.local for a session token.
# The legacy tokens are dummies so the CLI can't fall back to broader access.
# Calls with --advanced (the CLI's opt-in for mutating commands) use TRIPLETEX_WRITE_REFRESH_TOKEN
# when it is set; everything else uses the read-only TRIPLETEX_REFRESH_TOKEN.
tripletex() {
  (
    source ~/.config/tripletex/env.local
    local refresh_token=$TRIPLETEX_REFRESH_TOKEN
    if (( ${@[(Ie)--advanced]} )) && [[ -n $TRIPLETEX_WRITE_REFRESH_TOKEN ]]; then
      refresh_token=$TRIPLETEX_WRITE_REFRESH_TOKEN
    fi
    unset TRIPLETEX_REFRESH_TOKEN TRIPLETEX_WRITE_REFRESH_TOKEN
    export TRIPLETEX_CONSUMER_TOKEN=unused TRIPLETEX_EMPLOYEE_TOKEN=unused TRIPLETEX_SESSION_TOKEN
    TRIPLETEX_SESSION_TOKEN=$(curl -sf -X POST -H 'Content-Type: application/json' \
      -d "{\"refreshToken\":\"$refresh_token\",\"ttlSeconds\":3600}" \
      "$TRIPLETEX_BASE_URL/token/session/:createFromRefreshToken" | jq -er .value.token) || exit 1
    command tripletex "$@"
  )
}
