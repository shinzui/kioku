{-# LANGUAGE MultiWayIf #-}

-- | The schema identities of every Kioku read model registered in the
-- @keiro_read_models@ registry.
--
-- Kioku evolves its projections with /additive/ migrations: new columns are
-- added and backfill with sensible defaults, so existing rows remain correct
-- for the newer read-model version without a full offline rebuild. When such a
-- migration ships, the code-declared 'Keiro.ReadModel.version' /
-- 'Keiro.ReadModel.shapeHash' advance, but any pre-existing
-- @keiro_read_models@ row stays pinned at the old identity —
-- catalog registration refuses a row that disagrees, it never bumps one. Every
-- subsequent query then fails closed with
-- 'Keiro.ReadModel.ReadModelStaleSchema'.
--
-- 'reconcileReadModelRegistry' repairs those rows to the identity the compiled
-- code expects. 'kiokuReadModelSchemas' is derived from the same validated
-- projection catalog that registers and supplies the queries, so the migration
-- reconciler cannot drift into a second runtime inventory. The @kioku-migrate@ executable runs
-- it immediately after applying migrations, which is why a read-model version
-- bump needs no hand-written registry SQL. A host that applies migrations as a
-- library (by running @Kioku.Migrations.kiokuMigrationPlan@ through pg-migrate)
-- must call it itself; see @docs\/user\/library-api.md@.
--
-- Because Kioku guarantees its read-model migrations leave the table data correct
-- for the current version, advancing the registry guard is safe here without a
-- rebuild. A consumer that introduces a /non-additive/ reshape must instead
-- rewrite the projected data in its migration before reconciling.
module Kioku.ReadModel
  ( ReadModelSchema (..),
    kiokuReadModelSchemas,
    registerKiokuReadModels,
    ReconcileOutcome (..),
    ReconcileError (..),
    reconcileReadModelRegistry,
  )
where

import Data.List.NonEmpty qualified as NonEmpty
import Data.Set qualified as Set
import Effectful (Eff, (:>))
import Keiro.Projection.Catalog (CatalogRegistration (..), RebuildGroupId, catalogRegistrations, rebuildGroupIdText)
import Keiro.ReadModel.Rebuild
  ( CatalogAdoptionError,
    CatalogAdoptionPlan (..),
    CatalogRegistrationError,
    GroupAdoptionClass (..),
    GroupRebuildMetadata,
    OrphanedRegistration (..),
    adoptCatalogGroups,
    previewCatalogAdoption,
    registerProjectionCatalog,
  )
import Keiro.ReadModel.Schema qualified as Schema
import Kioku.Prelude
import Kioku.ProjectionCatalog (kiokuProjectionCatalog)
import Kiroku.Store.Effect (Store)

-- | The registry identity of a read model: its logical name plus the schema
-- 'version' and 'shapeHash' the current code expects.
data ReadModelSchema = ReadModelSchema
  { readModelName :: !Text,
    readModelVersion :: !Int,
    readModelShapeHash :: !Text
  }
  deriving stock (Eq, Show)

schemaOf :: CatalogRegistration -> ReadModelSchema
schemaOf registration =
  ReadModelSchema registration.registryName registration.version registration.shapeHash

-- | Every Kioku read model paired with the schema identity the current code
-- expects. Ordered session models first, then memory models.
kiokuReadModelSchemas :: [ReadModelSchema]
kiokuReadModelSchemas = schemaOf <$> catalogRegistrations kiokuProjectionCatalog

-- | Register Kioku's validated projection catalog at application startup.
--
-- This registers the query identities, rebuild groups, and persisted catalog
-- fingerprint in one idempotent handshake. A conflicting fingerprint or stale
-- query identity is returned as a typed registration error.
registerKiokuReadModels :: (Store :> es) => Eff es (Either CatalogRegistrationError [GroupRebuildMetadata])
registerKiokuReadModels = registerProjectionCatalog kiokuProjectionCatalog

-- | What reconciliation did to one read model's registry row.
data ReconcileOutcome
  = -- | No row existed; one was inserted at the current identity.
    Registered
  | -- | The row disagreed with the code and was bumped to the current identity.
    Reconciled
  | -- | The row already matched the code. Left untouched, status and all.
    AlreadyCurrent
  deriving stock (Eq, Show)

-- | Why reconciliation left the registry untouched.
data ReconcileError
  = -- | A rebuild group had never been registered, and registering the catalog
    -- was refused. Rows still bound to a retired @$legacy-read-model:@ group
    -- land here; start or migrate the database once with Kioku 0.15 first.
    ReconcileRegistrationFailed !CatalogRegistrationError
  | -- | These groups carry a different projection-catalog fingerprint.
    -- Accepting one is a reviewed operator decision: use
    -- 'previewCatalogAdoption' and 'adoptCatalogGroups' with the complete
    -- catalog of the host.
    ReconcileCatalogDrift ![RebuildGroupId]
  | -- | These registry rows belong to an affected group but to no Kioku read
    -- model. Repairing the group would delete them.
    ReconcileWouldRemoveRegistrations ![Text]
  | -- | Keiro refused the repair, for example because a rebuild is running.
    ReconcileAdoptionFailed !CatalogAdoptionError
  deriving stock (Eq, Show)

-- | Bring every row of keiro's @keiro_read_models@ registry up to the schema
-- identity the compiled code expects, and report what changed.
--
-- Idempotent: a second run reports 'AlreadyCurrent' for every model and writes
-- nothing. Repairs go through keiro's catalog lifecycle, limited to the rebuild
-- groups that hold a missing or disagreeing row. A repair keeps the row's
-- lifecycle status, and never accepts a changed catalog fingerprint or removes
-- another registration: those cases return a 'ReconcileError'.
reconcileReadModelRegistry ::
  (Store :> es) => Eff es (Either ReconcileError [(ReadModelSchema, ReconcileOutcome)])
reconcileReadModelRegistry = do
  inspected <- forM (catalogRegistrations kiokuProjectionCatalog) \registration -> do
    existing <- Schema.lookupReadModel registration.registryName
    pure (registration, outcomeFor registration existing)
  let affected =
        Set.fromList
          [registration.rebuildGroupId | (registration, outcome) <- inspected, outcome /= AlreadyCurrent]
      outcomes = [(schemaOf registration, outcome) | (registration, outcome) <- inspected]
  fmap (const outcomes) <$> maybe (pure (Right ())) (repairGroups affected) (NonEmpty.nonEmpty (Set.toList affected))
  where
    outcomeFor :: CatalogRegistration -> Maybe Schema.ReadModelMetadata -> ReconcileOutcome
    outcomeFor registration = \case
      Nothing -> Registered
      Just metadata
        | metadata.version == registration.version
            && metadata.shapeHash == registration.shapeHash
            && metadata.rebuildGroupId == rebuildGroupIdText registration.rebuildGroupId ->
            AlreadyCurrent
        | otherwise -> Reconciled

repairGroups ::
  (Store :> es) => Set.Set RebuildGroupId -> NonEmpty.NonEmpty RebuildGroupId -> Eff es (Either ReconcileError ())
repairGroups affected groups = do
  plan <- previewCatalogAdoption kiokuProjectionCatalog
  let states = [state | state@(groupId, _) <- plan.groupStates, groupId `Set.member` affected]
      unregistered = [groupId | (groupId, AdoptionNew) <- states]
      drifted = [groupId | (groupId, state) <- states, isDrift state]
      orphaned =
        [ orphan.registryName
        | orphan <- plan.orphanedRegistrations,
          orphan.boundGroupId `Set.member` affected
        ]
  if
    | not (null unregistered) ->
        bimap ReconcileRegistrationFailed (const ()) <$> registerProjectionCatalog kiokuProjectionCatalog
    | not (null drifted) -> pure (Left (ReconcileCatalogDrift drifted))
    | not (null orphaned) -> pure (Left (ReconcileWouldRemoveRegistrations orphaned))
    | otherwise ->
        bimap ReconcileAdoptionFailed (const ()) <$> adoptCatalogGroups kiokuProjectionCatalog groups
  where
    isDrift = \case
      AdoptionSliceChanged _ _ -> True
      AdoptionStaleFormat _ -> True
      AdoptionNew -> False
      AdoptionUnchanged -> False
