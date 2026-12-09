
# Use Tools available
- use `mcp_context7_query-docs` (and `mcp_context7_resolve-library-id`) to query for API documentation.
- use `sg` (`ast-grep`) CLI for AST/structural code search, `rg` for text search, `fd` for file discovery, and `jq` / `yq` for filtering JSON/YAML outputs.
- do not write or run ad-hoc `python3` scripts or one-liners for file search, text processing, or JSON/log filtering when `read_file`, `rg`, `fd`, `sg`, or `jq` can do the job.
- when querying MCP tools (Datadog, Linear, Notion, Retool), scope queries tightly (narrow time ranges, targeted filters, explicit limits) to avoid oversized payloads spilling to raw output files.
- prefer batching CLI queries and filtering output with bash/pipes (`gh`, `jq`, etc.) in a single shell call rather than making many sequential round-trips that waste tokens.
- for recurring or unattended multi-step bash workflows, encapsulate the logic in an executable script under `~/.gemini/skills/<skill>/scripts/` rather than repeating ad-hoc multi-line shell wrappers (`VAR=$(...)`, `if`/`for`, heredocs) that break prefix-based command auto-approval.
- store personal Antigravity skills under `~/.gemini/skills/<name>/` (tracked in dotfiles) rather than `~/.gemini/config/plugins/`.

# Git operations
never rebase or ammend commits. only merge origin/main and make new commits in monaco repos.

# Making changes
- break down commits by units of work
- commits should be broken down into logical parts
- do not group unrelated changes into a single commit
- default to no comments (code should be self-documenting); add concise *why*-comments only for non-obvious platform/environment constraints, workarounds, or rationale the code cannot convey.
- use clear naming, descriptive variables.
- code should prioritize readability
- code should be concise, but not obfuscated.
- single PR's should strive to be around 400 lines added maximum.  Any more than that is cognitively unreviewable.
- avoid excessively defensive code and silent-skip fallbacks (speculative runtime privilege probes, redundant existence guards for objects guaranteed by earlier migrations, cargo-culted checks from prior files, `try/except ImportError`, pointless casting/`isinstance` on owned internal types); assume DB migrations run as DB owner and fail loudly instead — except for known managed-engine restrictions (e.g. Lakebase `databricks_superuser` lacking `PGC_SUSET` / native replication), which should be gated explicitly (e.g. `is_lakebase()`) with a brief *why* comment rather than runtime privilege probes.

# code-review
- default to static review only: do not run lint, build, test tools, `kustomize`, ad-hoc Python scripts, or live MCP queries just to review code (CI validates build/lint/tests).
- always diff against the PR's actual base branch (`baseRefName`), not `origin/main` blindly.
- when posting a review to github: use inline comments with explicit line anchors, severity tags, and `suggestion` blocks capped at 10 lines; default to `MEDIUM`+ non-test findings; never summarize the PR or use excessive bolding/headers; use `"approved w/ comments"` when approving with non-blocking feedback.
- always check for dependency/import cycles (Terraform modules and Python imports), AI slop / excessively defensive code (`try/except ImportError`, pointless casting/`isinstance` trees on owned internal types, runtime privilege/capability probes with silent-skip fallbacks in migrations/infra, useless tests), and secrets hygiene (never generate passwords in Terraform state; never hardcode secrets in git).
- do not flag intentional DRY duplication across environments (`dev`/`staging`/`prod`) or between Alembic migrations and ORM models.
- never approve storing production credentials, API keys, or secrets (or credentials granting access to production projects/resources) in development, staging, or other non-production environments; flag as [CRITICAL] and request changes, and never auto-approve new non-prod secrets/keys without confirming the key is unique and scoped strictly to that non-production environment.
- never auto-approve high-risk PRs (secrets/IAM/auth, prod infra/networking/stateful Terraform, DB migrations/data-deletion pipelines, oversized ~400+ line or mixed infra+app PRs); review and comment/request changes, then defer approval to manual human sign-off. Exception: clean, CI/TFC-green, Artie-only changes (including `live/production/` Artie Terraform) may be auto-approved once unresolved threads are clear, provided they do not touch secrets/credentials/IAM/auth, bundle unrelated high-risk changes, or introduce `[CRITICAL]`/`[HIGH]` findings.
- always read all existing PR review comments and threads (including security/review bots like Parameter Sentinel and Devin) before approving a PR.
