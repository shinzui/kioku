# Troubleshooting & FAQ

## Common errors

### `PG_CONNECTION_STRING is not set`

Every CLI command needs the database connection string. Export it:

```bash
export PG_CONNECTION_STRING='host=localhost dbname=kioku user=me'
```

In the Nix dev shell this is exported for you.

### `kioku … store error: …`

The command reached Postgres but a query failed. Usual causes:

- The schema isn't migrated. Run `just migrate` (or `just create-database` for a fresh DB).
- The database in your connection string isn't the one you migrated.
- A `pgvector` operation ran against a database where the extension/column is missing — see the
  pgvector section below.

### Missing columns, or a missing table

If a command mentions `parent_session_id`, `delegation_depth`, `awaiting_reason`,
`awaiting_correlation_key`, `awaiting_deadline`, `resume_input` (session lineage and
park-and-resume), or a missing `kioku.l1_watermarks` table (L1 idempotency), the database is
on an older kioku migration set. Run:

```bash
just migrate
```

Check the ledger afterwards:

```bash
DATABASE_URL="$PG_CONNECTION_STRING" cabal run kioku-migrate -- status
DATABASE_URL="$PG_CONNECTION_STRING" cabal run kioku-migrate -- verify
```

`MigrationChecksumMismatch` means an applied SQL file differs from the compiled history. Restore
the reviewed migration bytes; do not edit the pg-migrate ledger to hide the mismatch.

