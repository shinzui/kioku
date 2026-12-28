# Upgrading Kioku 0.15 to 0.16

Build hosts, CLI and workers against the five Kioku 0.16.0.0 packages together.
The runtime uses mori://shinzui/keiro/packages/keiro 0.29.0.0,
mori://shinzui/keiki/packages/keiki 0.10.0.0,
mori://shinzui/baikai/packages/baikai 0.12.0.0 and
mori://shinzui/shikumi/packages/shikumi 0.6.0.0. Kiroku Store, its migrations
and the Shibuya adapters are unchanged.

## Before upgrading

- **Start Kioku 0.15 against the database once**, or run its `kioku-migrate up`.
  Either registers the projection catalog. Keiro 0.28 and later refuse read-model
  rows still bound to a `$legacy-read-model:` group, which older releases rebound
  at startup. This query must return no rows:

  ```sql
  SELECT name, rebuild_group_id FROM keiro.keiro_read_models
  WHERE rebuild_group_id LIKE '$legacy-read-model:%';
  ```

- **If the host runs its own Keiro workflows, outbox or read models**, follow the
  preflight in the `keiro-upgrade` 0.27.0.0-to-0.28.0.0 edge of mori://shinzui/keiro
  (project-relative `blueprints/keiro-upgrade/migrations/0.27.0.0-to-0.28.0.0.md`;
  artifact-level URI pending). Kioku itself uses only Keiro timers and the
  read-model registry.

## Database cutover

1. Restore a recent backup into a disposable clone. A complete Kioku 0.14 or 0.15
   database has 65 applied migrations and four pending, `keiro/0034` to `keiro/0037`.
   Hosts with additional components should use their composed runner and include
   their own migrations in the totals.
2. Stop every process that enqueues or publishes outbox rows or runs workflows.
   The migrations take exclusive locks on `keiro.keiro_outbox` and
   `keiro.keiro_workflows`, and 0034 and 0036 rewrite those tables. Each waits at
   most five seconds for its lock, then fails with `55P03` and changes nothing;
   find the open transaction and run `up` again.
3. Run `kioku-migrate up`:
   - `0034` orders the outbox by an enqueue sequence.
   - `0035` allows one live workflow identity per journal stream. It suspends active
     workflows that already share a stream.
   - `0036` adds workflow incarnations and cancellation receipts.
   - `0037` records exact awakeable suspensions.
4. Run `kioku-migrate verify` and `kioku-migrate status`. Expect 69 applied entries
   (17 Kiroku, 37 Keiro, 15 Kioku) and zero pending or unknown entries. A second `up`
   must apply zero migrations.
5. Quiesce the deployment, take the final backup, and repeat with the normal runner
   before starting upgraded workers. Do not mix old and new Keiro processes.

Kioku's own SQL, projections and catalog fingerprints do not change, so no catalog
adoption or ledger fixup is needed. For earlier baselines, first follow the
[Kioku 0.14 runbook](upgrading-to-keiro-0-26.md).

## Source changes

`Kioku.ReadModel.reconcileReadModelRegistry` now returns
`Either ReconcileError [(ReadModelSchema, ReconcileOutcome)]`. Keiro removed the
functions that wrote registry rows directly, so repairs go through its catalog
lifecycle. Handle a `Left` as a failed upgrade; nothing was written. It refuses to
accept a changed catalog fingerprint, to remove a registration Kioku does not own,
or to touch a group that is rebuilding. A repair no longer sets a rebuilding or
abandoned row back to live.

## AI execution

- `temperature` in an API `options` block has no effect on Claude models: Baikai now
  uses an Anthropic API version that rejects sampling parameters, and drops them.
- `claude-sonnet-4-5` is retired by Anthropic. Select a current model.
- Hosts that call Baikai directly should follow its 0.11.0.0-to-0.12.0.0 edge.
