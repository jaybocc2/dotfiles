---
name: reviewbot
description: >-
  Autonomous GitHub PR reviewbot that discovers PRs requesting review from Jay
  (jaybocc2) or monacoinc/cloud-platform, reviews them using code-review-commons
  and pr-code-review standards, posts concise inline reviews disclosed as Jay's
  personal reviewbot, and runs a 15-minute watcher daemon to approve PRs once
  concerns and CI checks are resolved. Use when the user invokes /reviewbot or
  asks to watch/review their PR review queue autonomously.
---

# Reviewbot

## Dependencies & Standards

Activate `code-review-commons` and `pr-code-review` (plus `gh-cli` if needed). Follow their review checklists, severity calibration, inline comment formatting, and static-review-only rules. This skill adds autonomous queue discovery, approval guardrails, and the recurring watcher daemon.

## Configuration Defaults

Override any default when the user specifies otherwise:

- **GitHub user:** `jaybocc2` (verify via `gh api user --jq .login` if uncertain)
- **Team:** `monacoinc/cloud-platform`
- **Org:** `monacoinc`
- **Local repo (read-only static context):** `/Users/jaybendon/repos/work/main.monaco`
- **Poll interval:** `*/15 * * * *` via `schedule` with `IsDaemon: true` (skip scheduling if the user asks for a single pass)
- **Session start UTC timestamp:** Capture `date -u +%Y-%m-%dT%H:%M:%SZ` at startup to scope newly arriving team PRs without pulling in stale pre-existing backlog.

## Phase 1 — Discover & Triage PR Queue

Run a single `gh api graphql` query covering direct requests and team requests (plus any PR numbers explicitly added by the user):

```graphql
{
  directPrs: search(query: "is:open is:pr org:monacoinc user-review-requested:jaybocc2 draft:false", type: ISSUE, first: 30) {
    nodes { ...prSummary }
  }
  teamPrs: search(query: "is:open is:pr org:monacoinc team-review-requested:monacoinc/cloud-platform draft:false", type: ISSUE, first: 50) {
    nodes { ...prSummary }
  }
}
fragment prSummary on PullRequest {
  repository { nameWithOwner }
  number
  title
  author { login }
  createdAt
  updatedAt
  baseRefName
  reviewDecision
  additions
  deletions
  changedFiles
  reviews(last: 10) { nodes { author { login } state } }
}
```

Apply triage filters before inspecting diffs:

1. **Skip drafts and bot authors** (`dependabot`, `devin-ai-integration[bot]`).
2. **Skip low-risk PRs that are already approved** (`reviewDecision == "APPROVED"` and small/routine non-security diff).
3. **Skip PRs already reviewed by `jaybocc2` at the current `headRefOid`**, unless new commits or thread replies arrived since Jay's last review.
4. **Stacked PRs:** If a PR's prerequisite PR is not yet merged/deployed, diff against its actual `baseRefName`, post any findings or note the prerequisite hold, and add it to the watch list instead of approving prematurely.

## Phase 2 — Inspect Each Qualifying PR

1. **Fetch metadata & CI status:**
   ```bash
   gh pr view <num> -R <repo> --json number,title,body,baseRefName,headRefName,headRefOid,state,reviewDecision,reviews,comments,statusCheckRollup,files,url
   ```
2. **Read all existing comments & bot threads (mandatory before approving):**
   ```bash
   gh api repos/<repo>/pulls/<num>/comments
   gh api repos/<repo>/pulls/<num>/reviews
   ```
   Check every thread from humans and bots (including `parameterai[bot]` / Parameter Sentinel and `devin-ai-integration[bot]`).
3. **Inspect diff & static context:**
   - Run `gh pr diff <num> -R <repo>`.
   - Use read-only tools (`read_file`, `rg`, `fd`, `sg`) in `/Users/jaybendon/repos/work/main.monaco` to verify callers or dependency cycles; default to static review only (no linters, test suites, `kustomize`, or live MCPs).
   - Apply all `code-review-commons` checks (Terraform module dependency cycles, Python import cycles / `tach.toml`, AI slop / `try/except ImportError` / pointless casting & `isinstance` trees on owned types / "make test pass" hacks, useless tests, DRY with env & migration exceptions, security & platform/DB guardrails).

