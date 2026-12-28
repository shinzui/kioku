# Changelog

## 0.16.0.0 — 2026-12-28

### Breaking Changes

- Upgrade to mori://shinzui/keiro/packages/keiro 0.29.0.0, mori://shinzui/keiki/packages/keiki 0.10.0.0, mori://shinzui/baikai/packages/baikai 0.12.0.0 and mori://shinzui/shikumi/packages/shikumi 0.6.0.0, with their matching companions. Rebuild hosts, CLI and workers together.
- Apply `keiro/0034` to `keiro/0037` before restarting upgraded workers. They take exclusive locks on Keiro's outbox and workflow tables and bring the composed plan from 65 to 69 entries. See the [upgrade runbook](docs/user/upgrading-to-keiro-0-29.md).
- `Kioku.ReadModel.reconcileReadModelRegistry` returns `Either ReconcileError [(ReadModelSchema, ReconcileOutcome)]`. Repairs go through Keiro's catalog lifecycle and keep a row's status. A changed catalog fingerprint, a registration Kioku does not own or a running rebuild is refused without writing.
- Read-model rows still bound to a `$legacy-read-model:` group are refused at startup. Start Kioku 0.15 or run its `kioku-migrate up` once before upgrading an older database.

### Changed

- `temperature` no longer affects Claude models: Baikai drops sampling parameters that the current Anthropic API rejects.
- Add a Kioku 0.15-to-0.16 upgrade edge that runs the required Keiro and Baikai steps. Test the incremental migration from a complete 65-entry database with timer, outbox and workflow rows.

### Fixed

- `kioku-migrate up` repairs a stale read-model registry row instead of failing on it. A changed projection catalog still needs explicit adoption.

## 0.15.0.0 — 2026-12-02

### Breaking Changes

- Require mori://shinzui/baikai/packages/baikai 0.11.0.0 with its matching Claude, OpenAI, Effectful and Shikumi releases. Hosts that use Baikai directly must align their dependency bounds. See the [upgrade guide](blueprints/kioku-upgrade/migrations/0-14-0-0-to-0-15-0-0.md).

### Changed

- OpenAI Responses preserves original text and function-call items across tool turns. The Claude transport preserves signed thinking on Fable 5.2 continuations.
- Document verified live L1–L3 distillation runs and the completed upgrade rehearsals.

## 0.14.0.0 — 2026-11-21

### Breaking Changes

- Upgrade to mori://shinzui/keiro 0.26.0.0, mori://shinzui/kiroku/packages/kiroku-store 0.13.0.2, mori://shinzui/shibuya/packages/shibuya-core 0.13.0.1 and mori://shinzui/kiroku/packages/shibuya-kiroku-adapter 0.8.0.0. Rebuild hosts, CLI and workers together.
- Apply `keiro/0033` before restarting upgraded workers. It adds nullable timer and workflow trace fields and brings the composed migration plan from 64 to 65 entries. See the [upgrade runbook](docs/user/upgrading-to-keiro-0-26.md).

### Changed

- Link embedding processing spans to the writing trace when an event carries a valid traceparent. Preserve stored trace context when rescheduling timers.
- Add a Kioku 0.13-to-0.14 upgrade edge that runs the required upstream steps. Test incremental migration from a fully migrated Kioku 0.13 database.
- Add the OKF CLI to the Nix development shell and refresh the Redpanda container input.

## 0.13.0.0 — 2026-11-08

### Breaking Changes

- Upgrade all five packages to the mori://shinzui/keiro 0.24.0.0 cohort and
  mori://shinzui/kiroku/packages/kiroku-store 0.13.0.1,
  mori://shinzui/kiroku/packages/kiroku-store-migrations 0.7.3.0 and
  mori://shinzui/kiroku/packages/shibuya-kiroku-adapter 0.7.0.1. Align package versions and internal bounds at 0.13.0.0;
  rebuild embedded hosts, CLI and workers together.

### Changed

- Require mori://shinzui/baikai/packages/baikai `^>=0.10.1.0`,
  mori://shinzui/shikumi/packages/shikumi `^>=0.5.1.0` and
  mori://shinzui/shikumi/packages/shikumi-trace `^>=0.3.2.0` in library and
  test dependencies. Keep mori://shinzui/baikai/packages/baikai-effectful at
  `^>=0.4.0.5`, the latest binding admitted by Shikumi 0.5.1.0's `<0.5` bound.
  Keep mori://shinzui/baikai/packages/baikai-claude and
  mori://shinzui/baikai/packages/baikai-openai at 0.7.3.0. No new `allow-newer`
  exception or schema change is required.
- Register the `kioku-upgrade` Seihou blueprint for discovery and installation,
  and bundle the 0.13 consumer runbook with explicit preview/run commands.
- Compose 64 migrations (17 Kiroku, 32 Keiro, 15 Kioku). From a complete
  0.12 database only `kiroku/0017` applies, installing store identity and an empty
  compaction ledger. Historical Kioku SQL/checksums, native event encodings,
  query catalogs and AI policies are unchanged; no ledger fixup is required.
- Qualify the released 63-to-64 transition with frozen migration bytes, exact
  data/checkpoint/ledger preservation, identity creation and repeat no-op.
- Add the 0.12.0.2-to-0.13.0.0 consumer edge, entailing Keiro 0.22-to-0.23 and
  0.23-to-0.24, plus the operator runbook in `docs/user/upgrading-to-keiro-0-24.md`.
  Database cutover remains operator-owned; compaction adoption is separate.

