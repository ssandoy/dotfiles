# Jira helpers for shell- and branch-based work.

jira-key() {
  local branch worktree key

  _jira_load_context || return 1
  if [[ -n "${JIRA_CURRENT_TICKET:-}" ]]; then
    print -r -- "$JIRA_CURRENT_TICKET"
    return
  fi

  # Fall back to a key in the branch name, then in the worktree's directory
  # name (herdr-worktree names it after the branch it was created for, so it
  # keeps the key even after switching branches there).
  branch="$(git branch --show-current 2>/dev/null)"
  worktree="$(git rev-parse --show-toplevel 2>/dev/null)"
  key="$(printf '%s\n' "$branch" "${worktree:t}" | grep -Eo '[A-Z][A-Z0-9]+-[0-9]+' | head -n 1)"

  if [[ -z "$key" ]]; then
    print -u2 "jira-key: no current Jira ticket; run 'jira-use' or use a ticket branch or worktree"
    return 1
  fi

  print -r -- "$key"
}

_jira_issue_key() {
  case "$1" in
    <->) print -r -- "WOW-$1" ;;
    *) print -r -- "$1" ;;
  esac
}

_jira_slug() {
  printf '%s\n' "$*" |
    tr '[:upper:]' '[:lower:]' |
    sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//; s/-+/-/g'
}

_jira_jq_cmd() {
  local jq_cmd="${JQ:-}"

  [[ -z "$jq_cmd" && -x "$HOME/.local/share/mise/installs/jq/1.8.1/jq" ]] &&
    jq_cmd="$HOME/.local/share/mise/installs/jq/1.8.1/jq"
  [[ -z "$jq_cmd" ]] && jq_cmd="$(command -v jq 2>/dev/null)"
  [[ -n "$jq_cmd" ]] && print -r -- "$jq_cmd"
}

# The selected ticket lives in the worktree's own git dir, so each worktree
# keeps its own selection and it disappears with `git worktree remove`.
_jira_context_file() {
  local git_dir
  git_dir="$(git rev-parse --absolute-git-dir 2>/dev/null)" || return 1
  print -r -- "$git_dir/jira-current"
}

_jira_save_context() {
  local key="${1:?Usage: _jira_save_context <ISSUE-KEY>}"
  local context_file

  context_file="$(_jira_context_file)" || {
    print -u2 "jira-use: not inside a git worktree"
    return 1
  }
  print -r -- "$key" >|"$context_file"
}

_jira_load_context() {
  local context_file key key_pattern='^[A-Z][A-Z0-9]*-[0-9]+$'

  # Always reset first: the variable is exported, so it would otherwise leak
  # across `cd` into another worktree and into child shells.
  unset JIRA_CURRENT_TICKET
  context_file="$(_jira_context_file)" || return 0
  [[ -r "$context_file" ]] || return 0

  key="$(<"$context_file")"
  [[ -z "$key" ]] && return
  if [[ ! "$key" =~ $key_pattern ]]; then
    print -u2 "jira: invalid current ticket in $context_file"
    return 1
  fi

  typeset -gx JIRA_CURRENT_TICKET="$key"
}

_jira_clear_context() {
  local context_file
  context_file="$(_jira_context_file)" || return 0
  rm -f "$context_file"
}

_jira_curl_cmd() {
  local curl_cmd="${CURL:-}"

  [[ -z "$curl_cmd" ]] && curl_cmd="$(command -v curl 2>/dev/null)"
  [[ -n "$curl_cmd" ]] && print -r -- "$curl_cmd"
}

_jira_rest_field() {
  local key="${1:?Usage: _jira_rest_field <ISSUE-KEY> <field> <jq-filter>}"
  local field="${2:?Usage: _jira_rest_field <ISSUE-KEY> <field> <jq-filter>}"
  local jq_filter="${3:?Usage: _jira_rest_field <ISSUE-KEY> <field> <jq-filter>}"
  local jq_cmd curl_cmd

  jq_cmd="$(_jira_jq_cmd)" || return 1
  curl_cmd="$(_jira_curl_cmd)" || return 1

  if [[ -z "$jq_cmd" || -z "$curl_cmd" ||
    -z "${ATLASSIAN_SITE:-}" || -z "${ATLASSIAN_EMAIL:-}" || -z "${ATLASSIAN_API_TOKEN:-}" ]]; then
    return 127
  fi

  "$curl_cmd" -fsS -u "$ATLASSIAN_EMAIL:$ATLASSIAN_API_TOKEN" \
    -G -H "Accept: application/json" \
    --data-urlencode "fields=$field" \
    "https://$ATLASSIAN_SITE/rest/api/3/issue/$key" 2>/dev/null |
    "$jq_cmd" -r "$jq_filter" 2>/dev/null
}

_jira_transition_id_for_status() {
  local key="${1:?Usage: _jira_transition_id_for_status <ISSUE-KEY> <status>}"
  local target_status="${2:?Usage: _jira_transition_id_for_status <ISSUE-KEY> <status>}"
  local jq_cmd curl_cmd transitions line transition_id transition_name to_status canonical_to canonical_name

  jq_cmd="$(_jira_jq_cmd)" || return 1
  curl_cmd="$(_jira_curl_cmd)" || return 1

  if [[ -z "$jq_cmd" || -z "$curl_cmd" ||
    -z "${ATLASSIAN_SITE:-}" || -z "${ATLASSIAN_EMAIL:-}" || -z "${ATLASSIAN_API_TOKEN:-}" ]]; then
    return 1
  fi

  transitions="$("$curl_cmd" -fsS -u "$ATLASSIAN_EMAIL:$ATLASSIAN_API_TOKEN" \
    -H "Accept: application/json" \
    "https://$ATLASSIAN_SITE/rest/api/3/issue/$key/transitions" 2>/dev/null |
    "$jq_cmd" -r '.transitions[] | [.id, .name, .to.name] | @tsv' 2>/dev/null)" || return 1

  while IFS=$'\t' read -r transition_id transition_name to_status; do
    canonical_to="$(_jira_canonical_status "$to_status" 2>/dev/null)" || canonical_to=""
    canonical_name="$(_jira_canonical_status "$transition_name" 2>/dev/null)" || canonical_name=""

    if [[ "$canonical_to" == "$target_status" || "$canonical_name" == "$target_status" ]]; then
      print -r -- "$transition_id"
      return
    fi
  done <<< "$transitions"

  return 1
}

