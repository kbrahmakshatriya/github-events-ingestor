#!/usr/bin/env bash
# Recreates the delivery plan on GitHub: labels, issues (closed = shipped,
# open = known follow-ups), and a Projects v2 board.
#
# Requires: gh auth login --scopes project,repo
# Idempotent: re-running updates rather than duplicates.
set -euo pipefail

REPO="${REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
OWNER="${REPO%%/*}"
PROJECT_TITLE="${PROJECT_TITLE:-GitHub Push Ingestor — Delivery Plan}"

say() { printf '\n\033[1m%s\033[0m\n' "$*"; }

say "Repo: $REPO"

# ---------------------------------------------------------------- labels
say "Creating labels"
label() { gh label create "$1" --repo "$REPO" --color "$2" --description "$3" --force >/dev/null && echo "  $1"; }
label "story"          "0E8A16" "Core user story from the exercise"
label "extension"      "5319E7" "Optional extension"
label "infra"          "1D76DB" "Build, runtime, or schema plumbing"
label "docs"           "C5DEF5" "README, design brief, ADR"
label "rate-limit"     "D93F0B" "Touches the 60/hr or search budget"
label "idempotency"    "FBCA04" "Duplicate handling and restart safety"
label "observability"  "BFD4F2" "Logging, metrics, operator surface"
label "testing"        "0052CC" "Specs and test infrastructure"
label "follow-up"      "E4E669" "Deliberately deferred; not required to ship"
label "wont-build"     "6A737D" "Considered and consciously excluded"

# ---------------------------------------------------------------- issues
# mk <state> <labels> <title> <body>
mk() {
  local state="$1" labels="$2" title="$3" body="$4" num
  num=$(gh issue list --repo "$REPO" --state all --search "$title in:title" --json number,title \
        -q ".[] | select(.title == \"$title\") | .number" | head -1)
  if [ -z "$num" ]; then
    num=$(gh issue create --repo "$REPO" --title "$title" --body "$body" --label "$labels" | grep -oE '[0-9]+$')
    echo "  #$num  $title"
  else
    echo "  #$num  $title (exists)"
  fi
  if [ "$state" = "closed" ]; then
    gh issue close "$num" --repo "$REPO" --reason completed >/dev/null 2>&1 || true
  elif [ "$state" = "not_planned" ]; then
    gh issue close "$num" --repo "$REPO" --reason "not planned" >/dev/null 2>&1 || true
  fi
  ISSUE_NUMBERS+=("$num")
}

ISSUE_NUMBERS=()
say "Creating issues"

mk closed "infra" "Rails 8 API + Docker Compose bootstrap" \
"Runnable skeleton before any domain logic, because the reviewer's three commands are the acceptance criteria.

