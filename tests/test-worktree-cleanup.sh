#!/usr/bin/env bash
# Tests for worktree-cleanup. Everything runs in a temporary folder with a fake
# gh and a fake herdr; the real repositories and timers are never touched.
# shellcheck disable=SC2016 # the fake commands expand their variables later
set -euo pipefail
script=$(cd "$(dirname "$0")/.." && pwd)/config/worktree-cleanup/.local/bin/worktree-cleanup
tmp=$(mktemp -d)
tmp=$(cd "$tmp" && pwd -P)
pids=()
cleanup() {
    [[ ${#pids[@]} -eq 0 ]] || kill "${pids[@]}" 2>/dev/null || true
    chmod -R u+rwx "$tmp" 2>/dev/null || true
    rm -rf "$tmp"
}
trap cleanup EXIT

export HOME="$tmp/home" WORKTREE_CLEANUP_ROOT="$tmp/root" FAKE="$tmp/fake"
export XDG_STATE_HOME="$tmp/state" XDG_CONFIG_HOME="$tmp/config"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE
mkdir -p "$HOME" "$WORKTREE_CLEANUP_ROOT" "$FAKE/prs" "$FAKE/bin"
export PATH="$FAKE/bin:$PATH"

passed=0
failed=0
ok() { passed=$((passed + 1)); }
bad() {
    failed=$((failed + 1))
    printf 'FAIL: %s\n' "$*" >&2
}
check() { # check <description> <command...>
    local what=$1
    shift
    if "$@"; then ok; else bad "$what"; fi
}
has() { grep -qF -- "$2" <<<"$1"; }
lacks() { ! has "$1" "$2"; }
# expect <action> <worktree> <part of the reason>: checks one line of $out.
expect() {
    local line
    line=$(grep -E "^(keep|remove|removed) .*  $2  " <<<"$out" || true)
    if [[ "$line" == "$1 "* && "$line" == *"$3"* ]]; then
        ok
    else
        bad "$2: expected [$1 ... $3], got [$line]"
    fi
}

fake() { # fake <name> <body>
    printf '#!/usr/bin/env bash\n%s\n' "$2" >"$FAKE/bin/$1"
    chmod +x "$FAKE/bin/$1"
}
fake gh '
[[ ! -e "$FAKE/gh-fails" ]] || exit 1
while (($#)); do case $1 in --head) head=$2 ;; esac; shift; done
echo "$head" >>"$FAKE/gh.log"
cat "$FAKE/prs/$head" 2>/dev/null || echo "[]"'
# A herdr that knows the workspaces made by make_workspace. A removal closes
# the panes (kills their processes) and removes the worktree, like the real one.
fake herdr '
[[ -d "$FAKE/herdr" ]] || exit 1
echo "$*" >>"$FAKE/herdr.log"
cd "$FAKE/herdr"
case "$1 $2" in
"worktree list") jq -s "{result:{worktrees:.}}" worktrees/* ;;
"workspace list") jq -s "{result:{workspaces:.}}" workspaces/* ;;
"workspace focus") ;;
"pane list") jq -s "{result:{panes:.}}" panes/* ;;
"agent list") jq -s "{result:{agents:.}}" agents/* ;;
"pane process-info") jq "{result:{process_info:{shell_pid:.}}}" "pids/$4" ;;
"worktree remove")
    kill "$(cat "pids/$4:p1")"
    path=$(jq -r .path "worktrees/$4")
    git -C "$path/../.." worktree remove "$path" ;;
*) exit 1 ;;
esac'

make_repo() { # make_repo <name>
    repo="$WORKTREE_CLEANUP_ROOT/$1"
    git init -q --bare -b main "$tmp/$1.git"
    git clone -q "$tmp/$1.git" "$repo" 2>/dev/null
    printf '.worktrees/\n.env\nnode_modules/\n' >"$repo/.gitignore"
    git -C "$repo" add .gitignore
    git -C "$repo" commit -qm init
    git -C "$repo" push -q origin main
    git -C "$repo" remote set-head origin main
}
age() { # age <worktree>: the last Git activity was long ago
    local gitdir file
    gitdir=$(git -C "$1" rev-parse --absolute-git-dir)
    for file in HEAD index logs/HEAD; do
        [[ ! -e "$gitdir/$file" ]] || touch -t 202001010000 "$gitdir/$file"
    done
}
make_wt() { # make_wt <name>: a worktree with one commit of its own; sets $wt
    wt="$repo/.worktrees/$1"
    git -C "$repo" worktree add -q -b "${1// /-}" "$wt" origin/main
    echo "$1" >"$wt/file"
    git -C "$wt" add file
    git -C "$wt" commit -qm "$1"
    age "$wt"
}
pr() { # pr <state> [head] [fork]: one PR as JSON, number 7
    printf '{"number":7,"state":"%s","headRefOid":"%s","isCrossRepository":%s}' \
        "$1" "${2:-$(git -C "$wt" rev-parse HEAD)}" "${3:-false}"
}
prs() { # prs <branch> <json...>
    local branch=$1 IFS=,
    shift
    mkdir -p "$(dirname "$FAKE/prs/$branch")"
    printf '[%s]\n' "$*" >"$FAKE/prs/$branch"
}
make_merged() { # make_merged <name>: a finished worktree
    make_wt "$1"
    prs "${1// /-}" "$(pr MERGED)"
}
run_inside() { # run_inside <folder>: a process with that working folder; sets $pid
    (cd "$1" && exec sleep 120) >/dev/null 2>&1 &
    pid=$!
    pids+=("$pid")
}
# make_workspace <id> <worktree> <agent status> [focused] [folder of the pane]
make_workspace() {
    local id=$1 path=$2 dir
    for dir in worktrees workspaces panes agents pids; do mkdir -p "$FAKE/herdr/$dir"; done
    cd "$FAKE/herdr"
    jq -n --arg p "$path" --arg w "$id" '{path:$p,open_workspace_id:$w}' >"worktrees/$id"
    jq -n --arg w "$id" --argjson f "${4:-false}" '{workspace_id:$w,focused:$f}' >"workspaces/$id"
    jq -n --arg w "$id" --arg c "$path" '{pane_id:($w+":p1"),workspace_id:$w,cwd:$c,foreground_cwd:$c}' >"panes/$id-1"
    jq -n --arg w "$id" --arg s "$3" '{pane_id:($w+":p1"),workspace_id:$w,agent_status:$s}' >"agents/$id"
    if [[ -n "${5:-}" ]]; then
        jq -n --arg w "$id" --arg c "$5" '{pane_id:($w+":p2"),workspace_id:$w,cwd:$c,foreground_cwd:$c}' >"panes/$id-2"
        echo 1 >"pids/$id:p2"
    fi
    cd - >/dev/null
    # The pane shell, with a child that is inside the worktree.
    (cd "$path" && exec bash -c 'trap "kill \$!; exit" TERM; sleep 120 & wait') >/dev/null 2>&1 &
    pid=$!
    pids+=("$pid")
    echo "$pid" >"$FAKE/herdr/pids/$id:p1"
}

# --- Report mode -----------------------------------------------------------
make_repo repo
make_merged merged
make_wt closed; prs closed "$(pr CLOSED)"
make_merged newer
git -C "$wt" commit -q --allow-empty -m "work after the merge"; age "$wt"

# The PR head is one commit ahead, and only the remote has that commit.
make_wt behind
ahead=$(git -C "$wt" commit-tree -p HEAD -m ahead 'HEAD^{tree}')
git -C "$wt" push -q origin "$ahead:refs/pull/7/head"
prs behind "$(pr MERGED "$ahead")"
git -C "$repo" prune --expire=now
check "setup: the PR head is not in the clone" \
    bash -c "! git -C '$repo' cat-file -e $ahead 2>/dev/null"
make_wt no-pr-head; prs no-pr-head "$(pr MERGED 1111111111111111111111111111111111111111)"

make_wt reopened; prs reopened "$(pr MERGED)" "$(pr OPEN)"
make_wt fork; prs fork "$(pr MERGED '' true)"
make_wt no-pr
git -C "$repo" worktree add -q -b in-main "$repo/.worktrees/in-main" origin/main; age "$repo/.worktrees/in-main"
git -C "$repo" worktree add -q --detach "$repo/.worktrees/detached" origin/main; age "$repo/.worktrees/detached"
make_wt detached-own; git -C "$wt" checkout -q --detach; age "$wt"
make_merged untracked; touch "$wt/new"
make_merged changed; echo more >>"$wt/file"
make_merged locked; git -C "$repo" worktree lock --reason "mine" "$wt"
make_merged merging; touch "$(git -C "$wt" rev-parse --absolute-git-dir)/MERGE_HEAD"
make_merged recent; touch "$(git -C "$wt" rev-parse --absolute-git-dir)/HEAD"
make_merged "with space"; run_inside "$wt"
make_merged "quiet space"
make_merged prefix; make_merged prefix-2; run_inside "$wt"
git -C "$repo" worktree add -q -b outside "$tmp/outside" origin/main; age "$tmp/outside"

make_merged ws-idle; make_workspace w1 "$wt" idle
make_merged ws-working; make_workspace w2 "$wt" working
make_merged ws-blocked; make_workspace w3 "$wt" blocked
make_merged ws-other; make_workspace w4 "$wt" idle; run_inside "$wt"
make_merged ws-shared; make_workspace w5 "$wt" idle false "$repo"
make_merged ws-focused; make_workspace w6 "$wt" idle true
make_merged ws-two; make_workspace w7 "$wt" idle
jq -n --arg p "$repo" '{path:$p,open_workspace_id:"w7"}' >"$FAKE/herdr/worktrees/w7-main"
sleep 1

before=$(git -C "$repo" worktree list | wc -l)
out=$("$script" 2>&1) || bad "report exits with $?"
expect remove merged "PR merged"
expect remove closed "PR closed"
expect keep newer "commits that the PR lacks"
expect remove behind "PR merged"
expect keep no-pr-head "cannot read the PR head"
expect keep reopened "PR open"
expect keep fork "no PR"
expect keep no-pr "no PR"
expect remove in-main "in the default branch"
expect remove detached "in the default branch"
expect keep detached-own "no branch"
expect keep untracked "uncommitted"
expect keep changed "uncommitted"
expect keep locked "locked"
expect keep merging "in progress"
expect keep recent "active in the last 3 days"
expect keep "with space" "process running inside"
expect remove "quiet space" "PR merged"
expect remove prefix "PR merged"
expect keep prefix-2 "process running inside"
expect remove ws-idle "closes its Herdr workspace"
expect keep ws-working "agent is working"
expect keep ws-blocked "agent is working"
expect keep ws-other "process running inside"
expect keep ws-shared "shared Herdr workspace"
expect keep ws-focused "focused"
expect keep ws-two "shared Herdr workspace"
check "a worktree outside .worktrees is ignored" lacks "$out" outside
check "the report ends with a count" grep -qE '^[0-9]+ to remove, [0-9]+ kept$' <<<"$out"
check "a report removes nothing" test "$before" -eq "$(git -C "$repo" worktree list | wc -l)"
check "gh is asked only when the local checks pass" lacks "$(cat "$FAKE/gh.log")" untracked

mv "$FAKE/herdr" "$FAKE/herdr-off"
out=$("$script" 2>&1) || true
expect keep ws-idle "process running inside"
mv "$FAKE/herdr-off" "$FAKE/herdr"

touch "$FAKE/gh-fails"
out=$("$script" 2>&1) || true
expect keep merged "cannot list PRs"
expect keep in-main "cannot list PRs"
rm "$FAKE/gh-fails"

git -C "$repo" remote set-url origin "$tmp/gone.git"
out=$("$script" 2>&1) || true
expect keep merged "cannot fetch"
git -C "$repo" remote set-url origin "$tmp/repo.git"

fake lsof 'exit 1'
out=$("$script" 2>&1) || true
expect keep merged "cannot list processes"
check "nothing is removable without a process list" lacks "$out" "remove "
rm "$FAKE/bin/lsof"

# --- Apply mode ------------------------------------------------------------
git -C "$repo" worktree unlock "$repo/.worktrees/locked"
git -C "$repo" worktree lock "$repo/.worktrees/locked"
kept_names=$("$script" | awk -F '  +' '$1 == "keep" {print $3}')
make_merged secrets
printf '.nx/\n.kotlin/\n*.tsbuildinfo\n' >>"$(git -C "$repo" rev-parse --absolute-git-dir)/info/exclude"
mkdir -p "$wt/apps/a b" "$wt/node_modules/x" "$wt/.nx" "$wt/.kotlin"
touch "$wt/.nx/graph" "$wt/.kotlin/log" "$wt/apps/a b/x.tsbuildinfo"
echo TOKEN >"$wt/apps/a b/.env"; echo js >"$wt/node_modules/x/index.js"
make_merged gone-by-hand; rm -rf "$wt"
"$script" >/dev/null
check "a report prunes nothing" has "$(git -C "$repo" worktree list)" gone-by-hand
head=$(git -C "$repo" rev-parse merged)

out=$("$script" --apply 2>&1) || bad "--apply exits with $?"
expect removed merged "PR merged"
check "merged: folder is gone" test ! -e "$repo/.worktrees/merged"
check "merged: branch is gone" bash -c "! git -C '$repo' rev-parse -q --verify refs/heads/merged"
log=$(cat "$XDG_STATE_HOME/worktree-cleanup/removed.log")
check "the log has the path, branch and commit" has "$log" "$repo/.worktrees/merged"$'\t'"merged"$'\t'"$head"$'\t-'
for name in closed in-main; do
    check "$name: folder is gone" test ! -e "$repo/.worktrees/$name"
    check "$name: branch stays" git -C "$repo" rev-parse -q --verify "refs/heads/$name" >/dev/null
done
check "detached: folder is gone" test ! -e "$repo/.worktrees/detached"
check "idle workspace: folder is gone" test ! -e "$repo/.worktrees/ws-idle"
check "idle workspace: herdr closed it" has "$(cat "$FAKE/herdr.log")" "worktree remove --workspace w1"
check "the focus goes back to the focused workspace" \
    test "$(grep -A1 'worktree remove' "$FAKE/herdr.log" | tail -1)" = "workspace focus w6"
check "herdr closed no other workspace" test "$(grep -c 'worktree remove' "$FAKE/herdr.log")" -eq 1
check "herdr never gets --force" lacks "$(cat "$FAKE/herdr.log")" --force
while IFS= read -r name; do
    check "$name: folder stays" test -d "$repo/.worktrees/$name"
done <<<"$kept_names"
check "a folder deleted by hand is pruned" lacks "$(git -C "$repo" worktree list)" gone-by-hand

archive=$(ls "$XDG_STATE_HOME"/worktree-cleanup/archive/*secrets*.tar.gz)
files=$(tar -tzf "$archive")
check "the archive has .env and no build output" test "$files" = "apps/a b/.env"
check "the archive is private" test "$(find "$archive" -perm 600)" = "$archive"
check "the log names the archive" has "$log" "$archive"
check "no archive without ignored files" test "$(find "$XDG_STATE_HOME/worktree-cleanup/archive" -type f | wc -l)" -eq 1

# Something changes between the first check and the removal.
real_tar=$(command -v tar)
export real_tar
make_merged late-file; echo s >"$wt/.env"; export late=$wt
fake tar '"$real_tar" "$@"; touch "$late/new"'
out=$("$script" --apply 2>&1) || true
expect keep late-file "uncommitted"
check "late file: folder stays" test -d "$wt"
make_merged late-process; echo s >"$wt/.env"; late=$wt
fake tar '"$real_tar" "$@"; (cd "$late" && exec sleep 5) >/dev/null 2>&1 & sleep 0.5'
out=$("$script" --apply 2>&1) || true
expect keep late-process "process running inside"
make_merged late-commit; echo s >"$wt/.env"; late=$wt
fake tar '"$real_tar" "$@"; git -C "$late" commit -q --allow-empty -m late; touch -t 202001010000 "$(git -C "$late" rev-parse --absolute-git-dir)"/{HEAD,index,logs/HEAD}'
out=$("$script" --apply 2>&1) || true
expect keep late-commit "new commit"
make_merged bad-tar; echo s >"$wt/.env"
fake tar 'exit 1'
code=0; out=$("$script" --apply 2>&1) || code=$?
expect keep bad-tar "cannot archive ignored files"
check "a failed archive exits 1" test "$code" -eq 1
rm "$FAKE/bin/tar"

chmod a-w "$XDG_STATE_HOME/worktree-cleanup/removed.log"
make_merged no-log
code=0; out=$("$script" --apply 2>&1) || code=$?
expect keep no-log "cannot write the log"
check "a failed log exits 1" test "$code" -eq 1
chmod u+w "$XDG_STATE_HOME/worktree-cleanup/removed.log"

mkdir "$XDG_STATE_HOME/worktree-cleanup/lock"
echo $$ >"$XDG_STATE_HOME/worktree-cleanup/lock/pid"
out=$("$script" --apply 2>&1) || bad "a second run exits with $?"
check "a second run stops" has "$out" "already running"
check "a second run removes nothing" test -d "$repo/.worktrees/no-log"
echo 99999999 >"$XDG_STATE_HOME/worktree-cleanup/lock/pid"
out=$("$script" --apply 2>&1) || true
expect removed no-log "PR merged"
check "the lock is released" test ! -e "$XDG_STATE_HOME/worktree-cleanup/lock"

# Work that Git itself does not protect.
printf 'data/\n' >>"$(git -C "$repo" rev-parse --absolute-git-dir)/info/exclude"
make_merged no-delete; mkdir "$wt/data"; echo s >"$wt/.env"; echo d >"$wt/data/db"; chmod 500 "$wt/data"
make_merged no-read; mkdir "$wt/data"; echo d >"$wt/data/db"; chmod 000 "$wt/data"
make_merged outer
git -C "$repo" worktree add -q -b inner "$wt/.worktrees/inner" origin/main; age "$wt/.worktrees/inner"
echo edit >>"$wt/.worktrees/inner/.gitignore"
make_merged skip-flag; git -C "$wt" update-index --skip-worktree file; echo local >>"$wt/file"; age "$wt"
make_merged assume-flag; git -C "$wt" update-index --assume-unchanged file; echo local >>"$wt/file"; age "$wt"
make_merged sparse; git -C "$wt" update-index --skip-worktree file; rm "$wt/file"; age "$wt"
make_merged målform; run_inside "$wt"
make_merged a-b; echo one >"$wt/.env"
make_merged a/b; echo two >"$wt/.env"
fake date 'case $* in +%Y%m%dT%H%M%S) echo 20260101T000000 ;; *) exec '"$(command -v date)"' "$@" ;; esac'
sleep 0.5
code=0; out=$(LC_ALL=C "$script" --apply 2>&1) || code=$?
rm "$FAKE/bin/date"
expect keep no-delete "cannot delete all its folders"
check "no-delete: .env stays" test -e "$repo/.worktrees/no-delete/.env"
expect keep no-read "cannot"
check "no-read: folder stays" test -d "$repo/.worktrees/no-read/data"
expect keep outer "another worktree is inside it"
check "inner: its edit stays" grep -q edit "$repo/.worktrees/outer/.worktrees/inner/.gitignore"
expect keep skip-flag "hidden from git status"
expect keep assume-flag "hidden from git status"
expect removed sparse "PR merged"
check "a name outside ASCII stays when its processes are unclear" test -d "$repo/.worktrees/målform"
expect removed a-b "PR merged"
expect removed a/b "PR merged"
check "a-b and a/b each have an archive" \
    test "$(find "$XDG_STATE_HOME/worktree-cleanup/archive" -name '*-a-b*' | wc -l)" -eq 2
chmod -R u+rwx "$repo/.worktrees/no-delete" "$repo/.worktrees/no-read"
git -C "$repo" worktree lock "$repo/.worktrees/no-delete"
git -C "$repo" worktree lock "$repo/.worktrees/no-read"

# Git stops halfway: it deleted .env, but the folder is still there.
make_merged halfway; echo s >"$wt/.env"
real_git=$(command -v git)
export real_git
fake git 'if [[ "$*" == *"worktree remove"*halfway ]]; then rm "${@: -1}/.env"; exit 1; fi; exec "$real_git" "$@"'
code=0; out=$("$script" --apply 2>&1) || code=$?
rm "$FAKE/bin/git"
expect keep halfway "removal is incomplete"
archive=$(find "$XDG_STATE_HOME/worktree-cleanup/archive" -name '*halfway*')
check "halfway: the archive stays" has "$(tar -tzf "$archive")" .env
check "halfway: the report names the archive" has "$out" "$archive"
check "halfway: exits 1" test "$code" -eq 1
check "halfway: the log says so" has "$(grep halfway "$XDG_STATE_HOME/worktree-cleanup/removed.log" | tail -1)" incomplete
git -C "$repo" worktree lock "$repo/.worktrees/halfway"

# --- Daily job -------------------------------------------------------------
fake systemctl 'echo "systemctl $*" >>"$FAKE/jobs.log"'
fake launchctl 'echo "launchctl $*" >>"$FAKE/jobs.log"; [[ "$1" != bootout ]] || exit 3'
units="$XDG_CONFIG_HOME/systemd/user"
plist="$HOME/Library/LaunchAgents/local.worktree-cleanup.plist"
job="$HOME/.local/bin/worktree-cleanup"

fake uname 'echo Linux'
if out=$("$script" install 2>&1); then bad "install works without the stowed script"; else ok; fi
check "install names the missing script" has "$out" "$job"
mkdir -p "$HOME/.local/bin"; ln -s "$script" "$job"

"$script" install >/dev/null || bad "install exits with $?"
check "the job removes by default" grep -qE "^ExecStart=.*$job\"? --scheduled --apply$" "$units/worktree-cleanup.service"
check "the job finds mise tools" grep -qF "$HOME/.local/share/mise/shims:" "$units/worktree-cleanup.service"
check "the timer runs daily" grep -qxF 'OnCalendar=*-*-* 12:30' "$units/worktree-cleanup.timer"
check "the timer catches up" grep -qxF 'Persistent=true' "$units/worktree-cleanup.timer"
check "the timer is on" has "$(cat "$FAKE/jobs.log")" "systemctl --user enable --now worktree-cleanup.timer"
"$script" install --report >/dev/null
check "--report turns removal off" lacks "$(cat "$units/worktree-cleanup.service")" --apply
"$script" install >/dev/null
check "install turns removal on again" has "$(cat "$units/worktree-cleanup.service")" --apply
"$script" install --report >/dev/null
"$script" install --keep-choice >/dev/null
check "provisioning keeps report mode" lacks "$(cat "$units/worktree-cleanup.service")" --apply
fake systemctl 'exit 1'
if "$script" install >/dev/null 2>&1; then bad "install hides a systemd failure"; else ok; fi
fake systemctl 'echo "systemctl $*" >>"$FAKE/jobs.log"'
"$script" uninstall >/dev/null || bad "uninstall exits with $?"
check "uninstall stops the timer" has "$(cat "$FAKE/jobs.log")" "systemctl --user disable --now worktree-cleanup.timer"
check "uninstall removes the units" test ! -e "$units/worktree-cleanup.service" -a ! -e "$units/worktree-cleanup.timer"
"$script" uninstall >/dev/null || bad "a second uninstall exits with $?"
"$script" install --keep-choice >/dev/null || bad "install --keep-choice exits with $?"
check "provisioning keeps an uninstall" test ! -e "$units/worktree-cleanup.timer"
rm -rf "$XDG_STATE_HOME/worktree-cleanup/job-mode"
"$script" install --keep-choice >/dev/null
check "a new machine gets removal" has "$(cat "$units/worktree-cleanup.service")" --apply
"$script" uninstall >/dev/null

fake uname 'echo Darwin'
"$script" install >/dev/null || bad "install on macOS exits with $?"
check "launchd: the job is loaded" has "$(cat "$FAKE/jobs.log")" "launchctl bootstrap gui/$(id -u) $plist"
check "launchd: valid plist" python3 -c '
import plistlib, sys
job = plistlib.load(open(sys.argv[1], "rb"))
assert job["ProgramArguments"] == [sys.argv[2], "--scheduled", "--apply"], job
assert job["StartCalendarInterval"] == {"Hour": 12, "Minute": 30}, job
assert "/opt/homebrew/bin" in job["EnvironmentVariables"]["PATH"], job
' "$plist" "$job"
"$script" install --report >/dev/null
check "launchd: --report turns removal off" lacks "$(cat "$plist")" --apply
"$script" uninstall >/dev/null || bad "uninstall on macOS exits with $?"
check "launchd: uninstall removes the plist" test ! -e "$plist"
"$script" uninstall >/dev/null || bad "a second uninstall on macOS exits with $?"
rm "$FAKE/bin/uname"

check "status before the first run" has "$("$script" status)" "no scheduled run yet"
out=$("$script" --scheduled 2>&1) || bad "--scheduled exits with $?"
check "a scheduled run prints nothing" test -z "$out"
out=$("$script" status)
check "status shows the time" has "$out" "$(date +%Y-%m-%d)"
expect keep no-pr "no PR"
check "status shows the count" grep -qE '^[0-9]+ to remove, [0-9]+ kept$' <<<"$out"

printf '%d passed, %d failed\n' "$passed" "$failed"
[[ "$failed" -eq 0 ]]
