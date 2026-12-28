{-# LANGUAGE MultilineStrings #-}

-- | Tests for the migration machinery itself, as opposed to the schema it produces
-- (that lives in @kioku-core@'s @Kioku.SchemaSpec@).
--
-- The interesting property here is that kioku's registry-bump migration must keep
-- working across keiro's pending schema relocation, which moves @keiro_read_models@
-- out of the @kiroku@ schema into a dedicated @keiro@ one. Kioku cannot compile against
-- that keiro yet, so the layout test builds each physical layout by hand in a bare
-- database and runs the shipped migration bytes against it.
module Main where

import Control.Exception (bracket)
import Data.ByteString (ByteString)
import Data.ByteString qualified as ByteString
import Data.Char (isHexDigit, isSpace)
import Data.Foldable (toList)
import Data.Int (Int64)
import Data.List (sort)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (mapMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Text.IO qualified as Text.IO
import Database.PostgreSQL.Migrate
  ( Confirmation (Confirmed),
    EquivalentHistoryPolicy (AllowEquivalentHistory),
    HistoryImportOutcome (AlreadyImported, Imported),
    HistoryImportReport (..),
    HistoryImportResult (..),
    MigrationComponent,
    MigrationId,
    MigrationOutcome (AlreadyApplied, AppliedNow),
    MigrationPlan,
    MigrationReport (..),
    MigrationResult (..),
    VerificationIssue (..),
    VerificationReport (..),
    connectionProviderFromSettings,
    defaultImportOptions,
    defaultRunOptions,
    migrationComponentFromEmbeddedSql,
    migrationFingerprint,
    migrationId,
    migrationPlan,
    runMigrationPlan,
    validateHistoryMappingTargets,
    verifyMigrationPlan,
    withEquivalentHistory,
  )
import Database.PostgreSQL.Migrate.Embed (checkMigrationManifest)
import Database.PostgreSQL.Migrate.History.Codd (importCoddHistoryWithValidators)
import Database.PostgreSQL.Migrate.Internal (migrationChecksumBytes)
import Hasql.Connection qualified as Connection
import Hasql.Connection.Settings qualified as Settings
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Session (Session)
import Hasql.Session qualified as Session
import Hasql.Statement (Statement, preparable)
import Keiro.Migrations qualified as KeiroMigrations
import Kioku.Migrations (kiokuMigrationPlan, kiokuMigrations)
import Kioku.Migrations.History.Codd
  ( cohortCoddHistoryMappings,
    cohortCoddSourceConfig,
    cohortCoddStateValidators,
    kiokuCoddHistoryMappings,
    kiokuLegacyMigrationNames,
  )
import Kioku.Migrations.TestSupport (withBareDatabase, withKiokuMigratedDatabase)
import Kiroku.Store.Migrations qualified as KirokuMigrations
import Numeric (showHex)
import Test.Tasty (TestTree, defaultMain, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))

main :: IO ()
main = defaultMain tests

tests :: TestTree
tests =
  testGroup
    "kioku-migrations"
    [ testGroup
        "the registry bump finds keiro_read_models wherever the keiro cohort put it"
        [ testCase "kiroku schema (the pinned keiro bootstrap)" (assertRegistryBump "kiroku"),
          testCase "keiro schema (after keiro's relocation)" (assertRegistryBump "keiro"),
          testCase "public schema (long-lived dev databases)" (assertRegistryBump "public")
        ],
      testCase "the full migration chain applies to a fresh database" testFreshDatabase,
      testCase "0.10.0.0 upgrades with one recency index and unchanged rows" testRecencyUpgrade,
      testCase "the released previous cohort preserves data and checkpoints through the store and timer upgrades" testPreviousCohortUpgrade,
      testCase "the 62-entry Keiro 0.21 cohort adds Kiroku 0016/0017 and Keiro 0033-0037" testKeiro021Upgrade,
      testCase "the 63-entry Keiro 0.22 cohort adds Kiroku 0017 and Keiro 0033-0037" testKeiro022Upgrade,
      testCase "the 64-entry Keiro 0.24 cohort preserves a pending timer through 0033-0037" testKeiro024Upgrade,
      testCase "the 65-entry Keiro 0.26 cohort preserves timers, outbox order and workflows through 0034-0037" testKeiro026Upgrade,
      testCase "a changed previous checksum refuses before migration writes" testKeiro021ChecksumRefusal,
      testGroup
        "migration-session isolation"
        [testCase "restores the host search path before later components" testHostSearchPathRestored],
      testGroup
        "released checksum re-baseline"
        [ testCase "restores strict verification and is idempotent" testLedgerChecksumRebaseline,
          testCase "rejects a missing default ledger table" testLedgerFixupRequiresDefaultLedger
        ],
      testGroup
        "migration source integrity"
        [ testCase "the migration manifest is complete and valid" testManifestIntegrity,
          testCase "the Codd lock matches its ten native payloads" testMigrationLockIntegrity,
          testCase "all thirteen released native payload hashes are frozen" testFrozenNativeHashes,
          testCase "the frozen history is exempt and every future entry passes policy" testForwardMigrationPolicy,
          testCase "an unqualified future object reports its filename" testUnqualifiedFutureMigrationRejected,
          testCase "a future search-path mutation reports its filename" testFutureSearchPathMutationRejected
        ],
      testCase "the pinned Codd history maps 30 known plan targets" testHistoryMappings,
      testCase "the pre-cutover Codd cohort imports 30 rows and applies only the forward migrations" testCoddCohortImport,
      testCase "fresh and supported Codd-upgrade databases converge on the frozen Kioku schema" testSchemaConvergence,
      testGroup
        "the partition-aware full-text index"
        [ testCase "a normal database replaces the content-only GIN" testPartitionAwareFtsIndex,
          testCase "extension failure is handled before the fallback can be dropped" testPartitionAwareFtsFallbackOrdering,
          testCase "re-applying its body changes nothing" testPartitionAwareFtsIndexIdempotent
        ],
      testGroup
        "the memory-space partition migration"
        [ testCase "backfills every pre-partition row into the legacy space" testMemorySpaceBackfill,
          testCase "refuses to finish when a derived row disagrees with its session" testMemorySpaceDriftAborts,
          testCase "re-applying its body changes nothing" testMemorySpaceBackfillIdempotent
        ],
      testGroup
        "the projection schema relocation"
        [ testCase "a fresh database owns seven relations in kioku and none in kiroku" testRelocatedFreshLayout,
          testCase "a Kiroku-only ledger adopts Kioku without replaying Kiroku" testKirokuOnlyAdoption,
          testCase "a data-bearing upgrade keeps every row, OID, index, and grant" testRelocationPreservesTables,
          testCase "re-applying its body against the new layout changes nothing" testRelocationRerunIsNoOp,
          testGroup
            "a layout that is neither wholly old nor wholly new aborts and changes nothing"
            [ testCase "one table already moved" (assertRelocationAborts moveOneTableForward),
              testCase "one source table missing" (assertRelocationAborts dropOneSourceTable),
              testCase "a target name taken by a table" (assertRelocationAborts occupyTargetWithTable),
              testCase "a target name taken by a view" (assertRelocationAborts occupyTargetWithView)
            ]
        ]
    ]

-- * The manifest guard

testManifestIntegrity :: Assertion
testManifestIntegrity = do
  result <- checkMigrationManifest "migrations/manifest"
  case result of
    Left err -> assertFailure ("invalid migration manifest: " <> show err)
    Right _ -> pure ()

testMigrationLockIntegrity :: Assertion
testMigrationLockIntegrity = do
  entries <- checkedMigrationEntries
  lockText <- Text.IO.readFile "migrations.lock"
  locked <- either assertFailure pure (parseMigrationLock lockText)
  let expected =
        zip
          (toList kiokuLegacyMigrationNames)
          (checksumHex . snd <$> take 10 (toList entries))
  locked @?= expected

testFrozenNativeHashes :: Assertion
testFrozenNativeHashes = do
  entries <- checkedMigrationEntries
  let actual = [(filename, checksumHex bytes) | (filename, bytes) <- toList entries]
  take (length frozenNativeMigrationChecksums) actual @?= frozenNativeMigrationChecksums

testForwardMigrationPolicy :: Assertion
testForwardMigrationPolicy = do
  entries <- checkedMigrationEntries
  futureMigrationPolicyViolations (toList entries) @?= []

testUnqualifiedFutureMigrationRejected :: Assertion
testUnqualifiedFutureMigrationRejected =
  futureMigrationPolicyViolations
    [("0014-unqualified.sql", "CREATE TABLE memories (id bigint);")]
    @?= ["0014-unqualified.sql: application object is not schema-qualified: create table memories"]

testFutureSearchPathMutationRejected :: Assertion
testFutureSearchPathMutationRejected =
  futureMigrationPolicyViolations
    [("0014-search-path.sql", "SET LOCAL search_path TO kioku, pg_catalog;")]
    @?= ["0014-search-path.sql: migration mutates search_path"]

checkedMigrationEntries :: IO (NonEmpty (FilePath, ByteString))
checkedMigrationEntries =
  checkMigrationManifest "migrations/manifest"
    >>= either (assertFailure . ("invalid migration manifest: " <>) . show) pure

parseMigrationLock :: Text -> Either String [(FilePath, Text)]
parseMigrationLock contents = do
  entries <- traverse parseLine (zip [1 :: Int ..] (Text.lines contents))
  let filenames = fst <$> entries
  if length filenames == Set.size (Set.fromList filenames)
    then Right entries
    else Left "migrations.lock contains a duplicate filename"
  where
    parseLine (lineNumber, line) =
      case Text.words line of
        [digest, filename]
          | Text.length digest == 64 && Text.all isLowerHex digest ->
              Right (Text.unpack filename, digest)
        _ -> Left ("invalid migrations.lock entry on line " <> show lineNumber)
    isLowerHex char = isHexDigit char && not (char >= 'A' && char <= 'F')

checksumHex :: ByteString -> Text
checksumHex =
  Text.pack
    . concatMap (leftPad . (`showHex` ""))
    . ByteString.unpack
    . migrationChecksumBytes
    . migrationFingerprint
  where
    leftPad [digit] = ['0', digit]
    leftPad digits = digits

frozenNativeMigrationChecksums :: [(FilePath, Text)]
frozenNativeMigrationChecksums =
  [ ("0001-kioku-base.sql", "bfc4fc77978588405f0f697a4831ca12a4972ab8f0e5fe320561a7e34122fb94"),
    ("0002-kioku-memory-embeddings.sql", "11b42d976d146b61023e102b8633fce0df445ebe2ef4f2b9fedd51e8ad93e349"),
    ("0003-kioku-distillation.sql", "a4dcaf496976a1d206c8c5c903f3e18a768eca62bc32c09a01822e32d5aeebae"),
    ("0004-kioku-session-delegation-lineage.sql", "70ca30dc4737ef5048a9b241ad87ed0d71f0f0c32527f442e9a0ffbf2047f7ba"),
    ("0005-kioku-awaiting-session-state.sql", "d849d7d8a2581ce25475542828462534d56454ab620522251adec5bc95ab1792"),
    ("0006-kioku-session-readmodel-registry-bump.sql", "76c3e43144ee7d158a73088fe38edee771994a38d796cc7dadf6ebd83b122542"),
    ("0007-kioku-l1-watermarks.sql", "2f5bce34b92de0e306dbba7dc978ebb531e5f7f09edb18a0fcc758daa2319a45"),
    ("0008-kioku-schema-hardening.sql", "c6b734e2ba1aacf4736a6714ef218ed26c89cbfb7ce02552af46d220a0be42ae"),
    ("0009-kioku-embedding-schema-heal.sql", "26b42f4fc265fb214ff3ab6b312be893eb447223322ac4bdb09d4ee1a649ece8"),
    ("0010-kioku-scope-identity-recompute.sql", "c88ad236c4d6ad54e8ad6c4b51821f72772d58ff2d028d60d9e4d32a5c3cb125"),
    ("0011-kioku-memory-space-partition.sql", "6c83d3f01f784d0d9395953d5bb1763b8eea6cd9439073df42f79775a85197a9"),
    ("0012-relocate-projections-to-kioku-schema.sql", "5ad602b1379694d30241e09ad77d78858cbf8f8094d2e7bdb0fe7ba12dda88e6"),
    ("0013-partition-aware-fts-index.sql", "b73a9fef16c523ef50d4c9cb0cb550abe276c974b2937b798e8d2ea7497ffd4a")
  ]

futureMigrationPolicyViolations :: [(FilePath, ByteString)] -> [Text]
futureMigrationPolicyViolations entries =
  concatMap
    inspect
    [ (filename, Text.Encoding.decodeUtf8 bytes)
    | (filename, bytes) <- entries,
      filename `Set.notMember` frozenMigrationNames
    ]
  where
    inspect (filename, sql) =
      (prefix filename <$> searchPathViolations sql)
        <> (prefix filename <$> qualificationViolations sql)
    prefix filename rule = Text.pack filename <> ": " <> rule

frozenMigrationNames :: Set.Set FilePath
frozenMigrationNames = Set.fromList (fst <$> frozenNativeMigrationChecksums)

searchPathViolations :: Text -> [Text]
searchPathViolations sql =
  [ "migration mutates search_path"
  | any (`Text.isInfixOf` normalized) ["set search_path", "set local search_path", "set session search_path"]
      || "set schema" `Text.isInfixOf` normalized
      || "set_config('search_path'" `Text.isInfixOf` compact
  ]
  where
    normalized = normalizeSql sql
    compact = Text.filter (not . isSpace) normalized

qualificationViolations :: Text -> [Text]
qualificationViolations sql =
  publicViolation <> concatMap inspectStatement statements
  where
    normalized = normalizeSql sql
    statements = filter (not . Text.null) (Text.strip <$> Text.splitOn ";" normalized)
    publicViolation = ["application object uses the public schema" | "public." `Text.isInfixOf` normalized]

inspectStatement :: Text -> [Text]
inspectStatement statement =
  mapMaybe (unqualifiedObject statement) objectPrefixes
    <> maybeToList (unqualifiedIndexTarget statement)
    <> unqualifiedReferences statement
  where
    objectPrefixes =
      [ "create table ",
        "alter table ",
        "drop table ",
        "truncate table ",
        "create type ",
        "alter type ",
        "drop type ",
        "create function ",
        "create or replace function ",
        "alter function ",
        "drop function ",
        "create view ",
        "create materialized view ",
        "create sequence ",
        "alter sequence ",
        "drop sequence "
      ]

unqualifiedObject :: Text -> Text -> Maybe Text
unqualifiedObject statement prefix = do
  remainder <- Text.stripPrefix prefix statement
  let objectName = firstObjectName remainder
  if isQualifiedObject objectName
    then Nothing
    else Just ("application object is not schema-qualified: " <> Text.stripEnd prefix <> " " <> objectName)

unqualifiedIndexTarget :: Text -> Maybe Text
unqualifiedIndexTarget statement
  | "create index " `Text.isPrefixOf` statement || "create unique index " `Text.isPrefixOf` statement =
      case Text.breakOn " on " statement of
        (_, remainder)
          | Text.null remainder -> Just "CREATE INDEX has no ON target"
          | otherwise ->
              let target = firstObjectName (Text.drop 4 remainder)
               in if isQualifiedObject target
                    then Nothing
                    else Just ("index target is not schema-qualified: " <> target)
  | otherwise = Nothing

unqualifiedReferences :: Text -> [Text]
unqualifiedReferences statement = go (Text.words statement)
  where
    go ("references" : target : remaining) =
      ["foreign-key target is not schema-qualified: " <> cleanObjectName target | not (isQualifiedObject target)]
        <> go remaining
    go (_ : remaining) = go remaining
    go [] = []

firstObjectName :: Text -> Text
firstObjectName =
  cleanObjectName
    . headOrEmpty
    . dropWhile (`elem` ["if", "not", "exists", "only"])
    . Text.words

headOrEmpty :: [Text] -> Text
headOrEmpty (value : _) = value
headOrEmpty [] = ""

cleanObjectName :: Text -> Text
cleanObjectName = Text.takeWhile (\char -> char /= '(' && char /= ',')

isQualifiedObject :: Text -> Bool
isQualifiedObject objectName =
  not (Text.null objectName)
    && "." `Text.isInfixOf` objectName
    && not ("public." `Text.isPrefixOf` objectName)

normalizeSql :: Text -> Text
normalizeSql =
  Text.unwords
    . Text.words
    . Text.toLower
    . Text.unlines
    . fmap (fst . Text.breakOn "--")
    . Text.lines

maybeToList :: Maybe value -> [value]
maybeToList (Just value) = [value]
maybeToList Nothing = []

testHistoryMappings :: Assertion
testHistoryMappings = do
  plan <- either (fail . show) pure kiokuMigrationPlan
  length (toList kiokuCoddHistoryMappings) @?= 10
  length (toList cohortCoddHistoryMappings) @?= 30
  case validateHistoryMappingTargets plan cohortCoddHistoryMappings of
    Left err -> assertFailure ("invalid Codd history mapping target: " <> show err)
    Right () -> pure ()

-- * The layout test

-- | Build @keiro_read_models@ in @schema@ exactly as a keiro bootstrap would, seed it with
-- a stale session row and an unrelated memory row, run the shipped registry-bump migration,
-- and assert it reconciled the session row to v3 without touching anything else.
--
-- Before the migration's body was rewritten this failed on the @keiro@ layout with
-- @42P01 undefined_table@: the old body pinned @search_path@ to @kiroku, public@ and named
-- the table unqualified.
assertRegistryBump :: Text -> Assertion
assertRegistryBump schema =
  withBareConnection \conn -> do
    registryBumpMigration <- loadRegistryBumpMigration
    run conn (Session.script (bootstrapLayout schema))
    run conn (Session.script seedRegistryRows)
    run conn (Session.script registryBumpMigration)
    session <- run conn (Session.statement "kioku-session-by-id" (selectRegistryRow schema))
    session @?= Just (3, "kioku-session-v3", "live")
    -- A too-broad UPDATE would sweep the memory models to the session identity along with
    -- the session ones. They are different read models at a different version.
    memory <- run conn (Session.statement "kioku-memory-by-id" (selectRegistryRow schema))
    memory @?= Just (1, "kioku-memory-v1", "live")

-- | keiro's bootstrap DDL for the registry table, verbatim apart from the schema. It is
-- identical at the pinned commit (unqualified, under @SET search_path TO kiroku@) and at
-- keiro HEAD (qualified as @keiro.keiro_read_models@).
bootstrapLayout :: Text -> Text
bootstrapLayout schema =
  "CREATE SCHEMA IF NOT EXISTS "
    <> schema
    <> ";\n\
       \CREATE TABLE IF NOT EXISTS "
    <> schema
    <> ".keiro_read_models (\n\
       \  name TEXT PRIMARY KEY,\n\
       \  version BIGINT NOT NULL,\n\
       \  shape_hash TEXT NOT NULL,\n\
       \  last_built_at TIMESTAMPTZ,\n\
       \  status TEXT NOT NULL,\n\
       \  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()\n\
       \);\n\
       \SET search_path TO "
    <> schema
    <> ", pg_catalog;\n"

-- | A session model left behind at v2 — the state that makes every session query fail
-- closed with @ReadModelStaleSchema@ — plus a memory model that is already current.
seedRegistryRows :: Text
seedRegistryRows =
  "INSERT INTO keiro_read_models (name, version, shape_hash, last_built_at, status)\n\
  \VALUES ('kioku-session-by-id', 2, 'kioku-session-v2', now(), 'live'),\n\
  \       ('kioku-memory-by-id', 1, 'kioku-memory-v1', now(), 'live');\n"

selectRegistryRow :: Text -> Statement Text (Maybe (Int64, Text, Text))
selectRegistryRow schema =
  preparable
    ( "SELECT version, shape_hash, status FROM "
        <> schema
        <> ".keiro_read_models WHERE name = $1"
    )
    (E.param (E.nonNullable E.text))
    ( D.rowMaybe
        ( (,,)
            <$> D.column (D.nonNullable D.int8)
            <*> D.column (D.nonNullable D.text)
            <*> D.column (D.nonNullable D.text)
        )
    )

loadRegistryBumpMigration :: IO Text
loadRegistryBumpMigration =
  loadMigration "0006-kioku-session-readmodel-registry-bump.sql"

-- | A migration's bytes as they were compiled into this binary, so a test exercises exactly
-- what ships. @-- codd:@ directives are ordinary SQL comments, so a whole file runs as one
-- script.
loadMigration :: FilePath -> IO Text
loadMigration name = do
  result <- checkMigrationManifest "migrations/manifest"
  entries <- either (fail . show) pure result
  case lookup name (toList entries) of
    Nothing -> fail ("no manifest migration named " <> name)
    Just bytes -> pure (Text.Encoding.decodeUtf8 bytes)

-- | Upgrade a released 12-entry Kiroku manifest with the historical framework component.
testPreviousCohortUpgrade :: Assertion
testPreviousCohortUpgrade = withBareDatabase $ \connStr -> do
  let fixtureRoot = "test/fixtures/kiroku-0.6.0.0/"
      settings = Settings.connectionString connStr
  entries <- checkMigrationManifest (fixtureRoot <> "manifest") >>= either (assertFailure . show) pure
  frozen <- Text.IO.readFile (fixtureRoot <> "SHA256SUMS") >>= either assertFailure pure . parseMigrationLock
  [(name, checksumHex bytes) | (name, bytes) <- toList entries] @?= frozen
  length entries @?= 12
  oldKiroku <- either (assertFailure . show) pure (migrationComponentFromEmbeddedSql "kiroku" Set.empty entries)
  keiro <- previousKeiroComponent
  kioku <- either (assertFailure . show) pure kiokuMigrations
  old <- either (assertFailure . show) pure (migrationPlan (oldKiroku :| [keiro, kioku]))
  current <- either (assertFailure . show) pure kiokuMigrationPlan
  installed <- runMigrationPlan defaultRunOptions settings old >>= either (assertFailure . show) pure
  length (appliedNow installed) @?= 59
  withConnection connStr $ \conn -> do
    run conn (Session.script previousCohortSeed)
    -- Seed all seven application projections using the existing preservation fixture.
    run conn (Session.script (Text.replace "kiroku.kioku_" "kioku." relocationSeedRows))
  before <- query connStr previousCohortSnapshot
  ledgerBefore <- query connStr previousCohortLedger
  checkpointsBefore <- query connStr previousCheckpointSnapshot
  query connStr previousCohortIsLegacy >>= (@?= True)
  migrated <- runMigrationPlan defaultRunOptions settings current >>= either (assertFailure . show) pure
  appliedNow migrated @?= [expectRight (migrationId "kiroku" n) | n <- ["0013", "0014", "0015", "0016", "0017"]] <> keiroSince0033
  query connStr previousCohortSnapshot >>= (@?= before)
  query connStr previousCohortLedger >>= (@?= ledgerBefore)
  query connStr previousCheckpointSnapshot >>= (@?= checkpointsBefore)
  query connStr upgradedCheckpointShape >>= (@?= True)
  verification <- verifyMigrationPlan defaultRunOptions settings current >>= either (assertFailure . show) pure
  let VerificationReport {issues, appliedMigrations, pendingMigrations, unknownMigrations} = verification
  issues @?= []
  length appliedMigrations @?= 69
  pendingMigrations @?= []
  unknownMigrations @?= []
  repeated <- runMigrationPlan defaultRunOptions settings current >>= either (assertFailure . show) pure
  let MigrationReport {results} = repeated
  length [() | MigrationResult {outcome = AlreadyApplied} <- toList results] @?= 69
  appliedNow repeated @?= []
  query connStr previousCohortSnapshot >>= (@?= before)
  query connStr previousCheckpointSnapshot >>= (@?= checkpointsBefore)

previousCohortSeed :: Text
previousCohortSeed =
  """
  INSERT INTO kiroku.streams (stream_id, stream_name, stream_version)
  VALUES (42, 'kioku_memory-upgrade-fixture', 1);
  INSERT INTO kiroku.events (event_id, event_type, data, metadata)
  VALUES ('00000000-0000-4000-8000-000000000048', 'UpgradeFixture', '{"content":"preserved"}', '{"origin":"previous-cohort"}');
  INSERT INTO kiroku.stream_events
    (event_id, stream_id, stream_version, original_stream_id, original_stream_version, category)
  VALUES ('00000000-0000-4000-8000-000000000048', 42, 1, 42, 1, NULL),
         ('00000000-0000-4000-8000-000000000048', 0, 1, 42, 1, 'kioku_memory');
  UPDATE kiroku.streams SET stream_version = 1 WHERE stream_id = 0;
  INSERT INTO kiroku.subscriptions
    (subscription_name, stream_name, last_seen, consumer_group_member, consumer_group_size)
  VALUES ('kioku-memory-embedding', 'kioku_memory', 1, 0, 1),
         ('upgrade-group', 'kioku_memory', 1, 0, 1),
         ('upgrade-group', 'kioku_memory', 0, 1, 1);
  """

-- Exact data, not just row counts: the envelope, junctions, stream metadata and
-- every Kioku projection survive. Stable ordering makes the comparison deterministic.
previousCohortSnapshot :: Statement () Text
previousCohortSnapshot =
  preparable
    """
    SELECT jsonb_build_object(
      'events', (SELECT jsonb_agg(to_jsonb(t) ORDER BY event_id) FROM kiroku.events t),
      'streams', (SELECT jsonb_agg(to_jsonb(t) ORDER BY stream_id) FROM kiroku.streams t),
      'junctions', (SELECT jsonb_agg(to_jsonb(t) ORDER BY stream_id, stream_version) FROM kiroku.stream_events t),
      'memories', (SELECT jsonb_agg(to_jsonb(t) ORDER BY memory_id) FROM kioku.memories t),
      'sessions', (SELECT jsonb_agg(to_jsonb(t) ORDER BY session_id) FROM kioku.sessions t),
      'turns', (SELECT jsonb_agg(to_jsonb(t) ORDER BY turn_id) FROM kioku.turns t),
      'watermarks', (SELECT jsonb_agg(to_jsonb(t) ORDER BY session_id) FROM kioku.l1_watermarks t),
      'decisions', (SELECT jsonb_agg(to_jsonb(t) ORDER BY decision_id) FROM kioku.consolidation_decisions t),
      'scenes', (SELECT jsonb_agg(to_jsonb(t) ORDER BY scene_id) FROM kioku.scenes t),
      'personas', (SELECT jsonb_agg(to_jsonb(t) ORDER BY persona_id) FROM kioku.personas t)
    )::text
    """
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.text)))

