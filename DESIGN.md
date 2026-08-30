# Design brief

## The problem as I understood it

Ingest GitHub `PushEvent`s durably, enrich them, and keep running unattended — without a
token, so **60 requests/hour per IP**.

The constraint is not incidental; it is the whole problem. One page of 100 events
references ~98 distinct repositories and ~98 distinct actors. Enriching naively costs
~196 requests: **more than three hours of budget for one page.** Meanwhile the feed's
300-event window turns over completely in under five minutes — two polls 75 seconds
apart shared 0 of 100 event ids.

So the honest framing, which shapes everything else: **this is a sampler, not a mirror.**
Event capture is a bounded, observable sample. What the system owes you is that the
sample is predictable, that nothing observed is lost or double-counted, and that the data
model is explicit about what was and was not enriched.

## Things I measured that changed the design

I probed the live API rather than trusting documentation. Four results mattered.

**1. Unauthenticated `304`s are not free.** GitHub's endpoint docs describe conditional
requests as free, but the REST best-practices page scopes that to requests *"made while
correctly authorized with an `Authorization` header."* We have no token. Measured:
`x-ratelimit-used` incremented on every `304`, on both `/events` and `/users`.

Consequence: **the freshness TTL, not the ETag, is the budget lever.** ETags still earn
their place — less bandwidth, no re-parsing, a clean "nothing changed" signal — but the
budget math never depends on them. The asymmetry decides it: a wrongly-free `304`
exhausts the window, a wrongly-charged one costs only local opportunity.

**2. The Search API is a separate bucket, and it batches.** `x-ratelimit-resource:
search`, 10 requests per *minute*, independent of core's 60/hour. Space-joined qualifiers
(`repo:a/b repo:c/d …`) return full items — 25 requested returned 24 in one request.
(`OR`-joined returns 422: *"Logical operators only apply to text, not to qualifiers."*)

This is the difference between enriching ~40 entities/hour and ~6,000. But the lanes are
asymmetric: a `/search/repositories` item carries 40 fields — everything `/repos` gives
except `subscribers_count` — while a `/search/users` item carries 9, adding nothing to
what the event payload already has. **So repositories enrich nearly exhaustively on the
search budget; actors stay rationed on core and are prioritised by `seen_count`.**

**3. The feed is unordered.** One 100-event page spanned ids `14.0e9…19.4e9` and
`created_at` over 37 hours, scrambled, with no `since` parameter. A `WHERE id >
watermark` cursor would silently drop events — the worst failure class, because it looks
like it works. **The unique index is the cursor:** fetch the window, insert-ignore
duplicates. Restart safety is a property of that index, not of remembered position.

**4. `PushEvent.payload` no longer carries `commits`.** Removed 2025-10-07; the payload is
now exactly `{repository_id, push_id, ref, head, before}` — which is precisely the field
list the exercise asks to be queryable. So there is no commits table: it would be
permanently empty. The parser still accepts a legacy payload and derives `commit_count`.

## Architecture

Four containers: `db`, `migrate` (one-shot), `web`, `jobs`. Two profile-gated one-shots,
`ingest` and `test`.

**Solid Queue over Sidekiq.** The workload is 60 API calls per *hour*. Sidekiq's advantage
is throughput we will never approach; its cost is a Redis container and a second
persistence story. Solid Queue keeps Postgres as the only stateful dependency and lets a
reviewer answer "what failed and why?" with SQL against the same database as the events.
At 10k jobs/sec this call flips.

**Fan-out is bounded three ways**, deliberately redundant: the governor's floor; ActiveJob
priority (poll 0, enrich 10); and a `github_api` queue pinned to one thread in one
process, which makes concurrent GitHub requests structurally impossible rather than a
matter of discipline.

**Polling is a one-minute tick whose decision lives in the database.** `PollFeedJob` reads
`feed_cursors.next_poll_at` and returns having made zero HTTP requests if it has not
elapsed. A self-rescheduling job chain dies permanently the moment one link fails and
then needs a watchdog — which is itself a tick. The tick is simpler and restart-safe by
construction.

## Rate limits and durability

