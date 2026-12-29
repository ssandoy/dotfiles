#!/usr/bin/env bash
# herdr-worktree handoff: only prompt the new agent when it has something to
# continue from (a context summary or a forked Codex session).
source "$(dirname "$0")/helpers.sh"
make_clone repo git@github.com:o/r.git
root="$CLONES_DIR/repo"
stub hunk 'true'
stub_herdr
mv "$SANDBOX/bin/herdr" "$SANDBOX/bin/herdr-base"

# handoff <agent-kind> <session-id> <args...>: run herdr-worktree from a pane
# with that agent; prints the herdr calls it made.
handoff() {
    local kind=$1 session=$2
    shift 2
    cat >"$SANDBOX/bin/herdr" <<STUB
#!/usr/bin/env bash
if [[ "\$1 \$2" == "agent get" ]]; then
    echo '{"result":{"agent":{"agent":"$kind","agent_session":{"value":"$session"}}}}'
    exit 0
fi
exec herdr-base "\$@"
STUB
    chmod +x "$SANDBOX/bin/herdr"
    : >"$STUB_LOG"
    HERDR_ACTIVE_PANE_ID=p0 "$HERDR_WORKTREE" --repo "$root" "$@" >/dev/null
    cat "$STUB_LOG"
}

# The picker keybinding has no context: the agent starts without a prompt.
log=$(handoff claude s1 --handoff-if-present claude-empty)
assert_contains "$log" "agent start claude-w1 --kind claude --pane p1"
assert_not_contains "$log" "Continue this task"

log=$(handoff copilot s1 --handoff-if-present copilot-empty)
assert_contains "$log" "agent start copilot-w1 --kind copilot --pane p1"
assert_not_contains "$log" "Continue this task"

# With context, the agent receives it.
log=$(handoff claude s1 --handoff-agent --context "Fix the parser" claude-context)
assert_contains "$log" "agent prompt claude-w1 Continue this task"
assert_contains "$log" "Fix the parser"

log=$(handoff copilot s1 --handoff-agent --context "Fix the parser" copilot-context)
assert_contains "$log" "-i Continue this task"
assert_contains "$log" "Fix the parser"

# A forked Codex session holds the conversation, so it needs no context.
log=$(handoff codex s1 --handoff-if-present codex-fork)
assert_contains "$log" "fork s1 -C $root/.worktrees/codex-fork"
assert_contains "$log" "agent prompt codex-w1 Continue this task"

# Codex without a session ID cannot fork: same as the other agents.
log=$(handoff codex "" --handoff-if-present codex-empty)
assert_contains "$log" "agent start codex-w1 --kind codex --pane p1"
assert_not_contains "$log" "Continue this task"