previousCheckpointSnapshot :: Statement () Text
previousCheckpointSnapshot =
  preparable
    "SELECT jsonb_agg(to_jsonb(t) ORDER BY subscription_name, consumer_group_member)::text FROM kiroku.subscription_checkpoints_v1 t"
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.text)))

previousCohortLedger :: Statement () Text
previousCohortLedger =
  preparable
    """
    SELECT jsonb_agg(to_jsonb(t) ORDER BY component, migration)::text
    FROM pgmigrate.migrations t
    WHERE NOT (component = 'kiroku' AND migration IN ('0013', '0014', '0015', '0016', '0017'))
      AND NOT (component = 'keiro' AND migration >= '0033')
    """
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.text)))

previousCohortIsLegacy :: Statement () Bool
previousCohortIsLegacy =
  preparable
    """
    SELECT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'kiroku'
      AND table_name = 'subscriptions' AND column_name = 'stream_name')
      AND NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'kiroku'
      AND table_name = 'subscriptions' AND column_name = 'target_kind')
      AND (SELECT bool_and(consumer_group_size = 1) FROM kiroku.subscriptions)
    """
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.bool)))

upgradedCheckpointShape :: Statement () Bool
upgradedCheckpointShape =
  preparable
    """
    SELECT (SELECT count(*) = 3 AND bool_and(target_kind = 'unbound' AND target_category IS NULL)
      AND bool_and(consumer_group_size = CASE WHEN subscription_name = 'upgrade-group' THEN 2 ELSE 1 END)
      FROM kiroku.subscriptions)
      AND NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'kiroku'
        AND table_name = 'subscriptions' AND column_name = 'stream_name')
      AND EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname = 'kiroku'
        AND indexname = 'ix_streams_browse_name')
    """
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.bool)))