## 0.12.0.2 — 2026-11-02

### Changed

- Align all five package versions and 16 internal dependency bounds at 0.12.0.2.

- Upgrade mori://shinzui/shikumi/packages/shikumi to `^>=0.5.0.0` and
  mori://shinzui/shikumi/packages/shikumi-trace to `^>=0.3.1.0` in library and
  test dependencies. Keep the already-current mori://shinzui/baikai cohort
  (Baikai 0.10.0.0, providers 0.7.3.0, Effectful 0.4.0.5) and remove the three
  Shikumi-to-Baikai `allow-newer` exceptions now supported by released bounds.

## 0.12.0.1 — 2026-10-28

### Changed

- Align all five package versions and 16 internal dependency bounds at 0.12.0.1.
- Run the release skill through verified publication from its explicit invocation, with progress reports and no separate routine approval pauses.
- Add the 0.12.0.0-to-0.12.0.1 consumer upgrade edge with scoped AI dependency exceptions, direct Baikai API checks and the qualified migration constraint.
- Refresh the README and user guides for the current CLI, AI configuration, bounded reads and upgrade operations.
- Record successful rehearsals on disposable restores of the current development database, with strict state comparisons; acceptance against historical pre-upgrade data remains pending.
- Require `mori://shinzui/baikai/packages/baikai` 0.10.0.0,
  Claude/OpenAI providers 0.7.3.0 and Effectful 0.4.0.5 in Core and CLI.
  Require the latest released Shikumi 0.4.1.1 and Trace 0.3.0.2, with scoped
  `cabal.project` exceptions for the Baikai upper bounds in
  `mori://shinzui/shikumi/packages/shikumi`,
  `mori://shinzui/shikumi/packages/shikumi-cache` and
  `mori://shinzui/shikumi/packages/shikumi-trace`. Embedded consumers need the
  same exceptions until Shikumi releases compatible bounds.
- Cover explicit `ThinkingNone` versus an absent preference through configuration
  and Shikumi dispatch, and structured assistant data through Shikumi's response codec.
- Keep `mori://shinzui/kiroku/packages/kiroku-store-migrations` at 0.7.2.0 in
  `cabal.project` so refreshing Hackage preserves the qualified 63-entry schema.

## 0.12.0.0 — 2026-10-27

### Breaking Changes

- Move all five packages to the released `mori://shinzui/keiro` 0.22.0.0,
  `mori://shinzui/kiroku/packages/kiroku-store` 0.12.0.0 and
  `mori://shinzui/shibuya` Core 0.12.0.0/adapter 0.7.0.0 cohort.
  Public upstream types require embedded hosts, CLI and workers to be rebuilt
  together. Kioku wire types and application API behavior are unchanged.

### Added

- Frozen previous-cohort migration fixtures prove the exact 62-to-63-entry
  upgrade and idempotent repeat. The composed plan contains 16 Kiroku, 32 Keiro
  and 15 Kioku migrations; only `kiroku/0016` applies from a complete 0.11 host.
- Add the 0.11.0.0-to-0.12.0.0 upgrade edge, entailing the Keiro 0.21-to-0.22
  edge, plus source-aware qualification and isolated operator rehearsal tools.

### Changed

- Preserve historical Kioku SQL/checksums, native event encodings, catalog bindings,
  exact-category subscriptions and host AI capabilities. No ledger fixup or new
  catalog adoption is required for a valid 0.11 host; namespaces remain opt-in.
- Document worker quiescence, backup rehearsal, migration verification, repeat
  no-op and coordinated restart in `docs/user/upgrading-to-keiro-0-22.md`.
  Candidate qualification passes 498 tests; actual restored-history acceptance
  and production activation remain operator prerequisites. Installing packages
  or recording an upgrade receipt does not migrate a database.
- Align all five versions and 16 internal dependency bounds at 0.12.0.0.

## 0.11.0.0 — 2026-10-19

### Breaking Changes

- `MemoryFilter` gains a fifth field, `scopeKind :: Maybe ScopeKind`. Existing positional callers append `Nothing`; record callers set the field explicitly. Kind intersects the explicit target and other filters before pages/counts.

### Added

- Deprecated `Kioku.Memory.archiveLegacyChanged` returns the authoritative `(MemoryId, Bool)`
  append receipt for existing legacy-space archives, preserving all supplied attribution,
  including `UnattributedPrincipal`. First/repeat and mixed concurrent calls share the
  context-first worker; partition gates and typed failures remain unchanged.
- Migration guidance explains receipt adoption without inventing principals, the host's
  existing authorization boundary and removal with `archive` after an announced migration.
  No schema, catalog or dependency-cohort change is required.

- Fixed-field Memory metadata point/page reads, separate ordinal tag pages, and dedicated newest-active metadata, all permission-checked before Store access. Complete content and tag values are retained; missing/foreign parents, empty collections, page failures and infrastructure failures stay distinct.
- Four catalog query registrations with a public pre-startup preview/adoption recipe, exact 0.10.0.0 historical catalog rehearsal and repeat-adoption checks.
- Migration 0015 adds an active-only partition/namespace/recency index, removing whole-population sorts in the measured fixture. It builds transactionally with a write pause; the composed plan grows from 61 to 62 entries. Previous SQL/checksums remain unchanged, with no ledger fixup.

### Changed

