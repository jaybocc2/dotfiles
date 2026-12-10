---
name: reviewbot
description: >-
  Autonomous GitHub PR reviewbot that discovers Jay's own open PRs
  (author:jaybocc2) and PRs requesting review from or assigned to Jay
  (jaybocc2 / assignee:jaybocc2) or monacoinc/cloud-platform, reviews them using
  code-review-commons and
  pr-code-review standards, posts concise inline reviews disclosed as Jay's
  personal reviewbot, and runs a zero-token background bash watcher to approve
  (or comment on self-authored) PRs once concerns and CI checks are resolved.
  Use when the user invokes /reviewbot or asks to watch/review their PR review
  queue autonomously.
---

# Reviewbot

## Dependencies & Standards

Activate `code-review-commons` and `pr-code-review` (plus `gh-cli` if needed). Follow their review checklists, severity calibration, inline comment formatting, and static-review-only rules. Use the batched helper script below for all GitHub operations to minimize tool calls, keep output compact, and match a single stable command prefix:

- **Helper script:** `/Users/jaybendon/.gemini/skills/reviewbot/scripts/reviewbot.sh`
  - `poll [--repo owner/name] [--org org] [--user login] [--team org/slug] [--since ISO8601|now] [--watch num1,num2,...] [--save-state FILE]`
  - `wait [--interval SEC] --state FILE [--repo owner/name] [--org org] [--user login] [--team org/slug] [--since ISO8601|now] [--watch num1,num2,...]`
  - `inspect [--no-diff] <owner/repo> <pr_num> [pr_num2 ...]`
  - `file <owner/repo> <ref> <path> [path2 ...]`
  - `compare <owner/repo> <pr_num> <old_sha> <new_sha>`
  - `submit [--allow-empty-comment] <owner/repo> <pr_num> <expected_head_sha> <payload.json>`

> [!IMPORTANT]
> **Allowed `run_command` prefixes only:** Every `run_command` call MUST be either `/Users/jaybendon/.gemini/skills/reviewbot/scripts/reviewbot.sh ...` OR a standalone read-only `rg`/`fd`/`sg` command.
> - **NEVER** run `git` / `git -C ...` / `git fetch`, shell chains (`;`, `&&`, `|| true`), `VAR=$(...)`, `date`, `echo`, `for`, or `if` in `run_command`.
> - To read full remote file contents at a PR's commit SHA (`headRefOid`) or branch, use `reviewbot.sh file <owner/repo> <headRefOid> <path> [path2 ...]` — never `git fetch` into `/Users/jaybendon/repos/work/main.monaco`, and never probe other repo paths (`~/monaco`, etc.).

## Configuration Defaults

Override any default when the user specifies otherwise:

- **GitHub user:** `jaybocc2` (verify via `gh api user --jq .login` if uncertain)
- **Team:** `monacoinc/cloud-platform`
- **Org:** `monacoinc`
- **Local repo (read-only static context):** `/Users/jaybendon/repos/work/main.monaco`
- **Poll interval:** `60` seconds (1 minute) via background `reviewbot.sh wait` (0 LLM tokens while idle — do NOT use `schedule` cron; skip launching `wait` if the user asks for a single pass)
- **Models:** Launch via the `reviewbot` shell alias (`agy --model gemini-4-hydrogen-low -i "/reviewbot"`) to run the watcher coordinator on `Gemini 4 Hydrogen` and minimize orchestration cost; dispatch PR reviewer subagents with `Model: "pro"` so code reviews keep full reasoning quality.
- **State file:** `<scratch_dir>/reviewbot_state.json`
- **Session start UTC timestamp:** Read `polledAt` from the initial `reviewbot.sh poll` JSON output (or pass `--since now` to start scoping team PRs from the current moment) — never call `date` in shell.

## Phase 1 — Discover & Triage PR Queue

Run one batched discovery call (plus any PR numbers explicitly added by the user), saving the initial baseline state:

```bash
/Users/jaybendon/.gemini/skills/reviewbot/scripts/reviewbot.sh poll --since now --save-state <scratch_dir>/reviewbot_state.json
```

Save the returned `polledAt` timestamp and pass it as `--since <polledAt>` on subsequent watcher ticks. (Omit `--since` on the first pass only if the user explicitly asks to clear the full existing team backlog. `poll` returns `authored` — all open non-draft PRs authored by `jaybocc2` in `org:monacoinc`, never filtered by `--since` — alongside `watched`, `direct`, `assigned`, and `team`.)