-- | Frozen released bytes, rather than private pg-migrate representation access.
previous021Plan :: IO MigrationPlan
previous021Plan = do
  entries <- checkMigrationManifest "test/fixtures/kiroku-0.7.1.0/manifest" >>= either (assertFailure . show) pure
  [(Text.dropEnd 4 (Text.pack name), checksumHex bytes) | (name, bytes) <- toList entries] @?= previous021Checksums
  oldKiroku <- either (assertFailure . show) pure (migrationComponentFromEmbeddedSql "kiroku" Set.empty entries)
  keiro <- previousKeiroComponent
  kioku <- either (assertFailure . show) pure kiokuMigrations
  either (assertFailure . show) pure (migrationPlan (oldKiroku :| [keiro, kioku]))

previous021Checksums :: [(Text, Text)]
previous021Checksums =
  [ ("0001-kiroku-bootstrap", "af7c777f8702d9b5bce6b3ea16540ab7542bc78725cb45e945c6d5b6025a4d66"),
    ("0002-add-subscription-dead-letters", "2771cdd2605a8808ea469c0bcba175c8ba4c5d2465f43eb05c56edb188fa8141"),
    ("0003-notify-trigger-append-guard", "432796c59389d45478ba773b62e9f38d0a562807061eb49280d295ec83248351"),
    ("0004-dead-letters-event-id-index", "f698db092ebf34beeddecc949bbd506afc0b9c63d3e9983ad5d14f203f2ee1cd"),
    ("0005-index-hygiene-and-streams-fillfactor", "80c28c7743f1d9967eadf921c0509fc8477db16500466bf7a49c5f59aadb0fa2"),
    ("0006-stream-name-length-check", "a0e4338a2feadf8f01499a3809d3de78966966689b095ea46195c4d07743e4aa"),
    ("0007-stream-truncate-before", "a4fe42ad8702b43c3d6f72edf263d6b301e783493d49f40a35dd14d2a7928fa7"),
    ("0008-schema-management-comment", "3fb3dd5a7172da3cd14edecb0877cc9963fc9a6dceaff9ed41705a2365070f70"),
    ("0009", "62c80d627dc8f17393d26ff7dbc00cabde11ed38ee7bf3cb1ae42ea89f484c74"),
    ("0010", "debc19187d79cd263be66c6c85cd789c1176e508d562a27390095aaa70f650c4"),
    ("0011", "bf8b76a712a31cb602aee793a11691283ccd1eafdc16224e45e14484512b5af7"),
    ("0012", "32a0a0c877ff1aa6c1f74de8db62c74884e96a9c7500b2b65725b9e654101a7a"),
    ("0013", "49e519280a578e5b0f02603173b492075b072d0ae52d0e5848fea8ae1d6f7d53"),
    ("0014", "b93580ef072e85a6a598724fa8746aaa079346d7dd4a9c859412cc07113ff4d1"),
    ("0015", "821b12e410c1cece52aee018f1916a8cb01b2e900784817ba9b33d37b78d3be5")
  ]

-- The event and application fixture is shared, while modern bindings cover all
-- three pre-namespace target kinds and nonzero checkpoint positions.
prepare021 :: Text -> IO ()
prepare021 connStr = do
  old <- previous021Plan
  installed <- runMigrationPlan defaultRunOptions (Settings.connectionString connStr) old >>= either (assertFailure . show) pure
  length (appliedNow installed) @?= 62
  withConnection connStr $ \conn -> do
    run conn (Session.script (fst (Text.breakOn "INSERT INTO kiroku.subscriptions" previousCohortSeed)))
    run conn (Session.script (Text.replace "kiroku.kioku_" "kioku." relocationSeedRows))
    run
      conn
      ( Session.script
          "INSERT INTO kiroku.subscriptions (subscription_name,last_seen,consumer_group_member,consumer_group_size,target_kind,target_category) VALUES ('upgrade-exact',1,0,1,'category','kioku_memory'),('upgrade-all',1,0,1,'all',NULL),('upgrade-unbound',0,0,1,'unbound',NULL)"
      )

ledgerWithout0016And0017 :: Statement () Text
ledgerWithout0016And0017 =
  preparable
    "SELECT jsonb_agg(to_jsonb(t) ORDER BY component,migration)::text FROM pgmigrate.migrations t WHERE NOT (component='kiroku' AND migration IN ('0016','0017')) AND NOT (component='keiro' AND migration >= '0033')"
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.text)))

bindingsSnapshot :: Statement () Text
bindingsSnapshot =
  preparable
    "SELECT jsonb_agg(to_jsonb(t) ORDER BY subscription_name,consumer_group_member)::text FROM kiroku.subscriptions t"
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.text)))

testKeiro021Upgrade :: Assertion
testKeiro021Upgrade = withBareDatabase $ \connStr -> do
  prepare021 connStr
  rows <- query connStr previousCohortSnapshot
  ledger <- query connStr ledgerWithout0016And0017
  bindings <- query connStr bindingsSnapshot
  checkpoints <- query connStr previousCheckpointSnapshot
  current <- either (assertFailure . show) pure kiokuMigrationPlan
  migrated <- runMigrationPlan defaultRunOptions (Settings.connectionString connStr) current >>= either (assertFailure . show) pure
  appliedNow migrated @?= [expectRight (migrationId "kiroku" n) | n <- ["0016", "0017"]] <> keiroSince0033
  query connStr previousCohortSnapshot >>= (@?= rows)
  query connStr ledgerWithout0016And0017 >>= (@?= ledger)
  query connStr bindingsSnapshot >>= (@?= bindings)
  query connStr previousCheckpointSnapshot >>= (@?= checkpoints)
  verification <- verifyMigrationPlan defaultRunOptions (Settings.connectionString connStr) current >>= either (assertFailure . show) pure
  let VerificationReport {issues, appliedMigrations, pendingMigrations, unknownMigrations} = verification
  issues @?= []
  length appliedMigrations @?= 69
  pendingMigrations @?= []
  unknownMigrations @?= []
  beforeRepeat <- query connStr fullLedgerSnapshot
  repeated <- runMigrationPlan defaultRunOptions (Settings.connectionString connStr) current >>= either (assertFailure . show) pure
  appliedNow repeated @?= []
  let MigrationReport {results} = repeated
  length [() | MigrationResult {outcome = AlreadyApplied} <- toList results] @?= 69
  query connStr fullLedgerSnapshot >>= (@?= beforeRepeat)
  query connStr previousCohortSnapshot >>= (@?= rows)
  query connStr bindingsSnapshot >>= (@?= bindings)
  query connStr previousCheckpointSnapshot >>= (@?= checkpoints)

-- The 0.7.2 release retains the preceding fifteen payloads byte-for-byte.
-- Freeze only its appended payload and verify all sixteen checksums.
previous022Plan :: IO MigrationPlan
previous022Plan = do
  entries <- checkMigrationManifest "test/fixtures/kiroku-0.7.1.0/manifest" >>= either (assertFailure . show) pure
  namespaceSql <- ByteString.readFile "test/fixtures/kiroku-0.7.2.0/0016.sql"
  let frozen = entries <> (("0016.sql", namespaceSql) :| [])
  [(Text.dropEnd 4 (Text.pack name), checksumHex bytes) | (name, bytes) <- toList frozen]
    @?= previous021Checksums <> [("0016", "53b22f14e20af7af0f444877544217a2433939be6a9a245295485e2f87228ee4")]
  oldKiroku <- either (assertFailure . show) pure (migrationComponentFromEmbeddedSql "kiroku" Set.empty frozen)
  keiro <- previousKeiroComponent
  kioku <- either (assertFailure . show) pure kiokuMigrations
  either (assertFailure . show) pure (migrationPlan (oldKiroku :| [keiro, kioku]))

testKeiro022Upgrade :: Assertion
testKeiro022Upgrade = withBareDatabase $ \connStr -> do
  prepare021 connStr
  let settings = Settings.connectionString connStr
  old <- previous022Plan
  installed <- runMigrationPlan defaultRunOptions settings old >>= either (assertFailure . show) pure
  appliedNow installed @?= [expectRight (migrationId "kiroku" "0016")]
  withConnection connStr $ \conn ->
    run conn (Session.script "INSERT INTO kiroku.subscriptions (subscription_name,last_seen,consumer_group_member,consumer_group_size,target_kind,target_category) VALUES ('upgrade-namespace',1,0,1,'category_namespace','kioku')")
  rows <- query connStr previousCohortSnapshot
  ledger <- query connStr ledgerWithout0017
  bindings <- query connStr bindingsSnapshot
  checkpoints <- query connStr previousCheckpointSnapshot
  current <- either (assertFailure . show) pure kiokuMigrationPlan
  before <- verifyMigrationPlan defaultRunOptions settings current >>= either (assertFailure . show) pure
  let VerificationReport {appliedMigrations = previousApplied, pendingMigrations = pending} = before
  length previousApplied @?= 63
  pending @?= expectRight (migrationId "kiroku" "0017") : keiroSince0033
  migrated <- runMigrationPlan defaultRunOptions settings current >>= either (assertFailure . show) pure
  appliedNow migrated @?= expectRight (migrationId "kiroku" "0017") : keiroSince0033
  query connStr previousCohortSnapshot >>= (@?= rows)
  query connStr ledgerWithout0017 >>= (@?= ledger)
  query connStr bindingsSnapshot >>= (@?= bindings)
  query connStr previousCheckpointSnapshot >>= (@?= checkpoints)
  query connStr compactionSchemaInstalled >>= (@?= True)
  identity <- query connStr storeIdentitySnapshot
  verification <- verifyMigrationPlan defaultRunOptions settings current >>= either (assertFailure . show) pure
  let VerificationReport {issues, appliedMigrations, pendingMigrations, unknownMigrations} = verification
  issues @?= []
  length appliedMigrations @?= 69
  pendingMigrations @?= []
  unknownMigrations @?= []
  after <- query connStr fullLedgerSnapshot
  repeated <- runMigrationPlan defaultRunOptions settings current >>= either (assertFailure . show) pure
  appliedNow repeated @?= []
  let MigrationReport {results} = repeated
  length [() | MigrationResult {outcome = AlreadyApplied} <- toList results] @?= 69
  query connStr fullLedgerSnapshot >>= (@?= after)
  query connStr storeIdentitySnapshot >>= (@?= identity)
  query connStr previousCohortSnapshot >>= (@?= rows)
  query connStr bindingsSnapshot >>= (@?= bindings)
  query connStr previousCheckpointSnapshot >>= (@?= checkpoints)

-- The lock from mori://shinzui/keiro/packages/keiro-migrations 0.24.0.0
-- identifies the exact filenames, order and bytes shared by the older plans.
previousKeiroComponent :: IO MigrationComponent
previousKeiroComponent = releasedKeiroComponent []

-- | The 0.24.0.0 payloads followed by the named later releases' frozen checksums.
releasedKeiroComponent :: [(FilePath, Text)] -> IO MigrationComponent
releasedKeiroComponent later = do
  lock <- Text.IO.readFile "test/fixtures/keiro-0.24.0.0/SHA256SUMS" >>= either assertFailure pure . parseMigrationLock
  let frozen = lock <> later
      first :| rest = KeiroMigrations.embeddedMigrationEntries
      entries = first :| take (length frozen - 1) rest
  [(name, checksumHex bytes) | (name, bytes) <- toList entries] @?= frozen
  either (assertFailure . show) pure (migrationComponentFromEmbeddedSql "keiro" (Set.singleton "kiroku") entries)

-- | Everything Keiro added after 0.24.0.0: 0033 in 0.26, 0034-0035 in 0.28, 0036-0037 in 0.29.
keiroSince0033 :: [MigrationId]
keiroSince0033 = [expectRight (migrationId "keiro" n) | n <- ["0033", "0034", "0035", "0036", "0037"]]

-- | The upgrade a Kioku 0.15 database takes. Kioku itself writes only timers, but hosts
-- share these Keiro tables, and 0034-0036 rewrite populated outbox and workflow rows.
testKeiro026Upgrade :: Assertion
testKeiro026Upgrade = withBareDatabase $ \connStr -> do
  let settings = Settings.connectionString connStr
  kiroku <- either (assertFailure . show) pure KirokuMigrations.kirokuMigrations
  keiro <- releasedKeiroComponent [("0033.sql", "3c309929582a4504559d85c774c7ca8aafeb75821afdaad7fcd2458b07a45dd6")]
  kioku <- either (assertFailure . show) pure kiokuMigrations
  old <- either (assertFailure . show) pure (migrationPlan (kiroku :| [keiro, kioku]))
  installed <- runMigrationPlan defaultRunOptions settings old >>= either (assertFailure . show) pure
  length (appliedNow installed) @?= 65
  withConnection connStr $ \conn -> run conn (Session.script keiro026Seed)
  before <- query connStr keiro026Snapshot
  current <- either (assertFailure . show) pure kiokuMigrationPlan
  migrated <- runMigrationPlan defaultRunOptions settings current >>= either (assertFailure . show) pure
  appliedNow migrated @?= drop 1 keiroSince0033
  query connStr legacyTimerPreserved >>= (@?= True)
  query connStr keiro026Snapshot >>= (@?= before)
  query connStr keiro029Backfill >>= (@?= True)
  verification <- verifyMigrationPlan defaultRunOptions settings current >>= either (assertFailure . show) pure
  let VerificationReport {issues, appliedMigrations, pendingMigrations, unknownMigrations} = verification
  (issues, length appliedMigrations, pendingMigrations, unknownMigrations) @?= ([], 69, [], [])
  ledger <- query connStr fullLedgerSnapshot
  repeated <- runMigrationPlan defaultRunOptions settings current >>= either (assertFailure . show) pure
  appliedNow repeated @?= []
  query connStr fullLedgerSnapshot >>= (@?= ledger)

