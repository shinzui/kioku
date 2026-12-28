# CLI Reference

kioku ships two executables: `kioku` for memory/session operations and `kioku-migrate` for schema
management. Every `kioku` command that reaches the database reads `PG_CONNECTION_STRING` and exits
with an error if it is unset. Migration commands use `DATABASE_URL` instead; see
[`kioku-migrate`](#kioku-migrate).

```text
kioku

Usage: kioku COMMAND

  kioku reusable agent memory tools

Available commands:
  demo               Run the memory/session demonstration (writes permanent events)
  demo-session       Run the session aggregate demonstration (writes permanent events)
  distill            Run distillation commands
  migrate-artifacts  Move pre-partition .kioku scene and persona mirrors into a memory space
  persona            Print distilled L3 persona
  recall             Recall memories by query
  scenes             Print distilled L2 scenes
  worker             Run kioku background workers
```

Run `kioku <command> --help` for the flags of any subcommand.
From a source checkout, use `cabal run kioku -- <command>` and
`cabal run kioku-migrate -- <command>`.

Shell completion generation needs no database:

```bash
kioku --bash-completion-script kioku > kioku.bash
kioku --zsh-completion-script kioku > _kioku
kioku --fish-completion-script kioku > kioku.fish
```

## Runtime configuration

| Variable                | Used by                | Purpose                                    |
|-------------------------|------------------------|--------------------------------------------|
| `PG_CONNECTION_STRING`  | every `kioku` database operation | libpq connection string to the database. |
| `KIOKU_AI_CONFIG`       | `recall`, `distill session`, and worker modes | Explicit version 1 AI file; `--ai-config FILE` overrides it. Absent configuration disables AI. |
| `KIOKU_MEMORY_SPACE`    | runtime reads and writes | Memory space, default `kioku_legacy`. Workers discover work across spaces. |
| `KIOKU_ACTOR`           | runtime writes and workers | Attributed principal, default `kioku_cli`. |
| `DATABASE_URL`          | `kioku-migrate` database operations | migration target connection string; an explicit `--database-url` overrides it. |

Credentials are resolved from the selected AI file. Legacy `KIOKU_EMBEDDING_*` variables and
provider keys alone do not enable AI. See [Configuration](configuration.md).

The scope string format used by several commands is:

```text
NAMESPACE                 # global scope
NAMESPACE:KIND:REF         # entity scope
```

Only the **first two** colons split the string. Everything after the second colon is the ref,
colons included, so refs that are URLs or `host:port` pairs need no escaping:

```text
ops:host:db.internal:5432             # ref = db.internal:5432
rei:url:https://example.com:8080/x    # ref = https://example.com:8080/x
```

`NAMESPACE` and `KIND` are short vocabulary labels and may not contain `:`, `/`, or `%`; all
three parts must be non-empty.

---

## `kioku demo`

Records one example memory (`kioku_demo:demo:demo`, a `preference` with `high` confidence) and
reads back the active memories in that scope. Useful as a smoke test that your database and
connection string work.

> **This writes permanent events.** kioku is event-sourced and has no delete: the events this
> command appends to the database at `PG_CONNECTION_STRING` cannot be removed. It therefore
> requires `--yes-write-events`; without it the command is a parse error and nothing is written
> (the environment is not even read).

```bash
kioku demo --yes-write-events
```

| Flag                | Description                                                          |
|---------------------|----------------------------------------------------------------------|
| `--yes-write-events`| **Required.** Confirms you accept permanent writes to the target database. |

Before writing, the command prints what it is about to do — the permanence warning, the target
connection string with any password redacted, and the scope:

```text
kioku demo appends permanent memory events (kioku has no delete).
Target: host=localhost dbname=kioku user=me
Scope:  kioku_demo/demo/demo
Recorded memory kioku_memory_01... in scope kioku_demo/demo/demo
- kioku_memory_01... [preference/high] prefers concise answers
```

The demo writes into the `kioku_demo` namespace, which nothing else reads, so demo residue is
unmistakable and distillation of demo data stays confined to it.

---

## `kioku demo-session`

Demonstrates the **session** aggregate end to end (start → record → complete). Useful to verify
the session read model and projections are wired up.

> **This writes permanent events**, and completing the demo session also schedules a real
> distillation timer — a running `kioku worker` processes it using its configured AI capabilities.
> Enabled generation can incur a model call. Like
> `kioku demo`, it requires `--yes-write-events` and prints a preflight notice first.

```bash
kioku demo-session --yes-write-events
```

| Flag                | Description                                                          |
|---------------------|----------------------------------------------------------------------|
| `--yes-write-events`| **Required.** Confirms you accept permanent writes to the target database. |

---

## `kioku recall`

Recall memories relevant to a query, within one target, using the chosen strategy.

```bash
kioku recall QUERY (--scope NAMESPACE:KIND:REF | --global-bucket NAMESPACE | --namespace-wide NAMESPACE) [options]
```

Exactly one target flag is required, and each of the three things recall can search has exactly
one spelling:

| Argument / flag    | Default  | Description                                                    |
|--------------------|----------|---------------------------------------------------------------|
| `QUERY` (positional) | —      | The natural-language query to match against.                  |
| `--scope`          | —        | One entity scope, exactly: `NAMESPACE:KIND:REF`. `REF` may contain `:`. |
| `--global-bucket`  | —        | Only the rows recorded in `NAMESPACE` with no entity scope.    |
| `--namespace-wide` | —        | Every scope in `NAMESPACE`: the global bucket and every entity under it. |
| `--strategy`       | `hybrid` | `keyword`, `embedding`, or `hybrid`.                          |
| `--limit N`        | `8`      | Maximum hits to return. Must be between **1 and 100**; anything else is a parse error stating the range. |
| `--show-scores`    | off      | Print the fused score and the FTS/vector component ranks.     |
| `--ai-config FILE` | `KIOKU_AI_CONFIG` | Explicit AI file for query embeddings. |

Examples:

```bash
# The demo does not create an embedding, so this immediate smoke test is keyword-only
kioku recall "concise answers" --scope kioku_demo:demo:demo --strategy keyword

# Keyword-only, limited to 3 hits
kioku recall "deploy script" --scope mori:repo:proj_01h4... --strategy keyword --limit 3

# Everything in the namespace, with scoring detail
kioku recall "testing practices" --namespace-wide mori --show-scores

# Only the rows recorded against `mori` itself, with no entity scope
kioku recall "testing practices" --global-bucket mori
```

Every run prints the target and memory space it searched to **stderr**, so widening is visible
without changing what a script reading stdout sees:

```text
kioku recall: searching every scope in mori, in memory space kioku_legacy
```

Output (`--show-scores`):

```text
1. score=0.1664 fts=1 vec=- preference "prefers concise answers"
```

- `score` — fused RRF score plus recency/priority/confidence signals.
- `fts` — full-text rank (`-` if FTS did not contribute).
- `vec` — pgvector rank (`-` if vector recall did not run or the query failed to embed).

The exact score changes as the memory ages. In this immediate demo result, rank-1 FTS contributes
about `0.0164`, recency about `0.10`, and high confidence `0.05`; the demo's default priority adds
no boost.

When nothing matches, `kioku recall` prints `(no matches)`.

> **`--scope mori` used to work, and no longer does.** A bare namespace meant the *broadest*
> search — every active memory in `mori`, entity-scoped rows included — which is the opposite of
> what `kioku scenes --scope mori` means by the same text. It is now a parse error naming both
> replacements: `--namespace-wide mori` is what it used to return, and `--global-bucket mori` is
> the narrow reading. It is an error rather than a silent re-reading because the two answers differ
> in how many rows come back, and a script would otherwise keep exiting zero while returning a
> fraction of them. See [Recall](recall.md#recall-targets-vs-scoped-reads).

With query embeddings enabled, missing pgvector makes `embedding` and `hybrid` fall back to
keyword search. Disabled query embeddings produce a keyword-fallback notice for `hybrid`, while
explicit `embedding` requests fail with unavailable AI. A stored/configured model mismatch is
also a refusal; changing a model name does not re-embed existing vectors.
See **[Recall](recall.md)** for the full scoring model.

---

## `kioku distill`

Run a distillation pass. Currently one subcommand exists: `session`.

### `kioku distill session`

Run one **L1** distillation pass for a session: extract candidate atoms from the session's
evidence, decide store/update/merge/skip against existing memory, and append the resulting
events.

```bash
kioku distill session SESSION_ID [options]
```

| Argument / flag      | Default | Description                                                       |
|----------------------|---------|-------------------------------------------------------------------|
| `SESSION_ID` (positional) | — | The session to distill. Must carry the `kioku_session` prefix; any other prefix (a `kioku_memory` id, a bare UUID) is rejected with an error naming both the expected and the received prefix. |
| `--candidates`       | `scan`  | How merge candidates are found: `scan` (scope SQL scan) or `recall` (hybrid recall). |
| `--limit N`          | `5`     | Maximum merge candidates considered per extracted atom. Must be between **1 and 50**; anything else is a parse error stating the range. |
| `--force`            | off     | Re-run even when the session has no turns newer than the last successful pass. |
| `--ai-config FILE`   | `KIOKU_AI_CONFIG` | Explicit API, batch, or foreground interactive configuration. |

- `--candidates scan` uses the exact scope's priority-ordered active-memory scan and needs no
  embedding capability.
- `--candidates recall` uses the separately configured `candidate-embedding` capability for
  semantic candidates. With it disabled, it uses the scoped scan; a transport failure after
  enabling it falls back to FTS. A stored model mismatch is refused.
- Generation requires an explicitly authorized API, batch, or foreground interactive capability.
  Supply the credentials required by the selected transport; no provider is implicit.

These flags govern **the CLI only**. The `kioku worker` timer path — the one that actually runs in
production — always uses recall-based candidates with a fixed limit of 8.

Example:

```bash
kioku distill session kioku_session_01h455vb4pex5vsknk084sn02q --candidates recall --limit 8
```

Output:

```text
Distilled session kioku_session_01h455vb4pex5vsknk084sn02q: extracted=4 stored=2 merged=1 skipped=1
```

- `extracted` — atoms the LLM proposed.
- `stored` — new memories created.
- `merged` — atoms folded into existing memories (both the `update` and `merge` actions land here;
  there is no `updated=` count).
- `skipped` — atoms judged redundant or low value.

L1 is **watermarked per session**: a pass whose turns are all covered by the last successful pass is
skipped before any LLM call, and prints

```text
Session already distilled (no new turns); use --force to re-run.
```

---

## `kioku scenes`

Print the distilled **L2** scene blocks for a scope (markdown).

```bash
kioku scenes --scope NAMESPACE[:KIND:REF]
```

| Flag      | Description                                  |
|-----------|----------------------------------------------|
| `--scope` | Scope whose scenes to print. Required.       |

Prints each scene as `# <title>` followed by its markdown body, or `(no scenes)` if none have
been distilled yet.

```bash
kioku scenes --scope mori:repo:proj_01h4...
```

---

## `kioku persona`

Print the distilled **L3** persona for a scope (markdown).

```bash
kioku persona --scope NAMESPACE[:KIND:REF]
```

| Flag      | Description                                  |
|-----------|----------------------------------------------|
| `--scope` | Scope whose persona to print. Required.      |

Prints the persona markdown, or `(no persona yet)` if none has been distilled.

```bash
kioku persona --scope rei:intention:intention_01h4...
```

---

## `kioku worker`

Run kioku's background workers. With no flags it runs **continuously**; the flags select
one-shot modes.

```bash
kioku worker [--backfill [--space MEMORY_SPACE_ID] | --timers-once]
kioku worker deferred list
kioku worker deferred resume TIMER_ID --ai-config FILE
```

| Flag             | Description                                                                            |
|------------------|----------------------------------------------------------------------------------------|
| *(none)*         | Run continuously. When API memory embeddings and pgvector are available it first runs an idempotent **startup backfill** across every space, then runs the embedding worker and timer loop under supervision. Otherwise it runs timers only. |
| `--backfill`     | Compute embeddings for any memories missing them, then exit, printing `Backfilled N memory embeddings across every memory space.` Refuses (exit 1) if the configured embedding dimension does not match the column. |
| `--space ID`     | With `--backfill` only: bound the pass to one memory space. Default is every space in the database. |
| `--timers-once`  | Claim and fire at most one due distillation timer, then exit.                           |
| `--ai-config FILE` | Override `KIOKU_AI_CONFIG` in any worker mode. Background modes cannot launch interactive sessions. |

`--backfill` covers every space by default rather than `KIOKU_MEMORY_SPACE`. A worker serves
every space in its database, so a per-space default would let you run a backfill, read a count,
and never learn that the other spaces are still unsearchable. A malformed `--space` value is a
parse error, not an empty result.

Both the explicit and startup backfills select only active rows whose embedding is missing or
whose stored content hash is stale. PostgreSQL applies that predicate before returning candidates,
so a settled corpus sends no unchanged memory content to the worker merely to skip it in Haskell.

The two one-shot modes are **mutually exclusive** — they do unrelated work, so there is no
combined meaning. Passing both is a parse error naming whichever flag came *second*
(``Invalid option `--timers-once'`` for `--backfill --timers-once`, and ``Invalid option
`--backfill'`` for the reverse). It used to be silent: `--timers-once` won and `--backfill` was
ignored without a word.

Behavior of the continuous worker depends on the detected vector capability:

- **memory embeddings disabled by AI policy** — prints a notice and runs timers only.
- **pgvector available** — runs the embedding worker host (embeds new memories) and the timer
  loop concurrently.
- **pgvector extension missing** — prints a notice; recall will be FTS-only; runs the timer
  worker only.
- **pgvector columns missing** — prints which columns are missing; runs the timer worker only.
- **embedding dimension mismatch** — the column differs from the supported width of 1536.
  Logs to **stderr** and runs the timer worker only; `--backfill` refuses outright and exits 1.
  AI files selecting another dimension fail configuration validation. See
  [Troubleshooting](troubleshooting.md#embedding-dimension-mismatch).

The continuous worker is built to be **supervised**: if either pipeline stops, it prints the reason
to stderr and exits `1` so a supervisor restarts it, rather than lingering as a process that looks
alive with half its work dead. Transient store errors in the timer loop are *not* fatal — they are
logged and retried with capped backoff (5s doubling to 60s). Each poll **drains** all due timers,
not just one.

Examples:

```bash
# Long-running worker (typical service deployment)
kioku worker

# One-off embedding backfill after importing memories
kioku worker --backfill

# Repair one tenant's embeddings without re-scanning every other space
kioku worker --backfill --space space_prod

# Fire a single due timer (useful in cron or tests)
kioku worker --timers-once
```

See **[The Distillation Pyramid](distillation.md)** for what the timers do and
**[Recall](recall.md)** for how embeddings affect retrieval.

### Deferred interactive timers

Background workers park interactive-only work on the original timer with reason
`kioku:deferred:interactive-unavailable`. Polling does not consume further attempts.
`worker deferred list` prints authorized timer UUIDs, spaces, required features, attempts,
reasons, and a resume command; the trusted CLI provider covers all database spaces.

```bash
kioku worker deferred list
kioku worker deferred resume <TIMER_UUID> --ai-config /path/to/ai-interactive.json
```

Resume rechecks memory access and foreground execution availability before claiming the timer.
A refusal consumes no attempt; a successful claim consumes one of the eight total attempts.
Leases renew every 30 seconds and expire after 120 seconds. Execution failure re-parks the same
work for explicit retry and exits non-zero. Only completed work prints
`Completed the original deferred timer.` See [Configuration](configuration.md#ai-execution).

---

## `kioku migrate-artifacts`

Relocate the plaintext scene and persona mirrors written before memory spaces existed.

```bash
kioku migrate-artifacts [--workspace DIR] [--apply]
```

Mirrors used to be written to `.kioku/scenes/<scope-slug>.md` and `.kioku/persona/<scope-slug>.md`,
keyed by scope alone — so two memory spaces holding the same scope wrote to one file. They now
live under `.kioku/spaces/<space-dir>/{scenes,persona}/`, and nothing writes to the old tree any
more. This command copies what is already there and retains the historical source.

| Flag              | Description                                                                        |
|-------------------|-------------------------------------------------------------------------------------|
| *(none)*          | **Dry run.** Print every file, its destination, and its verdict; write nothing.      |
| `--apply`         | Copy the files. The originals stay where they are.                                   |
| `--workspace DIR` | The directory holding `.kioku`. Default: the current directory.                      |

The destination space is `KIOKU_MEMORY_SPACE`, defaulting to `kioku_legacy` — every file in the
historical tree was written before the partition existed, so that is the space it belongs to.

Each file gets one of three verdicts:

- `copy` — nothing at the destination; it will be copied.
- `migrated` — the destination already holds byte-identical content. Skipped, which is what makes
  a second run a no-op.
- `COLLISION` — the destination holds *different* content. Refused and never overwritten: the
  partitioned file is what the running worker writes, and the historical one is older.

The command exits `1` if any collision was reported, in dry-run mode as well as under `--apply`.
`--apply` also revalidates each `copy` atomically. A byte-identical destination created after the
plan is accepted as already migrated; a differing late destination makes the command exit
non-zero without replacing it. Complete copies are staged under a hidden
`.kioku-migrate-artifacts` prefix before publication. If a killed process leaves one behind, it
may be removed after confirming no migration process is running.

Removing the old tree after you have verified the new layout is your decision; this command will
not delete anything.

```bash
# See what would happen
kioku migrate-artifacts

# Do it
kioku migrate-artifacts --apply

# A workspace other than the current directory, into a named space
KIOKU_MEMORY_SPACE=space_prod kioku migrate-artifacts --workspace /srv/agent --apply
```

---

## `kioku-migrate`

The migration executable manages one dependency-ordered plan: Kiroku, then Keiro, then Kioku.
Kioku 0.16.0.0 embeds **69 migrations (17 Kiroku, 37 Keiro, 15 Kioku)**. Follow the
[current upgrade runbook](upgrading-to-keiro-0-29.md) before applying it to persistent data.

```text
kioku-migrate COMMAND

Available commands:
  plan     Show the component dependency order
  list     List embedded migrations
  check    Validate an ordered SQL manifest
  status   Compare the database ledger with the embedded plan
  verify   Verify applied migration history and checksums
  up       Apply pending migrations
  repair   Repair an interrupted non-transactional migration
  new      Scaffold and append a migration to a manifest
  import   Import the pinned 30-migration Codd cohort
```

`plan` and `list` inspect the compiled plan. `check --manifest PATH` validates a manifest on disk.
These commands need no database. Database-backed commands default to `DATABASE_URL`;
pass `--database-url URL` to select a target explicitly.
`status` and `verify` are read-only. A successful `up` also reconciles Keiro's read-model registry
with the schemas compiled into this executable.
That reconciliation does not adopt a changed projection-catalog fingerprint. Upgrades crossing
the 0.10 or 0.11 reader additions need the [administrative catalog adoption](bounded-reads.md)
before normal startup. After repairing the registry, `up` runs normal registration and fails if the
fingerprint has changed; its SQL migrations stay applied.

Use `kioku-migrate <command> --help` for command-specific filters and output options. All commands
support text output and `--json`. The usual operational sequence is:

```bash
cabal run kioku-migrate -- plan
cabal run kioku-migrate -- check --manifest kioku-migrations/migrations/manifest
DATABASE_URL="$PG_CONNECTION_STRING" cabal run kioku-migrate -- status
DATABASE_URL="$PG_CONNECTION_STRING" cabal run kioku-migrate -- up
DATABASE_URL="$PG_CONNECTION_STRING" cabal run kioku-migrate -- verify
```

`import` is the deprecated one-time Codd cutover bridge, retained until existing Codd-era
databases have migrated. Fresh databases never need it. It accepts a separate source database and advisory
lock key when needed:

```bash
cabal run kioku-migrate -- import \
  --database-url "$DATABASE_URL" \
  --source-database-url "$OLD_DATABASE_URL" \
  --reason 'verified Codd-to-pg-migrate cohort cutover' \
  --confirm
```

The source defaults to the target, and the target defaults to `DATABASE_URL`.
`--source-lock-key` defaults to the cooperating Codd lock key `7739843257482693991`. `--reason` is
required. Although the parser accepts an omitted `--confirm`, the evidence validator refuses to
import without that acknowledgement. `--strict-source` additionally rejects unrelated entries in
a shared Codd ledger; leave it off when application-owned migrations share that ledger. See the
backup-first [Codd upgrade runbook](upgrading-to-pg-migrate.md) before using this command.
