---
name: pr-code-review
description: Reviews the code changes in your pull request
---
<CONTEXT>
    **GitHub Repository & PR**: Use `gh` CLI (see `gh-cli` skill if needed).
    **Pull Request Metadata**: `gh pr view <num> --json number,title,body,baseRefName,headRefName,headRefOid,state,reviewDecision,reviews,comments,statusCheckRollup,url`
    **Existing Reviews & Threads**: Read all existing PR review comments and threads (including security/review bots like Parameter Sentinel and Devin) via `gh api repos/<owner>/<repo>/pulls/<num>/comments` and `gh api repos/<owner>/<repo>/pulls/<num>/reviews` before deciding whether to approve.
    **Code Changes**: Retrieve the PR diff via `gh pr diff <num>` (scoped to the PR's `baseRefName`).
</CONTEXT>

<PROTOCOL>
Activate the `code-review-commons` skill for persona, mindset, checklist, constraints, and severity guidelines. Then submit the review using the rules in `<SUBMIT_REVIEW>`.
</PROTOCOL>

<SUBMIT_REVIEW>
**Filtering & Scope**

- By default when posting to GitHub, post **`MEDIUM` and above** issues only and exclude stylistic test-file comments (still include `[MEDIUM]`+ useless/AI-slop test findings), unless the user specifies a different threshold (e.g., `HIGH` only).
- **Line Accuracy:** Ensure comments and suggestions align with the exact `path`, `line` (and `start_line` for multi-line), `side` (`"RIGHT"` for added/modified lines, `"LEFT"` for deleted lines), and indentation of the diff.

**Inline Comment Formatting**

- With a code suggestion (only when **10 lines or fewer**):

  ````markdown
  [{{SEVERITY}}] {{COMMENT_TEXT}}

  ```suggestion
  {{CODE_SUGGESTION}}
  ```
  ````

- Without a code suggestion (or when the fix exceeds 10 lines — describe the fix concisely in prose instead):

  ````markdown
  [{{SEVERITY}}] {{COMMENT_TEXT}}
  ````

- Label optional or defensive guardrails explicitly as non-blocking (e.g., `[MEDIUM] (non-blocking) ...`).
- Verify every posted `suggestion` block contains the complete intended change (no truncated one-liners).

**Top-Level Review Body**

- **Never** summarize or describe the PR (no `## 📋 Review Summary`, no `## 🔍 General Feedback`, no excessive bolding or oversized headers).
- Approving with non-blocking comments: `"approved w/ comments"` (or 1-2 plain sentences max).
- Approving with no comments: empty body or `"LGTM"`.
- Requesting changes or commenting without approval: empty body or a single plain sentence; let inline comments carry the feedback.

**Submitting the Review (`gh api`)**

Write the JSON payload (`commit_id` / `headRefOid`, `event`, `body`, and `comments`) via `write_file` and submit with `gh api repos/<owner>/<repo>/pulls/<num>/reviews --method POST --input <payload.json>` (or use `/Users/jaybendon/.gemini/skills/reviewbot/scripts/reviewbot.sh submit <owner/repo> <num> <headRefOid> <payload.json>` for atomic `OPEN` + `headRefOid` verification).

Select `event` based on findings:
- `REQUEST_CHANGES`: Mandatory for `[CRITICAL]` issues (including production credentials/keys in non-prod) and blocking `[HIGH]` issues when requesting changes.
- `APPROVE`: Only on low/moderate-risk PRs authored by someone else when clean (or only non-blocking feedback remains), after confirming all existing reviewer/bot threads are addressed or benign. Never auto-approve high-risk PRs (secrets/IAM/auth, prod infra/networking/stateful Terraform, DB migrations/data-deletion pipelines, oversized ~400+ line or mixed infra+app PRs), except clean, CI/TFC-green, Artie-only changes (including `live/production/` Artie Terraform) that do not touch secrets/credentials/IAM/auth, bundle unrelated high-risk changes, or introduce `[CRITICAL]`/`[HIGH]` findings.
- `COMMENT`: Always use `COMMENT` on self-authored PRs (GitHub forbids `APPROVE`/`REQUEST_CHANGES` on your own PRs), on clean high-risk PRs deferred for manual human sign-off, when leaving feedback without approving/requesting changes, or when explicitly requested.

**Autonomous / Batch / Watcher Mode**

For full queue discovery, auto-approval guardrails, and recurring watcher daemon orchestration, use the `reviewbot` skill. When reviewing tagged/team PRs in batch or watching PRs:
- Always review your own open PRs (`author == viewer`) using `event: "COMMENT"` only.
- Skip low-risk PRs that are already approved.
- Note concisely in the review body that the review is from Jay's personal reviewbot.
- Never auto-approve high-risk PRs; post `COMMENT` (or `REQUEST_CHANGES` for `[CRITICAL]`/blockers) and defer approval to manual sign-off.
- When watching low/moderate-risk PRs, check new commits and thread replies and approve (or `COMMENT` on self-authored PRs) once blocking concerns are resolved and CI checks pass.
</SUBMIT_REVIEW>