-- | Two outbox rows whose insertion order disagrees with created_at, two ordinary
-- workflows, and two workflow identities that spell one journal stream.
keiro026Seed :: Text
keiro026Seed =
  """
  INSERT INTO keiro.keiro_timers (timer_id,process_manager_name,correlation_id,fire_at,payload)
  VALUES ('00000000-0000-0000-0000-000000000001','upgrade','legacy',now(),'{}');
  INSERT INTO keiro.keiro_outbox
    (outbox_id,message_id,source,destination,event_type,schema_version,content_type,payload_bytes,occurred_at,created_at)
  VALUES
    ('00000000-0000-0000-0000-000000000011','later','host','topic','E',1,'application/json','\\x7b7d','2026-01-02','2026-01-02'),
    ('00000000-0000-0000-0000-000000000012','earlier','host','topic','E',1,'application/json','\\x7b7d','2026-01-01','2026-01-01');
  INSERT INTO keiro.keiro_workflows (workflow_id,workflow_name,status)
  VALUES ('one','ordinary','running'), ('two','ordinary','completed'),
         ('x','order-fulfillment','running'), ('fulfillment-x','order','running');
  """

-- | What the upgrade must leave alone. The shared-stream pair is excluded: 0035 parks it.
keiro026Snapshot :: Statement () Text
keiro026Snapshot =
  preparable
    """
    SELECT jsonb_build_object(
      'timers', (SELECT jsonb_agg(to_jsonb(t) ORDER BY timer_id) FROM keiro.keiro_timers t),
      'outbox', (SELECT jsonb_agg(to_jsonb(t) - 'enqueue_seq' ORDER BY outbox_id) FROM keiro.keiro_outbox t),
      'workflows', (SELECT jsonb_agg(to_jsonb(t) - 'stream_share' - 'incarnation' - 'gc_started' - 'gc_owner' - 'awaiting_awakeable_id' ORDER BY workflow_id)
        FROM keiro.keiro_workflows t WHERE workflow_name = 'ordinary')
    )::text
    """
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.text)))

keiro029Backfill :: Statement () Bool
keiro029Backfill =
  preparable
    """
    SELECT (SELECT array_agg(message_id ORDER BY enqueue_seq) = ARRAY['earlier','later'] FROM keiro.keiro_outbox)
      AND (SELECT count(DISTINCT incarnation) = 4 AND bool_and(NOT gc_started AND awaiting_awakeable_id IS NULL)
        FROM keiro.keiro_workflows)
      AND (SELECT bool_and(stream_share = 0) FROM keiro.keiro_workflows WHERE workflow_name = 'ordinary')
      AND (SELECT array_agg(stream_share ORDER BY stream_share) = ARRAY[1,2]::smallint[]
        AND bool_and(status = 'suspended' AND last_error LIKE 'parked:%')
        FROM keiro.keiro_workflows WHERE workflow_name <> 'ordinary')
    """
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.bool)))

testKeiro024Upgrade :: Assertion
testKeiro024Upgrade = withBareDatabase $ \connStr -> do
  let settings = Settings.connectionString connStr
  kiroku <- either (assertFailure . show) pure KirokuMigrations.kirokuMigrations
  keiro <- previousKeiroComponent
  kioku <- either (assertFailure . show) pure kiokuMigrations
  old <- either (assertFailure . show) pure (migrationPlan (kiroku :| [keiro, kioku]))
  installed <- runMigrationPlan defaultRunOptions settings old >>= either (assertFailure . show) pure
  length (appliedNow installed) @?= 64
  withConnection connStr $ \conn ->
    run conn (Session.script "INSERT INTO keiro.keiro_timers (timer_id,process_manager_name,correlation_id,fire_at,payload) VALUES ('00000000-0000-0000-0000-000000000001','upgrade','legacy',now(),'{}')")
  current <- either (assertFailure . show) pure kiokuMigrationPlan
  migrated <- runMigrationPlan defaultRunOptions settings current >>= either (assertFailure . show) pure
  appliedNow migrated @?= keiroSince0033
  query connStr legacyTimerPreserved >>= (@?= True)
  verification <- verifyMigrationPlan defaultRunOptions settings current >>= either (assertFailure . show) pure
  let VerificationReport {issues, appliedMigrations, pendingMigrations, unknownMigrations} = verification
  (issues, length appliedMigrations, pendingMigrations, unknownMigrations) @?= ([], 69, [], [])
  repeated <- runMigrationPlan defaultRunOptions settings current >>= either (assertFailure . show) pure
  appliedNow repeated @?= []

legacyTimerPreserved :: Statement () Bool
legacyTimerPreserved =
  preparable
    "SELECT EXISTS (SELECT 1 FROM keiro.keiro_timers WHERE correlation_id='legacy' AND status='scheduled' AND payload='{}' AND traceparent IS NULL AND tracestate IS NULL)"
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.bool)))

ledgerWithout0017 :: Statement () Text
ledgerWithout0017 =
  preparable
    "SELECT jsonb_agg(to_jsonb(t) ORDER BY component,migration)::text FROM pgmigrate.migrations t WHERE NOT (component='kiroku' AND migration='0017') AND NOT (component='keiro' AND migration >= '0033')"
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.text)))

storeIdentitySnapshot :: Statement () Text
storeIdentitySnapshot =
  preparable
    "SELECT to_jsonb(t)::text FROM kiroku.store_identity t WHERE singleton"
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.text)))

compactionSchemaInstalled :: Statement () Bool
compactionSchemaInstalled =
  preparable
    """
    SELECT (SELECT count(*) = 1 FROM kiroku.store_identity WHERE singleton)
      AND (SELECT count(*) = 0 FROM kiroku.event_compactions)
      AND obj_description(to_regnamespace('kiroku'), 'pg_namespace') =
        'Managed by pg-migrate component kiroku through 0017'
    """
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.bool)))

testKeiro021ChecksumRefusal :: Assertion
testKeiro021ChecksumRefusal = withBareDatabase $ \connStr -> do
  prepare021 connStr
  withConnection connStr $ \conn ->
    run
      conn
      ( Session.script
          "UPDATE pgmigrate.migrations SET checksum=decode(repeat('00',32),'hex') WHERE component='kiroku' AND migration='0015'"
      )
  ledger <- query connStr fullLedgerSnapshot
  schema <- query connStr cohortSchemaSnapshotStatement
  rows <- query connStr previousCohortSnapshot
  bindings <- query connStr bindingsSnapshot
  current <- either (assertFailure . show) pure kiokuMigrationPlan
  result <- runMigrationPlan defaultRunOptions (Settings.connectionString connStr) current
  case result of
    Left _ -> pure ()
    Right report -> assertFailure ("changed checksum unexpectedly accepted: " <> show report)
  query connStr fullLedgerSnapshot >>= (@?= ledger)
  query connStr cohortSchemaSnapshotStatement >>= (@?= schema)
  query connStr previousCohortSnapshot >>= (@?= rows)
  query connStr bindingsSnapshot >>= (@?= bindings)

-- * The fresh-database test

-- | The rewritten body still applies inside the real pg-migrate chain.
testFreshDatabase :: Assertion
testFreshDatabase =
  withKiokuMigratedDatabase \connStr ->
    withConnection connStr \conn -> do
      found <- run conn (Session.statement () registryTableExists)
      found @?= True
      plan <- either (fail . show) pure kiokuMigrationPlan
      repeated <-
        runMigrationPlan defaultRunOptions (Settings.connectionString connStr) plan
          >>= either (assertFailure . show) pure
      let MigrationReport {results = repeatedResults} = repeated
      length [() | MigrationResult {outcome = AlreadyApplied} <- toList repeatedResults] @?= 69
      length [() | MigrationResult {outcome = AppliedNow} <- toList repeatedResults] @?= 0
      verification <-
        verifyMigrationPlan defaultRunOptions (Settings.connectionString connStr) plan
          >>= either (assertFailure . show) pure
      let VerificationReport {issues = freshIssues, pendingMigrations = freshPending, unknownMigrations = freshUnknown} = verification
      freshIssues @?= []
      freshPending @?= []
      freshUnknown @?= []

registryTableExists :: Statement () Bool
registryTableExists =
  preparable
    "SELECT to_regclass('keiro.keiro_read_models') IS NOT NULL"
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.bool)))

-- * Migration-session isolation

-- | A host component that follows Kioku on the same pg-migrate connection must inherit the
-- database's configured search path, not session state left by a Kioku migration.
testHostSearchPathRestored :: Assertion
testHostSearchPathRestored =
  withBareDatabase \connStr -> do
    withConnection connStr \conn -> do
      run conn (Session.script hostSchemaSetup)
      databaseName <- run conn (Session.statement () quotedCurrentDatabase)
      run conn (Session.script ("ALTER DATABASE " <> databaseName <> " SET search_path TO host_app, pg_catalog"))

    plan <- hostComposedPlan
    report <-
      runMigrationPlan defaultRunOptions (Settings.connectionString connStr) plan
        >>= either (assertFailure . show) pure
    hostMigration <- either (assertFailure . show) pure (migrationId "host" "0001-host-table")
    let MigrationReport {results = migrationResults} = report
    case reverse (toList migrationResults) of
      MigrationResult {migration = finalMigration, outcome = finalOutcome} : _ -> do
        finalMigration @?= hostMigration
        finalOutcome @?= AppliedNow
      [] -> assertFailure "the composed migration plan returned no results"
    query connStr hostMigratedColumnExists >>= (@?= True)
    query connStr currentSearchPath >>= (@?= "host_app, pg_catalog")
    verification <- verifyMigrationPlan defaultRunOptions (Settings.connectionString connStr) plan >>= either (assertFailure . show) pure
    let VerificationReport {issues = hostIssues, pendingMigrations = hostPending, unknownMigrations = hostUnknown} = verification
    hostIssues @?= []
    hostPending @?= []
    hostUnknown @?= []

hostComposedPlan :: IO MigrationPlan
hostComposedPlan = do
  kiroku <- either (fail . show) pure KirokuMigrations.kirokuMigrations
  keiro <- either (fail . show) pure KeiroMigrations.keiroMigrations
  kioku <- either (fail . show) pure kiokuMigrations
  host <-
    either
      (fail . show)
      pure
      ( migrationComponentFromEmbeddedSql
          "host"
          (Set.singleton "kioku")
          ( ( "0001-host-table.sql",
              Text.Encoding.encodeUtf8
                "ALTER TABLE host_table ADD COLUMN migrated boolean NOT NULL DEFAULT true;"
            )
              :| []
          )
      )
  either (fail . show) pure (migrationPlan (kiroku :| [keiro, kioku, host]))

hostSchemaSetup :: Text
hostSchemaSetup =
  """
  CREATE SCHEMA host_app;
  CREATE TABLE host_app.host_table (id bigint PRIMARY KEY);
  """

quotedCurrentDatabase :: Statement () Text
quotedCurrentDatabase =
  preparable
    "SELECT quote_ident(current_database())"
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.text)))

hostMigratedColumnExists :: Statement () Bool
hostMigratedColumnExists =
  preparable
    """
    SELECT EXISTS (
      SELECT 1
      FROM information_schema.columns
      WHERE table_schema = 'host_app'
        AND table_name = 'host_table'
        AND column_name = 'migrated'
    )
    """
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.bool)))

currentSearchPath :: Statement () Text
currentSearchPath =
  preparable
    "SELECT current_setting('search_path')"
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.text)))

-- * Released checksum re-baseline

ledgerFixupPath :: FilePath
ledgerFixupPath = "ledger-fixups/2026-08-19-rebaseline-0011-checksum.sql"

withdrawnKioku0011Checksum :: Text
withdrawnKioku0011Checksum = "eee9cd252b32b563c50f8457596347fff1b2e4d3ea4dafe5b45043e991624192"

testLedgerChecksumRebaseline :: Assertion
testLedgerChecksumRebaseline =
  withBareDatabase \connStr -> do
    plan <- either (fail . show) pure kiokuMigrationPlan
    let settings = Settings.connectionString connStr
    initial <- runMigrationPlan defaultRunOptions settings plan >>= either (assertFailure . show) pure
    length (appliedNow initial) @?= 69

    baselineLedger <- query connStr fullLedgerSnapshot
    fst baselineLedger @?= 69
    baselineSchema <- query connStr cohortSchemaSnapshotStatement
    fixup <- Text.IO.readFile ledgerFixupPath

    withConnection connStr \conn -> run conn (Session.statement () installWithdrawnChecksumFixture)
    query connStr kioku0011Checksum >>= (@?= withdrawnKioku0011Checksum)
    query connStr cohortSchemaSnapshotStatement >>= (@?= baselineSchema)

    mismatch <- verifyMigrationPlan defaultRunOptions settings plan >>= either (assertFailure . show) pure
    expectedMigration <-
      either
        (assertFailure . show)
        pure
        (migrationId "kioku" "0011-kioku-memory-space-partition")
    case issues mismatch of
      [MigrationChecksumMismatch actualMigration _ _] -> actualMigration @?= expectedMigration
      other -> assertFailure ("expected one MigrationChecksumMismatch, got: " <> show other)

    withConnection connStr \conn -> run conn (Session.script fixup)
    query connStr fullLedgerSnapshot >>= (@?= baselineLedger)
    query connStr cohortSchemaSnapshotStatement >>= (@?= baselineSchema)
    verified <- verifyMigrationPlan defaultRunOptions settings plan >>= either (assertFailure . show) pure
    issues verified @?= []

    repeated <- runMigrationPlan defaultRunOptions settings plan >>= either (assertFailure . show) pure
    let MigrationReport {results = repeatedResults} = repeated
    length [() | MigrationResult {outcome = AlreadyApplied} <- toList repeatedResults] @?= 69
    length [() | MigrationResult {outcome = AppliedNow} <- toList repeatedResults] @?= 0

    withConnection connStr \conn -> run conn (Session.script fixup)
    query connStr fullLedgerSnapshot >>= (@?= baselineLedger)
    query connStr cohortSchemaSnapshotStatement >>= (@?= baselineSchema)