_jira_transition_rest() {
  local key="${1:?Usage: _jira_transition_rest <ISSUE-KEY> <status> [--yes] }"
  local target_status="${2:?Usage: _jira_transition_rest <ISSUE-KEY> <status> [--yes] }"
  local yes_flag="${3:-}"
  local jq_cmd curl_cmd transition_id reply payload response http_status error_message

  transition_id="$(_jira_transition_id_for_status "$key" "$target_status")" || return 127
  jq_cmd="$(_jira_jq_cmd)" || return 127
  curl_cmd="$(_jira_curl_cmd)" || return 127

  if [[ "$yes_flag" != "--yes" ]]; then
    printf 'Transition %s to %s? [Y/n] ' "$key" "$target_status"
    read -r reply
    [[ -z "$reply" || "$reply" == [Yy]* ]] || return 1
  fi

  payload="$("$jq_cmd" -nc --arg id "$transition_id" '{transition: {id: $id}}')" || return 1
  response="$("$curl_cmd" -sS -u "$ATLASSIAN_EMAIL:$ATLASSIAN_API_TOKEN" \
    -X POST \
    -H "Accept: application/json" \
    -H "Content-Type: application/json" \
    --data "$payload" \
    -w $'\n%{http_code}' \
    "https://$ATLASSIAN_SITE/rest/api/3/issue/$key/transitions")" || return 1

  http_status="${response##*$'\n'}"
  response="${response%$'\n'$http_status}"
  if [[ "$http_status" == 2* ]]; then
    return
  fi

  error_message="$(print -r -- "$response" |
    "$jq_cmd" -r '
      [
        (.errorMessages // [])[],
        ((.errors // {}) | to_entries[] | "\(.key): \(.value)")
      ]
      | join("; ")
    ' 2>/dev/null)"
  [[ -z "$error_message" ]] && error_message="HTTP $http_status"
  print -u2 "jira-transition: $key -> $target_status failed: $error_message"
  return 1
}

_jira_account_id_for_assignee() {
  local assignee="${1:?Usage: _jira_account_id_for_assignee <email|account-id|@me|default>}"
  local jq_cmd curl_cmd account_id

  jq_cmd="$(_jira_jq_cmd)" || return 1
  curl_cmd="$(_jira_curl_cmd)" || return 1

  if [[ -z "$jq_cmd" || -z "$curl_cmd" ||
    -z "${ATLASSIAN_SITE:-}" || -z "${ATLASSIAN_EMAIL:-}" || -z "${ATLASSIAN_API_TOKEN:-}" ]]; then
    return 127
  fi

  case "$assignee" in
    @me)
      "$curl_cmd" -fsS -u "$ATLASSIAN_EMAIL:$ATLASSIAN_API_TOKEN" \
        -H "Accept: application/json" \
        "https://$ATLASSIAN_SITE/rest/api/3/myself" 2>/dev/null |
        "$jq_cmd" -r '.accountId // empty' 2>/dev/null
      return
      ;;
    default)
      print -r -- "-1"
      return
      ;;
  esac

  account_id="$("$curl_cmd" -fsS -u "$ATLASSIAN_EMAIL:$ATLASSIAN_API_TOKEN" \
    -G -H "Accept: application/json" \
    --data-urlencode "query=$assignee" \
    --data-urlencode "maxResults=1" \
    "https://$ATLASSIAN_SITE/rest/api/3/user/search" 2>/dev/null |
    "$jq_cmd" -r '.[0].accountId // empty' 2>/dev/null)" || return 1

  if [[ -n "$account_id" ]]; then
    print -r -- "$account_id"
  elif [[ "$assignee" == *:* || "$assignee" == [0-9a-fA-F]* ]]; then
    print -r -- "$assignee"
  else
    return 1
  fi
}

_jira_assign_rest() {
  local key="${1:?Usage: _jira_assign_rest <ISSUE-KEY> <email|account-id|@me|default> [--yes] }"
  local assignee="${2:?Usage: _jira_assign_rest <ISSUE-KEY> <email|account-id|@me|default> [--yes] }"
  local yes_flag="${3:-}"
  local jq_cmd curl_cmd account_id reply payload response http_status error_message

  jq_cmd="$(_jira_jq_cmd)" || return 127
  curl_cmd="$(_jira_curl_cmd)" || return 127
  account_id="$(_jira_account_id_for_assignee "$assignee")" || return 127

  if [[ "$yes_flag" != "--yes" ]]; then
    printf 'Assign %s to %s? [Y/n] ' "$key" "$assignee"
    read -r reply
    [[ -z "$reply" || "$reply" == [Yy]* ]] || return 1
  fi

  payload="$("$jq_cmd" -nc --arg accountId "$account_id" '{accountId: $accountId}')" || return 1
  response="$("$curl_cmd" -sS -u "$ATLASSIAN_EMAIL:$ATLASSIAN_API_TOKEN" \
    -X PUT \
    -H "Accept: application/json" \
    -H "Content-Type: application/json" \
    --data "$payload" \
    -w $'\n%{http_code}' \
    "https://$ATLASSIAN_SITE/rest/api/3/issue/$key/assignee")" || return 1

  http_status="${response##*$'\n'}"
  response="${response%$'\n'$http_status}"
  if [[ "$http_status" == 2* ]]; then
    return
  fi

  error_message="$(print -r -- "$response" |
    "$jq_cmd" -r '
      [
        (.errorMessages // [])[],
        ((.errors // {}) | to_entries[] | "\(.key): \(.value)")
      ]
      | join("; ")
    ' 2>/dev/null)"
  [[ -z "$error_message" ]] && error_message="HTTP $http_status"
  print -u2 "jira-assign: $key -> $assignee failed: $error_message"
  return 1
}

_jira_summary() {
  local key="${1:?Usage: _jira_summary <ISSUE-KEY>}"
  local summary

  summary="$(_jira_rest_field "$key" summary '.fields.summary // empty')" && [[ -n "$summary" ]] && {
    print -r -- "$summary"
    return
  }

  local jq_cmd
  jq_cmd="$(_jira_jq_cmd)" || return 1
  if [[ -z "$jq_cmd" ]]; then
    return 1
  fi

  _jira_acli jira workitem view "$key" --fields summary --json 2>/dev/null |
    "$jq_cmd" -r '.fields.summary // .summary // empty' 2>/dev/null
}

_jira_status() {
  local key="${1:?Usage: _jira_status <ISSUE-KEY>}"
  local current_status

  current_status="$(_jira_rest_field "$key" status '.fields.status.name // .fields.status // empty')" && [[ -n "$current_status" ]] && {
    print -r -- "$current_status"
    return
  }

  local jq_cmd
  jq_cmd="$(_jira_jq_cmd)" || {
    print -u2 "_jira_status: jq is required to validate workflow order"
    return 1
  }

  _jira_acli jira workitem view "$key" --fields status --json 2>/dev/null |
    "$jq_cmd" -r '.fields.status.name // .fields.status // .status.name // .status // empty' 2>/dev/null
}

_jira_next_status() {
  case "$(_jira_canonical_status "$1")" in
    "Triage") print -r -- "Backlog" ;;
    "Backlog") print -r -- "In Progress" ;;
    "In Progress") print -r -- "In SIT" ;;
    "In SIT") print -r -- "Ready for Testing" ;;
    "Ready for Testing") print -r -- "In Test" ;;
    "In Test") print -r -- "Ready for PROD" ;;
    "Ready for PROD") print -r -- "Done" ;;
    "Done") return 1 ;;
    *) return 1 ;;
  esac
}