### Auto-Approval Guardrails (Hard Stops)

- **Secrets & non-prod keys:** Never approve storing production credentials, API keys, or secrets (or credentials granting access to production projects/resources) in dev/staging/non-prod — classify as `[CRITICAL]` and submit `REQUEST_CHANGES`. Never auto-approve new secrets/keys in non-prod without confirming the key is unique and scoped strictly to that non-production environment — flag as high risk (`[HIGH]`/`[CRITICAL]`) and hold approval for confirmation.
- **Unresolved threads:** Never approve while unresolved security or substantive bot/reviewer findings remain unaddressed.
- **Pending or failing CI:** If the PR is otherwise clean, hold `APPROVE` and add it to the watch list so the next tick approves once relevant CI checks pass. Never approve while relevant tests/checks are failing.

## Phase 3 — Post Review (`gh api`)

Submit via `gh api repos/<repo>/pulls/<num>/reviews --method POST --input -` following `pr-code-review` formatting (`MEDIUM`+ non-test findings plus useless/AI-slop tests, explicit `path`/`line`/`side`, `[SEVERITY]` prefix, `suggestion` blocks <= 10 lines, no PR summary, no excessive bolding/headers). Never double-review at the same `headRefOid`.

Always disclose the personal reviewbot in the review `body`:

- **Clean approval:** `LGTM\n\n_— Jay's personal reviewbot_` (or `LGTM — concerns addressed.\n\n_— Jay's personal reviewbot_` on re-review)
- **Approval with non-blocking comments:** `approved w/ comments\n\n_— Jay's personal reviewbot_`
- **Comment / holding approval:** single plain sentence (e.g., `_Automated review from Jay's personal reviewbot — watching and will approve once concerns are addressed._`)
- **Request changes (`[CRITICAL]` / hard blockers):** single plain sentence + `_— Jay's personal reviewbot_`

## Phase 4 — Recurring 15-Minute Watcher Daemon

Unless the user requested a one-shot run, start one `schedule` task (`CronExpression: "*/15 * * * *"`, `IsDaemon: true`). Maintain a single active watcher schedule — if the user adds PRs or updates rules mid-session, kill the old schedule with `manage_task` before creating the replacement.

On each tick, run one combined `gh api graphql` query covering watched PRs and new PR discovery:

```graphql
{
  repository(owner: "monacoinc", name: "monaco") {
    p<NUM>: pullRequest(number: <NUM>) { ...watched }
  }
  directPrs: search(query: "is:open is:pr org:monacoinc user-review-requested:jaybocc2 draft:false", type: ISSUE, first: 30) {
    nodes { ...prSummary }
  }
  teamPrs: search(query: "is:open is:pr org:monacoinc team-review-requested:monacoinc/cloud-platform draft:false", type: ISSUE, first: 50) {
    nodes { ...prSummary }
  }
}
fragment watched on PullRequest {
  number
  state
  headRefOid
  reviewDecision
  updatedAt
  commits(last: 1) {
    nodes { commit { oid statusCheckRollup { state } } }
  }
  comments(last: 5) {
    nodes { author { login } createdAt body }
  }
  reviewThreads(last: 20) {
    nodes {
      isResolved
      path
      line
      comments(first: 10) { nodes { author { login } createdAt body } }
    }
  }
}
```

Process each tick concisely:

1. **Watched PRs** (commented, blocked, pending-CI, or waiting on a prerequisite):
   - Drop from the watch list once `CLOSED`, `MERGED`, or `APPROVED` by `jaybocc2` (and not reversed).
   - If held solely for pending CI and CI is now green with no new commits/findings, submit `APPROVE`.
   - If new commits or replies arrived, inspect the incremental diff (`gh api repos/<repo>/compare/<old_sha>...<new_sha>`), updated `gh pr diff`, and all review/bot threads; approve if all concerns are resolved and CI passes, otherwise post concise inline follow-up comments.
2. **New PRs:** Run Phases 1–3 on newly qualifying PRs (team PRs updated/created since session start; any direct requests or user-added PRs) and add any commented, blocked, or pending-CI PRs to the watch list.
3. **Report concisely:** Summarize only status changes, new reviews, or approvals (or a 1-line "no changes" note).