Missing `embedding`, `embedding_model`, `dimensions`, or `content_hash` columns can instead mean
that the embedding DDL was deliberately skipped when pgvector was unavailable. Follow
["columns are missing"](#columns-are-missing) below; whether another `up` is sufficient depends on
whether the heal migration is still pending.

### `read model … stale schema` / `ReadModelStaleSchema`

A read model's registered version or shape hash no longer matches the one compiled into the
binary, so every query against it **fails closed** rather than returning rows built to an old
shape.

Run `just migrate`. The migration binary reconciles the read-model registry against what the code
declares. If the upgrade also changed the projection catalog, it stops with `ReconcileCatalogDrift`
and needs [catalog adoption](bounded-reads.md) first. Do not hand-edit the registry.

Two variants of this are worth telling apart, because only one of them is fixed by migrating:

- **The binary expects a newer identity than the registry has** (for instance it wants session v5
  and finds v4). The migrations ran but nothing reconciled the registry. `kioku-migrate up` does
  it for you; a host that applies the plan as a library must call
  `Kioku.ReadModel.reconcileReadModelRegistry` itself — see
  [Library API](library-api.md#applying-migrations-as-a-library-reconcile-the-read-model-registry).
- **The binary expects an older identity than the registry has** (it wants session v4 and finds
  v5). That is an old binary running against an already-migrated database, and the guard is doing
  its job: since
  [`0012-relocate-projections-to-kioku-schema`](upgrading-to-the-kioku-schema.md) that binary's
  SQL names relations that no longer exist. Deploy the matching binary. Migrating again will not
  help, and neither will editing the registry.

### Projection-catalog startup failure

Kioku validates both event streams and its projection catalog before user effects
run. A message naming catalog diagnostics, a fingerprint conflict, or a stale query identity is a
startup refusal, not a warning to bypass. Run the matching migrations first. If the database was
migrated through a host-owned composed plan, call
`Kioku.ReadModel.reconcileReadModelRegistry` after it succeeds. Do not delete registry or catalog
rows: the persisted fingerprint is what prevents a target or owner from disappearing silently.

The bounded readers added in 0.10 and 0.11 change query registrations without reshaping existing
projection rows. They need [catalog preview/adoption](bounded-reads.md#fixed-memory-metadata-01100)
before ordinary `withNoopAppEnv` startup. Reconciliation alone cannot adopt the fingerprint, and
`kioku-migrate up` checks the catalog after SQL, so it can apply migrations and then refuse the
catalog. Use an administrative `AppEnv` as shown in that recipe. A complete 0.11-to-0.12 upgrade
does not change Kioku's catalog; use the [0.12 runbook](upgrading-to-keiro-0-22.md).

The catalog owns Kioku's application projections only. `keiro.keiro_timers` is shared framework
state and intentionally remains an explicit same-transaction handler; its absence from the Kioku
catalog is not an incomplete registration.

### `recall` returns `(no matches)`

- **The target is wrong.** `--scope rei:intention:abc` matches exactly and does not match
  `rei:intention:xyz`. `--global-bucket rei` matches only the rows recorded against `rei` with no
  entity scope, so a memory under `rei:intention:abc` is *not* one of them; `--namespace-wide rei`
  is the broad search that includes them both. (Library reads like `getActiveByScope` are
  exact-scope even for a global scope. See
  [Recall](recall.md#recall-targets-vs-scoped-reads).)
- The memory isn't `active` (it was superseded/merged/archived). Only active memories are
  recalled.
- Keyword strategy with no lexical overlap. Try `--strategy hybrid` (the default) so semantic
  matching can help — assuming embeddings are configured.

### `Session already distilled (no new turns); use --force to re-run.`

Not an error. L1 is watermarked per session: a pass whose turns are all covered by the last
successful pass is skipped **before any LLM call**. Re-run with `--force` if you want it anyway.

## pgvector

### How do I know if pgvector is active?

With an AI file enabling `memory-embedding`, run the worker; it reports detected capability.
Without that capability it reports `Memory embeddings disabled by AI policy` and runs timers
only, so that message alone does not diagnose pgvector. Three unhealthy capability answers:

```text
pgvector is not available; recall will run FTS-only; running kioku timer worker only.
pgvector columns are missing (embedding, embedding_model, dimensions, content_hash); running kioku timer worker only.
kioku worker: embedding dimension mismatch: KIOKU_EMBEDDING_DIMENSIONS=1536 but kioku.memories.embedding is vector(512); fix the env var or migrate the column; running kioku timer worker only.
```

A healthy start prints, in order:

```text
Startup backfill: embedded N missing memory embeddings.
kioku timer worker started.
kioku embedding worker started. Press Ctrl+C to stop.
```

### pgvector is installed but reports as not available

This is the most common false alarm. kioku names its own tables explicitly (`kioku.memories`),
but it casts query vectors with a bare `$1::vector`, which resolves through the connection's
`search_path = kiroku, pg_catalog`. An extension installed into `public` — the usual operator
default — therefore **cannot be named** and reports as unavailable even though
`CREATE EXTENSION vector` succeeded. Move it, then follow the healing procedure below:

```bash
psql "$PG_CONNECTION_STRING" -c 'ALTER EXTENSION vector SET SCHEMA kiroku;'
```

### "columns are missing"

The database was migrated while the server had no pgvector, so the embedding DDL was skipped. The
heal migration `kioku/0009-kioku-embedding-schema-heal` re-attempts it. First install pgvector in
the `kiroku` schema (or move an existing extension there), then inspect the ledger:

```bash
DATABASE_URL="$PG_CONNECTION_STRING" cabal run kioku-migrate -- status
```

If 0009 is **pending**, the normal migration run applies it:

```bash
DATABASE_URL="$PG_CONNECTION_STRING" cabal run kioku-migrate -- up
```

If 0009 is already **applied**, pg-migrate correctly will not replay it. Apply the same idempotent
checked-in SQL manually instead:

```bash
psql "$PG_CONNECTION_STRING" --set=ON_ERROR_STOP=1 \
  --file=kioku-migrations/migrations/0009-kioku-embedding-schema-heal.sql
```

Then populate vectors:

```bash
kioku worker --backfill
```

The Nix dev shell now ships pgvector, so a fresh dev database is fine.

Capability detection checks the vector type and required columns, but **not** the HNSW index. If
vector recall works but is unexpectedly slow, check it separately:

```bash
psql "$PG_CONNECTION_STRING" -tAc \
  "SELECT to_regclass('kioku.kioku_memories_embedding_hnsw')"
```

An empty result means the index is absent. Reapplying the idempotent 0009 SQL above recreates it;
the absence of the index does not trigger keyword-only degradation.

The index name still carries the old `kioku_memories_` prefix even though the table is now
`kioku.memories`. That is deliberate: `0012` moved the tables by object identity and left every
index and constraint name alone, so nothing that referred to them by name had to change.



### Embedding dimension mismatch

```text
embedding dimension mismatch: KIOKU_EMBEDDING_DIMENSIONS=1536 but kioku.memories.embedding is vector(512)
```

The shipped embedding column is `vector(1536)`. AI files must select 1536; another dimension
fails configuration validation. The capability probe compares that supported width against the
column **at startup**, rather than discovering
it one failed event at a time:

- `kioku worker --backfill` **refuses and exits non-zero** before embedding anything.
- `kioku worker` prints the message to stderr and runs the **distillation timers only**.
- `kioku recall` degrades to **keyword-only, silently**.

The diagnostic retains the old environment-variable label; changing `KIOKU_EMBEDDING_DIMENSIONS`
has no effect. Check the selected AI file and database schema. Supporting another width requires
changes to Kioku's runtime validation and SQL as well as a migration and re-embedding; changing
only the column is insufficient. See [Configuration](configuration.md#embeddings).

### Recall ignores the semantic channel

If `--show-scores` shows `vec=-` on **every** hit, the vector channel did not run at all. In order
of likelihood:

1. `--strategy keyword`.
2. Query embeddings are disabled. Select a file with an API `query-embedding` entry using
   `--ai-config FILE` or `KIOKU_AI_CONFIG`. Hybrid reports keyword fallback; explicit embedding
   strategy is refused. Credentials alone do not enable AI.
3. pgvector is unavailable, its columns are missing, or its width differs from 1536. With query
   embeddings enabled these make recall keyword-only. Check worker capability as above.
4. The embedding endpoint failed or has no key: recall falls back to keyword for that request,
   silently.
5. The memories have no embeddings yet: enable `memory-embedding`, then run
   `kioku worker --backfill`.

A stored/configured model mismatch is an explicit `RecallAIUnavailable` error. Re-embed the
space with a compatible model; renaming the setting does not migrate stored vectors.

A `vec=-` on *some* hits is normal — that hit was found by the keyword channel and was not in the
vector channel's 50-candidate pool.

**Semantic results that are plausible but incomplete.** The HNSW index is post-filtered, so on a
selective scope inside a large namespace the approximate scan can spend its whole budget on
out-of-scope rows and return nothing. kioku detects this and re-runs an exact pass that cannot
starve, so results stay correct — but the exact pass scans the scope, so a starving *and* very
large scope is slow rather than wrong. Library hosts can observe this directly:
`selectVectorCandidatesDiagnosed` returns a `VectorChannelOutcome`, and `vectorChannelStarved`
tells you whether the fallback had to rescue the query — worth counting as a health metric. The
CLI does not surface it. See [Recall](recall.md#the-vector-channels-two-passes).

## Dead letters and worker halts

kioku's two background pipelines both give up eventually — **visibly**, rather than retrying
forever. If scenes, personas, or embeddings silently stop appearing, look here.

### Embedding events

A failing embedding provider is retried (`5s, 20s, 60s, 180s`) and then dead-lettered after five
deliveries; an undecodable event is dead-lettered on sight.

```sql
SELECT dead_letter_id, event_id, created_at, reason
  FROM kiroku.dead_letters
 WHERE subscription_name = 'kioku-memory-embedding'
 ORDER BY dead_letter_id DESC;
```

There is no drain command, and you do not need one: `kioku worker --backfill` re-embeds every
active memory whose embedding is missing or whose stored content hash doesn't match its content,
which recovers exactly the memories a dead-lettered event would have embedded. The candidate
predicate runs in PostgreSQL, so settled rows do not transfer their full content to the worker.
A backfill also runs automatically at every `kioku worker` start; on a settled corpus that scan
returns zero candidates.

### Distillation timers

A failing distillation retries with backoff (`30s` doubling to `900s`) and is dead-lettered after
**8 claims** — roughly an hour — so a structurally impossible pass stops burning LLM tokens. The
first check is the selected AI configuration and its explicitly named credential source.

Authorization/configuration failures do not retry: provider refusal, an L2/L3 context without
`MemoryDistill`, or a provider returning a context for a different space is dead-lettered on the
first claim. The `last_error` names the missing permission or both the requested and returned
spaces. Fix the host's `MemoryContextProvider` before requeueing the work; provider success alone
does not authorize a fire.

A dead **L1** timer means that session is never distilled. A dead **L2/L3** timer means that
scope's scene or persona never regenerates.

```sql
SELECT timer_id, process_manager_name, correlation_id, attempts, last_error
  FROM keiro.keiro_timers
 WHERE status = 'dead' AND process_manager_name LIKE 'kioku-%';
```

The `last_error` prefix distinguishes explicit ownership from missing attribution. A payload that
names the legacy space says `[memory space kioku_legacy]`; an absent, null, or unreadable
`memorySpaceId` says `[memory space unknown]`. Treat `unknown` as a prompt to inspect or repair the
payload, not as another space. Native Kioku timers from before memory-space partitioning still
execute in `kioku_legacy`; only their generic diagnostic attribution is unknown when the stored
payload does not name the field.

Failures are logged to stderr as `kioku-distill-timer[<process-manager> attempt N]: …`. For a dead
L1 timer, the simplest recovery is `kioku distill session <id> --force`.

### The worker exits non-zero

If either pipeline stops — a fatal store error, a halted embedding processor, a crash — the worker
prints `kioku worker: <reason>; exiting` and exits `1`, rather than lingering as a process that
looks alive with half its work dead. **Run it under a supervisor that restarts it.** Transient
store errors in the timer loop are *not* fatal; they retry with capped backoff.

## FAQ

**Is kioku a standalone app?**
No. It's a library plus a CLI, embedded by host applications (rei, mori, shikigami, or your own).
The CLI is for operations, demos, and inspection.

**Where is the source of truth — the row table or the event log?**
The **event log**. The `kioku.memories` row (with its `tsvector` and `embedding`) is a
projection of the memory's event stream. Recall reads the projection; writes append events.

**Can I run without an embedding endpoint?**
Yes. With embeddings disabled, hybrid recall reports keyword fallback; an explicit embedding-only
request reports unavailable AI. Distillation uses its separately authorized API, batch, or
interactive configuration. See [Configuration](configuration.md).

**Do I have to record conversation turns?**
No. Turns are opt-in L0 evidence. Without them, distillation can still work from recorded
memories. With them, the pyramid has richer raw material.

**Do different hosts interfere with each other?**
Memory spaces isolate data; namespaces and scopes organize it within each space. Hosts must
authorize access to the requested space. One shared database and worker can serve multiple spaces
and namespaces; a namespace alone grants no isolation from another caller. See
[Scopes & Integrations](integrations.md).

**Why does a high `--limit` sometimes return fewer hits?**
A character budget (2000 per memory, 12000 total) is applied after ranking, so output is capped to
fit an agent's context window. See [Recall](recall.md#character-budgets). Note that `--limit` is
also clamped at the parser — 1–100 for `recall`, 1–50 for `distill session` — so `--limit 500` is a
parse error, not a big result set.

**Where do the mirrored scene/persona files live?**
In the working directory of the process that regenerates them — in practice, wherever you started
`kioku worker` — under `.kioku/spaces/<space-dir>/scenes/<slug>.md` and
`.kioku/spaces/<space-dir>/persona/<slug>.md`. The space directory is a sanitized prefix plus a
digest, so derive it with Kioku's workspace helpers. The slug is a
readable rendering of the scope plus a short hash of its exact identity, so
`rei:intention:abc` becomes `rei-intention-abc-1f4a9c7e2b.md`. The hash is what keeps two different
scopes from colliding on one filename; don't construct these names by hand, derive them or list the
directory. Mirroring is best-effort and the database remains authoritative. When a scope's last
memory is forgotten, the scene/persona row **and** its mirror file are deleted. See
[Distillation](distillation.md#workspace-mirroring).

## Deferred interactive work

A timer reason beginning `kioku:deferred:interactive-unavailable` means the host supplied no
interactive session. It is stored as dead so polling and restarts do not consume retries. It is
not successful distillation, and no API key should be added to bypass the policy. Run
`kioku worker deferred list`, then `kioku worker deferred resume TIMER_ID --ai-config FILE`
from the authorized foreground host. Apply migrations first. Refused preflights leave attempts
unchanged; each actual resume claim counts toward the eight-attempt ceiling. A refusal can also
mean another caller claimed the timer or it reached that ceiling. A failed foreground attempt
prints its outcome and re-parks the work. Generic dead-letter replay does not establish memory
authorization or interactive ownership.