- Preserve priority-based ordinary lists, session recency and ascending supersession order. Newest-active ignores priority, resolves ties by ascending ID and intersects explicitly non-active status to absence.
- Document tag cursor restart after updates, memory-space isolation, filter migration, locking and rollback; record the durable contract in ADR-15.
- Add the 0.10.0.0-to-0.11.0.0 consumer upgrade edge. All five package versions and 16 internal bounds align at 0.11.0.0; upstream cohorts are unchanged.

## 0.10.0.0 — 2026-10-19

### Breaking Changes

- The 0.9.1.0 bounded Session/Memory reads now require `MemoryRead` on their
  context and return one flat `BoundedReadError`; `SessionFilter.status` is a typed
  `SessionStatus`. In 0.9.1.0 these reads never checked the context, so a context
  minted only to record or forget could list and count its whole memory space.
  No migration, catalog or read-model identity change; the composed plan stays at
  61 entries.

### Changed

- Cover delegation children, started ranges, memory type/session filters, page-size
  errors and the read permission gate in the bounded-read suite.
- Document that migration 0014 blocks writes to `kioku.sessions`, `kioku.turns` and
  `kioku.memories` while its indexes build.
- Add the `kioku-upgrade` 0.9.1.0-to-0.10.0.0 edge. A consumer moving from 0.9.0.2
  crosses the 0.9.1.0 edge and then this one.
- 0.9.1.0 was tagged but never published to Hackage, so that it would not ship the
  ungated reads. Hackage moves from 0.9.0.2 to 0.10.0.0.

## 0.9.1.0 — 2026-10-19

- Add context-first, SQL-bounded Session and Memory pages, scalar counts,
  complete relation counts and turns/lineage traversal. Existing facades remain.
- Retain native Memory priority order and exact versus namespace-wide scope.
- Expose an authoritative archive changed receipt, including duplicate races.
- Add Kioku migration 0014 with keyset indexes. The composed plan has 61 entries;
  the 13 previously released Kioku payload hashes are unchanged.
- Register six additional immediate query models. Existing persisted catalogs
  require the supported Keiro catalog preview/adoption before ordinary startup.
- Align all five packages at 0.9.1.0.

## 0.9.0.2 — 2026-10-16

### Changed

- Admit `mori://shinzui/baikai/packages/baikai` 0.8 in Kioku Core and CLI while
  retaining 0.7 compatibility. No migration change.
- Include libcurl development metadata in the project shell so fresh Cabal libpq
  configuration succeeds with the pinned PostgreSQL package.
- Release all five packages together at 0.9.0.2 with aligned internal bounds.
- No upgrade blueprint edge is needed: the widened optional Baikai range requires
  no consumer source changes, and the composed 60-entry plan and SQL are unchanged.

## 0.9.0.1 — 2026-10-14

### Changed

- Require the released `mori://shinzui/keiro` `^>=0.21.0.0` cohort throughout runtime,
  migrations, test support, and the optional PGMQ constraint. Kioku does not use the
  changed DSL APIs. The upstream dependency cohort and composed 60-entry migration plan
  are unchanged; no new database migration or ledger fixup is required.

- No new `kioku-upgrade` edge is needed: upstream DSL adaptation does not reach Kioku
  consumers through the packages Kioku exposes.

## 0.9.0.0 — 2026-10-12

### Breaking Changes

- Align all five packages at 0.9.0.0 with Keiro `^>=0.20.0.0`, Kiroku Store
  `^>=0.11.0.0`, migrations `^>=0.7.1.0`, Shibuya core `^>=0.10.0.1`, and
  the Kiroku adapter `^>=0.6.0.1`. AI and Effectful bounds are unchanged.
- The composed plan grows to **60 entries (15 Kiroku, 32 Keiro, 13 Kioku)**.
  Stop all subscription workers for upstream 0013/0014, confirm historical
  checkpoint targets before legacy adoption, and schedule the 0015 index-build
  write pause. See `docs/user/upgrading-to-pg-migrate.md`.

### Changed

- Treat typed stored-event decode failures as permanent. Exercise the real
  embedding adapter's delivery, checkpoint adoption/refusal, and bounded shutdown.
- Freeze the released previous-cohort migration fixture and verify preservation,
  repeat-up, fresh installation, and the existing 30-entry Codd import.
- Publish blueprint artifact 0.4.0 with an append-only 0.8.0.2-to-0.9.0.0 edge,
  entailing Keiro's exact 0.19.0.1-to-0.20.0.0 edge and its two recursive Kiroku
  edges. No new Kioku SQL, historical checksum changes, or new ledger fixup.

## 0.8.0.2 — 2026-10-06

### Fixed

- Share the stable per-user temporary root owned by `mori://shinzui/keiro/packages/keiro-test-support` across bare and migrated test fixtures so later starts can reclaim abandoned PostgreSQL clusters across shell sessions.

## 0.8.0.1 — 2026-10-05

### Changed

- Admit effectful 2.7 alongside the existing supported range: `effectful <2.8` and
  `effectful-core >=2.5 && <2.7 || >=2.7.1.1 && <2.8`. Exclude the
  effectful-core 2.7.0.0–2.7.1.0 performance regression. Bounds only; no source changed.
- No upgrade blueprint edge is required: existing consumers need no source, fixture or database changes. The composed migration plan remains at 57 entries.

## 0.8.0.0 — 2026-09-26

### Breaking Changes