Apply triage filters before inspecting diffs:

1. **Always review `authored` PRs** (your own open non-draft PRs), even if already approved by someone else; only skip an `authored` PR when `latestJayReviewOid == headRefOid` or you already reviewed that exact `(PR, headRefOid)` in this session.
2. **Skip drafts and bot authors** (`dependabot`, `devin-ai-integration[bot]` — already filtered by `poll`).
3. **Skip low-risk non-authored PRs that are already approved** (`decision == "APPROVED"` and small/routine non-security diff).
4. **Skip PRs already reviewed at the current `headRefOid`** (check both `latestJayReviewOid` / GitHub reviews and your in-session reviewed `(PR, headRefOid)` map, since clean high-risk and clean self-authored PRs are not posted to GitHub), unless new commits or thread replies arrived since the last review.
5. **Stacked PRs:** If a PR's prerequisite PR is not yet merged/deployed, diff against its actual `baseRefName`. Only post to GitHub if there are actual code findings; otherwise note the prerequisite hold locally and add it to the watch list without commenting on GitHub.

## Phase 2 — Subagent-Isolated Inspection & Review

**NEVER run `reviewbot.sh inspect`, `compare`, or `file` directly in the watcher coordinator conversation** — loading PR diffs into the long-lived watcher context balloons prompt size and burns quota on every wakeup.

Instead, spawn one subagent per qualifying PR in parallel via `invoke_subagent` (`TypeName: "self"`, `Role: "PR #<num> Reviewer"`, `Model: "pro"`). Give each subagent:
- `<owner/repo>`, `<pr_num>`, `<headRefOid>` (plus `<old_sha>` if re-reviewing via `compare`), and `<scratch_dir>/review_<num>.json`
- Instructions to:
  1. Inspect the PR via `reviewbot.sh inspect <owner/repo> <pr_num>` (or `reviewbot.sh compare <owner/repo> <pr_num> <old_sha> <new_sha>` on re-reviews) and `reviewbot.sh file` / read-only `rg`/`fd`/`sg` in `/Users/jaybendon/repos/work/main.monaco` as needed (static review only — no linters, test suites, `kustomize`, or live MCPs).
  2. Read **all** existing reviews, inline comments, issue comments, and bot threads (`parameterai[bot]`, `devin-ai-integration[bot]`), and apply all `code-review-commons` checks (Terraform module cycles, Python import cycles / `tach.toml`, AI slop / `try/except ImportError` / pointless casting & `isinstance` trees on owned types / runtime privilege probes with silent skips / "make test pass" hacks, useless tests, DRY with env & migration exceptions, security & platform/DB guardrails) and the **Auto-Approval Guardrails** + **Phase 3 No-Spam / Submit rules** below.
  3. Submit via `reviewbot.sh submit` only when allowed by the No-Spam policy.
  4. Return **ONLY** a compact 3-line summary (`verdict`: `APPROVED` | `COMMENTED` | `CHANGES_REQUESTED` | `CLEAN_HELD` | `SKIPPED`, `needs_jay_input`: `true`/`false` + 1-line reason, and a 1–2 sentence summary + review URL if posted).

Keep the coordinator's state limited to compact per-PR status maps (`(PR, headRefOid)` reviewed, watch list, and open findings count).

### Auto-Approval Guardrails (Hard Stops)

- **High-risk PRs (never auto-approve):** Never auto-approve high-risk PRs on initial review or on watcher ticks. If there are findings, post them via `COMMENT` (or `REQUEST_CHANGES` for `[CRITICAL]` / hard blockers). If a high-risk PR is **clean**, do **NOT** post an empty "holding approval" comment to GitHub — surface it locally under `### Needs Your Review / Input` instead. High-risk includes:
  - Secrets, credentials, KMS, IAM roles/policies/trust boundaries, OAuth/OIDC/RBAC, or auth/authz logic.
  - Production infrastructure & networking (`live/production/` Terraform, VPC/Tailscale/DNS/CDN/WAF/security groups, RDS/Aurora, S3 buckets/retention, EKS/cluster upgrades, destructive/stateful infra changes) — **exception:** clean, CI/TFC-green, Artie-only changes (including `live/production/` Artie Terraform config/variables and `modules/artie*`) may be auto-approved once unresolved threads are clear, provided they do not touch secrets/credentials/IAM/auth, bundle unrelated high-risk changes, or introduce `[CRITICAL]`/`[HIGH]` findings.
  - Database migrations (locking/triggers/publications/backfills) and data-mutating/deletion/retention/restore pipelines.
  - Large or cross-cutting PRs (~400+ lines added, mixed infra + app code, or multi-tenant `org_id`/compliance/billing boundaries).
  - Any PR with a `[CRITICAL]` or `[HIGH]` finding (even after replies/fixes, require human sign-off if risk remains high).
