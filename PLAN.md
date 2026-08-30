# Delivery plan

How the work was broken down and what shipped. Mirrored as GitHub issues by
[`scripts/seed-github-project.sh`](scripts/seed-github-project.sh).

**Status: shipped.** 972 events ingested from the live API during development,
876 repositories and 122 actors enriched, 119 specs green, all three reviewer
commands verified from a clean checkout.

## Labels

| Label | Meaning |
|---|---|
| `story` | Core user story from the exercise |
| `extension` | Optional extension |
| `infra` | Build, runtime, or schema plumbing |
| `docs` | README, design brief |
| `rate-limit` | Touches the 60/hr core or 10/min search budget |
| `idempotency` | Duplicate handling and restart safety |
| `observability` | Logging, operator surface |
| `testing` | Specs and test infrastructure |
| `follow-up` | Deliberately deferred; not required to ship |
| `wont-build` | Considered and consciously excluded |

## Shipped

### Phase 1 — Runnable skeleton
Built before any domain logic: the reviewer's three commands *are* the acceptance
criteria, and they are the thing most likely to fail on someone else's machine.

**#1 Rails 8 API + Docker Compose bootstrap** · `infra`
- `rails new --api`, PostgreSQL 17, multi-stage Dockerfile, non-root, tini for SIGTERM
- Compose: `db`, `migrate` (one-shot), `web`, `jobs`; `tools` profile for `ingest`/`test`
- Dedicated `migrate` service so `web` and `jobs` cannot race a migration
- Override Rails 8's `force_ssl`/`assume_ssl` — they 301 the healthcheck otherwise
- Keep test gems in the image: one image serves web, jobs, ingest **and** test