`RateLimit::Governor` is a reserve-then-reconcile arbiter over one locked row per bucket.
GitHub's headers are authoritative and are read after *every* response including errors,
so the governor self-heals after a restart or when another tenant on a shared IP has spent
budget behind our back. `GET /rate_limit` is free (verified), so an operator can resync
at zero cost — but the ordinary path needs no such call.

Three rules make failure boring:

- **Exhaustion is not an exception.** `acquire` returns a `Decision`; callers write a
  future timestamp on a row. Raising would produce exactly the retry storm to avoid.
- **Deferral is never a `sleep`.** It is always a timestamp, so it survives restarts and
  never holds a worker thread.
- **No Faraday retry middleware.** Every attempt must pass the governor; internal retries
  would spend budget it never sees. Retries live in ActiveJob.

Sustained failures back off progressively (`consecutive_failures`, capped at 30 minutes),
so a GitHub outage produces a quiet decaying log rather than a wall of errors.

**Idempotency.** `insert_all … ON CONFLICT DO NOTHING RETURNING`. Events are immutable, so
a replay *skips* rather than overwrites — overwriting would destroy `ingested_at` and
`ingestion_run_id`, the first-observation provenance that is the point of an ingestion
log. Re-deriving after a parser fix is an explicit backfill from `raw_events`, which needs
no GitHub requests at all.

The write pipeline is three phases and the order is load-bearing: upsert entity identity
only → insert events with `RETURNING` → bump `seen_count` **from the returned rows only**.
Driving the counter from `RETURNING` is what makes it idempotent; the naive
`seen_count + 1` in the upsert double-counts on replay and silently corrupts enrichment
priority. (`upsert_all` also raises on in-batch duplicate keys — a 100-event page holds
~98 distinct repos, so collisions are routine, hence the `uniq` guard.)

**Enrichment claims are leases**, not flags: one `UPDATE … FOR UPDATE SKIP LOCKED …
RETURNING` does selection, prioritisation, budget limiting, the in-flight guard, and crash
recovery — because a lease *expires*, a killed worker's rows simply become claimable
again. No orphan-cleanup job, no stuck-in-processing state.

## Tradeoffs

| Decision | Gave up |
|---|---|
| Skip duplicates, never overwrite | In-place repair during ingest (backfill from raw instead) |
| `github_event_id` as the key, `push_id` merely indexed | GitHub doesn't document `push_id` as global; a unique index it could violate turns a duplicate into a 500 |
| Separate `raw_events` table | One extra insert and a join — but payloads average 635 bytes, *under* the TOAST threshold, so co-locating them would bloat every scan of the table analysts query |
| Natural GitHub ids as primary keys | Cannot represent an entity without one; PK is externally controlled |
| Non-unique index on `login`/`full_name` | Logins are renameable and recyclable; a unique index would turn a recycled login into a hard insert failure |
| Session advisory lock for polling | A blocked run waits up to 30s rather than failing fast — deliberate, so a reviewer's manual `ingest` produces output instead of a confusing abort |

## What I intentionally did not build

- **A commits table** — the field no longer exists. Recovering commit detail via
  `/compare/{before}...{head}` would cost one request per push out of 60/hour:
  structurally unaffordable.
- **Object storage (Extension C).** Worth noting the one slice that would pay: avatars are
  served from a CDN that returns *no* rate-limit headers, so they are free of the API
  budget. Everything else about it is a container and a migration for no new insight here.
- **A GIN index on `raw_events.payload`** — 30–50% size overhead on the highest-volume
  insert path to serve queries nobody has written. One migration away if needed.
- **Octokit** — it would hide the rate-limit and conditional-request handling that is the
  actual subject of the exercise.
- **Partitioning, Kafka, Prometheus, a frontend, `database_cleaner`** (transactional
  fixtures suffice), and a per-request audit table (logs plus `ingestion_runs` aggregates
  cover it at 60 req/hr).

## Known limits

- `in_flight` can leak if a process is hard-killed mid-request. Bounded: the window roll
  zeroes it, and the free `/rate_limit` resync corrects it sooner.
- Events that leave the 300-event window before a poll are never seen. Inherent to the
  source at this quota; `ingestion_runs` makes the sampling rate visible rather than
  pretending otherwise.
- Multi-worker `SKIP LOCKED` contention is tested single-connection only; true concurrency
  testing needs a second connection and a truncation strategy.
