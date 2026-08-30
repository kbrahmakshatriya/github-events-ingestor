# GitHub Push Event Ingestor

[![CI](https://github.com/kbrahmakshatriya/github-events-ingestor/actions/workflows/ci.yml/badge.svg)](https://github.com/kbrahmakshatriya/github-events-ingestor/actions/workflows/ci.yml)

Ingests `PushEvent`s from GitHub's unauthenticated public events feed into PostgreSQL,
enriches the referenced actors and repositories, and runs unattended under Docker Compose.

Rails 8 (API-only) · PostgreSQL 17 · Solid Queue (no Redis) · no GitHub token.

## Quick start

```bash
docker compose up --build          # db, migrate, web, jobs
docker compose run --rm ingest     # one ingestion cycle, inline, with a summary
docker compose run --rm test       # RSpec (119 examples, no network required)
```

Nothing else is needed — no `.env`, no `--profile` flag, no host Ruby.

## How to verify it's working

**1. The service is up** (~30s after `up`):

```bash
curl -s localhost:3000/health | jq
```

**2. Run one cycle and read the summary.** This is the fastest proof:

```bash
docker compose run --rm ingest
```

```
  INGESTION RUN #1  [succeeded]  source=live
  http_status              200
  events_seen              100
  push_events_seen         96
  push_events_persisted    96
  duplicates_skipped       0
  other_types_skipped      4
  http_requests_made       1
  rate_limit_remaining     58
  enriched_repositories    50
  enriched_actors          5
  core budget              53/60
  search budget            3/10
```

If it reports **POLL SKIPPED**, the interval floor has not elapsed — that is the budget
discipline working. To poll anyway: `docker compose run --rm -e FORCE=1 ingest`.

**3. Run it a second time to see idempotency.** `push_events_persisted` drops to 0 and
`duplicates_skipped` rises; totals do not move.

**4. Watch the logs.** `docker compose logs -f jobs` — one JSON object per line:

```
{"event":"poll.tick"}
{"event":"poll.request","url":"/events","etag_present":true}
{"event":"ingest.batch","events_seen":100,"push_events":96,"inserted":96,"duplicates":0}
{"event":"enrich.batch","lane":"repository","requested":10,"applied":10}
{"event":"poll.skipped","reason":"interval_not_elapsed","seconds_remaining":241}
```

`poll.skipped` once a minute between polls is the service deliberately *not* spending
budget. That is the expected steady state, not a problem.

**5. Check the database:**

```bash
docker compose exec db psql -U postgres -d gh_events_ingestor -c "
  SELECT count(*) FROM push_events;
  SELECT enrichment_status, count(*) FROM repositories GROUP BY 1;
  SELECT started_at, status, events_seen, push_events_persisted, duplicates_skipped
    FROM ingestion_runs ORDER BY started_at DESC LIMIT 5;"
```

**6. Or use the API:** `/stats`, `/push_events`, `/push_events/:github_event_id`
(the last returns structured columns *and* the raw payload side by side).

### Timing

| What | When |
|---|---|
| First events | within seconds of `docker compose up` |
| Repository enrichment | first sweep, within ~1 minute |
| Next poll | 5 minutes later (deliberate — see budget below) |

If your IP's hourly budget is already spent you will see `budget.denied` and
`github.rate_limited` and no new events. That is correct behaviour. To see the full
system work anyway, use fixture mode:

```bash
GITHUB_SOURCE_MODE=fixture docker compose up
```

Fixtures are recorded from the live API and return **synthetic rate-limit headers**, so
the budget governor genuinely grants, denies and backs off with zero network.

## The budget problem

Unauthenticated GitHub allows **60 requests/hour per IP**. One page of 100 events
references ~98 distinct repos and ~98 distinct actors. Enriching them one-by-one would
need ~196 requests — **3+ hours of budget for a single page.**

Two things make it work:

1. **Poll every 300s, not 60s.** `x-poll-interval: 60` is a documented *floor*
   ("wait at least"), and `/events` is served `cache-control: max-age=300`. Polling at
   60s would spend the entire budget on polling alone.
2. **Repositories enrich on a different bucket.** GitHub's Search API is a *separate*
   rate limit — 10/minute, `x-ratelimit-resource: search` — and space-joined qualifiers
   batch: `repo:a/b repo:c/d …`, ~10 per request.

```
core   (60/hr) : 12 polls + 5 reserve  →  ~43/hr for actor enrichment
search (10/min): 10 req/min × 10 repos →  ~6,000 repos/hr
```

Actors stay rationed and prioritised by `seen_count`, because `/search/users` returns
only 9 fields — nothing beyond what the event payload already has.

## Configuration

All optional; defaults are shipped in `docker-compose.yml`.

| Variable | Default | Notes |
|---|---|---|
| `GITHUB_SOURCE_MODE` | `live` | `fixture` for a deterministic offline demo |
| `GITHUB_MIN_POLL_INTERVAL_SECONDS` | `300` | Floor. Never polls faster |
| `GITHUB_EVENTS_PER_PAGE` | `100` | Same cost as 15; always take 100 |
| `GITHUB_SEARCH_BATCH_SIZE` | `10` | Repos per search request |
| `GITHUB_MAX_ENRICH_PER_SWEEP` | `5` | Stops one sweep draining the window |
| `RAW_EVENT_RETENTION_DAYS` | `7` | Raw payload pruning |

## Data model

| Table | Purpose |
|---|---|
| `push_events` | Structured columns — `ref`, `head_sha`, `before_sha`, `push_id`, `repository_id` — queryable without touching JSON |
| `raw_events` | Full payload as `jsonb`, for audit and for re-deriving after a parser fix |
| `actors`, `repositories` | Enriched entities + enrichment state and `seen_count` |
| `ingestion_runs` | One row per cycle: counts, status, budget observed |
| `rate_limit_states` | Budget ledger, one row per bucket (`core`, `search`) |
| `feed_cursors` | Poll schedule + ETag |

`push_events.github_event_id` is unique — it is the idempotency key *and* the restart
cursor. See [DESIGN.md](DESIGN.md) for why there is no high-water-mark cursor.

## Tests

```bash
docker compose run --rm test
```

119 examples, run in random order, covering:

- **Parsing** — every rejection path, schema drift, legacy payloads.
- **Budget** — header parsing, governor decisions (including that a 304 is charged),
  the reserve floors that stop enrichment starving the poller.
- **HTTP** — the live transport against WebMock: timeout/connection-failure mapping,
  `If-None-Match`, unparseable bodies, and that search qualifiers are space-joined
  and never `OR`-joined.
- **Idempotency** — replay skips rather than overwrites, `seen_count` bumped only
  from newly inserted rows, id-less malformed events still retained for audit.
- **Enrichment** — the leased claim query, batch binding by immutable id, and
  backoff-then-abandon for repositories Search will never return.
- **End to end** — the full `scenario.yml` demo path (`200 → 200 → overlapping →
  malformed → 403 → recovery`), so the path a reviewer runs is itself a test.
- **API** — all four endpoints, including limit clamping and the 404 path.

`WebMock.disable_net_connect!` means the suite never touches the network.