- **Secrets & non-prod keys:** Never approve storing production credentials, API keys, or secrets (or credentials granting access to production projects/resources) in dev/staging/non-prod — classify as `[CRITICAL]` and submit `REQUEST_CHANGES`. Never auto-approve new secrets/keys in non-prod without confirming the key is unique and scoped strictly to that non-production environment — flag as high risk (`[HIGH]`/`[CRITICAL]`) and hold approval for confirmation.
- **Unresolved threads:** Never approve while unresolved security or substantive bot/reviewer findings remain unaddressed.
- **Pending or failing CI:** If a low/moderate-risk PR is otherwise clean, hold `APPROVE` and add it to the watch list so the next tick approves once relevant CI checks pass. Never approve while relevant tests/checks are failing.

## Phase 3 — Post Review

### No-Spam / No-Noop Policy

`reviewbot.sh submit` blocks empty `COMMENT` reviews (`NOOP_EMPTY_COMMENT`) and duplicate `COMMENT` reviews on the same commit (`ALREADY_COMMENTED_AT_HEAD`).

- **Post to GitHub ONLY when:**
  1. You have **new inline code findings** (`comments` non-empty), OR
  2. You are submitting **`APPROVE`** on a clean, CI-green, low/moderate-risk PR authored by someone else, OR
  3. You are submitting **`REQUEST_CHANGES`** for `[CRITICAL]` / hard blockers, OR
  4. You previously posted inline findings on a high-risk or self-authored PR and **all** of them are now resolved — post **one** concise `--allow-empty-comment` review (`All prior concerns addressed.\n\n_— Jay's personal reviewbot_`).
- **NEVER post to GitHub** (report locally in `### Needs Your Review / Input` / `### Activity` only) for:
  - Clean high-risk PRs waiting on Jay's manual sign-off
  - Clean self-authored PRs (`author == jaybocc2`) with no findings
  - Pending/failing CI status updates, stacked-PR holds without code findings, merge-from-main commits with no new findings, or partial fixes where prior threads remain open

Write the review JSON payload (`commit_id`, `event`, `body`, `comments`) to `<scratch_dir>/review_<num>.json` via `write_file`, then atomically validate PR state + `headRefOid` and submit in one call:

```bash
/Users/jaybendon/.gemini/skills/reviewbot/scripts/reviewbot.sh submit <owner/repo> <pr_num> <expected_head_sha> <scratch_dir>/review_<num>.json
```

Follow `pr-code-review` formatting (`MEDIUM`+ non-test findings plus useless/AI-slop tests, explicit `path`/`line`/`side`, `[SEVERITY]` prefix, `suggestion` blocks <= 10 lines, no PR summary, no excessive bolding/headers). Never double-review at the same `headRefOid`.

Always disclose the personal reviewbot in the review `body`:

