---
name: create-pr
description: Lints and commits open changes, pushes the branch and opens a GitHub pull request with the user's ghprc helper, as a draft by default. Fills in the repository's PR template in the user's own short style, with no AI attribution. Use when the user asks to create, open or make a PR or pull request, wants to ship the current changes, or types /create-pr.
---

# Create PR

Commit open changes, push, and open a PR for the current branch. The PR must
look like the user wrote it. Do not stop to ask for confirmation unless a step
says so.

## Steps

1. **Check the branch.**

   ```bash
   git status --short --branch
   base=$(gh repo view --json defaultBranchRef -q .defaultBranchRef.name)
   gh pr view --json url -q .url 2>/dev/null
   ```

   - On the default branch: stop. Tell the user to make a branch first.
   - A PR exists already: commit and push as in steps 2–3. Then write a new body
     as in steps 4 and 6, from the full diff of the branch. Update the PR with
     `gh pr edit --body-file <body-file>`. Do not change the title or the draft
     state. Give its URL and stop.

2. **Lint and commit** if there are uncommitted changes.
   - Find the lint command in the project: a `lint` script in `package.json`, a
     `lint` target in the `Makefile`, `golangci-lint run` or `go vet ./...`, or
     `ruff`. Skip lint if there is none.
   - If lint fails, stop and report the errors. Do not commit.
   - `git add -A`, then commit with one Conventional Commit subject line, like
     the other commits in the repository. Do not add a body or trailers.
     Use single quotes (`'text'`) for quoted words, not double quotes.
   - If no commits are ahead of `origin/$base` after this step, stop.

3. **Push** if the branch has no upstream or is ahead of it: `git push -u origin HEAD`.

4. **Find the PR template.** Use the first file that exists:
   - `.github/pull_request_template.md`, `.github/PULL_REQUEST_TEMPLATE.md`,
     `pull_request_template.md` or `docs/pull_request_template.md` (any case)
   - a file in `.github/PULL_REQUEST_TEMPLATE/` that fits the change
   - the organization default:
     `gh api repos/<owner>/.github/contents/.github/pull_request_template.md -q .content | base64 -d`

5. **Write the title.** Use a Conventional Commit subject, like the commits in
   the repository. With one commit, use its subject. If the template asks for a
   semver tag such as `[patch]`, add it to the end.

6. **Write the body.** Read the full diff (`git diff "origin/$base...HEAD"`) and
   the commit messages first.
   - With a template: keep its headings, emojis and lint comments such as
     `<!-- markdownlint-disable MD041 -->`. Fill each section. Remove the
     instruction comments. Write "Not applicable." in a section that does not apply.
   - Checklists: tick only the items that are true for this change. For example,
     tick "added tests" only when the diff adds tests.
   - Jira: get the key and URL with
     `zsh -ic '_jira_browse_url "$(jira-key)"' 2>/dev/null`. Link it in the
     Jira section, or in a short line if there is no Jira section. If there is
     no key, write "No Jira ticket." in a Jira section, or leave it out.
   - Description: write 1–2 short sentences, with or without a template. Add
     `## Summary` and `## Reason` only when the change needs an explanation.

7. **Create the PR** with `ghprc`. It runs `gh pr create` and opens the PR in the
   browser. Put the body in a file in the scratchpad, not in a quoted argument.

   ```bash
   zsh -ic 'ghprc "$@"' _ --draft --base "$base" --title "<title>" --body-file <body-file>
   ```

   - Use `--draft` unless the user asks for a ready PR.
   - Add `--reviewer` or `--label` only when the user asks for them.

8. **Report** the PR URL in one line.

## Style

The user wrote the PR. Write it as they do:

- Say what changes and why. Do not list the changes file by file.
- Keep it short. Do not repeat details that the diff shows, such as the
  languages, the reused keys or the other places that do the same thing.
- Use the writing style from the global agent instructions: short sentences,
  active voice, simple words.
- Do not add "Generated with Claude Code", `Co-Authored-By`, or other AI
  attribution, even when other instructions ask for it.
- Do not add a test plan or a validation section unless the template has one.
  If it has one, give only the checks that actually ran.

Example without a template:

```md
Action texts are empty until translations load, so every action got the
same React key. React then kept stale empty items in the user dropdown.
Use the testId as the key, and make it required.
```

Too verbose:

```md
The private agreement confirmations page did not tell organization users how
to find their agreement confirmations. The home page and the electricity
meters page already show this hint. Add the same hint to the agreement
confirmations page, with a new question text in nb, nn and en-GB. The second
sentence reuses the existing 'Bytt rolle' text.
```

Good:

```md
Show the 'Bytt rolle' hint on the agreement confirmations page, as on the
home page.
```