- **Keiro cohort:** all direct Keiro packages now require `^>=0.19.0.0`, which moves the upstream
  cohort to `kiroku-store ^>=0.9.0.1`, `kiroku-store-migrations ^>=0.6.0.0`,
  `shibuya-core ^>=0.10.0.0`, `shibuya-kiroku-adapter ^>=0.5.1.5`, `keiki ^>=0.9.1.0`, and the
  `pg-migrate` 1.2 family. The floor is `kiroku-store` 0.9.0.1 because 0.9.0.0 retains heap in
  idle publishers. The optional PGMQ solve moves to Keiro PGMQ 0.19, `pgmq-migration >=0.6.1.1`,
  and `shibuya-pgmq-adapter ^>=0.16.1.0`.
- **Kiroku `0012` cutover:** the composed migration plan grows from 56 to **57** entries (Kiroku
  12, Keiro 32, Kioku 13) through Kiroku's appended `kiroku/0012`. It adds a `category` column to
  `$all` junction rows of `kiroku.stream_events`, backfills it, adds the check constraint
  `ck_stream_events_all_category`, and indexes category reads. A database that holds data must
  apply it with every Kiroku 0.8 writer stopped, then start the 0.9 code; a 0.8 writer that keeps
  appending after `0012` fails with `23514`. Fresh databases need no special action.
- **Package cohort:** all five Kioku packages move together to 0.8.0.0 and require one another at
  `^>=0.8.0.0`.

### Changed

- No Kioku source or public API changes. Kioku adds no migration, alters no released payload, and
  requires **no Kioku ledger fixup**.
- The `0.7.0.0 -> 0.8.0.0` `kioku-upgrade` blueprint edge entails `keiro-upgrade`
  `0.17.0.0 -> 0.18.0.0` and `0.18.0.0 -> 0.19.0.0`, the latter entailing `kiroku-upgrade`
  `0.8.0.2 -> 0.9.0.0`.

## 0.7.0.0 — 2026-09-18

### Breaking Changes

- **Keiro cohort:** all direct Keiro packages now require `^>=0.17.0.0`. This excludes the 0.16
  cohort and adopts Keiro's truthful read-model freshness and typed projection-catalog APIs. A
  downstream package that also names Keiro must move its complete Keiro cohort in lockstep; the
  optional PGMQ solve moves to Keiro PGMQ 0.17, PGMQ 0.6, and
  `shibuya-pgmq-adapter ^>=0.16.0.0`.
- **Package cohort:** all five Kioku packages move together to 0.7.0.0 and require one another at
  `^>=0.7.0.0`. The conservative PVP bump reflects the exposed Keiro types and the new catalog
  contract even though existing command names and Kioku migration identities are unchanged.

### Added

- **kioku-core:** `Kioku.ProjectionCatalog`, one validated declaration of two event sources,
  three application-owned projection targets, two rebuild groups, two projection owners, and
  nineteen query-model bindings. Startup validates and registers it before user effects run.
- **kioku-core:** public `ReadModelBlueprint` values beside all nineteen existing read-model
  values, so registration, querying, catalog inventory, and migration reconciliation share one
  identity source.
- **kioku-cli:** tested 100-column help, semantic option groups, and built-in bash, zsh, and fish
  completion generation.
- An evidence-backed [Keiro 0.17 conformance matrix](docs/architecture/keiro-017-pattern-conformance.md)
  and the `0.6.0.0 -> 0.7.0.0` `kioku-upgrade` blueprint edge.

### Changed

- Every read-model query now uses `runQueryWithFreshness Immediate`; no Kioku source or test uses
  Keiro's deprecated `ConsistencyMode`, `StrongScope`, direct `ReadModel` fields, or
  `runQueryWith` compatibility API.
- The migration suite now freezes all thirteen native SQL payloads separately from the ten-entry
  Codd source evidence, lints future migration ownership, delegates framework setup to
  `keiro-test-support`, and proves fresh/Codd-upgrade schema convergence.
- All five packages declare the GHC 9.12/GHC 2024 and shared warning baselines, with repository
  convention checks wired into pre-commit and Nix.
- The composed migration plan remains **56** entries: Kiroku 11, Keiro 32, Kioku 13. Keiro 0.17
  and Kioku 0.7 append no migration, alter no released payload, and require **no ledger fixup**.

## 0.6.0.0 — 2026-09-08

### Breaking Changes

- **kioku-core:** AI execution is now host-owned and explicit. `DistillRuntime` hides its
  constructor and record fields, `newDistillRuntime` is removed, and a runtime is built from an
  `AIRuntime` the host supplies — no implicit provider, model, or credential activation. `recall`
  and `Kioku.Distill.L1.recallCandidates` take an `AIRuntime` where they took an `EmbeddingModel`
  (the previous shapes survive as `recallWithEmbeddingAdapter` and
  `recallCandidatesWithEmbeddingAdapter`), `resolveEmbeddingConfig` becomes
  `AIRuntime -> AIFeature -> Either AIExecutionError EmbeddingModel`, and the embedding worker's
  `mkEmbeddingWorkerEnv`, `runEmbeddingWorkerHost`, and `embeddingWorkerProcessor` change
  signature. Distillation errors consolidate onto `L1ExecutionFailed`, `L2ExecutionFailed`, and
  `L3ExecutionFailed`, and `RecallError` gains `RecallAIUnavailable`.
- **kioku-core, kioku-cli:** the `KIOKU_EMBEDDING_BASE_URL`, `KIOKU_EMBEDDING_MODEL`,
  `KIOKU_EMBEDDING_DIMENSIONS`, `KIOKU_EMBEDDING_API_KEY`, and `OPENAI_API_KEY` environment
  variables no longer configure or enable AI. Configuration comes from an explicit file selected by
  `--ai-config FILE` or `KIOKU_AI_CONFIG`; absent configuration means AI is disabled.