_jira_canonical_status() {
  case "$1" in
    [Tt]riage) print -r -- "Triage" ;;
    [Bb]acklog) print -r -- "Backlog" ;;
    [Nn]ew) print -r -- "Triage" ;;
    [Tt]o\ [Dd]o) print -r -- "Backlog" ;;
    [Ii]n\ [Pp]rogress) print -r -- "In Progress" ;;
    [Ii]n\ SIT|[Ii]n\ Sit|[Ii]n\ sit) print -r -- "In SIT" ;;
    [Rr]eady\ for\ [Tt]esting|[Pp]eer\ [Rr]eview|[Tt]o\ UAT) print -r -- "Ready for Testing" ;;
    [Ii]n\ [Tt]est|IN\ TEST) print -r -- "In Test" ;;
    [Rr]eady\ for\ PROD|[Rr]eady\ for\ Prod|[Rr]eady\ for\ prod) print -r -- "Ready for PROD" ;;
    [Dd]one) print -r -- "Done" ;;
    [Pp]aused) print -r -- "Paused" ;;
    *) return 1 ;;
  esac
}

# Workflow transition name, where it differs from the target status name.
_jira_transition_name() {
  case "$1" in
    "Ready for Testing") print -r -- "To UAT" ;;
    *) return 1 ;;
  esac
}

_jira_status_index() {
  case "$(_jira_canonical_status "$1")" in
    "Triage") print -r -- 1 ;;
    "Backlog") print -r -- 2 ;;
    "In Progress") print -r -- 3 ;;
    "In SIT") print -r -- 4 ;;
    "Ready for Testing") print -r -- 5 ;;
    "In Test") print -r -- 6 ;;
    "Ready for PROD") print -r -- 7 ;;
    "Done") print -r -- 8 ;;
    *) return 1 ;;
  esac
}

_jira_status_at() {
  case "$1" in
    1) print -r -- "Triage" ;;
    2) print -r -- "Backlog" ;;
    3) print -r -- "In Progress" ;;
    4) print -r -- "In SIT" ;;
    5) print -r -- "Ready for Testing" ;;
    6) print -r -- "In Test" ;;
    7) print -r -- "Ready for PROD" ;;
    8) print -r -- "Done" ;;
    *) return 1 ;;
  esac
}

_jira_linear_transition_path() {
  local current_index="${1:?Usage: _jira_linear_transition_path <current-index> <target-index>}"
  local target_index="${2:?Usage: _jira_linear_transition_path <current-index> <target-index>}"
  local index

  if (( target_index > current_index )); then
    for (( index = current_index + 1; index <= target_index; index++ )); do
      _jira_status_at "$index"
    done
  else
    for (( index = current_index - 1; index >= target_index; index-- )); do
      _jira_status_at "$index"
    done
  fi
}

_jira_transition_path() {
  local key="${1:?Usage: _jira_transition_path <ISSUE-KEY> <status>}"
  local target="${2:?Usage: _jira_transition_path <ISSUE-KEY> <status>}"
  local current target_status current_index target_index backlog_index

  current="$(_jira_status "$key")" || return 1
  if [[ -z "$current" ]]; then
    print -u2 "jira-transition: could not read current status for $key"
    return 1
  fi

  current="$(_jira_canonical_status "$current")" || {
    print -u2 "jira-transition: unknown WOW status for $key: $current"
    return 1
  }

  target_status="$(_jira_canonical_status "$target")" || {
    print -u2 "jira-transition: unknown WOW target status: $target"
    return 1
  }

  if [[ "$current" == "$target_status" ]]; then
    print "$key is already $target_status"
    return 2
  fi

  if [[ "$target_status" == "Paused" ]]; then
    if [[ "$current" != "In Progress" ]]; then
      print -u2 "jira-transition: $key is $current; Paused is only available from In Progress"
      return 1
    fi
    print -r -- "Paused"
    return 0
  fi

  if [[ "$current" == "Paused" ]]; then
    print -r -- "$target_status"
    return 0
  fi

  current_index="$(_jira_status_index "$current")" || {
    print -u2 "jira-transition: unknown WOW status for $key: $current"
    return 1
  }

  target_index="$(_jira_status_index "$target_status")" || return 1

  if (( target_index == current_index )); then
    print "$key is already $target_status"
    return 2
  fi

  _jira_linear_transition_path "$current_index" "$target_index"
}