testLedgerFixupRequiresDefaultLedger :: Assertion
testLedgerFixupRequiresDefaultLedger =
  withBareDatabase \connStr -> do
    fixup <- Text.IO.readFile ledgerFixupPath
    withConnection connStr \conn -> do
      result <- Connection.use conn (Session.script fixup)
      case result of
        Left err ->
          assertBool
            ("missing-ledger error did not explain how to adapt LedgerConfig: " <> show err)
            ("Could not find pgmigrate.migrations" `Text.isInfixOf` Text.pack (show err))
        Right () -> assertFailure "ledger re-baseline unexpectedly accepted a missing ledger table"

installWithdrawnChecksumFixture :: Statement () ()
installWithdrawnChecksumFixture =
  preparable
    """
    UPDATE pgmigrate.migrations
       SET checksum = decode('eee9cd252b32b563c50f8457596347fff1b2e4d3ea4dafe5b45043e991624192', 'hex')
     WHERE component = 'kioku'
       AND migration = '0011-kioku-memory-space-partition'
       AND status = 'applied'
    """
    E.noParams
    D.noResult

kioku0011Checksum :: Statement () Text
kioku0011Checksum =
  preparable
    """
    SELECT encode(checksum, 'hex')
    FROM pgmigrate.migrations
    WHERE component = 'kioku'
      AND migration = '0011-kioku-memory-space-partition'
    """
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.text)))

fullLedgerSnapshot :: Statement () (Int64, Text)
fullLedgerSnapshot =
  preparable
    """
    SELECT count(*),
           md5(string_agg(
             component || '/' || migration || ':' || encode(checksum, 'hex') || ':' || status,
             E'\n' ORDER BY component COLLATE "C", position))
    FROM pgmigrate.migrations
    """
    E.noParams
    (D.singleRow ((,) <$> required D.int8 <*> required D.text))
  where
    required = D.column . D.nonNullable

-- * The partition-aware full-text index

partitionAwareFtsMigration :: FilePath
partitionAwareFtsMigration = "0013-partition-aware-fts-index.sql"

-- | The ordinary ephemeral role can install @btree_gin@, so the preferred branch must exist as
-- a catalog fact: extension present, replacement GIN present, historical GIN absent. The index
-- definition also proves that all three candidate predicates and the active-row partial clause
-- are carried by the access path.
testPartitionAwareFtsIndex :: Assertion
testPartitionAwareFtsIndex =
  withKiokuMigratedDatabase \connStr -> do
    (extensionPresent, replacementPresent, fallbackPresent, definition) <-
      query connStr partitionAwareFtsIndexLayout
    extensionPresent @?= True
    replacementPresent @?= True
    fallbackPresent @?= False
    mapM_
      ( \fragment ->
          assertBool
            ("partition-aware GIN definition is missing " <> Text.unpack fragment <> ": " <> Text.unpack definition)
            (fragment `Text.isInfixOf` definition)
      )
      [ "USING gin (memory_space_id, namespace, content_tsv)",
        "WHERE (status = 'active'::text)"
      ]

-- | The fallback is a source-order guarantee as well as a happy-path database test. A role that
-- cannot install @btree_gin@ must reach the exception handler before any statement can remove
-- the old index, and the replacement receives a catalog check before that removal too.
testPartitionAwareFtsFallbackOrdering :: Assertion
testPartitionAwareFtsFallbackOrdering = do
  migration <- loadMigration partitionAwareFtsMigration
  let dropStatement = "DROP INDEX IF EXISTS kioku.kioku_memories_tsv_idx"
      (beforeDrop, dropAndAfter) = Text.breakOn dropStatement migration
  assertBool "the migration never names the historical fallback index" (not (Text.null dropAndAfter))
  assertBool
    "the btree_gin exception handler appears after the fallback drop"
    ("WHEN OTHERS THEN" `Text.isInfixOf` beforeDrop)
  assertBool
    "the fallback drop is not guarded by a catalog-visible replacement"
    ( "IF to_regclass('kioku.kioku_memories_space_namespace_tsv_idx') IS NOT NULL THEN"
        `Text.isInfixOf` beforeDrop
    )

testPartitionAwareFtsIndexIdempotent :: Assertion
testPartitionAwareFtsIndexIdempotent =
  withKiokuMigratedDatabase \connStr ->
    withConnection connStr \conn -> do
      migration <- loadMigration partitionAwareFtsMigration
      before <- run conn (Session.statement () partitionAwareFtsIndexLayout)
      run conn (Session.script migration)
      run conn (Session.statement () partitionAwareFtsIndexLayout) >>= (@?= before)

partitionAwareFtsIndexLayout :: Statement () (Bool, Bool, Bool, Text)
partitionAwareFtsIndexLayout =
  preparable
    """
    SELECT EXISTS (
             SELECT 1 FROM pg_catalog.pg_extension WHERE extname = 'btree_gin'
           ),
           to_regclass('kioku.kioku_memories_space_namespace_tsv_idx') IS NOT NULL,
           to_regclass('kioku.kioku_memories_tsv_idx') IS NOT NULL,
           coalesce(pg_catalog.pg_get_indexdef(
             to_regclass('kioku.kioku_memories_space_namespace_tsv_idx')::oid
           ), '')
    """
    E.noParams
    ( D.singleRow
        ( (,,,)
            <$> D.column (D.nonNullable D.bool)
            <*> D.column (D.nonNullable D.bool)
            <*> D.column (D.nonNullable D.bool)
            <*> D.column (D.nonNullable D.text)
        )
    )

-- * The memory-space partition migration

-- | Prove the backfill on data that genuinely predates the partition.
--
-- The migrated database already has the column, so the test first puts it back the way it
-- was: 'undoMemorySpacePartition' drops every @memory_space_id@ (taking its indexes and
-- constraints with it) and restores the single-column scene and persona primary keys. Rows
-- inserted after that are indistinguishable from rows written by an older kioku, which is
-- what makes running the shipped migration bytes over them a test of the real upgrade
-- rather than of a mock of one.
testMemorySpaceBackfill :: Assertion
testMemorySpaceBackfill =
  withPrePartitionDatabase \conn -> do
    partition <- loadMigration memorySpacePartitionMigration
    run conn (Session.script partition)

    run conn (Session.statement () countMemorySpaces)
      >>= (@?= [("kioku_legacy", 8)])

    -- The turn whose session row is missing is the one case the derivation cannot answer
    -- from a parent, and it must still land somewhere explicit.
    run conn (Session.statement "t-orphan" selectTurnSpace)
      >>= (@?= Just "kioku_legacy")

    -- The partition-leading indexes and the composite scene/persona keys are what make the
    -- boundary enforceable rather than merely recorded.
    indexes <- run conn (Session.statement () selectKiokuIndexes)
    mapM_
      (\name -> assertBool (Text.unpack name <> " is missing") (name `elem` indexes))
      [ "kioku_memories_space_scope_idx",
        "kioku_memories_space_type_idx",
        "kioku_memories_space_namespace_idx",
        "kioku_sessions_space_scope_idx",
        "kioku_sessions_space_namespace_started_idx",
        "kioku_sessions_space_namespace_focus_idx",
        "kioku_sessions_space_awaiting_corr_idx",
        "kioku_consolidation_space_scope_idx"
      ]
    assertBool
      "kioku_scenes_scope_idx still exists; it duplicates the prefix of kioku_scenes_scope_scene_key_unique"
      ("kioku_scenes_scope_idx" `notElem` indexes)

    run conn (Session.statement "kioku_scenes" selectPrimaryKeyColumns)
      >>= (@?= ["memory_space_id", "scene_id"])
    run conn (Session.statement "kioku_personas" selectPrimaryKeyColumns)
      >>= (@?= ["memory_space_id", "persona_id"])

    -- Two spaces may now hold the same namespace, scope, and scene key. Before the composite
    -- key this pair collided on the scope-derived primary key and one silently overwrote the
    -- other through the upsert's ON CONFLICT clause.
    run conn (Session.script twoSpacesOneScopeKey)

-- | The derivation rule is a guard, not a comment: a turn that disagrees with its session
-- aborts the whole migration instead of quietly persisting a row in the wrong space.
--
-- Tampering after a first successful pass is how the state is reached, because the backfill
-- itself cannot produce it. On the second pass the @IS NULL@ updates match nothing and the
-- validation block is what runs.
testMemorySpaceDriftAborts :: Assertion
testMemorySpaceDriftAborts =
  withPrePartitionDatabase \conn -> do
    partition <- loadMigration memorySpacePartitionMigration
    run conn (Session.script partition)
    run conn (Session.script "UPDATE kiroku.kioku_turns SET memory_space_id = 'space_elsewhere' WHERE turn_id = 't-1'")

    result <- Connection.use conn (Session.script partition)
    case result of
      Right () -> assertFailure "the migration accepted a turn in a different space from its session"
      Left err ->
        assertBool
          ("expected a drift failure, got: " <> show err)
          ("different space from their session" `Text.isInfixOf` Text.pack (show err))

-- | Re-applying the body must be a no-op, which is what makes it safe to re-run after a
-- partially failed deployment.
testMemorySpaceBackfillIdempotent :: Assertion
testMemorySpaceBackfillIdempotent =
  withPrePartitionDatabase \conn -> do
    partition <- loadMigration memorySpacePartitionMigration
    run conn (Session.script partition)
    before <- run conn (Session.statement () kiokuSchemaSnapshot)
    spacesBefore <- run conn (Session.statement () countMemorySpaces)

    run conn (Session.script partition)
    run conn (Session.statement () kiokuSchemaSnapshot) >>= (@?= before)
    run conn (Session.statement () countMemorySpaces) >>= (@?= spacesBefore)

memorySpacePartitionMigration :: FilePath
memorySpacePartitionMigration = "0011-kioku-memory-space-partition.sql"

-- | A fully migrated database rolled back to the shape it had before memory spaces, then
-- seeded with one row in every partitioned table.
--
-- Migration 0011 predates the @kioku@ schema, so it names @kiroku.kioku_*@ throughout. The
-- database has to be walked back past 0012 before 0011 can be tested in the layout it was
-- written for; 'undoSchemaRelocation' is that step. It is a test fixture, not an operator
-- procedure — a released migration is never reversed in a real database.
withPrePartitionDatabase :: (Connection.Connection -> IO a) -> IO a
withPrePartitionDatabase use =
  withPreRelocationDatabase \conn -> do
    run conn (Session.script undoMemorySpacePartition)
    run conn (Session.script prePartitionRows)
    use conn

-- | @DROP COLUMN … CASCADE@ takes the column's indexes and constraints with it, including the
-- composite primary keys, which is why the single-column ones have to be put back by hand.
-- The rest of the DDL below is the pre-partition index set verbatim.
undoMemorySpacePartition :: Text
undoMemorySpacePartition =
  """
  ALTER TABLE kiroku.kioku_memories DROP COLUMN memory_space_id CASCADE;
  ALTER TABLE kiroku.kioku_sessions DROP COLUMN memory_space_id CASCADE;
  ALTER TABLE kiroku.kioku_turns DROP COLUMN memory_space_id CASCADE;
  ALTER TABLE kiroku.kioku_l1_watermarks DROP COLUMN memory_space_id CASCADE;
  ALTER TABLE kiroku.kioku_consolidation_decisions DROP COLUMN memory_space_id CASCADE;
  ALTER TABLE kiroku.kioku_scenes DROP COLUMN memory_space_id CASCADE;
  ALTER TABLE kiroku.kioku_personas DROP COLUMN memory_space_id CASCADE;

  ALTER TABLE kiroku.kioku_scenes ADD CONSTRAINT kioku_scenes_pkey PRIMARY KEY (scene_id);
  ALTER TABLE kiroku.kioku_personas ADD CONSTRAINT kioku_personas_pkey PRIMARY KEY (persona_id);
  ALTER TABLE kiroku.kioku_scenes ADD CONSTRAINT kioku_scenes_scope_scene_key_unique
    UNIQUE NULLS NOT DISTINCT (namespace, scope_kind, scope_ref, scene_key);
  ALTER TABLE kiroku.kioku_personas ADD CONSTRAINT kioku_personas_scope_unique
    UNIQUE NULLS NOT DISTINCT (namespace, scope_kind, scope_ref);

  CREATE INDEX kioku_memories_scope_idx
    ON kiroku.kioku_memories (namespace, scope_kind, scope_ref) WHERE status = 'active';
  CREATE INDEX kioku_memories_type_idx
    ON kiroku.kioku_memories (memory_type) WHERE status = 'active';
  CREATE INDEX kioku_sessions_scope_idx
    ON kiroku.kioku_sessions (namespace, scope_kind, scope_ref);
  CREATE INDEX kioku_sessions_namespace_started_idx
    ON kiroku.kioku_sessions (namespace, started_at DESC);
  CREATE INDEX kioku_sessions_namespace_focus_idx
    ON kiroku.kioku_sessions (namespace, focus, started_at DESC);
  CREATE INDEX kioku_sessions_awaiting_corr_idx
    ON kiroku.kioku_sessions (namespace, awaiting_correlation_key) WHERE status = 'awaiting';
  CREATE INDEX kioku_consolidation_scope_idx
    ON kiroku.kioku_consolidation_decisions (namespace, scope_kind, scope_ref);
  CREATE INDEX kioku_scenes_scope_idx
    ON kiroku.kioku_scenes (namespace, scope_kind, scope_ref);
  """

-- | Eight rows: one per partitioned table, plus a turn whose session does not exist.
prePartitionRows :: Text
prePartitionRows =
  """
  INSERT INTO kiroku.kioku_sessions (session_id, agent_id, focus, namespace, started_at)
  VALUES ('s-1', 'agent', 'focus', 'ns', now());

  INSERT INTO kiroku.kioku_turns (turn_id, session_id, turn_index, role, content, recorded_at)
  VALUES ('t-1', 's-1', 1, 'user', 'hello', now()),
         ('t-orphan', 's-vanished', 1, 'user', 'hello', now());

  INSERT INTO kiroku.kioku_l1_watermarks (session_id, last_turn_index) VALUES ('s-1', 1);

  INSERT INTO kiroku.kioku_memories
    (memory_id, agent_id, session_id, namespace, memory_type, content, created_at, updated_at)
  VALUES ('m-1', 'agent', 's-1', 'ns', 'fact', 'content', now(), now());

  INSERT INTO kiroku.kioku_consolidation_decisions
    (decision_id, session_id, namespace, candidate_content, decision)
  VALUES ('d-1', 's-1', 'ns', 'content', 'store');

  INSERT INTO kiroku.kioku_scenes (scene_id, namespace, scene_key, title, body_md, source_hash)
  VALUES ('kioku_scene:ns:default', 'ns', 'default', 'title', 'body', 'hash');

  INSERT INTO kiroku.kioku_personas (persona_id, namespace, body_md, source_hash)
  VALUES ('kioku_persona:ns', 'ns', 'body', 'hash');
  """