- **kioku-migrations, kioku-migrate:** `keiro-migrations` moves to `^>=0.16.0.0`, whose appended
  `keiro/0032` adds timer resume claims and leases. The composed plan grows from 55 to **56**
  migrations: Kiroku 11, Keiro 32, Kioku 13. Projects asserting on the plan's length must update
  the count. No Kioku migration payload changed, so **no ledger fixup is required**.

### Added

- **kioku-core:** `Kioku.AI.Config`, `Kioku.AI.File`, `Kioku.AI.Interactive`, and
  `Kioku.AI.Runtime` — per-feature AI configuration, an explicit versioned file boundary, and
  validated interactive signature execution, so every AI-touching entry point honors one host
  execution policy.
- **kioku-core:** `Kioku.Distill.Timer.Deferred` — authorized paginated discovery and foreground
  resume of the original parked timer, with lease renewal, fenced finalization, and bounded
  explicit retry of re-parked work.
- **kioku-core:** embedding-model compatibility checks that refuse semantic recall, candidate
  search, and backfill when a memory space's stored model differs from the configured one.
- **kioku-cli:** `kioku worker deferred list` and
  `kioku worker deferred resume TIMER_ID --ai-config FILE`, plus the `--ai-config` option and
  `Kioku.Cli.AIConfig`.

### Changed

- **Baikai and Shikumi cohorts:** `baikai`, `baikai-claude`, and the newly required
  `baikai-openai` at `^>=0.7.0.0`, `baikai-effectful ^>=0.4.0.1`, `shikumi ^>=0.4.0.0`, and
  `shikumi-trace ^>=0.3.0.0`. API configuration now supports the explicitly selected
  `openai-responses` transport.
- **Keiro cohort:** `keiro`, `keiro-core`, and `keiro-migrations` at `^>=0.16.0.0`.
- **kioku-api:** version bump only; its source and API are unchanged.
- Documentation: added the `docs/capabilities` OKF bundle recording 19 capabilities across the
  released surface, an ADR for host-owned AI execution, and an automation that records a registry
  release fact from each `kioku` tag.

## 0.5.2.0 — 2026-08-31

### Changed

- **Keiro cohort:** moved `keiro`, `keiro-core`, and `keiro-migrations` to `^>=0.15.0.0`, and
  aligned the forward-looking `keiro-pgmq` constraint with the same lockstep release. Keiro
  0.15.0.0's only breaking change is in `keiro-dsl`, which Kioku does not depend on; the three
  packages Kioku consumes are republished at the shared version with no source change. No other
  cohort member moves — `keiki`, `keiki-codec-json`, `kiroku-store`, `kiroku-store-migrations`,
  `shibuya-core`, `shibuya-kiroku-adapter`, and `pg-migrate` keep their existing bounds — and the
  composed migration plan stays at 55 migrations (Kiroku 11, Keiro 31, Kioku 13). This is a
  bounds-only change: no Kioku source changed and nothing any package exports moved.

## 0.5.1.0 — 2026-08-29

### Changed

- **kioku-core:** upgraded to the Baikai 0.6 cohort: `baikai ^>=0.6.0.0`,
  `baikai-claude ^>=0.6.0.0`, `baikai-effectful ^>=0.4.0.0`, `shikumi
  ^>=0.3.0.3`, and `shikumi-trace ^>=0.2.0.3`. `toEmbeddingModel` now starts
  from Baikai's exported `emptyEmbeddingModel`, because Baikai 0.6 hides the
  evolvable `EmbeddingModel` constructor. The project selects
  `http-client-tls ^>=0.4.0`, whose removal of a direct `crypton` dependency
  lets the cohort coexist with Kioku's `crypton ^>=1.1.4` requirement.

## 0.5.0.0 — 2026-08-22

### Breaking Changes

- **kioku-core:** `parseMemoryEvent` and `parseSessionEvent` retain their public types but no
  longer accept Rei's retired `agent_memory_*`, `agent_session_*`, or
  `interactive_session_recorded` values. Native Kioku compatibility is unchanged: pre-partition
  events and `SessionResumed` payloads written before `force` still decode. Foreign migration
  codecs now belong to their consumers, and this narrowing ships on the 0.5.0.0 line.
- **kioku-migrations:** corrected the exact payload of
  `0011-kioku-memory-space-partition.sql` so it restores the host's configured `search_path`
  before committing. Its SHA-256 changes from
  `eee9cd252b32b563c50f8457596347fff1b2e4d3ea4dafe5b45043e991624192` to
  `6c83d3f01f784d0d9395953d5bb1763b8eea6cd9439073df42f79775a85197a9`. A database that
  already applied `0011` under Kioku 0.4.0.0 or 0.4.1.0 must run
  `kioku-migrations/ledger-fixups/2026-08-19-rebaseline-0011-checksum.sql` before the corrected
  `up` or `verify`; a database where `0011` is pending needs no special action. The next Kioku
  release must use the 0.5.0.0 series.
- **Keiro cohort:** upgraded `keiro`, `keiro-core`, and `keiro-migrations` to `^>=0.14.0.0`, and
  aligned the optional `keiro-pgmq` constraint with the same lockstep release. Keiro's exported
  outbox types gain the terminal rejected outcome and audit fields; Kioku neither exhaustively
  matches nor directly constructs the affected types, so its source and exported API are
  unchanged. Migration `keiro/0031` adds the corresponding audit fields and indexes, bringing the
  composed plan to 55 migrations: Kiroku 11, Keiro 31, and Kioku 13.