jira-branch() {
  local key="${1:?Usage: jira-branch <ISSUE-KEY|WOW-NUMBER> [branch description]}"
  shift

  local key_pattern='^[A-Z][A-Z0-9]*-[0-9]+$'
  key="$(_jira_issue_key "$key")"
  if [[ ! "$key" =~ $key_pattern ]]; then
    print -u2 "jira-branch: invalid Jira ticket key: $key"
    return 1
  fi

  git rev-parse --is-inside-work-tree >/dev/null 2>&1 || {
    print -u2 "jira-branch: not inside a Git worktree"
    return 1
  }

  if [[ -n "$(git status --porcelain)" ]]; then
    print -u2 "jira-branch: worktree has uncommitted changes; handle them before switching branches"
    return 1
  fi

  local description="$*"
  if [[ -z "$description" ]]; then
    description="$(_jira_summary "$key")" || return
  fi

  local slug branch
  slug="$(_jira_slug "$description")"
  branch="$key"
  [[ -n "$slug" ]] && branch="$branch-$slug"

  if git show-ref --verify --quiet "refs/heads/$branch"; then
    git switch "$branch"
    return
  fi

  local matches match_count
  matches="$(git for-each-ref --format='%(refname:short)' refs/heads |
    grep -E "^${key}(-|$)" || true)"
  if [[ -n "$matches" ]]; then
    match_count="$(printf '%s\n' "$matches" | wc -l)"
    if [[ "$match_count" -eq 1 ]]; then
      git switch "$matches"
      return
    fi
    print -u2 "jira-branch: multiple local branches found for $key:"
    print -u2 -r -- "$matches"
    return 1
  fi

  git remote get-url origin >/dev/null 2>&1 || {
    print -u2 "jira-branch: origin remote is required"
    return 1
  }
  git fetch origin --prune || return

  if git show-ref --verify --quiet "refs/remotes/origin/$branch"; then
    git switch --track "origin/$branch"
    return
  fi

  matches="$(git for-each-ref --format='%(refname:short)' refs/remotes/origin |
    grep -Ev '^origin/HEAD$' |
    grep -E "^origin/${key}(-|$)" || true)"
  if [[ -n "$matches" ]]; then
    match_count="$(printf '%s\n' "$matches" | wc -l)"
    if [[ "$match_count" -eq 1 ]]; then
      git switch --track "$matches"
      return
    fi
    print -u2 "jira-branch: multiple remote branches found for $key:"
    print -u2 -r -- "$matches"
    return 1
  fi

  local default_ref default_branch
  default_ref="$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null)"
  if [[ -z "$default_ref" ]]; then
    git remote set-head origin --auto >/dev/null || return
    default_ref="$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null)"
  fi
  if [[ -z "$default_ref" ]]; then
    print -u2 "jira-branch: could not determine origin's default branch"
    return 1
  fi

  default_branch="${default_ref#origin/}"
  git switch "$default_branch" 2>/dev/null ||
    git switch --track "$default_ref" || return
  git pull --ff-only origin "$default_branch" || return
  git switch -c "$branch"
}

jira-start() {
  local yes_flag
  if [[ "$1" == "--yes" || "$1" == "-y" ]]; then
    yes_flag="--yes"
    shift
  fi

  local key="${1:?Usage: jira-start [--yes] <ISSUE-KEY|WOW-NUMBER> [branch description]}"
  key="$(_jira_issue_key "$key")"
  shift

  # Preflight before creating a branch so a missing provisioned dependency
  # cannot leave this workflow half-complete.
  _jira_require_acli || return

  local description="$*"
  if [[ -z "$description" ]]; then
    description="$(_jira_summary "$key")"
  fi

  local slug="$(_jira_slug "$description")"
  local branch="$key"
  [[ -n "$slug" ]] && branch="$branch-$slug"

  git switch -c "$branch" &&
    jira-assign-me ${yes_flag:+"$yes_flag"} "$key"
}