-- | The same scope-derived scene and persona ids, in a second space. Both inserts must
-- succeed; if either the primary key or the scope-uniqueness constraint had kept its old
-- shape, the second space would collide with the first.
twoSpacesOneScopeKey :: Text
twoSpacesOneScopeKey =
  """
  INSERT INTO kiroku.kioku_scenes
    (memory_space_id, scene_id, namespace, scene_key, title, body_md, source_hash)
  VALUES ('space_other', 'kioku_scene:ns:default', 'ns', 'default', 'title', 'body', 'hash');

  INSERT INTO kiroku.kioku_personas (memory_space_id, persona_id, namespace, body_md, source_hash)
  VALUES ('space_other', 'kioku_persona:ns', 'ns', 'body', 'hash');
  """

-- | Every partitioned row, grouped by the space it landed in.
countMemorySpaces :: Statement () [(Text, Int64)]
countMemorySpaces =
  preparable
    """
    SELECT memory_space_id, count(*)
    FROM (
      SELECT memory_space_id FROM kiroku.kioku_memories
      UNION ALL SELECT memory_space_id FROM kiroku.kioku_sessions
      UNION ALL SELECT memory_space_id FROM kiroku.kioku_turns
      UNION ALL SELECT memory_space_id FROM kiroku.kioku_l1_watermarks
      UNION ALL SELECT memory_space_id FROM kiroku.kioku_consolidation_decisions
      UNION ALL SELECT memory_space_id FROM kiroku.kioku_scenes
      UNION ALL SELECT memory_space_id FROM kiroku.kioku_personas
    ) AS partitioned
    GROUP BY memory_space_id
    ORDER BY memory_space_id
    """
    E.noParams
    (D.rowList ((,) <$> D.column (D.nonNullable D.text) <*> D.column (D.nonNullable D.int8)))

selectTurnSpace :: Statement Text (Maybe Text)
selectTurnSpace =
  preparable
    "SELECT memory_space_id FROM kiroku.kioku_turns WHERE turn_id = $1"
    (E.param (E.nonNullable E.text))
    (D.rowMaybe (D.column (D.nonNullable D.text)))

-- | @pg_indexes.indexname@ is a @name@, not a @text@; the cast is what lets hasql decode it.
selectKiokuIndexes :: Statement () [Text]
selectKiokuIndexes =
  preparable
    "SELECT indexname::text FROM pg_indexes WHERE schemaname = 'kiroku'"
    E.noParams
    (D.rowList (D.column (D.nonNullable D.text)))

selectPrimaryKeyColumns :: Statement Text [Text]
selectPrimaryKeyColumns =
  preparable
    """
    SELECT a.attname::text
    FROM pg_constraint c
    JOIN pg_class t ON t.oid = c.conrelid
    JOIN pg_namespace n ON n.oid = t.relnamespace
    CROSS JOIN LATERAL unnest(c.conkey) WITH ORDINALITY AS k(attnum, ordinality)
    JOIN pg_attribute a ON a.attrelid = t.oid AND a.attnum = k.attnum
    WHERE c.contype = 'p' AND n.nspname = 'kiroku' AND t.relname = $1
    ORDER BY k.ordinality
    """
    (E.param (E.nonNullable E.text))
    (D.rowList (D.column (D.nonNullable D.text)))

kiokuSchemaSnapshot :: Statement () Text
kiokuSchemaSnapshot =
  preparable
    """
    SELECT md5(
      coalesce((SELECT string_agg(table_name || '.' || column_name || ':' || data_type || ':' || is_nullable,
                                  E'\n' ORDER BY table_name, ordinal_position)
                  FROM information_schema.columns
                 WHERE table_schema = 'kiroku' AND table_name LIKE 'kioku\\_%'), '')
      || coalesce((SELECT string_agg(indexname || ':' || indexdef, E'\n' ORDER BY indexname)
                     FROM pg_indexes
                    WHERE schemaname = 'kiroku' AND tablename LIKE 'kioku\\_%'), ''))
    """
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.text)))

-- * The projection schema relocation

-- | The seven relations Kioku owns: the name migration 0011 left them under, and the name
-- migration 0012 puts them under. The schema changes with the name — @kiroku.kioku_memories@
-- becomes @kioku.memories@ — because the schema now supplies the namespace the prefix used to.
relocatedRelations :: [(Text, Text)]
relocatedRelations =
  [ ("kioku_memories", "memories"),
    ("kioku_sessions", "sessions"),
    ("kioku_turns", "turns"),
    ("kioku_l1_watermarks", "l1_watermarks"),
    ("kioku_consolidation_decisions", "consolidation_decisions"),
    ("kioku_scenes", "scenes"),
    ("kioku_personas", "personas")
  ]

relocationMigration :: FilePath
relocationMigration = "0012-relocate-projections-to-kioku-schema.sql"

-- | What 'projectionLayout' must report once the relocation has run: seven ordinary tables in
-- @kioku@, and nothing at all left behind in @kiroku@ under the old prefix.
targetProjectionLayout :: [(Text, Text, Text)]
targetProjectionLayout =
  [("kioku", target, "r") | target <- sort (snd <$> relocatedRelations)]

-- | Every relation that could occupy one of the fourteen names this migration cares about.
--
-- Indexes are excluded deliberately: they share PostgreSQL's relation namespace, so the
-- migration itself has to treat an index named @kioku.memories@ as a collision, but listing the
-- twenty-odd projection indexes here would drown the layout the assertions are about. The
-- relkind travels with each row so a view squatting on a target name is visible as a view.
projectionLayout :: Statement () [(Text, Text, Text)]
projectionLayout =
  preparable
    """
    SELECT n.nspname::text, c.relname::text, c.relkind::text
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE c.relkind IN ('r', 'v', 'm', 'f', 'p')
      AND (n.nspname = 'kioku'
           OR (n.nspname = 'kiroku' AND c.relname LIKE 'kioku\\_%'))
    ORDER BY n.nspname COLLATE "C", c.relname COLLATE "C"
    """
    E.noParams
    ( D.rowList
        ( (,,)
            <$> D.column (D.nonNullable D.text)
            <*> D.column (D.nonNullable D.text)
            <*> D.column (D.nonNullable D.text)
        )
    )

-- | A fresh database must land in the target layout with nothing left in the event store's
-- schema. This is the whole point of the migration stated as a catalog fact.
testRelocatedFreshLayout :: Assertion
testRelocatedFreshLayout =
  withKiokuMigratedDatabase \connStr ->
    query connStr projectionLayout >>= (@?= targetProjectionLayout)

-- | The adoption case: a host that already runs Kiroku, and whose ledger therefore holds the
-- Kiroku component and nothing else.
--
-- pg-migrate identities are component-qualified, so Kioku's composed plan recognises those rows
-- as its own first component, verifies their checksums, and skips them. Nothing about the event
-- store is re-run or rewritten; only the missing Keiro and Kioku components apply. A host that
-- also has its own migration component is a different case on purpose — the standalone runner
-- rejects a ledger row outside its plan, and that host must compose one complete plan instead.
testKirokuOnlyAdoption :: Assertion
testKirokuOnlyAdoption =
  withBareDatabase \connStr -> do
    let settings = Settings.connectionString connStr
    kirokuOnly <- kirokuOnlyPlan
    full <- either (fail . show) pure kiokuMigrationPlan

    kirokuReport <- runMigrationPlan defaultRunOptions settings kirokuOnly >>= either (assertFailure . show) pure
    length (appliedNow kirokuReport) @?= 17
    ledgerBefore <- query connStr kirokuLedgerSnapshot

    adoption <- runMigrationPlan defaultRunOptions settings full >>= either (assertFailure . show) pure
    let MigrationReport {results = adoptionResults} = adoption
    length [() | MigrationResult {outcome = AlreadyApplied} <- toList adoptionResults] @?= 17
    length [() | MigrationResult {outcome = AppliedNow} <- toList adoptionResults] @?= 52

    -- Verified and skipped, never re-executed: the stored rows keep their checksums and their
    -- original application timestamps.
    query connStr kirokuLedgerSnapshot >>= (@?= ledgerBefore)

    -- Kioku adopted the host's event store rather than standing up a second one beside it.
    query connStr eventStoreRelationsExist >>= (@?= True)
    query connStr projectionLayout >>= (@?= targetProjectionLayout)

    verification <- verifyMigrationPlan defaultRunOptions settings full >>= either (assertFailure . show) pure
    let VerificationReport {issues = adoptionIssues, appliedMigrations, pendingMigrations, unknownMigrations} = verification
    adoptionIssues @?= []
    length appliedMigrations @?= 69
    pendingMigrations @?= []
    unknownMigrations @?= []

-- | The Kiroku component on its own, which is what an existing Kiroku host's database has
-- applied before it adopts Kioku.
kirokuOnlyPlan :: IO MigrationPlan
kirokuOnlyPlan = do
  component <- either (fail . show) pure KirokuMigrations.kirokuMigrations
  either (fail . show) pure (migrationPlan (component :| []))

kirokuLedgerSnapshot :: Statement () Text
kirokuLedgerSnapshot =
  preparable
    """
    SELECT coalesce(
      string_agg(migration || ':' || encode(checksum, 'hex') || ':' || status
                   || ':' || started_at::text || ':' || coalesce(finished_at::text, ''),
                 E'\n' ORDER BY position),
      '')
    FROM pgmigrate.migrations
    WHERE component = 'kiroku'
    """
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.text)))

eventStoreRelationsExist :: Statement () Bool
eventStoreRelationsExist =
  preparable
    "SELECT to_regclass('kiroku.events') IS NOT NULL AND to_regclass('kiroku.streams') IS NOT NULL"
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.bool)))

-- | The data-bearing upgrade. @ALTER TABLE … SET SCHEMA@ and @… RENAME TO@ are catalog metadata
-- edits, so the table keeps its object identity — and that is the claim worth asserting, because
-- a relocation implemented as create-copy-drop would pass a row-count check and still silently
-- rebuild every index and drop every grant.
testRelocationPreservesTables :: Assertion
testRelocationPreservesTables =
  withPreRelocationDatabase \conn -> do
    relocation <- loadMigration relocationMigration
    run conn (Session.script relocationSeedRows)

    oidsBefore <- run conn (Session.statement () oldLayoutTableOids)
    rowsBefore <- run conn (Session.statement () oldLayoutRowCounts)
    attachmentsBefore <- run conn (Session.statement () oldLayoutAttachments)
    length oidsBefore @?= 7
    rowsBefore @?= [(target, 1) | target <- sort (snd <$> relocatedRelations)]

    run conn (Session.script relocation)

    run conn (Session.statement () projectionLayout) >>= (@?= targetProjectionLayout)
    run conn (Session.statement () newLayoutTableOids) >>= (@?= oidsBefore)
    run conn (Session.statement () newLayoutRowCounts) >>= (@?= rowsBefore)
    run conn (Session.statement () newLayoutAttachments) >>= (@?= attachmentsBefore)

-- | Rerunning the body against the finished layout is the second of the migration's only two
-- accepted states, and it must not so much as touch a catalog row.
testRelocationRerunIsNoOp :: Assertion
testRelocationRerunIsNoOp =
  withKiokuMigratedDatabase \connStr ->
    withConnection connStr \conn -> do
      relocation <- loadMigration relocationMigration
      oidsBefore <- run conn (Session.statement () newLayoutTableOids)
      attachmentsBefore <- run conn (Session.statement () newLayoutAttachments)

      run conn (Session.script relocation)

      run conn (Session.statement () projectionLayout) >>= (@?= targetProjectionLayout)
      run conn (Session.statement () newLayoutTableOids) >>= (@?= oidsBefore)
      run conn (Session.statement () newLayoutAttachments) >>= (@?= attachmentsBefore)

-- | Every layout other than wholly-old and wholly-new is refused before a single table moves.
--
-- The migration is transactional, so \"refused\" has to mean the catalog is bit-for-bit what it
-- was before the attempt — not merely that an error was reported after a partial move.
assertRelocationAborts :: Text -> Assertion
assertRelocationAborts damage =
  withPreRelocationDatabase \conn -> do
    relocation <- loadMigration relocationMigration
    run conn (Session.script damage)
    before <- run conn (Session.statement () projectionLayout)

    result <- Connection.use conn (Session.script relocation)
    case result of
      Right () -> assertFailure "the relocation accepted a layout that is neither wholly old nor wholly new"
      Left err ->
        assertBool
          ("expected a layout refusal, got: " <> show err)
          ("refusing to relocate" `Text.isInfixOf` Text.pack (show err))

    run conn (Session.statement () projectionLayout) >>= (@?= before)

moveOneTableForward :: Text
moveOneTableForward =
  """
  ALTER TABLE kiroku.kioku_turns SET SCHEMA kioku;
  ALTER TABLE kioku.kioku_turns RENAME TO turns;
  """

dropOneSourceTable :: Text
dropOneSourceTable = "DROP TABLE kiroku.kioku_personas"

occupyTargetWithTable :: Text
occupyTargetWithTable = "CREATE TABLE kioku.memories (placeholder text)"

occupyTargetWithView :: Text
occupyTargetWithView = "CREATE VIEW kioku.scenes AS SELECT 1 AS placeholder"