### Fixed

- Kioku's migration component no longer leaves pg-migrate's reused connection pinned to
  `kiroku, pg_catalog`, so a later host migration can resolve its own unqualified tables against
  the configured database or role default in the same run.

## 0.4.1.0 — 2026-08-18

A cohort release. `kioku-core` moves onto Baikai 0.5; no Kioku source changed, and nothing any
package exports moved. The other four packages are version bumps only, carried along by the shared
version.

### Changed

- **kioku-core:** moved onto Baikai 0.5 — `baikai ^>=0.5.0.0`, `baikai-claude ^>=0.5.0.0`,
  `baikai-effectful ^>=0.3.0.3`, and with them `shikumi ^>=0.3.0.2` and
  `shikumi-trace ^>=0.2.0.2`, the patches that carry the Baikai 0.5 bounds.
  `baikai-effectful` has no 0.5 release and never had a 0.4 one; 0.3.0.3 is the
  patch that widened its own `baikai` bound, so its version lags the rest of the
  cohort by design. This is a bounds-only change: no Kioku source changed.

  None of Baikai 0.5's breaking changes reach Kioku. Kioku touches only
  `Baikai.Auth`, `Baikai.Embedding`, `Baikai.Model`, `Baikai.Models.Generated`,
  `Baikai.Provider.Claude.Api`, and `Baikai.Provider.Registry`, none of which
  changed. `Response` gained an `evidence` field, but Kioku only ever builds one
  in tests through the exported empty value rather than the record constructor,
  so the new field defaults in. Kioku implements no provider, so the
  `doneTerminal`/`errorTerminal` signature change is unreachable; it decodes no
  `TraceEvent`, so the hand-written `FromJSON` is not a concern; and it stores no
  Baikai call identifier, so `newCallId`'s widening from 16 to 32 characters
  crosses no schema.

- Repository tooling only, shipping in no package: the release skill now drives
  `process-compose` over a unix socket, a `just` target upgrades the Baikai cohort
  automatically at release time, and the skill records that `cabal-fmt` strips the version
  bound off a same-package sublibrary self-dep, so `kioku-migrations-test`'s dependency on
  `kioku-migrations:test-support` stays deliberately bare.

## 0.4.0.0 — 2026-08-17

Two changes ship together, and a consumer upgrading from 0.2.0.0 or 0.3.0.0 meets both at once.

**Memory spaces and principals become mandatory across the command and query API.** Every command
names the memory space it writes into and the principal responsible for the write; every read takes
the space it reads from. A single-tenant deployment keeps all of its data — it lands in one explicit
space named `kioku_legacy` — but it does not keep compiling: this is a type-level change at every
call site. The full rollout, including what to pass at each one, is in
[docs/user/upgrading-to-memory-spaces.md](docs/user/upgrading-to-memory-spaces.md).

**Kioku's projections move into a schema of their own.** Kioku keeps sharing the host application's
Kiroku event store — that sharing is the integration boundary and it is unchanged — but the seven
relations Kioku alone reads and writes leave `kiroku` for a dedicated `kioku` schema, dropping the
now-redundant name prefix: `kiroku.kioku_memories` becomes `kioku.memories`, and likewise for
`sessions`, `turns`, `l1_watermarks`, `consolidation_decisions`, `scenes`, and `personas`. The
full rollout is in [docs/user/upgrading-to-the-kioku-schema.md](docs/user/upgrading-to-the-kioku-schema.md);
the reasoning is in [ADR-10](docs/adr/projections-live-in-the-kioku-schema.md).

Migration order matters: `0011` backfills the partition, `0012` relocates the schema, and they
apply in that order in one planned outage. `kioku-core`'s own changelog carries the full
API-by-API detail.

### Breaking Changes

- **kioku-core:** Memory spaces and principals are mandatory. Every session and memory command
  record grew a required `memorySpaceId` and `actorPrincipal`; `StartSessionData` and
  `RecordMemoryData` also grew `ownerPrincipal`. Every read grew a leading `MemorySpaceId`
  argument — `Session.getById`, `Session.getByScope`, `Session.getTurns`,
  `Session.getDelegationChildren`, `Memory.getRowsBySession`, and `Recall.getActiveByScope`.
  A consumer gets a type error at every call site rather than a silent behavior change, which is
  the intended direction. What to pass is a decision, not a mechanical substitution: a host with
  no principal directory records `LegacyPrincipal`, and one with a directory records a
  `KnownPrincipal`. Minting a `KnownPrincipal` from a free-text agent name fabricates the
  directory vouching that
  [ADR-5](docs/adr/historical-attribution-is-marked-never-invented.md) exists to prevent.
  `Kioku.Api.Access` is the module to read first; see also
  [docs/user/upgrading-to-memory-spaces.md](docs/user/upgrading-to-memory-spaces.md) and
  [ADR-1](docs/adr/kioku-owns-memory-not-identity.md).
- **kioku-core:** `Recall.recall` changed shape entirely. It takes a `MemoryAccessContext` and a
  new `RecallQuery` instead of a `RecallRequest`, and returns `Either RecallError [RecallHit]`
  where it previously returned the list. The space comes from the context and nothing in the query
  can widen it. `legacyRecall` is a deprecated wrapper preserving the old request shape for one
  release.