jira-use() {
  local key="${1:-}"
  local key_pattern='^[A-Z][A-Z0-9]*-[0-9]+$'
  local jq_cmd jql items

  if [[ $# -gt 1 ]]; then
    print -u2 "Usage: jira-use [ISSUE-KEY|WOW-NUMBER]"
    return 1
  fi

  _jira_context_file >/dev/null || {
    print -u2 "jira-use: not inside a git worktree"
    return 1
  }

  if [[ -z "$key" ]]; then
    jq_cmd="$(_jira_jq_cmd)"
    if [[ -z "$jq_cmd" ]]; then
      print -u2 "jira-use: jq is required"
      return 1
    fi
    if ! command -v fzf >/dev/null 2>&1; then
      print -u2 "jira-use: fzf is required to select a ticket"
      return 1
    fi

    jql='assignee = currentUser() AND resolution IS EMPTY ORDER BY updated DESC'
    items="$(_jira_acli jira workitem search \
      --jql "$jql" \
      --limit 50 \
      --fields key,status,summary \
      --json)" || return

    local selection
    selection="$(print -r -- "$items" |
      "$jq_cmd" -r --arg current "${JIRA_CURRENT_TICKET:-}" '
        .[] |
        [
          .key,
          (if .key == $current then "\u001b[1;33m●\u001b[0m" else " " end),
          .key,
          .fields.status.name,
          .fields.summary
        ] |
        @tsv
      ' |
      fzf \
        --ansi \
        --delimiter=$'\t' \
        --with-nth=2,3,4,5 \
        --height=70% \
        --layout=reverse \
        --border=rounded \
        --prompt="Jira > " \
        --pointer="→" \
        --header="● current ticket · ESC cancel · Enter select")" || return
    key="${selection%%$'\t'*}"
  fi

  key="$(_jira_issue_key "$key")"
  if [[ ! "$key" =~ $key_pattern ]]; then
    print -u2 "jira-use: invalid Jira ticket key: $key"
    return 1
  fi

  _jira_save_context "$key" || return
  typeset -gx JIRA_CURRENT_TICKET="$key"
  print -r -- "Current Jira ticket: $JIRA_CURRENT_TICKET"
}

jira-pickup() {
  local key yes_flag selection
  local args=()
  local key_pattern='^[A-Z][A-Z0-9]*-[0-9]+$'
  local jq_cmd jql items item_count

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --yes|-y) yes_flag="--yes" ;;
      *) args+=("$1") ;;
    esac
    shift
  done
  set -- "${args[@]}"

  if [[ $# -gt 1 ]]; then
    print -u2 "Usage: jira-pickup [--yes] [ISSUE-KEY|WOW-NUMBER]"
    return 1
  fi

  key="${1:-}"
  if [[ -n "$key" ]]; then
    key="$(_jira_issue_key "$key")"
    if [[ ! "$key" =~ $key_pattern ]]; then
      print -u2 "jira-pickup: invalid Jira ticket key: $key"
      return 1
    fi
    jql="key = $key AND assignee IS EMPTY AND resolution IS EMPTY"
  else
    jql='project = WOW AND assignee IS EMPTY AND sprint in openSprints() AND resolution IS EMPTY ORDER BY priority DESC, updated DESC'
  fi

  jq_cmd="$(_jira_jq_cmd)"
  if [[ -z "$jq_cmd" ]]; then
    print -u2 "jira-pickup: jq is required"
    return 1
  fi

  items="$(_jira_acli jira workitem search \
    --jql "$jql" \
    --limit 50 \
    --fields key,status,priority,summary,description \
    --json)" || return

  item_count="$("$jq_cmd" -r 'length' <<<"$items")" || return
  if [[ "$item_count" -eq 0 ]]; then
    if [[ -n "$key" ]]; then
      print -u2 "jira-pickup: $key is not an unassigned unresolved ticket"
    else
      print -u2 "jira-pickup: no unassigned tickets in the active WOW sprint"
    fi
    return 1
  fi

  if [[ -z "$key" ]]; then
    if ! command -v fzf >/dev/null 2>&1; then
      print -u2 "jira-pickup: fzf is required to select a ticket"
      return 1
    fi

    selection="$(print -r -- "$items" |
      "$jq_cmd" -r '
        def description_text:
          if . == null then "No description"
          elif type == "string" then .
          elif type == "array" then map(description_text) | join("")
          elif type == "object" then
            if .type == "hardBreak" then " "
            elif .text then .text
            elif .content then
              (.content | description_text) +
              (if .type == "paragraph" or .type == "heading" or .type == "listItem"
               then " "
               else ""
               end)
            else ""
            end
          else tostring
          end;
        .[] |
        [
          .key,
          .key,
          .fields.status.name,
          (.fields.priority.name // ""),
          .fields.summary,
          (.fields.description | description_text | gsub("[\t\r\n]+"; " "))
        ] |
        @tsv
      ' |
      fzf \
        --ansi \
        --delimiter=$'\t' \
        --with-nth=2,3,4,5 \
        --height=70% \
        --layout=reverse \
        --border=rounded \
        --prompt="Jira pickup > " \
        --pointer="→" \
        --preview='printf "%s\n" {6}' \
        --preview-window=down,50%,wrap,hidden \
        --preview-label="Description" \
        --bind="ctrl-d:toggle-preview" \
        --header="Ctrl-D description · ESC cancel · Enter assign and select")" || return
    key="${selection%%$'\t'*}"
  fi

  _jira_acli jira workitem assign \
    --key "$key" \
    --assignee "@me" \
    ${yes_flag:+"$yes_flag"} &&
    jira-use "$key"
}

jira-clear() {
  _jira_clear_context || return
  unset JIRA_CURRENT_TICKET
  print -r -- "Current Jira ticket cleared"
}

_jira_prompt_current_ticket() {
  _jira_load_context || return
  [[ -n "${JIRA_CURRENT_TICKET:-}" ]] &&
    PROMPT="%F{209}[$JIRA_CURRENT_TICKET]%f $PROMPT"
}

autoload -Uz add-zsh-hook
# Re-read the selection per worktree when moving between them.
add-zsh-hook chpwd _jira_load_context
if (( $+functions[_omp_precmd] )); then
  add-zsh-hook precmd _jira_prompt_current_ticket
fi

jira-current() {
  local key
  key="$(jira-key)" || return 1
  _jira_acli jira workitem view "$key"
}

_jira_browse_url() {
  local key="${1:?Usage: _jira_browse_url <ISSUE-KEY>}"
  local base_url="${ATLASSIAN_BASE_URL:-}"

  [[ -z "$base_url" && -n "${ATLASSIAN_SITE:-}" ]] &&
    base_url="https://$ATLASSIAN_SITE"
  [[ -n "$base_url" ]] || return 1
  print -r -- "${base_url%/}/browse/$key"
}

jira-open() {
  local key="${1:-}"
  [[ -z "$key" ]] && key="$(jira-key)"
  [[ -n "$key" ]] && key="$(_jira_issue_key "$key")"

  local url
  url="$(_jira_browse_url "$key")" || {
    _jira_acli jira workitem view "$key" --web
    return
  }

  if command -v wsl-browser >/dev/null 2>&1; then
    wsl-browser "$url"
  elif command -v open >/dev/null 2>&1; then
    open "$url"
  elif command -v xdg-open >/dev/null 2>&1; then
    xdg-open "$url"
  else
    print -u2 "jira-open: no browser launcher found"
    print -r -- "$url"
    return 1
  fi
}

# Print the ticket's browse URL and copy it to the clipboard when available.
jira-copy() {
  local key="${1:-}"
  [[ -z "$key" ]] && key="$(jira-key)"
  [[ -n "$key" ]] || return 1
  key="$(_jira_issue_key "$key")"

  local url
  url="$(_jira_browse_url "$key")" || {
    print -u2 "jira-copy: set ATLASSIAN_BASE_URL or ATLASSIAN_SITE"
    return 1
  }

  print -r -- "$url"

  if command -v pbcopy >/dev/null 2>&1; then
    printf %s "$url" | pbcopy
  elif command -v clip.exe >/dev/null 2>&1; then
    printf %s "$url" | clip.exe
  elif command -v wl-copy >/dev/null 2>&1; then
    printf %s "$url" | wl-copy
  elif command -v xclip >/dev/null 2>&1; then
    printf %s "$url" | xclip -selection clipboard
  elif command -v xsel >/dev/null 2>&1; then
    printf %s "$url" | xsel --clipboard --input
  fi
}

jira-view() {
  local key="${1:-}"
  [[ -z "$key" ]] && key="$(jira-key)"
  [[ -n "$key" ]] && key="$(_jira_issue_key "$key")"
  _jira_acli jira workitem view "$key"
}

jira-component() {
  local yes_flag
  if [[ "$1" == "--yes" || "$1" == "-y" ]]; then
    yes_flag="--yes"
    shift
  fi

  local key component
  if [[ $# -eq 1 ]]; then
    key="$(jira-key)" || return 1
    component="$1"
  elif [[ $# -eq 2 ]]; then
    key="$(_jira_issue_key "$1")"
    component="$2"
  else
    print -u2 "Usage: jira-component [--yes] [ISSUE-KEY] <component>"
    return 1
  fi

  local key_pattern='^[A-Z][A-Z0-9]*-[0-9]+$'
  if [[ ! "$key" =~ $key_pattern ]]; then
    print -u2 "jira-component: invalid Jira ticket key: $key"
    return 1
  fi

  local jq_cmd curl_cmd project components component_id reply payload response http_status error_message
  jq_cmd="$(_jira_jq_cmd)" || return 1
  curl_cmd="$(_jira_curl_cmd)" || return 1
  if [[ -z "$jq_cmd" || -z "$curl_cmd" ||
    -z "${ATLASSIAN_SITE:-}" || -z "${ATLASSIAN_EMAIL:-}" || -z "${ATLASSIAN_API_TOKEN:-}" ]]; then
    print -u2 "jira-component: Jira REST credentials and jq are required"
    return 1
  fi

  project="${key%%-*}"
  components="$("$curl_cmd" -fsS -u "$ATLASSIAN_EMAIL:$ATLASSIAN_API_TOKEN" \
    -H "Accept: application/json" \
    "https://$ATLASSIAN_SITE/rest/api/3/project/$project/components")" || {
    print -u2 "jira-component: could not load components for $project"
    return 1
  }
  component_id="$(print -r -- "$components" |
    "$jq_cmd" -r --arg name "$component" '
      map(select((.name | ascii_downcase) == ($name | ascii_downcase)))
      | if length == 1 then .[0].id else empty end
    ')" || return 1
  if [[ -z "$component_id" ]]; then
    print -u2 "jira-component: component not found in $project: $component"
    return 1
  fi

  if [[ "$yes_flag" != "--yes" ]]; then
    printf 'Set %s component to %s? [Y/n] ' "$key" "$component"
    read -r reply
    [[ -z "$reply" || "$reply" == [Yy]* ]] || return 1
  fi

  payload="$("$jq_cmd" -nc --arg id "$component_id" '{fields: {components: [{id: $id}]}}')" ||
    return 1
  response="$("$curl_cmd" -sS -u "$ATLASSIAN_EMAIL:$ATLASSIAN_API_TOKEN" \
    -X PUT \
    -H "Accept: application/json" \
    -H "Content-Type: application/json" \
    --data "$payload" \
    -w $'\n%{http_code}' \
    "https://$ATLASSIAN_SITE/rest/api/3/issue/$key")" || return 1

  http_status="${response##*$'\n'}"
  response="${response%$'\n'$http_status}"
  if [[ "$http_status" == 2* ]]; then
    print -r -- "$key component: $component"
    return
  fi

  error_message="$(print -r -- "$response" |
    "$jq_cmd" -r '
      [
        (.errorMessages // [])[],
        ((.errors // {}) | to_entries[] | "\(.key): \(.value)")
      ]
      | join("; ")
    ' 2>/dev/null)"
  [[ -z "$error_message" ]] && error_message="HTTP $http_status"
  print -u2 "jira-component: $key -> $component failed: $error_message"
  return 1
}

jira-transition() {
  local key target_status yes_flag

  local args=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --yes|-y) yes_flag="--yes" ;;
      *) args+=("$1") ;;
    esac
    shift
  done
  set -- "${args[@]}"

  if [[ $# -eq 1 ]]; then
    key="$(jira-key)" || return 1
    target_status="$1"
  elif [[ $# -ge 2 ]]; then
    key="$(_jira_issue_key "$1")"
    shift
    target_status="$*"
  else
    print -u2 "Usage: jira-transition [--yes] [ISSUE-KEY] <status>"
    return 1
  fi

  local path_output statuses path_status path_result rest_result acli_output acli_result transition_name
  path_output="$(_jira_transition_path "$key" "$target_status")"
  path_result=$?
  [[ $path_result -eq 2 ]] && {
    print -r -- "$path_output"
    return 0
  }
  [[ $path_result -ne 0 ]] && return 1
  statuses=("${(@f)path_output}")
  if [[ ${#statuses[@]} -eq 0 ]]; then
    print -u2 "jira-transition: no transition path found for $key -> $target_status"
    return 1
  fi

  for path_status in "${statuses[@]}"; do
    _jira_transition_rest "$key" "$path_status" "$yes_flag"
    rest_result=$?
    [[ $rest_result -eq 0 ]] && {
      print -r -- "$key -> $path_status"
      continue
    }
    [[ $rest_result -ne 127 ]] && return 1

    acli_output="$(_jira_acli jira workitem transition --key "$key" --status "$path_status" ${yes_flag:+"$yes_flag"} 2>&1)"
    acli_result=$?
    # Some transitions are named differently from the status they lead to;
    # retry under the transition's own name when the status name finds nothing.
    if [[ "$acli_output" == *"No allowed transitions found"* ]] &&
      transition_name="$(_jira_transition_name "$path_status")"; then
      acli_output="$(_jira_acli jira workitem transition --key "$key" --status "$transition_name" ${yes_flag:+"$yes_flag"} 2>&1)"
      acli_result=$?
    fi
    [[ -n "$acli_output" ]] && print -r -- "$acli_output"
    [[ $acli_result -ne 0 || "$acli_output" == *"Failure:"* ]] && return 1
    [[ -z "$acli_output" ]] && print -r -- "$key -> $path_status"
  done
  return 0
}

jira-statuses() {
  print -l \
    "Triage" \
    "Backlog" \
    "In Progress" \
    "In SIT" \
    "Ready for Testing" \
    "In Test" \
    "Ready for PROD" \
    "Done" \
    "Paused"
}

jira-triage() {
  jira-transition "$@" "Triage"
}

jira-backlog() {
  jira-transition "$@" "Backlog"
}

jira-progress() {
  jira-transition "$@" "In Progress"
}

jira-in-progress() {
  jira-transition "$@" "In Progress"
}

jira-paused() {
  jira-transition "$@" "Paused"
}

jira-sit() {
  jira-transition "$@" "In SIT"
}

jira-uat() {
  jira-transition "$@" "Ready for Testing"
}

jira-test() {
  jira-transition "$@" "In Test"
}

jira-prod() {
  jira-transition "$@" "Ready for PROD"
}

jira-done() {
  jira-transition "$@" "Done"
}

jira-assign() {
  local key assignee yes_flag
  local args=()

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --yes|-y) yes_flag="--yes" ;;
      *) args+=("$1") ;;
    esac
    shift
  done
  set -- "${args[@]}"

  if [[ $# -eq 1 ]]; then
    key="$(jira-key)" || return 1
    assignee="$1"
  elif [[ $# -eq 2 ]]; then
    key="$(_jira_issue_key "$1")"
    assignee="$2"
  else
    print -u2 "Usage: jira-assign [--yes] [ISSUE-KEY] <email|account-id|@me|default>"
    return 1
  fi

  local rest_result
  _jira_assign_rest "$key" "$assignee" "$yes_flag"
  rest_result=$?
  [[ $rest_result -eq 0 ]] && return
  [[ $rest_result -ne 127 ]] && return 1

  _jira_acli jira workitem assign --key "$key" --assignee "$assignee" ${yes_flag:+"$yes_flag"}
}

jira-assign-me() {
  jira-assign "$@" "@me"
}

jira-unassign() {
  local key yes_flag
  local args=()

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --yes|-y) yes_flag="--yes" ;;
      *) args+=("$1") ;;
    esac
    shift
  done
  set -- "${args[@]}"

  if [[ $# -eq 0 ]]; then
    key="$(jira-key)" || return 1
  elif [[ $# -eq 1 ]]; then
    key="$(_jira_issue_key "$1")"
  else
    print -u2 "Usage: jira-unassign [--yes] [ISSUE-KEY]"
    return 1
  fi

  _jira_acli jira workitem assign --key "$key" --remove-assignee ${yes_flag:+"$yes_flag"}
}

jira-uat-to() {
  local key assignee yes_flag
  local args=()

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --yes|-y) yes_flag="--yes" ;;
      *) args+=("$1") ;;
    esac
    shift
  done
  set -- "${args[@]}"

  if [[ $# -eq 1 ]]; then
    key="$(jira-key)" || return 1
    assignee="$1"
  elif [[ $# -eq 2 ]]; then
    key="$(_jira_issue_key "$1")"
    assignee="$2"
  else
    print -u2 "Usage: jira-uat-to [--yes] [ISSUE-KEY] <email|account-id|@me|default>"
    return 1
  fi

  jira-uat ${yes_flag:+"$yes_flag"} "$key" &&
    jira-assign ${yes_flag:+"$yes_flag"} "$key" "$assignee"
}

_jira_search_items_rest() {
  local jql="${1:?Usage: _jira_search_items_rest <jql> <limit>}"
  local limit="${2:?Usage: _jira_search_items_rest <jql> <limit>}"
  local jq_cmd curl_cmd
  jq_cmd="$(_jira_jq_cmd)" || return 1
  curl_cmd="$(_jira_curl_cmd)" || return 1

  if [[ -z "$jq_cmd" || -z "$curl_cmd" ||
    -z "${ATLASSIAN_SITE:-}" || -z "${ATLASSIAN_EMAIL:-}" || -z "${ATLASSIAN_API_TOKEN:-}" ]]; then
    return 1
  fi

  local json formatted
  json="$("$curl_cmd" -sS -u "$ATLASSIAN_EMAIL:$ATLASSIAN_API_TOKEN" \
    -G -H "Accept: application/json" \
    --data-urlencode "jql=$jql" \
    --data-urlencode "maxResults=$limit" \
    --data-urlencode "fields=summary,status" \
    "https://$ATLASSIAN_SITE/rest/api/3/search/jql" 2>/dev/null)" || return 1

  formatted="$(print -r -- "$json" |
    "$jq_cmd" -er '
      ["KEY", "STATUS", "SUMMARY"],
      (.issues[] |
        [
          (.key // ""),
          (.fields.status.name // .fields.status // ""),
          (.fields.summary // "")
        ]
      )
      | @tsv
    ' 2>/dev/null)" || return 1

  print -r -- "$formatted" | _jira_print_items_table
}

jira-mine() {
  local jql='assignee = currentUser() AND resolution IS EMPTY ORDER BY updated DESC'
  _jira_search_items_rest "$jql" 25 && return
  _jira_acli jira workitem search --jql "$jql" --limit 25 --fields key,status,summary
}

jira-my-items() {
  local limit="${1:-25}"
  if [[ "$limit" != <-> ]]; then
    print -u2 "Usage: jira-my-items [limit]"
    return 1
  fi

  local jql='assignee = currentUser() AND resolution IS EMPTY ORDER BY status ASC, updated DESC'
  _jira_search_items_rest "$jql" "$limit" && return
  _jira_acli jira workitem search --jql "$jql" --limit "$limit" --fields key,status,summary
}

jira-backlog-items() {
  local limit="${1:-25}"
  if [[ "$limit" != <-> ]]; then
    print -u2 "Usage: jira-backlog-items [limit]"
    return 1
  fi

  local jql='assignee = currentUser() AND status = "Backlog" ORDER BY updated DESC'
  _jira_search_items_rest "$jql" "$limit" && return
  _jira_acli jira workitem search --jql "$jql" --limit "$limit" --fields key,status,summary
}

_jira_print_items_table() {
  awk -F '\t' '
    function repeat(char, count, out, i) {
      out = ""
      for (i = 0; i < count; i++) out = out char
      return out
    }
    function cell(value, width) {
      gsub(/\r|\n|\t/, " ", value)
      if (length(value) > width) return substr(value, 1, width - 3) "..."
      return value
    }
    function chunk(value, width, part) {
      gsub(/\r|\n|\t/, " ", value)
      return substr(value, ((part - 1) * width) + 1, width)
    }
    function line_count(value, width, count) {
      count = int((length(value) + width - 1) / width)
      if (count < 1) count = 1
      return count
    }
    function top_border() {
      print "┌" repeat("─", 10) "┬" repeat("─", 15) "┬" repeat("─", 92) "┐"
    }
    function mid_border() {
      print "├" repeat("─", 10) "┼" repeat("─", 15) "┼" repeat("─", 92) "┤"
    }
    function bottom_border() {
      print "└" repeat("─", 10) "┴" repeat("─", 15) "┴" repeat("─", 92) "┘"
    }
    function row(key, status, summary, lines, i) {
      lines = line_count(summary, 90)
      for (i = 1; i <= lines; i++) {
        if (i == 1) {
          printf "│ %-8s │ %-13s │ %-90s │\n", \
            cell(key, 8), cell(status, 13), chunk(summary, 90, i)
        } else {
          printf "│ %-8s │ %-13s │ %-90s │\n", "", "", chunk(summary, 90, i)
        }
      }
    }
    NR == 1 {
      top_border()
      row($1, $2, $3)
      mid_border()
      next
    }
    {
      row($1, $2, $3)
    }
    END {
      if (NR > 0) bottom_border()
    }
  '
}

_jira_print_pickup_table() {
  awk -F '\t' '
    function repeat(char, count, out, i) {
      out = ""
      for (i = 0; i < count; i++) out = out char
      return out
    }
    function cell(value, width) {
      gsub(/\r|\n|\t/, " ", value)
      if (length(value) > width) return substr(value, 1, width - 3) "..."
      return value
    }
    function chunk(value, width, part) {
      gsub(/\r|\n|\t/, " ", value)
      return substr(value, ((part - 1) * width) + 1, width)
    }
    function line_count(value, width, count) {
      count = int((length(value) + width - 1) / width)
      if (count < 1) count = 1
      return count
    }
    function top_border() {
      print "┌" repeat("─", 10) "┬" repeat("─", 15) "┬" repeat("─", 10) "┬" repeat("─", 26) "┬" repeat("─", 62) "┐"
    }
    function mid_border() {
      print "├" repeat("─", 10) "┼" repeat("─", 15) "┼" repeat("─", 10) "┼" repeat("─", 26) "┼" repeat("─", 62) "┤"
    }
    function bottom_border() {
      print "└" repeat("─", 10) "┴" repeat("─", 15) "┴" repeat("─", 10) "┴" repeat("─", 26) "┴" repeat("─", 62) "┘"
    }
    function row(key, status, priority, component, summary, lines, i) {
      lines = line_count(summary, 60)
      for (i = 1; i <= lines; i++) {
        if (i == 1) {
          printf "│ %-8s │ %-13s │ %-8s │ %-24s │ %-60s │\n", \
            cell(key, 8), cell(status, 13), cell(priority, 8), cell(component, 24), chunk(summary, 60, i)
        } else {
          printf "│ %-8s │ %-13s │ %-8s │ %-24s │ %-60s │\n", "", "", "", "", chunk(summary, 60, i)
        }
      }
    }
    NR == 1 {
      top_border()
      row($1, $2, $3, $4, $5)
      mid_border()
      next
    }
    {
      row($1, $2, $3, $4, $5)
      if (!last_row) last_row = 1
    }
    END {
      if (NR > 0) bottom_border()
    }
  '
}

jira-pickup-items() {
  local limit="${1:-25}"
  if [[ "$limit" != <-> ]]; then
    print -u2 "Usage: jira-pickup-items [limit]"
    return 1
  fi

  local jql='project = WOW AND assignee IS EMPTY AND sprint in openSprints() AND resolution IS EMPTY ORDER BY priority DESC, updated DESC'
  if command -v jq >/dev/null 2>&1 &&
    command -v curl >/dev/null 2>&1 &&
    [[ -n "${ATLASSIAN_SITE:-}" && -n "${ATLASSIAN_EMAIL:-}" && -n "${ATLASSIAN_API_TOKEN:-}" ]]; then
    local json formatted
    json="$(curl -sS -u "$ATLASSIAN_EMAIL:$ATLASSIAN_API_TOKEN" \
      -G -H "Accept: application/json" \
      --data-urlencode "jql=$jql" \
      --data-urlencode "maxResults=$limit" \
      --data-urlencode "fields=summary,status,priority,components" \
      "https://$ATLASSIAN_SITE/rest/api/3/search/jql" 2>/dev/null)" && {
      formatted="$(print -r -- "$json" |
        jq -r '
          def name_value:
            if type == "array" then map(.name // .value // .) | join(", ")
            elif type == "object" then .name // .value // ""
            else . // "" end;
          ["KEY", "STATUS", "PRIORITY", "COMPONENT", "SUMMARY"],
          (.issues[] |
            [
              (.key // ""),
              (.fields.status | name_value),
              (.fields.priority | name_value),
              (.fields.components | name_value),
              (.fields.summary // "")
            ]
          )
          | @tsv
        ' 2>/dev/null)" && {
          print -r -- "$formatted" | _jira_print_pickup_table
          return
        }
    }
  fi

  _jira_acli jira workitem search --jql "$jql" --limit "$limit" --fields key,status,priority,summary
}

_jira_load_context
