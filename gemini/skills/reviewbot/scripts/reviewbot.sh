#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  reviewbot.sh poll [--repo owner/name] [--org org] [--user login] [--team org/slug] [--since ISO8601|now] [--watch num1,num2,...] [--save-state FILE]
  reviewbot.sh wait [--interval SEC] --state FILE [--repo owner/name] [--org org] [--user login] [--team org/slug] [--since ISO8601|now] [--watch num1,num2,...]
  reviewbot.sh inspect [--no-diff] <owner/repo> <pr_num> [pr_num2 ...]
  reviewbot.sh file <owner/repo> <ref> <path> [path2 ...]
  reviewbot.sh compare <owner/repo> <pr_num> <old_sha> <new_sha>
  reviewbot.sh submit [--allow-empty-comment] <owner/repo> <pr_num> <expected_head_sha> <payload.json>
EOF
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

validate_repo() {
  [[ "$1" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "Invalid repo format: $1"
}

validate_pr_num() {
  [[ "$1" =~ ^[0-9]+$ ]] || die "Invalid PR number: $1"
}

validate_sha() {
  [[ "$1" =~ ^[0-9A-Za-z._-]+$ ]] || die "Invalid SHA/ref: $1"
}

validate_ref() {
  [[ "$1" =~ ^[0-9A-Za-z._/-]+$ && "$1" != *..* ]] || die "Invalid ref: $1"
}

fingerprint_poll() {
  local user="$1"
  jq -S --arg user "$user" '{
    watched: [(.watched // [])[] | {
      number,
      state,
      headRefOid,
      reviewDecision,
      ci,
      nonUserCommentCount: ([.recentComments[]? | select(.author != $user)] | length),
      lastNonUserCommentAt: ([.recentComments[]? | select(.author != $user) | .createdAt] | max // null),
      threads: ([.jayThreads[]? | {
        path,
        line,
        isResolved,
        nonUserReplies: ([.comments[]? | select(.author != $user)] | length),
        lastNonUserReplyAt: ([.comments[]? | select(.author != $user) | .createdAt] | max // null)
      }] | sort_by(.path, .line))
    }] | sort_by(.number),
    authored: [(.authored // [])[] | {repo, number, headRefOid, decision, ci}] | sort_by(.repo, .number),
    direct: [(.direct // [])[] | {repo, number, headRefOid, ci}] | sort_by(.repo, .number),
    assigned: [(.assigned // [])[] | {repo, number, headRefOid, ci}] | sort_by(.repo, .number),
    team: [(.team // [])[] | {repo, number, headRefOid, ci}] | sort_by(.repo, .number)
  }'
}

has_actionable_change() {
  local prev_file="$1"
  local cur_fp="$2"
  local changed
  changed="$(jq -r --slurpfile prev "$prev_file" '
    ($prev[0]) as $p | . as $c |
    def queue_changed($prev_list; $cur_list):
      ($prev_list | map({("\(.repo)#\(.number)"): .}) | add // {}) as $pm |
      any($cur_list[]; . as $item | ($pm["\($item.repo)#\($item.number)"] == null) or ($pm["\($item.repo)#\($item.number)"] != $item));
    (($c.authored != $p.authored)
    or (
      ($p.watched | map({(.number | tostring): .}) | add // {}) as $pw |
      any($c.watched[]; . as $w | ($pw[($w.number | tostring)] != null) and ($pw[($w.number | tostring)] != $w))
    )
    or queue_changed($p.direct; $c.direct)
    or queue_changed($p.assigned; $c.assigned)
    or queue_changed($p.team; $c.team))
  ' <<< "$cur_fp")"
  [[ "$changed" == "true" ]]
}

write_atomic() {
  local dest="$1"
  local content="$2"
  mkdir -p "$(dirname "$dest")"
  printf '%s\n' "$content" > "${dest}.tmp"
  mv "${dest}.tmp" "$dest"
}

cmd_poll() {
  local repo="monacoinc/monaco"
  local org="monacoinc"
  local user="jaybocc2"
  local team="monacoinc/cloud-platform"
  local since=""
  local watch=""
  local save_state=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --repo) repo="${2:-}"; shift 2 ;;
      --org) org="${2:-}"; shift 2 ;;
      --user) user="${2:-}"; shift 2 ;;
      --team) team="${2:-}"; shift 2 ;;
      --since) since="${2:-}"; shift 2 ;;
      --watch) watch="${2:-}"; shift 2 ;;
      --save-state) save_state="${2:-}"; shift 2 ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown option for poll: $1" ;;
    esac
  done

  validate_repo "$repo"
  local owner="${repo%%/*}"
  local name="${repo#*/}"
  local polled_at
  polled_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  if [[ "$since" == "now" ]]; then
    since="$polled_at"
  fi

  local watch_block=""
  local watch_fragment=""
  if [[ -n "$watch" ]]; then
    local fields=""
    local num
    IFS=',' read -ra nums <<< "$watch"
    for num in "${nums[@]}"; do
      [[ -z "$num" ]] && continue
      validate_pr_num "$num"
      fields+="    p${num}: pullRequest(number: ${num}) { ...watched }"$'\n'
    done
    if [[ -n "$fields" ]]; then
      watch_block="  repository(owner: \"${owner}\", name: \"${name}\") {
${fields}  }"
      watch_fragment='fragment watched on PullRequest {
  number
  title
  url
  author { login }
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
}'
    fi
  fi

  local query
  query="{
${watch_block}
  authoredPrs: search(query: \"is:open is:pr org:${org} author:${user} draft:false\", type: ISSUE, first: 30) {
    nodes { ...prSummary }
  }
  directPrs: search(query: \"is:open is:pr org:${org} user-review-requested:${user} draft:false\", type: ISSUE, first: 30) {
    nodes { ...prSummary }
  }
  assignedPrs: search(query: \"is:open is:pr org:${org} assignee:${user} draft:false\", type: ISSUE, first: 30) {
    nodes { ...prSummary }
  }
  teamPrs: search(query: \"is:open is:pr org:${org} team-review-requested:${team} draft:false\", type: ISSUE, first: 50) {
    nodes { ...prSummary }
  }
}
fragment prSummary on PullRequest {
  repository { nameWithOwner }
  number
  title
  url
  author { login }
  createdAt
  updatedAt
  baseRefName
  headRefOid
  reviewDecision
  additions
  deletions
  changedFiles
  commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
  reviews(last: 10) { nodes { author { login } state commit { oid } } }
}
${watch_fragment}"

  local poll_json
  poll_json="$(gh api graphql -f query="$query" | jq --arg user "$user" --arg since "$since" --arg polled_at "$polled_at" '
    def not_bot: ((.author.login // "") | IN("dependabot", "dependabot[bot]", "devin-ai-integration", "devin-ai-integration[bot]") | not);
    def map_pr: {
      repo: .repository.nameWithOwner,
      number,
      url,
      author: .author.login,
      createdAt,
      updatedAt,
      base: .baseRefName,
      headRefOid,
      decision: .reviewDecision,
      ci: (.commits.nodes[0].commit.statusCheckRollup.state // null),
      diff: "+\(.additions)/-\(.deletions) (\(.changedFiles)f)",
      jayReviewed: ([.reviews.nodes[] | select(.author.login == $user)] | length > 0),
      latestJayReviewOid: ([.reviews.nodes[] | select(.author.login == $user) | .commit.oid] | last // null),
      title
    };
    {
      polledAt: $polled_at,
      watched: [
        (.data.repository // {} | to_entries[] | .value | select(. != null) | {
          number,
          title,
          url,
          author: .author.login,
          state,
          headRefOid,
          reviewDecision,
          updatedAt,
          ci: (.commits.nodes[0].commit.statusCheckRollup.state // null),
          recentComments: [.comments.nodes[] | select($since == "" or .createdAt > $since) | {author: .author.login, createdAt, body: (.body | .[0:300])}],
          jayThreads: [.reviewThreads.nodes[] | select([.comments.nodes[].author.login] | any(. == $user)) | {isResolved, path, line, comments: [.comments.nodes[] | {author: .author.login, createdAt, body: (.body | .[0:300])}]}]
        })
      ],
      authored: [.data.authoredPrs.nodes[] | map_pr],
      direct: [.data.directPrs.nodes[] | select(not_bot) | map_pr],
      assigned: [.data.assignedPrs.nodes[] | select(not_bot) | select(.author.login != $user) | map_pr],
      team: [.data.teamPrs.nodes[] | select(not_bot) | select($since == "" or .createdAt > $since or .updatedAt > $since) | map_pr]
    }')"

  if [[ -n "$save_state" ]]; then
    local fp
    fp="$(fingerprint_poll "$user" <<< "$poll_json")"
    write_atomic "$save_state" "$fp"
  fi

  printf '%s\n' "$poll_json"
}

cmd_wait() {
  local interval="60"
  local state_file=""
  local user="jaybocc2"
  local since=""
  local pass_args=()

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --interval) interval="${2:-}"; shift 2 ;;
      --state) state_file="${2:-}"; shift 2 ;;
      --user) user="${2:-}"; pass_args+=(--user "$user"); shift 2 ;;
      --since) since="${2:-}"; shift 2 ;;
      --repo|--org|--team|--watch) pass_args+=("$1" "${2:-}"); shift 2 ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown option for wait: $1" ;;
    esac
  done

  [[ "$interval" =~ ^[1-9][0-9]*$ ]] || die "Invalid interval: $interval"
  [[ -n "$state_file" ]] || die "Missing required --state FILE for wait"

  if [[ "$since" == "now" ]]; then
    since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  fi
  if [[ -n "$since" ]]; then
    pass_args+=(--since "$since")
  fi

  local poll_json cur_fp
  while true; do
    if ! poll_json="$(cmd_poll "${pass_args[@]}")"; then
      sleep "$interval"
      continue
    fi

    cur_fp="$(fingerprint_poll "$user" <<< "$poll_json")"
    if [[ ! -f "$state_file" ]]; then
      write_atomic "$state_file" "$cur_fp"
      sleep "$interval"
      continue
    fi

    if has_actionable_change "$state_file" "$cur_fp"; then
      write_atomic "$state_file" "$cur_fp"
      printf '%s\n' "$poll_json"
      exit 0
    fi

    write_atomic "$state_file" "$cur_fp"
    sleep "$interval"
  done
}

cmd_inspect() {
  local no_diff=false
  local repo=""
  local pr_nums=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --no-diff) no_diff=true; shift ;;
      -h|--help) usage; exit 0 ;;
      -*) die "Unknown option for inspect: $1" ;;
      *)
        if [[ -z "$repo" ]]; then
          repo="$1"
        else
          validate_pr_num "$1"
          pr_nums+=("$1")
        fi
        shift
        ;;
    esac
  done

  [[ -n "$repo" && ${#pr_nums[@]} -gt 0 ]] || die "Usage: reviewbot.sh inspect [--no-diff] <owner/repo> <pr_num> [pr_num2 ...]"
  validate_repo "$repo"

  local pr_num
  for pr_num in "${pr_nums[@]}"; do
    echo "########## PR #${pr_num} (${repo}) ##########"
    echo "=== METADATA ==="
    gh pr view "$pr_num" -R "$repo" --json number,title,state,isDraft,author,assignees,baseRefName,headRefName,headRefOid,reviewDecision,additions,deletions,changedFiles,url,files,body,statusCheckRollup | jq '{
      number,
      title,
      state,
      isDraft,
      author: .author.login,
      assignees: [.assignees[].login],
      baseRefName,
      headRefName,
      headRefOid,
      reviewDecision,
      diff: "+\(.additions)/-\(.deletions) (\(.changedFiles)f)",
      url,
      files: [.files[].path],
      checks: [.statusCheckRollup[]? | {name: (.name // .context), status: (.status // .state), conclusion: (.conclusion // null)}],
      body
    }'

    echo "=== REVIEWS ==="
    gh api "repos/${repo}/pulls/${pr_num}/reviews" --jq '[.[] | {id, user: .user.login, state, submitted_at, body}]'

    echo "=== REVIEW_COMMENTS ==="
    gh api "repos/${repo}/pulls/${pr_num}/comments" --jq '[.[] | {id, in_reply_to_id, user: .user.login, path, line, side, created_at, body}]'

    echo "=== ISSUE_COMMENTS ==="
    gh api "repos/${repo}/issues/${pr_num}/comments" --jq '[.[] | {id, user: .user.login, created_at, body}]'

    if [[ "$no_diff" == false ]]; then
      echo "=== DIFF ==="
      gh pr diff "$pr_num" -R "$repo"
    fi
  done
}

cmd_file() {
  [[ $# -ge 3 ]] || die "Usage: reviewbot.sh file <owner/repo> <ref> <path> [path2 ...]"
  local repo="$1"
  local ref="$2"
  shift 2

  validate_repo "$repo"
  validate_ref "$ref"

  local encoded_ref
  encoded_ref="$(jq -rn --arg v "$ref" '$v|@uri')"

  local path
  for path in "$@"; do
    path="${path#/}"
    [[ -n "$path" && "$path" != *..* ]] || die "Invalid file path: $path"
    echo "=== FILE: ${path} @ ${ref} ==="
    gh api -H "Accept: application/vnd.github.raw" "repos/${repo}/contents/${path}?ref=${encoded_ref}"
    echo
  done
}

cmd_compare() {
  [[ $# -eq 4 ]] || die "Usage: reviewbot.sh compare <owner/repo> <pr_num> <old_sha> <new_sha>"
  local repo="$1"
  local pr_num="$2"
  local old_sha="$3"
  local new_sha="$4"

  validate_repo "$repo"
  validate_pr_num "$pr_num"
  validate_sha "$old_sha"
  validate_sha "$new_sha"

  echo "=== INCREMENTAL_COMPARE ==="
  gh api "repos/${repo}/compare/${old_sha}...${new_sha}" --jq '{
    ahead_by,
    commits: [.commits[] | {sha: .sha[0:10], message: (.commit.message | split("\n")[0])}],
    files: [.files[] | {filename, status, additions, deletions}]
  }'

  cmd_inspect "$repo" "$pr_num"
}

cmd_submit() {
  local allow_empty_comment=false
  if [[ "${1:-}" == "--allow-empty-comment" ]]; then
    allow_empty_comment=true
    shift
  fi

  [[ $# -eq 4 ]] || die "Usage: reviewbot.sh submit [--allow-empty-comment] <owner/repo> <pr_num> <expected_head_sha> <payload.json>"
  local repo="$1"
  local pr_num="$2"
  local expected_sha="$3"
  local payload_file="$4"

  validate_repo "$repo"
  validate_pr_num "$pr_num"
  validate_sha "$expected_sha"
  [[ -f "$payload_file" ]] || die "Payload file not found: $payload_file"
  jq empty "$payload_file" || die "Invalid JSON in $payload_file"

  local event comment_count
  event="$(jq -r '.event // "COMMENT"' "$payload_file")"
  comment_count="$(jq -r '(.comments // []) | length' "$payload_file")"

  if [[ "$event" == "COMMENT" && "$comment_count" -eq 0 && "$allow_empty_comment" == false ]]; then
    echo "NOOP_EMPTY_COMMENT"
    exit 1
  fi

  local pr_meta state actual_sha pr_author viewer
  pr_meta="$(gh pr view "$pr_num" -R "$repo" --json state,headRefOid,author)"
  state="$(jq -r '.state' <<< "$pr_meta")"
  actual_sha="$(jq -r '.headRefOid' <<< "$pr_meta")"
  pr_author="$(jq -r '.author.login // ""' <<< "$pr_meta")"

  if [[ "$state" != "OPEN" ]]; then
    echo "PR_NOT_OPEN:${state}"
    exit 1
  fi
  if [[ "$actual_sha" != "$expected_sha" ]]; then
    echo "HEAD_CHANGED:${actual_sha}"
    exit 1
  fi

  viewer="$(gh api user --jq .login)"
  if [[ "$event" != "COMMENT" && "$pr_author" == "$viewer" ]]; then
    echo "SELF_PR_COMMENT_ONLY:${event}"
    exit 1
  fi
  if [[ "$event" == "COMMENT" ]] && gh api "repos/${repo}/pulls/${pr_num}/reviews" | jq -e --arg viewer "$viewer" --arg sha "$expected_sha" 'any(.[]; .user.login == $viewer and .commit_id == $sha and .state == "COMMENTED")' >/dev/null; then
    echo "ALREADY_COMMENTED_AT_HEAD:${expected_sha}"
    exit 1
  fi

  gh api "repos/${repo}/pulls/${pr_num}/reviews" --method POST --input "$payload_file" --jq "{pr: ${pr_num}, id, state, html_url}"
}

main() {
  [[ $# -ge 1 ]] || { usage; exit 1; }
  local subcommand="$1"
  shift

  case "$subcommand" in
    poll) cmd_poll "$@" ;;
    wait) cmd_wait "$@" ;;
    inspect) cmd_inspect "$@" ;;
    file) cmd_file "$@" ;;
    compare) cmd_compare "$@" ;;
    submit) cmd_submit "$@" ;;
    -h|--help|help) usage ;;
    *) die "Unknown subcommand: $subcommand" ;;
  esac
}

main "$@"