- **kioku-migrations:** New migration `0011-kioku-memory-space-partition.sql`, which adds a
  non-null `memory_space_id` to every read-model table and backfills it to `kioku_legacy`. It
  applies **before** `0012`. Nothing moves between spaces and nothing is deleted.
- **kioku-migrations:** New migration `0012-relocate-projections-to-kioku-schema.sql`. The move is
  metadata only — `ALTER TABLE ... SET SCHEMA` plus `... RENAME TO` keep every table's OID, rows,
  indexes, constraints, owner, and grants, and index and constraint names are left alone. It
  accepts exactly two catalog states and raises transactionally on any other, so a partial upgrade
  or a name collision changes nothing. The composed plan is now 53 migrations (kiroku 11, keiro 30,
  kioku 12).
- **kioku-core:** Every statement names its relation explicitly through the new internal
  `Kioku.Database.Schema` instead of resolving it through `search_path`. Read-model identities
  advance to memory v3, session v5, and turn v3 so a binary on the wrong side of the migration
  fails closed with `ReadModelStaleSchema` rather than querying relations that have moved.
- **Operational:** This is a migration-first upgrade with a short planned outage. Stop writers,
  back up, migrate, grant `USAGE ON SCHEMA kioku` if the runtime role is not the schema owner,
  reconcile the read-model registry (`kioku-migrate up` does it; library embedders must call
  `Kioku.ReadModel.reconcileReadModelRegistry` themselves), then start the new binary. There are
  no compatibility views, and restarting the old binary is not a rollback.

### Changed

- The `vector` extension is deliberately not moved: it is a database-wide object the host may
  share. pgvector capability detection probes `kioku.memories`, while the `vector` type itself
  still resolves against the connection's search path.
- **Cohort:** moved onto Keiro 0.13, Kiroku 0.8, and Shibuya 0.9 —
  `keiro`/`keiro-core` `^>=0.13.0.0`, `keiro-migrations ^>=0.13.0.0`, `kiroku-store ^>=0.8.0.0`,
  `kiroku-store-migrations ^>=0.4.0.0`, `shibuya-core ^>=0.9.0.0`, and
  `shibuya-kiroku-adapter ^>=0.5.1.1`. Kioku uses none of the surfaces Keiro 0.12 or 0.13 broke —
  it has no workflows and no `keiro-dsl` dependency, it registers no custom or mock `Store`
  interpreter that Kiroku's new effect constructors would make partial, and it only constructs
  `DeadLetterReason` rather than matching on it, so Shibuya 0.9's `ApplicationFailure` arm does not
  reach it. One classifier did have to change; see below.

### Fixed

- **kioku-core:** `Kioku.Worker.Failure.isTransientStoreError` was missing two `StoreError`
  constructors, and classified one of them wrongly by omission. `TransientTransactionFailure`
  (new in `kiroku-store` 0.8.0.0, carrying PostgreSQL's class-40 rollback codes `40001` and
  `40P01`) is now **transient**: Kiroku documents it as retryable — the transaction rolled back
  completely and nothing was committed — and until 0.8.0.0 those codes arrived as
  `UnexpectedServerError`, which this function called permanent, so a serialization failure or
  deadlock halted the embedding worker on a conflict it should have retried.
  `HistoryRetentionActive` (new in `kiroku-store` 0.7.0.0) is **not** transient: it is an
  operator-policy refusal that fails identically until the lease is released, and Kioku's workers
  never hard-delete, so it is unreachable today.

  The function deliberately carries no wildcard so that a new upstream constructor forces a
  classification decision. That only worked as a warning, and `HistoryRetentionActive` slipped
  through a whole release cycle unnoticed, leaving a partial function that would have raised a
  pattern-match failure at runtime. `kioku-core`, `kioku-api`, and `kioku-cli` therefore now build
  with `-Werror=incomplete-patterns`, which they already do cleanly.

### Deprecated

- Keiro deprecates `Keiro.ReadModel.runQueryWith`, the `Eventual` constructor of
  `ConsistencyMode`, and the `defaultConsistency` record field, in favour of
  `runQueryWithFreshness` and `QueryFreshness`/`Immediate`. Their 0.12 notices said "removed in
  0.13"; 0.13 kept them as compatibility surface, so the removal release is still ahead. Kioku
  calls the old surface at 25 sites across `Kioku.Recall`, `Kioku.Memory`, and `Kioku.Session`,
  plus 28 `defaultConsistency = Eventual` read-model fields — 135 deprecation warnings in all.
  This still builds, and still must be migrated before Keiro drops the surface.

## 0.3.0.0 — 2026-08-05

Kioku moves onto the Keiki 0.9 / Keiro 0.11 cohort. This is a bounds-only release: no Kioku source
file changed, no migration was added, and no event payload or snapshot is affected. It is a major
bump because `kioku-core` forces its consumers onto Keiki 0.9's sealed constructor API, and no
version of `kioku-core` spans the 0.4 and 0.9 cohorts.

### Breaking Changes

- **kioku-core:** Moved to `keiki ^>=0.9.0.0`, `keiro ^>=0.11.0.0`, `keiro-core ^>=0.11.0.0`. A
  consumer now links Keiki 0.9's sealed `InCtor` / `WireCtor` construction — manual behavior needs
  `unavailableInCtor` / `unavailableWireCtor`, trusted evidence needs Keiki's Generic or TH
  producers, and `mkWireCtor` / `mkWireCtor0` / `mkInCtor` / `mkInCtor0` are deprecated. Kioku's
  own aggregates already used the trusted TH path.