- [x] \`rails new --api\`, PostgreSQL 17, multi-stage Dockerfile, non-root, tini
- [x] Compose: db, migrate (one-shot), web, jobs + \`tools\` profile for ingest/test
- [x] Dedicated \`migrate\` service so web and jobs cannot race a migration
- [x] Override Rails 8's \`force_ssl\`/\`assume_ssl\`, which otherwise 301s the healthcheck
- [x] Keep test gems in the image — one image serves web, jobs, ingest AND test"

mk closed "infra,idempotency" "Data model and migrations" \
"Seven tables. Notable choices:

- [x] \`push_events.github_event_id\` unique — the idempotency key AND the restart cursor
- [x] \`push_id\` indexed but NOT unique (GitHub does not document it as global)
- [x] Separate \`raw_events\`: payloads average 635 bytes, under the TOAST threshold, so
      co-locating would bloat every scan of the table analysts query
- [x] Natural GitHub ids as primary keys on actors/repositories
- [x] Non-unique \`lower(login)\` / \`lower(full_name)\` — logins are renameable and recyclable
- [x] \`timestamptz\` everywhere via initializer
- [x] Partial index \`WHERE enrichment_due_at IS NOT NULL\` so abandoned rows leave the index"

mk closed "infra" "GitHub client: live and fixture transports behind one contract" \
"- [x] \`Github::Response\` value object shared by both transports
- [x] Faraday client, no retry middleware (retries must re-acquire budget)
- [x] Fixture transport returns **synthetic rate-limit headers**, so the governor
      genuinely grants, denies and backs off with zero network
- [x] Fixtures recorded from the live API + a scripted \`scenario.yml\`"

mk closed "story" "Story 1 — Ingest GitHub push events" \
"- [x] Poll \`/events\` with \`per_page=100\` (same cost as 15)
- [x] Only PushEvent processed; other types counted and skipped
- [x] Durable persistence, uniquely identifiable by \`github_event_id\`
- [x] Continuous via a recurring tick, repeatable via \`docker compose run --rm ingest\`"

mk closed "story" "Story 2 — Persist raw and structured data" \
"- [x] \`ref\`, \`head_sha\`, \`before_sha\`, \`push_id\`, \`repository_id\` as real columns
- [x] Full payload retained as jsonb in \`raw_events\`
- [x] \`GET /push_events/:github_event_id\` returns structured + raw side by side
- [x] No commits table: the public payload dropped \`commits\` on 2025-10-07, so it
      would be permanently empty. Parser still reads legacy payloads."

mk closed "story,rate-limit" "Story 3 — Enrich actors and repositories" \
"Two lanes on two budgets, because measurement showed they are not symmetric.

- [x] Repositories: batched \`/search/repositories\` on the **search** bucket
      (10/min, separate from core) — ~10 per request, ~6000/hr
- [x] Actors: \`/user/{id}\` on core, rationed and prioritised by \`seen_count\`,
      because \`/search/users\` returns only 9 fields
- [x] Validate returned items by immutable id, never by name
- [x] TTL-based freshness, not ETag revalidation — an unauthenticated 304 costs a request"

mk closed "story,observability" "Story 4 — Operability and observability" \
"- [x] Structured JSON to stdout on a dedicated untagged sink (Rails' TaggedLogging
      stringifies Hash messages before any custom formatter sees them)
- [x] Fixed, greppable event vocabulary + \`run_id\` correlation
- [x] \`ingestion_runs\` row per cycle, finalized even on failure
- [x] \`/health\`, \`/stats\`, \`/push_events\`
- [x] Malformed events rejected individually; the other 99 on the page still persist
- [x] No crash-loop: tick not chain, timestamps not sleeps, progressive backoff"

mk closed "extension,rate-limit" "Extension A — Rate limiting and fan-out control" \
"- [x] Reserve-then-reconcile governor over one locked row per bucket
- [x] Exhaustion returns a Decision, never raises — raising would cause the retry storm
- [x] Deferral is always a timestamp, never a sleep
- [x] Fan-out bounded three ways: governor floor, ActiveJob priority, and a
      \`github_api\` queue pinned to one thread in one process
- [x] Poll interval floor of 300s (\`x-poll-interval\` is a floor, not a cadence)
- [x] Free \`GET /rate_limit\` used to resync after restart"

mk closed "extension,idempotency" "Extension B — Idempotency and restart safety" \
"- [x] \`insert_all … ON CONFLICT DO NOTHING RETURNING\` — skip, never overwrite,
      so first-observation provenance survives replay
- [x] Three-phase write: identity upsert → insert with RETURNING → bump \`seen_count\`
      **from returned rows only**, which is what makes the counter idempotent
- [x] \`uniq\` guard before upserts (ON CONFLICT DO UPDATE cannot touch a row twice)
- [x] Session advisory lock so a manual \`ingest\` cannot double-spend with the poller
- [x] Retention pruning for raw payloads and ingestion runs"

mk closed "extension,testing" "Extension D — Testing strategy" \
"67 examples, no network (\`WebMock.disable_net_connect!\`).

- [x] Unit: parsing and every rejection path, rate-limit header parsing, budget
      decisions (including that a 304 is charged), lease/priority claim semantics
- [x] Integration: full cycles through 200 → 304 → 403 → malformed, asserting no
      exception escapes and the run is always recorded
- [x] Idempotency: replay asserts 0 inserted, N duplicates, unchanged totals
- [x] Deliberately untested: Rails' own conflict handling, Solid Queue internals,
      live-API contract tests (flaky and they spend budget)"

mk closed "docs" "README and design brief" \
"- [x] README: three commands, \"how to verify it's working\", expected log lines
- [x] DESIGN.md: the four measurements that changed the design, tradeoffs table,
      and an explicit \"what I intentionally did not build\"
- [x] CLAUDE.md: non-negotiable measured facts, so they are not optimized away"

mk not_planned "extension,wont-build" "Extension C — Object storage" \
"Not built. The one slice that would pay: contributor avatars are served from a CDN
that returns **no** rate-limit headers, so they are free of the API budget.

Everything else about it — a MinIO container, ActiveStorage, a migration — adds
review surface and another way for a clean checkout to fail, for no insight this
submission does not already demonstrate. Recorded here as considered, not overlooked."

# ---- open follow-ups: shows the work is bounded, not that it is finished ----
mk open "follow-up,testing" "Follow-up: multi-worker SKIP LOCKED contention test" \
"Claim semantics are covered on a single connection. True contention needs a second
connection and a truncation strategy instead of transactional fixtures. Documented
as a known gap in DESIGN.md rather than silently uncovered."

mk open "follow-up,extension" "Follow-up: avatars to object storage" \
"Avatar CDN costs no API budget, so this is the cheapest possible Extension C.
Would need content-hash dedup and a bounded LRU to stay honest about growth."

mk open "follow-up,infra" "Follow-up: partition raw_events by month at scale" \
"Turns pruning into an O(1) DROP TABLE with no VACUUM pressure. Correct at scale,
wrong for a take-home: partition management is code a reviewer must decode.
Trigger: sustained ingest beyond ~10M raw rows."

mk open "follow-up,rate-limit" "Follow-up: authenticated mode behind a flag" \
"A token raises core to 5000/hr and makes 304s genuinely free, which would flip the
TTL-vs-ETag decision. Deliberately out of scope — the exercise forbids a token — but
the governor is already resource-aware, so it is a config change, not a redesign."

# ---------------------------------------------------------------- project
say "Creating project board"
PROJECT_NUMBER=$(gh project list --owner "$OWNER" --format json \
  -q ".projects[] | select(.title == \"$PROJECT_TITLE\") | .number" 2>/dev/null | head -1 || true)

if [ -z "${PROJECT_NUMBER:-}" ]; then
  PROJECT_NUMBER=$(gh project create --owner "$OWNER" --title "$PROJECT_TITLE" --format json -q .number)
  echo "  created project #$PROJECT_NUMBER"
else
  echo "  project #$PROJECT_NUMBER exists"
fi

say "Adding issues to the project"
for n in "${ISSUE_NUMBERS[@]}"; do
  gh project item-add "$PROJECT_NUMBER" --owner "$OWNER" \
     --url "https://github.com/$REPO/issues/$n" >/dev/null 2>&1 \
     && echo "  added #$n" || echo "  skip #$n"
done

say "Done"
echo "  Issues:  https://github.com/$REPO/issues"
echo "  Project: https://github.com/users/$OWNER/projects/$PROJECT_NUMBER"