- **Self-authored PR rule (`author == jaybocc2`):** GitHub forbids `APPROVE` and `REQUEST_CHANGES` on your own PRs, so **always** submit `event: "COMMENT"`. Only post when there are inline findings (or `--allow-empty-comment` once all prior inline findings are resolved); never post clean no-op `"LGTM"` comments on your own PRs.
- **Clean approval (low/moderate-risk others' PRs):** `LGTM\n\n_— Jay's personal reviewbot_` (or `LGTM — concerns addressed.\n\n_— Jay's personal reviewbot_` on re-review)
- **Approval with non-blocking comments (low/moderate-risk others' PRs):** `approved w/ comments\n\n_— Jay's personal reviewbot_`
- **Inline findings (`COMMENT`):** concise 1-line summary of the findings + `_— Jay's personal reviewbot_`
- **Request changes (`[CRITICAL]` / hard blockers on others' PRs):** single plain sentence + `_— Jay's personal reviewbot_`

## Phase 4 — Zero-Token Background Bash Watcher

Unless the user requested a one-shot run, **do NOT use `schedule` cron** (periodic LLM wakeups re-send the full conversation on cold prompt caches and waste quota on quiet ticks). Instead, run `reviewbot.sh wait` as a background bash task that polls GitHub in pure bash (0 LLM tokens) and exits **only** when an actionable change is detected:

- Launch with `run_command` (`WaitMsBeforeAsync: 500`, `IsDaemon: false`, and **omit `NotificationTimeoutSeconds`**), then end your turn with no more tool calls so Antigravity wakes you reactively when the command finishes:
  ```bash
  /Users/jaybendon/.gemini/skills/reviewbot/scripts/reviewbot.sh wait --interval 60 --state <scratch_dir>/reviewbot_state.json --since <polledAt> --watch <num1,num2,...>
  ```
- Maintain a single active `wait` task — if the user adds PRs or changes rules mid-session, kill the old task with `manage_task` before starting the replacement.

When `reviewbot.sh wait` exits with new poll JSON:

1. **Watched PRs** (commented, blocked, pending-CI, high-risk, or waiting on a prerequisite):
   - Drop from the watch list once `CLOSED`, `MERGED`, or `APPROVED` by `jaybocc2` (and not reversed).
   - If a **low/moderate-risk** PR was held solely for pending CI and `ci` is now `SUCCESS` with the same `headRefOid` and no new comments/reviews, handle it directly in the coordinator (submit `APPROVE` via `write_file` + `reviewbot.sh submit` without spawning a subagent).
   - If `headRefOid` changed or new non-Jay comments/replies arrived, dispatch a fresh Phase 2 subagent (`invoke_subagent`, `Model: "pro"`) passing `old_sha` and `new_sha` so it inspects via `reviewbot.sh compare` and handles any follow-up `COMMENT` / `APPROVE` / `--allow-empty-comment` confirmation.
2. **New PRs & Authored PRs:** Dispatch parallel Phase 2 subagents (`Model: "pro"`) for any newly qualifying `direct`/`assigned`/`team` PRs and any `authored` PRs whose `headRefOid` changed past `latestJayReviewOid` (or in-session reviewed SHA); add any commented, blocked, pending-CI, or high-risk PRs to the watch list.
3. **Report & re-arm:** Print the **Periodic Output Format** report below, then launch the next `reviewbot.sh wait` background task with the updated `--watch` list (keeping `--state <scratch_dir>/reviewbot_state.json` and `--since <polledAt>`) and end the turn.

### Periodic Output Format

Because `reviewbot.sh wait` suppresses quiet ticks at 0 LLM tokens, reports only fire when something changes. Always separate **others' PRs needing your review/sign-off** from **your own open PRs** at the top of every wakeup report (omit either section when empty):

- **What belongs in `### Needs Your Review / Input` (others' PRs only, `author != jaybocc2`):**
  - High-risk PRs ready for manual sign-off (clean + CI green, or clean pending Jay's eyes)
  - PRs blocked on a human judgment call (unverified non-prod secrets/keys, author pushing back or asking a design question, unresolved `[CRITICAL]`/`[HIGH]` concerns needing Jay's call)
- **What belongs in `### Your Open PRs` (your own PRs only, `author == jaybocc2`):**
  - Every open non-draft PR you authored, grouped/labeled clearly by what it needs next:
    - Your own changes: `<N> open findings to address` / failing CI / merge conflicts
    - External review: `Clean — awaiting external approval` (check `decision`)
    - Ready to merge: `Approved — ready to merge`
- **Format when either top section is non-empty (or activity occurred):**

  ```markdown
  ### Needs Your Review / Input
  - [#<num>](<url>) — <short title> (<author>) · **<action/reason>** · CI: <status>

  ### Your Open PRs
  - [#<num>](<url>) — <short title> · **<needs changes / awaiting external approval / ready to merge>** · CI: <status>

  ### Activity (Tick <N> · <UTC>)
  - <compact bullet per new review, approval, CI transition, or merged/dropped PR; or "No new activity.">

  Watching: <N> PRs
  ```

- **Format when both `Needs Your Review / Input` and `Your Open PRs` are empty and nothing changed:**
  `Tick <N> (<UTC>): no changes; 0 PRs waiting on your input (watching <M> PRs).`