-- | A fully migrated database put back into the layout migration 0011 left behind: the seven
-- tables in @kiroku@ under their @kioku_@ names. The empty @kioku@ schema stays, which is also
-- the state a host is in if it created the schema ahead of the upgrade.
withPreRelocationDatabase :: (Connection.Connection -> IO a) -> IO a
withPreRelocationDatabase use =
  withKiokuMigratedDatabase \connStr ->
    withConnection connStr \conn -> do
      run conn (Session.script undoSchemaRelocation)
      use conn

undoSchemaRelocation :: Text
undoSchemaRelocation =
  """
  ALTER TABLE kioku.memories RENAME TO kioku_memories;
  ALTER TABLE kioku.kioku_memories SET SCHEMA kiroku;
  ALTER TABLE kioku.sessions RENAME TO kioku_sessions;
  ALTER TABLE kioku.kioku_sessions SET SCHEMA kiroku;
  ALTER TABLE kioku.turns RENAME TO kioku_turns;
  ALTER TABLE kioku.kioku_turns SET SCHEMA kiroku;
  ALTER TABLE kioku.l1_watermarks RENAME TO kioku_l1_watermarks;
  ALTER TABLE kioku.kioku_l1_watermarks SET SCHEMA kiroku;
  ALTER TABLE kioku.consolidation_decisions RENAME TO kioku_consolidation_decisions;
  ALTER TABLE kioku.kioku_consolidation_decisions SET SCHEMA kiroku;
  ALTER TABLE kioku.scenes RENAME TO kioku_scenes;
  ALTER TABLE kioku.kioku_scenes SET SCHEMA kiroku;
  ALTER TABLE kioku.personas RENAME TO kioku_personas;
  ALTER TABLE kioku.kioku_personas SET SCHEMA kiroku;
  """

-- | One row in each of the seven relations, in the pre-relocation layout. Each carries a memory
-- space, because this database is already past migration 0011.
relocationSeedRows :: Text
relocationSeedRows =
  """
  INSERT INTO kiroku.kioku_sessions
    (memory_space_id, session_id, agent_id, focus, namespace, started_at)
  VALUES ('space_a', 's-1', 'agent', 'focus', 'ns', now());

  INSERT INTO kiroku.kioku_turns
    (memory_space_id, turn_id, session_id, turn_index, role, content, recorded_at)
  VALUES ('space_a', 't-1', 's-1', 1, 'user', 'hello', now());

  INSERT INTO kiroku.kioku_l1_watermarks (memory_space_id, session_id, last_turn_index)
  VALUES ('space_a', 's-1', 1);

  INSERT INTO kiroku.kioku_memories
    (memory_space_id, memory_id, agent_id, session_id, namespace, memory_type,
     content, created_at, updated_at)
  VALUES ('space_a', 'm-1', 'agent', 's-1', 'ns', 'fact', 'content', now(), now());

  INSERT INTO kiroku.kioku_consolidation_decisions
    (memory_space_id, decision_id, session_id, namespace, candidate_content, decision)
  VALUES ('space_a', 'd-1', 's-1', 'ns', 'content', 'store');

  INSERT INTO kiroku.kioku_scenes
    (memory_space_id, scene_id, namespace, scene_key, title, body_md, source_hash)
  VALUES ('space_a', 'kioku_scene:ns:default', 'ns', 'default', 'title', 'body', 'hash');

  INSERT INTO kiroku.kioku_personas
    (memory_space_id, persona_id, namespace, body_md, source_hash)
  VALUES ('space_a', 'kioku_persona:ns', 'ns', 'body', 'hash');
  """

oldLayoutTableOids :: Statement () [(Text, Int64)]
oldLayoutTableOids =
  preparable
    """
    SELECT substr(c.relname, 7)::text, c.oid::int8
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'kiroku' AND c.relkind = 'r' AND c.relname LIKE 'kioku\\_%'
    ORDER BY substr(c.relname, 7) COLLATE "C"
    """
    E.noParams
    (D.rowList ((,) <$> D.column (D.nonNullable D.text) <*> D.column (D.nonNullable D.int8)))

newLayoutTableOids :: Statement () [(Text, Int64)]
newLayoutTableOids =
  preparable
    """
    SELECT c.relname::text, c.oid::int8
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'kioku' AND c.relkind = 'r'
    ORDER BY c.relname COLLATE "C"
    """
    E.noParams
    (D.rowList ((,) <$> D.column (D.nonNullable D.text) <*> D.column (D.nonNullable D.int8)))

oldLayoutRowCounts :: Statement () [(Text, Int64)]
oldLayoutRowCounts =
  preparable
    """
    SELECT relation, row_count
    FROM (
      SELECT 'consolidation_decisions'::text AS relation, count(*) AS row_count FROM kiroku.kioku_consolidation_decisions
      UNION ALL SELECT 'l1_watermarks'::text, count(*) FROM kiroku.kioku_l1_watermarks
      UNION ALL SELECT 'memories'::text, count(*) FROM kiroku.kioku_memories
      UNION ALL SELECT 'personas'::text, count(*) FROM kiroku.kioku_personas
      UNION ALL SELECT 'scenes'::text, count(*) FROM kiroku.kioku_scenes
      UNION ALL SELECT 'sessions'::text, count(*) FROM kiroku.kioku_sessions
      UNION ALL SELECT 'turns'::text, count(*) FROM kiroku.kioku_turns
    ) AS counts
    ORDER BY relation COLLATE "C"
    """
    E.noParams
    (D.rowList ((,) <$> D.column (D.nonNullable D.text) <*> D.column (D.nonNullable D.int8)))

newLayoutRowCounts :: Statement () [(Text, Int64)]
newLayoutRowCounts =
  preparable
    """
    SELECT relation, row_count
    FROM (
      SELECT 'consolidation_decisions'::text AS relation, count(*) AS row_count FROM kioku.consolidation_decisions
      UNION ALL SELECT 'l1_watermarks'::text, count(*) FROM kioku.l1_watermarks
      UNION ALL SELECT 'memories'::text, count(*) FROM kioku.memories
      UNION ALL SELECT 'personas'::text, count(*) FROM kioku.personas
      UNION ALL SELECT 'scenes'::text, count(*) FROM kioku.scenes
      UNION ALL SELECT 'sessions'::text, count(*) FROM kioku.sessions
      UNION ALL SELECT 'turns'::text, count(*) FROM kioku.turns
    ) AS counts
    ORDER BY relation COLLATE "C"
    """
    E.noParams
    (D.rowList ((,) <$> D.column (D.nonNullable D.text) <*> D.column (D.nonNullable D.int8)))

-- | Everything PostgreSQL is supposed to carry along with a table when it changes schema and
-- name: its owner, its table grants, the names of its indexes, and the full text of its
-- constraints. None of Kioku's seven constraints names a schema, so their definitions are
-- expected to be identical on both sides of the move rather than merely similar.
tableAttachmentsSql :: Text -> Text -> Text
tableAttachmentsSql schema shortName =
  "SELECT "
    <> shortName
    <> "::text,\n\
       \       (pg_catalog.pg_get_userbyid(c.relowner)\n\
       \         || '|' || coalesce(c.relacl::text, '')\n\
       \         || '|' || coalesce((SELECT string_agg(i.relname, ',' ORDER BY i.relname COLLATE \"C\")\n\
       \                               FROM pg_catalog.pg_index x\n\
       \                               JOIN pg_catalog.pg_class i ON i.oid = x.indexrelid\n\
       \                              WHERE x.indrelid = c.oid), '')\n\
       \         || '|' || coalesce((SELECT string_agg(con.conname || '=' || pg_catalog.pg_get_constraintdef(con.oid),\n\
       \                                               ',' ORDER BY con.conname COLLATE \"C\")\n\
       \                               FROM pg_catalog.pg_constraint con\n\
       \                              WHERE con.conrelid = c.oid), ''))::text\n\
       \FROM pg_catalog.pg_class c\n\
       \JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace\n\
       \WHERE n.nspname = '"
    <> schema
    <> "' AND c.relkind = 'r'"
    <> (if schema == "kiroku" then " AND c.relname LIKE 'kioku\\_%'" else "")
    <> "\nORDER BY "
    <> shortName
    <> " COLLATE \"C\""

oldLayoutAttachments :: Statement () [(Text, Text)]
oldLayoutAttachments =
  preparable
    (tableAttachmentsSql "kiroku" "substr(c.relname, 7)")
    E.noParams
    (D.rowList ((,) <$> D.column (D.nonNullable D.text) <*> D.column (D.nonNullable D.text)))

newLayoutAttachments :: Statement () [(Text, Text)]
newLayoutAttachments =
  preparable
    (tableAttachmentsSql "kioku" "c.relname")
    E.noParams
    (D.rowList ((,) <$> D.column (D.nonNullable D.text) <*> D.column (D.nonNullable D.text)))

-- * The downstream Codd cutover rehearsal

-- | Exercise the operator runbook against the exact 30 historical migration
-- payloads from the pinned cohort. The fixture deliberately starts with Keiro's
-- tables in @kiroku@ and sentinel Codd filenames, then runs the two filename
-- fixups and schema relocation before importing history.
testCoddCohortImport :: Assertion
testCoddCohortImport =
  withBareDatabase \connStr -> do
    plan <- either (fail . show) pure kiokuMigrationPlan
    fixture <- Text.IO.readFile "test/fixtures/pre-cutover-schema.sql"
    let legacyNames = fixtureMigrationNames fixture
        settings = Settings.connectionString connStr
        provider = connectionProviderFromSettings settings
    length legacyNames @?= 30

    kirokuFixup <- Text.IO.readFile "codd-upgrade/realign-kiroku-migration-timestamps.sql"
    keiroFixup <- Text.IO.readFile "codd-upgrade/realign-keiro-migration-timestamps.sql"
    relocation <- Text.IO.readFile "codd-upgrade/relocate-keiro-tables-to-keiro-schema.sql"
    withConnection connStr \conn -> do
      run conn (Session.script fixture)
      run conn (Session.script (coddV5Ledger legacyNames))
      run conn (Session.script kirokuFixup)
      run conn (Session.script keiroFixup)
      run conn (Session.script relocation)
      run conn (Session.script seedSessionRegistry)

    beforeSource <- query connStr coddSnapshotStatement
    beforeSchema <- query connStr cohortSchemaSnapshotStatement
    query connStr forwardMigrationEffectCountStatement >>= (@?= 0)

    sourceConfig <-
      either
        (assertFailure . show)
        pure
        (cohortCoddSourceConfig provider False "Codd cohort rehearsal" Confirmed)
    first <-
      importCoddHistoryWithValidators
        (withEquivalentHistory AllowEquivalentHistory defaultImportOptions)
        cohortCoddStateValidators
        sourceConfig
        provider
        plan
        cohortCoddHistoryMappings
        >>= either (assertFailure . show) pure
    importOutcomes first @?= replicate 30 Imported
    query connStr importedLedgerCountsStatement >>= (@?= (30, 30))
    query connStr coddSnapshotStatement >>= (@?= beforeSource)
    query connStr cohortSchemaSnapshotStatement >>= (@?= beforeSchema)
    query connStr forwardMigrationEffectCountStatement >>= (@?= 0)

    second <-
      importCoddHistoryWithValidators
        (withEquivalentHistory AllowEquivalentHistory defaultImportOptions)
        cohortCoddStateValidators
        sourceConfig
        provider
        plan
        cohortCoddHistoryMappings
        >>= either (assertFailure . show) pure
    importOutcomes second @?= replicate 30 AlreadyImported

    migrated <- runMigrationPlan defaultRunOptions settings plan >>= either (assertFailure . show) pure
    let MigrationReport {results = migratedResults} = migrated
    appliedNow migrated @?= expectedForwardMigrationIds
    length [() | MigrationResult {outcome = AlreadyApplied} <- toList migratedResults] @?= 30
    query connStr forwardMigrationEffectCountStatement >>= (@?= 6)
    query connStr projectionLayout >>= (@?= targetProjectionLayout)

    verification <- verifyMigrationPlan defaultRunOptions settings plan >>= either (assertFailure . show) pure
    let VerificationReport {issues = verificationIssues, appliedMigrations, pendingMigrations, unknownMigrations} = verification
    verificationIssues @?= []
    length appliedMigrations @?= 69
    pendingMigrations @?= []
    unknownMigrations @?= []

    repeated <- runMigrationPlan defaultRunOptions settings plan >>= either (assertFailure . show) pure
    let MigrationReport {results = repeatedResults} = repeated
    length [() | MigrationResult {outcome = AlreadyApplied} <- toList repeatedResults] @?= 69
    length [() | MigrationResult {outcome = AppliedNow} <- toList repeatedResults] @?= 0

testSchemaConvergence :: Assertion
testSchemaConvergence = do
  fresh <- withKiokuMigratedDatabase (\connStr -> query connStr kiokuSchemaSnapshotStatement)
  upgraded <- withSupportedCoddUpgrade (\connStr -> query connStr kiokuSchemaSnapshotStatement)
  upgraded @?= fresh
  checksumHex (Text.Encoding.encodeUtf8 fresh) @?= expectedKiokuSchemaChecksum

withSupportedCoddUpgrade :: (Text -> IO a) -> IO a
withSupportedCoddUpgrade use =
  withBareDatabase \connStr -> do
    plan <- either (fail . show) pure kiokuMigrationPlan
    fixture <- Text.IO.readFile "test/fixtures/pre-cutover-schema.sql"
    let legacyNames = fixtureMigrationNames fixture
        settings = Settings.connectionString connStr
        provider = connectionProviderFromSettings settings
    kirokuFixup <- Text.IO.readFile "codd-upgrade/realign-kiroku-migration-timestamps.sql"
    keiroFixup <- Text.IO.readFile "codd-upgrade/realign-keiro-migration-timestamps.sql"
    relocation <- Text.IO.readFile "codd-upgrade/relocate-keiro-tables-to-keiro-schema.sql"
    withConnection connStr \conn -> do
      run conn (Session.script fixture)
      run conn (Session.script (coddV5Ledger legacyNames))
      run conn (Session.script kirokuFixup)
      run conn (Session.script keiroFixup)
      run conn (Session.script relocation)
      run conn (Session.script seedSessionRegistry)
    sourceConfig <-
      either
        (assertFailure . show)
        pure
        (cohortCoddSourceConfig provider False "schema convergence rehearsal" Confirmed)
    _ <-
      importCoddHistoryWithValidators
        (withEquivalentHistory AllowEquivalentHistory defaultImportOptions)
        cohortCoddStateValidators
        sourceConfig
        provider
        plan
        cohortCoddHistoryMappings
        >>= either (assertFailure . show) pure
    _ <- runMigrationPlan defaultRunOptions settings plan >>= either (assertFailure . show) pure
    use connStr