- **kioku-core:** Keiki 0.9's rewritten inversion-ambiguity analysis can change the warning set
  from `validateEventStream` / `mkEventStream`. Kioku's two streams still assemble clean, but
  `mkEventStreamOrThrow` fails at runtime rather than compile time, so a consumer with its own
  streams should exercise its startup path.
- **kioku-migrations / kioku-migrate:** `keiro-migrations ^>=0.11.0.0`. The bound is breaking; the
  plan is unchanged. Keiro ships the same 20 SQL files at 0.4.0.1 and 0.11.0.0, so the plan still
  carries 38 forward migrations and an existing database has nothing to apply.
- **kioku-api / kioku-cli:** No API change; released in lockstep under the shared version.

### Changed

- Existing snapshots stay valid. Keiki's `Keiki.Shape` only gained a `CanonicalTypeName Natural`
  instance and no Kioku register slot uses `Natural`, so the shape hashes are unchanged.
- The `keiki-codec-json` wire format is unchanged across 0.4 → 0.9.
- The rest of the cohort holds its existing bounds: `kiroku-store`, `kiroku-store-migrations`,
  `shibuya-core`, `shibuya-kiroku-adapter`, `baikai`, `baikai-claude`, `baikai-effectful`,
  `shikumi`, `shikumi-trace`, `pg-migrate`.

## 0.2.0.0 — 2026-07-30

Kioku moves onto the released July 2026 cohort. Before this release there was no combination of
published packages that paired Kioku with the current Keiro and Keiki: `kioku-core-0.1.0.0`
declared `keiki ^>=0.2` and `keiro ^>=0.3`, while `keiro-0.4.0.1` requires `keiki >=0.4 && <0.5`.
A downstream project that wanted both had to pass `--allow-newer` or pin raw Git commits. It no
longer does.

### Breaking Changes

- **kioku-core:** Moved to `keiki ^>=0.4.0.0`, `keiro ^>=0.4.0.1`, `keiro-core ^>=0.4.0.1`. Kioku
  no longer builds against Keiki 0.2 or Keiro 0.3. Keiro 0.4's stricter validated event-stream
  assembly applies at startup, and a consumer linking `kioku-core` links Keiro 0.4's snapshot and
  timer API changes.
- **kioku-core:** Moved to the Baikai 0.4 / Shikumi cohort — `baikai ^>=0.4.1.0`,
  `baikai-claude ^>=0.4.0.1`, `baikai-effectful ^>=0.3.0.2`, `shikumi ^>=0.3.0.1`,
  `shikumi-trace ^>=0.2.0.1`.
- **kioku-migrations / kioku-migrate:** `keiro-migrations ^>=0.4.0.1` brings two additive Keiro
  migrations into the plan — `0019-keiro-snapshots-state-shape-hash.sql` and
  `0020-keiro-workflow-children-failure-reason.sql`. An existing database picks up exactly those
  two on the next `kioku-migrate up`.

### Deprecated

- The one-time codd import bridge — `Kioku.Migrations.History.Codd`, the `kioku-migrate import`
  subcommand, and `kioku-migrations/codd-upgrade/` — is deprecated and scheduled for removal once
  the last codd-era downstream database has crossed over.

### Changed

- No Kioku source change was required by the upgrade. The connection-settings path through
  `Kioku.App.AppEnv.connectionSettings` is unchanged.
- Added `Kioku.CodecCompatSpec`, which decodes literal pre-upgrade event payloads under the new
  cohort so a codec regression cannot pass unnoticed.

## 0.1.0.0 — 2026-07-14

### Added

- **kioku-api:** Introduced host-agnostic memory scopes, TypeID-backed memory and session
  identifiers, shared memory wire types, and a common prelude.
- **kioku-core:** Added event-sourced memory and session aggregates with delegation, awaiting and
  resume state, scoped reads, idempotent commands, and durable read models.
- **kioku-core:** Added hybrid full-text and pgvector recall, embedding workers, and L1 memory, L2
  scene, and L3 persona distillation with timer-driven processing.
- **kioku-cli:** Added commands for demonstrations, recall, distillation, scenes, personas, memory
  backfills, timers, and continuously supervised workers.
- **kioku-migrations:** Added the manifest-ordered Kioku migration component, Codd-history import,
  schema repair and hardening migrations, and ephemeral PostgreSQL test support.
- **kioku-migrate:** Added the migration administration executable, including planning, applying,
  verifying, repairing, Codd-history import, and read-model registry reconciliation.

### Fixed

- Prevented filtered approximate-nearest-neighbor searches from starving the vector recall channel
  and ordered vector candidates by distance alone.
- Made distillation identities deterministic and collision-safe, validated LLM outputs, propagated
  forgotten memories, and regenerated scenes when memory confidence changes.
- Enforced session lineage and resume invariants, cycle-safe traversal, and honest idempotency
  conflicts for session and memory writes.
- Hardened migration discovery, embedding schema repair, read-model registration, and migration
  manifest freshness checks.

### Changed

- Adopted Keiki 0.2, Keiro 0.3, Kiroku Store 0.3, PGMQ 0.4, and pg-migrate 1.1 from Hackage.
- Demo commands now require explicit `--yes-write-events` consent and write only to the isolated
  `kioku_demo` scope.
- Operator-supplied identifiers use strict prefix validation; explicitly named lenient parsing is
  retained only for legacy events, LLM responses, and timer correlations.
