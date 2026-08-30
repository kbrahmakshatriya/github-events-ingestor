# github-events-ingestor

Ingests GitHub `PushEvent`s from the unauthenticated public firehose into Postgres,
enriches actors and repositories, runs unattended under Docker Compose.

## Commands

```bash
docker compose up --build        # db, migrate (one-shot), web, jobs
docker compose run --rm ingest   # one inline ingestion cycle
docker compose run --rm test     # RSpec
```

Rails is not installed on the host — run everything through Docker. To iterate without
rebuilding: `docker compose run --rm --no-deps -v "$PWD":/app -u root web bash -c '...'`.

## Non-negotiable facts (measured, not assumed)

These drive the design. Don't "optimize" them away without re-measuring.

| Fact | Consequence |
|---|---|
| Unauthenticated 304s **cost** a request — the free-304 rule is scoped to authorized requests | Budget every request at 1; TTL, not ETag, is the budget lever |
| `search` is a **separate** bucket (10/min) from `core` (60/hr) | Repos enrich via batched `/search/repositories` at ~6000/hr |
| Space-joined `repo:a/b repo:c/d` batches; `OR`-joined returns 422 | Never OR-join qualifiers |
| `/search/users` returns only 9 fields (no name/company/bio/followers) | Actors need `/user/{id}` on scarce core budget |
| `/events` is unordered by **both** `id` and `created_at`; no `since` param | No watermark cursor — the unique index is the cursor |
| PushEvent payload is exactly `{repository_id, push_id, ref, head, before}` since 2025-10-07 | No commits table; `commit_count` is nil on live data |
| `event.repo.name` is the **full** `owner/name` | Map to `full_name`, not `name` |
| `/repos` `watchers_count` is the **star** count; real watchers are `subscribers_count` | Store both honestly |
| `GET /rate_limit` is free | Safe for health checks and budget resync |

## Conventions

- Comments explain the non-obvious *why* in 1–2 lines. No essays. Same for docs.
- Budget denial is a **timestamp on a row**, never an exception and never a `sleep`.
- `upsert_all` raises on in-batch duplicate keys — `uniq_by` before every upsert.
- Log via `Ingestion::Log.info(:"event.name", **fields)`; keep the vocabulary fixed.