expectedKiokuSchemaChecksum :: Text
expectedKiokuSchemaChecksum = "793da81763342806e2e29ea71b4fe17b5d620052dca23be355b8602bc61d6fbc"

kiokuSchemaSnapshotStatement :: Statement () Text
kiokuSchemaSnapshotStatement =
  preparable
    """
    WITH facts AS (
      SELECT 'relation|' || c.relname::text || '|' || c.relkind::text AS fact
      FROM pg_catalog.pg_class c
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'kioku' AND c.relkind IN ('r', 'p')

      UNION ALL

      SELECT 'column|' || c.relname::text || '|' || a.attnum::text || '|'
             || a.attname::text || '|' || pg_catalog.format_type(a.atttypid, a.atttypmod)
             || '|' || a.attnotnull::text || '|'
             || coalesce(pg_catalog.pg_get_expr(d.adbin, d.adrelid, true), '')
      FROM pg_catalog.pg_class c
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      JOIN pg_catalog.pg_attribute a ON a.attrelid = c.oid
      LEFT JOIN pg_catalog.pg_attrdef d ON d.adrelid = c.oid AND d.adnum = a.attnum
      WHERE n.nspname = 'kioku' AND c.relkind IN ('r', 'p')
        AND a.attnum > 0 AND NOT a.attisdropped

      UNION ALL

      SELECT 'constraint|' || c.relname::text || '|' || con.conname::text || '|'
             || con.contype::text || '|'
             || pg_catalog.regexp_replace(pg_catalog.pg_get_constraintdef(con.oid, true), '\\s+', ' ', 'g')
      FROM pg_catalog.pg_constraint con
      JOIN pg_catalog.pg_class c ON c.oid = con.conrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'kioku'

      UNION ALL

      SELECT 'index|' || table_class.relname::text || '|' || index_class.relname::text || '|'
             || pg_catalog.regexp_replace(pg_catalog.pg_get_indexdef(index_class.oid), '\\s+', ' ', 'g')
      FROM pg_catalog.pg_index i
      JOIN pg_catalog.pg_class index_class ON index_class.oid = i.indexrelid
      JOIN pg_catalog.pg_class table_class ON table_class.oid = i.indrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = table_class.relnamespace
      WHERE n.nspname = 'kioku'
    )
    SELECT coalesce(string_agg(fact, E'\n' ORDER BY fact COLLATE "C"), '')
    FROM facts
    """
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.text)))

fixtureMigrationNames :: Text -> [FilePath]
fixtureMigrationNames =
  fmap (Text.unpack . Text.takeWhile (/= ' '))
    . mapMaybe (Text.stripPrefix "-- BEGIN ")
    . Text.lines

coddV5Ledger :: [FilePath] -> Text
coddV5Ledger filenames =
  Text.unlines
    [ "CREATE SCHEMA codd;",
      "CREATE TABLE codd.sql_migrations (",
      "  id serial PRIMARY KEY,",
      "  migration_timestamp timestamptz NOT NULL UNIQUE,",
      "  applied_at timestamptz,",
      "  name text NOT NULL UNIQUE,",
      "  application_duration interval,",
      "  num_applied_statements int,",
      "  no_txn_failed_at timestamptz,",
      "  txnid bigint,",
      "  connid int",
      ");",
      "INSERT INTO codd.sql_migrations (migration_timestamp, applied_at, name, num_applied_statements)",
      "SELECT timestamptz '2024-01-01 00:00:00+00' + ordinal * interval '1 second',",
      "       timestamptz '2024-01-02 00:00:00+00' + ordinal * interval '1 second',",
      "       name, 1",
      "FROM unnest(ARRAY[" <> Text.intercalate "," (sqlString . Text.pack <$> filenames) <> "]::text[])",
      "  WITH ORDINALITY AS historical(name, ordinal);"
    ]

sqlString :: Text -> Text
sqlString value = "'" <> Text.replace "'" "''" value <> "'"

seedSessionRegistry :: Text
seedSessionRegistry =
  """
  INSERT INTO keiro.keiro_read_models (name, version, shape_hash, last_built_at, status)
  SELECT name, 3, 'kioku-session-v3', now(), 'live'
  FROM unnest(ARRAY[
    'kioku-session-by-id',
    'kioku-sessions-by-namespace',
    'kioku-sessions-by-scope',
    'kioku-sessions-by-focus',
    'kioku-sessions-by-started-range',
    'kioku-session-chain',
    'kioku-session-delegation-children',
    'kioku-sessions-awaiting-by-correlation-key'
  ]) AS session_models(name)
  ON CONFLICT (name) DO UPDATE
    SET version = EXCLUDED.version,
        shape_hash = EXCLUDED.shape_hash,
        status = EXCLUDED.status;
  """

importOutcomes :: HistoryImportReport -> [HistoryImportOutcome]
importOutcomes HistoryImportReport {importResults} = importOutcome <$> toList importResults

appliedNow :: MigrationReport -> [MigrationId]
appliedNow MigrationReport {results} =
  [migration | MigrationResult {migration, outcome = AppliedNow} <- toList results]

expectedForwardMigrationIds :: [MigrationId]
expectedForwardMigrationIds =
  expectRight
    <$> [ migrationId "kiroku" "0007-stream-truncate-before",
          migrationId "kiroku" "0008-schema-management-comment",
          migrationId "kiroku" "0009",
          migrationId "kiroku" "0010",
          migrationId "kiroku" "0011",
          migrationId "kiroku" "0012",
          migrationId "kiroku" "0013",
          migrationId "kiroku" "0014",
          migrationId "kiroku" "0015",
          migrationId "kiroku" "0016",
          migrationId "kiroku" "0017",
          migrationId "keiro" "0015-keiro-outbox-claim-order-index",
          migrationId "keiro" "0016-keiro-inbox-drop-received-idx",
          migrationId "keiro" "0017-schema-management-comment",
          migrationId "keiro" "0018",
          migrationId "keiro" "0019-keiro-snapshots-state-shape-hash",
          migrationId "keiro" "0020-keiro-workflow-children-failure-reason",
          migrationId "keiro" "0021-keiro-workflows-exact-discovery",
          migrationId "keiro" "0022",
          migrationId "keiro" "0023",
          migrationId "keiro" "0024",
          migrationId "keiro" "0025",
          migrationId "keiro" "0026",
          migrationId "keiro" "0027",
          migrationId "keiro" "0028",
          migrationId "keiro" "0029",
          migrationId "keiro" "0030",
          migrationId "keiro" "0031",
          migrationId "keiro" "0032",
          migrationId "keiro" "0033",
          migrationId "keiro" "0034",
          migrationId "keiro" "0035",
          migrationId "keiro" "0036",
          migrationId "keiro" "0037",
          migrationId "kioku" "0011-kioku-memory-space-partition",
          migrationId "kioku" "0012-relocate-projections-to-kioku-schema",
          migrationId "kioku" "0013-partition-aware-fts-index",
          migrationId "kioku" "0014-bounded-session-memory-pages",
          migrationId "kioku" "0015-active-memory-recency"
        ]

expectRight :: (Show error) => Either error value -> value
expectRight = either (error . show) id

importedLedgerCountsStatement :: Statement () (Int64, Int64)
importedLedgerCountsStatement =
  preparable
    "SELECT (SELECT count(*) FROM pgmigrate.migrations WHERE status = 'applied'), (SELECT count(*) FROM pgmigrate.history_imports)"
    E.noParams
    (D.singleRow ((,) <$> required D.int8 <*> required D.int8))
  where
    required = D.column . D.nonNullable

coddSnapshotStatement :: Statement () (Int64, Text)
coddSnapshotStatement =
  preparable
    "SELECT count(*), string_agg(name, ',' ORDER BY name) FROM codd.sql_migrations"
    E.noParams
    (D.singleRow ((,) <$> required D.int8 <*> required D.text))
  where
    required = D.column . D.nonNullable

cohortSchemaSnapshotStatement :: Statement () Text
cohortSchemaSnapshotStatement =
  preparable
    """
    SELECT md5(string_agg(
      table_schema || '.' || table_name || '.' || column_name || ':' || data_type || ':' || is_nullable || ':' || coalesce(column_default, ''),
      E'\n' ORDER BY table_schema, table_name, ordinal_position))
    FROM information_schema.columns
    WHERE table_schema IN ('kiroku', 'keiro')
    """
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.text)))

forwardMigrationEffectCountStatement :: Statement () Int64
forwardMigrationEffectCountStatement =
  preparable
    """
    SELECT (
      (EXISTS (SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'kiroku' AND table_name = 'streams' AND column_name = 'truncate_before'))::int
      + (coalesce(obj_description(to_regnamespace('kiroku'), 'pg_namespace'), '') =
          'Managed by pg-migrate component kiroku through 0017')::int
      + (to_regclass('keiro.keiro_outbox_claim_order_idx') IS NOT NULL)::int
      + (to_regclass('keiro.keiro_inbox_received_idx') IS NULL)::int
      + (coalesce(obj_description(to_regnamespace('keiro'), 'pg_namespace'), '') =
          'Managed by pg-migrate component keiro through 0017-schema-management-comment')::int
      + (to_regclass('kioku.memories') IS NOT NULL
          AND to_regclass('kiroku.kioku_memories') IS NULL)::int
    )::bigint
    """
    E.noParams
    (D.singleRow (D.column (D.nonNullable D.int8)))

-- * Harness

withBareConnection :: (Connection.Connection -> IO a) -> IO a
withBareConnection use = withBareDatabase \connStr -> withConnection connStr use

withConnection :: Text -> (Connection.Connection -> IO a) -> IO a
withConnection connStr =
  bracket
    ( Connection.acquire (Settings.connectionString connStr)
        >>= either (\err -> assertFailure ("could not connect: " <> show err)) pure
    )
    Connection.release

run :: Connection.Connection -> Session a -> IO a
run conn session =
  Connection.use conn session
    >>= either (\err -> assertFailure (show err)) pure

query :: Text -> Statement () a -> IO a
query connStr statement = withConnection connStr \conn -> run conn (Session.statement () statement)

-- The previous released Kioku manifest prefix is preserved byte-for-byte. With
-- the current upstream schema already installed, only the appended index runs.
testRecencyUpgrade :: Assertion
testRecencyUpgrade = withBareDatabase $ \connStr -> do
  let settings = Settings.connectionString connStr
  entries <- checkMigrationManifest "migrations/manifest" >>= either (assertFailure . show) pure
  let prefix = takeWhile ((/= "0015-active-memory-recency.sql") . fst) (toList entries)
  length prefix @?= 14
  oldKioku <- either (assertFailure . show) pure (migrationComponentFromEmbeddedSql "kioku" (Set.singleton "keiro") (case prefix of first : rest -> first :| rest; [] -> error "empty historical prefix"))
  kiroku <- either (assertFailure . show) pure KirokuMigrations.kirokuMigrations
  keiro <- either (assertFailure . show) pure KeiroMigrations.keiroMigrations
  old <- either (assertFailure . show) pure (migrationPlan (kiroku :| [keiro, oldKioku]))
  current <- either (assertFailure . show) pure kiokuMigrationPlan
  initial <- runMigrationPlan defaultRunOptions settings old >>= either (assertFailure . show) pure
  length (appliedNow initial) @?= 68
  withConnection connStr $ \conn ->
    run
      conn
      ( Session.script
          """
          INSERT INTO kioku.memories
            (memory_space_id,memory_id,agent_id,namespace,memory_type,content,priority,confidence,tags,status,created_at,updated_at)
          VALUES ('upgrade-space','upgrade-memory','upgrade','upgrade','fact','complete 記憶',50,'high','["tag","長い"]','active','2026-01-01','2026-01-01');
          """
      )
  let snapshot = preparable "SELECT row_to_json(m)::text FROM kioku.memories m WHERE memory_id='upgrade-memory'" E.noParams (D.singleRow (D.column (D.nonNullable D.text)))
  before <- query connStr snapshot
  oldSchema <- query connStr kiokuSchemaSnapshotStatement
  checksumHex (Text.Encoding.encodeUtf8 oldSchema) @?= "54fa912ca9f6332cb30ed604eaca9e4fdf25d38c09efc74bd1a5b5760273a112"
  migrated <- runMigrationPlan defaultRunOptions settings current >>= either (assertFailure . show) pure
  appliedNow migrated @?= [expectRight (migrationId "kioku" "0015-active-memory-recency")]
  query connStr snapshot >>= (@?= before)
  newSchema <- query connStr kiokuSchemaSnapshotStatement
  let oldFacts = Text.lines oldSchema
      newFacts = Text.lines newSchema
      addedFacts = filter (`notElem` oldFacts) newFacts
  length addedFacts @?= 1
  assertBool "only the recency index is added" (all (Text.isPrefixOf "index|memories|memories_space_active_recency_idx|") addedFacts)
  filter (`notElem` addedFacts) newFacts @?= oldFacts
  checksumHex (Text.Encoding.encodeUtf8 newSchema) @?= expectedKiokuSchemaChecksum
  indexExists <- query connStr (preparable "SELECT to_regclass('kioku.memories_space_active_recency_idx') IS NOT NULL" E.noParams (D.singleRow (D.column (D.nonNullable D.bool))))
  indexExists @?= True
  repeated <- runMigrationPlan defaultRunOptions settings current >>= either (assertFailure . show) pure
  appliedNow repeated @?= []
  query connStr snapshot >>= (@?= before)
  VerificationReport {issues, pendingMigrations, unknownMigrations} <- verifyMigrationPlan defaultRunOptions settings current >>= either (assertFailure . show) pure
  (issues, pendingMigrations, unknownMigrations) @?= ([], [], [])