**#2 Data model and migrations** · `infra` `idempotency`
- `push_events.github_event_id` unique — the idempotency key *and* the restart cursor
- `push_id` indexed but **not** unique (GitHub doesn't document it as global)
- Separate `raw_events`: payloads average 635 B, under the TOAST threshold, so
  co-locating would bloat every scan of the table analysts query
- Natural GitHub ids as primary keys; non-unique `lower(login)` / `lower(full_name)`
  because logins are renameable and recyclable
- `timestamptz` everywhere; partial index `WHERE enrichment_due_at IS NOT NULL`

**#3 GitHub client: live and fixture transports** · `infra`
- One `Github::Response` contract, two transports
- No Faraday retry middleware — retries must re-acquire budget
- Fixture transport returns **synthetic rate-limit headers**, so the governor
  genuinely grants, denies and backs off with zero network

### Phase 2 — Core stories

**#4 Story 1 — Ingest push events** · `story`
`per_page=100` (same cost as 15), PushEvent only, durable and uniquely identifiable,
continuous via a recurring tick and repeatable via `docker compose run --rm ingest`.

**#5 Story 2 — Raw and structured persistence** · `story`
`ref`, `head_sha`, `before_sha`, `push_id`, `repository_id` as real columns; full
payload as jsonb; `GET /push_events/:id` returns both side by side. No commits table —
the public payload dropped `commits` on 2025-10-07, so it would be permanently empty.

**#6 Story 3 — Enrich actors and repositories** · `story` `rate-limit`
Two lanes on two budgets, because measurement showed they aren't symmetric:
repositories batch through `/search/repositories` on the **search** bucket
(~6,000/hr); actors need `/user/{id}` on core (~40/hr, prioritised by `seen_count`)
because `/search/users` returns only 9 fields. Returned items validated by immutable id.

**#7 Story 4 — Operability and observability** · `story` `observability`
Structured JSON on a dedicated untagged sink (Rails' `TaggedLogging` stringifies Hash
messages before any custom formatter sees them), fixed event vocabulary with `run_id`
correlation, an `ingestion_runs` row finalized even on failure, `/health` `/stats`
`/push_events`, per-event rejection so one bad event can't poison a page.

### Phase 3 — Extensions

**#8 Extension A — Rate limiting and fan-out control** · `extension` `rate-limit`
Reserve-then-reconcile governor over one locked row per bucket. Exhaustion returns a
`Decision` and never raises; deferral is always a timestamp, never a `sleep`. Fan-out
bounded three ways: governor floor, ActiveJob priority, and a `github_api` queue pinned
to one thread in one process. 300s poll floor. Free `GET /rate_limit` for resync.

**#9 Extension B — Idempotency and restart safety** · `extension` `idempotency`
`insert_all … ON CONFLICT DO NOTHING RETURNING` — skip, never overwrite, so
first-observation provenance survives replay. Three-phase write: identity upsert →
insert with `RETURNING` → bump `seen_count` **from returned rows only**, which is what
makes the counter idempotent. `uniq` guard before upserts. Session advisory lock.

**#10 Extension D — Testing strategy** · `extension` `testing`
119 examples, random order, no network. Unit: parsing and every rejection path, header
parsing, budget decisions (including that a 304 is charged), lease/priority semantics,
and the live transport against WebMock (transient-error mapping, `If-None-Match`,
space-joined search qualifiers). Integration: full cycles through
`200 → 304 → 403 → malformed`, the whole shipped `scenario.yml` demo path, and the four
HTTP endpoints — asserting no exception escapes.

**#11 README and design brief** · `docs`

**#12 Extension C — Object storage** · `wont-build` *(closed as not planned)*
The one slice that would pay: avatars come from a CDN that returns **no** rate-limit
headers, so they're free of the API budget. Everything else adds a container and another
way for a clean checkout to fail, for no insight this submission doesn't already show.

## Post-audit hardening

A review pass against the exercise brief found three things worth fixing, all now done.

- **Repositories absent from Search re-claimed forever.** The unmatched branch set a
  0-second retry and pointed at a "core detail lane" that does not exist, so a deleted
  or renamed repo was re-claimed every sweep — and `seen_count DESC` ordering put the
  busiest dead repo at the head of the queue. Now backs off and abandons at
  `MAX_FETCH_ATTEMPTS`, like the actor lane always did.
- **Events whose id would not parse were dropped from `raw_events`** — precisely the
  payloads audit exists for. The row builder keyed on a parsed id; it now carries each
  event with its own parse result. `github_event_id` is nullable with a partial unique
  index, so unidentifiable payloads survive.
- **Testing gaps behind a good testing story.** `Github::HttpClient` (the only class
  touching the network), `Enrichment::Sweep` (the budget-spending coordinator), all four
  endpoints and the shipped `scenario.yml` demo path had no coverage; WebMock was a
  declared dependency used only as a net blocker. 67 → 119 examples, now random-ordered.

Also: removed a committed `config/master.key`, deleted generator leftovers whose gems
were never in the Gemfile (`bin/brakeman`, `bin/bundler-audit`, `bin/thrust`), dropped
the unused `factory_bot_rails`, wired the documented startup budget-feasibility check
into an initializer, and corrected a README log line that named an event
(`poll.response`) the code never emits.

## Open follow-ups

Left open deliberately — the scope is bounded, not exhausted.

| # | Item | Trigger |
|---|---|---|
| #13 | Multi-worker `SKIP LOCKED` contention test | Needs a second connection and truncation instead of transactional fixtures |
| #14 | Avatars to object storage | Cheapest Extension C; needs content-hash dedup and a bounded LRU |
| #15 | Partition `raw_events` by month | Sustained ingest beyond ~10M raw rows |
| #16 | Authenticated mode behind a flag | A token raises core to 5000/hr and makes 304s genuinely free, flipping the TTL-vs-ETag call. Out of scope here — the exercise forbids a token — but the governor is already resource-aware, so it's config, not redesign |

## Measurements that drove the plan

Probed against the live API rather than assumed. Recorded in [CLAUDE.md](CLAUDE.md)
so they don't get "optimized" away.

1. **Unauthenticated 304s cost a request.** GitHub's free-304 rule is scoped to
   requests made *with* an `Authorization` header. So TTL, not ETag, is the budget lever.
2. **`search` is a separate bucket** (10/min) from `core` (60/hr), and space-joined
   `repo:` qualifiers batch — 25 requested returned 24 in one request. `OR`-joined 422s.
3. **The feed is unordered** by both `id` and `created_at`, with no `since` param — so
   there is no watermark cursor; the unique index is the cursor.
4. **`PushEvent.payload` lost `commits`** on 2025-10-07 and is now exactly the field
   list the exercise asks to be queryable.
