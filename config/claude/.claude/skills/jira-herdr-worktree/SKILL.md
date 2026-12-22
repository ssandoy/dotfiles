---
name: jira-herdr-worktree
description: Start implementation of a Jira issue in a dedicated Herdr worktree and hand it to an agent with the ticket, comments, and relevant conversation decisions as context. Use whenever the user asks to implement or delegate a Jira task in a Herdr workspace, especially across repositories; do not use for read-only ticket requests.
---

# Jira Herdr Worktree

Use this workflow when the user wants implementation started by an agent in a Jira-specific Herdr workspace. It composes the existing `jira-ticket` and `issue-autopilot` helpers so Jira handling, worktree setup, standard workspace tabs, and agent startup follow the established conventions.

## Confirm prerequisites

1. Require `HERDR_ENV=1` and `HERDR_PANE_ID`. If either is missing, explain that the handoff needs to be started from a Herdr pane and stop.
2. Resolve the Jira issue from the conversation. If multiple issue keys are present, ask which one to start. If none is present, ask for a key or URL; do not guess the current issue.
3. Identify the target repository and its local clone path. Prefer a repository explicitly named by the user. If the task could belong to more than one repository or the clone path is unknown, ask before changing Jira state or creating a worktree.
4. Confirm the requested agent. Use Copilot when requested; otherwise use the agent the user specified. If the user only says “an agent,” use Copilot.
5. Read the repo's working-tree state without modifying it. A dirty primary checkout is not a reason to stop because work will happen in a linked worktree. Never stash, clean, reset, or overwrite existing work.

Read-only requests such as “read this ticket,” “summarize this issue,” or “don't change anything” are not authorization to start the ticket or create a workspace. Use the `jira-ticket` skill for those requests.

## Read and start the Jira issue

Use the existing Jira helper and follow the `jira-ticket` skill's start-work requirements:

1. Read the issue and its comments. Comments may clarify or supersede the description, so include them in the handoff.
2. Select the issue as `jira-current` and immediately verify that the selected key matches.
3. Run the helper's `start` action to assign the issue to the current user if needed and move it to In Progress. Do not make other Jira-side changes.
4. If reading, selecting, verifying, assigning, or transitioning fails, stop and report the error. Do not create the worktree or pretend the handoff succeeded.

Do not run the Jira helper's `branch` action: it changes the current checkout. This workflow creates a separate worktree instead.

## Prepare the worktree and handoff

1. Resolve the repository root and its origin default branch. Fetch that branch and verify it is available before creating the worktree. If the default branch cannot be determined or fetched, stop and report the problem.
2. Build a short branch name from the issue key and summary, for example `WOW-2737-driftsmelding-feature-toggle`. Use the path `<repo-root>/.worktrees/<branch>`. If that branch or path already exists, inspect whether it is already an open handoff; do not overwrite it or start a duplicate agent. Ask the user how to proceed if it cannot be safely reused.
3. Write a concise handoff prompt containing:
   - Jira key, summary, full description, and comments.
   - Relevant task decisions and corrections from this conversation, including acceptance criteria and constraints. Summarize only relevant context rather than copying the whole chat.
   - The exact worktree path and a requirement to make changes only there.
   - A direction not to fetch Jira again or use Jira helpers; the ticket context is already supplied.
   - A direction to inspect the repository, implement in its style, run appropriate validation, and stop with a summary for the user to review. Do not commit, push, or open a PR unless the user explicitly requested it.
4. Use the `herdr-worktree` helper to create the Herdr workspace and start the agent. It creates the standard Agents, Diff, and Run tabs and stores the prompt as `.issue-prompt.md` in the worktree. It prints `<workspace-id> <pane-id> <path>`.

   ```bash
   "$HOME/.config/herdr/herdr-worktree" \
     --repo "$repo_root" --base "$default_branch" --label "$key $short_summary" --no-focus \
     --prompt-file "$prompt_file" --agent copilot \
     "$branch"
   ```

   Use `--agent copilot` for Copilot or `--agent claude` for Claude. Pass extra agent options with `--agent-args` only when the user asks for them.
5. If workspace or agent creation fails after Jira was started, report that the Jira issue is already In Progress and clearly state what failed. Do not silently roll back Jira or claim the agent started.

## Finish

Report the issue key and its resulting Jira status, repository, branch, worktree path, Herdr workspace, and agent pane. Mention any failure or unresolved issue plainly. Leave the source checkout and source conversation available; the worktree agent owns subsequent implementation.
