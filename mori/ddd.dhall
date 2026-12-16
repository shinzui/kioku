-- DDD model for kioku, bootstrapped on 2026-12-16.
--
-- kioku has no keiro-dsl specs and no service-topology document, so there is no
-- mori/keiro.dhall and no coordinator here names a keiro component. Aggregates come from the
-- hand-written domain modules, coordinators from the hand-written workers, and prose from
-- README.md, docs/user/, docs/adr/ and docs/capabilities/.
--
-- Every record names its evidence. Every inferred value has a REVIEW comment above it.
let Ddd =
      https://raw.githubusercontent.com/shinzui/mori-schema/b8e715402b0f2174763590946d4573d32d292ca0/extensions/ddd/package.dhall
        sha256:161f306c24b3585cb7615bd9a6010758215f6284867fc3073442fbfe02c9edc6

let Schema =
      https://raw.githubusercontent.com/shinzui/mori-schema/b8e715402b0f2174763590946d4573d32d292ca0/package.dhall
        sha256:04ed841410adb9a6c574b903aa10633127b3f0ba4344a242f434f6482a5f6886

let event =
      \(message : Text) ->
        Ddd.CoordinationMessage::{ message, kind = Ddd.MessageKind.Event }

let command =
      \(message : Text) ->
        Ddd.CoordinationMessage::{ message, kind = Ddd.MessageKind.Command }

let step =
      \(order : Natural) ->
      \(message : Text) ->
      \(kind : Ddd.MessageKind) ->
      \(from : Text) ->
      \(to : Text) ->
        Ddd.FlowStep::{ order, message, kind, from, to }

let kiokuContext =
      Schema.MoriRef::{
      , namespace = "shinzui"
      , name = "kioku"
      , kind = Some Schema.MoriArtifactKind.DddContext
      , key = Some "kioku"
      }

let kiokuCore =
      Schema.MoriRef::{
      , namespace = "shinzui"
      , name = "kioku"
      , kind = Some Schema.MoriArtifactKind.Package
      , key = Some "kioku-core"
      }

let host = "host application"

let modelProviders = "AI model providers"

let -- REVIEW: inferred; no command type exists, named after distillSessionL1 (kioku-core/src/Kioku/Distill/L1.hs:185)
    distillSession =
      command "DistillSession"

let -- REVIEW: inferred; no command type exists, named after regenerateScene (kioku-core/src/Kioku/Distill/L2.hs:237)
    regenerateScene =
      command "RegenerateScene"

let -- REVIEW: inferred; no command type exists, named after scheduleL3PersonaTimerTx (kioku-core/src/Kioku/Distill/L3.hs:127)
    schedulePersonaRegeneration =
      command "SchedulePersonaRegeneration"

let -- REVIEW: inferred; no command type exists, named after regeneratePersona (kioku-core/src/Kioku/Distill/L3.hs:168)
    regeneratePersona =
      command "RegeneratePersona"

let -- The message names are the AIFeature constructors (kioku-core/src/Kioku/AI/Config.hs:26).
    -- REVIEW: inferred; the kind Query, because a model call returns a result and changes nothing at the provider
    modelCall =
      \(order : Natural) ->
      \(feature : Text) ->
        step order feature Ddd.MessageKind.Query "kioku" modelProviders

let -- REVIEW: inferred; one documented library API serves every host (docs/user/integrations.md:3, :93), no doc names a pattern
    hostPattern =
      Ddd.RelationshipPattern.OpenHostService

in  Ddd.DddModel::{
    , -- evidence: mori.dhall:25 (domains = [ "AgentMemory", "EventSourcing" ]; the second is a technique)
      domain = Some "Agent Memory"
    , subdomains =
      [ -- evidence: README.md:3 (one library for memories, sessions, recall and distillation, so one subdomain)
        Ddd.Subdomain::{
        , key = "memory-and-sessions"
        , name = "Memory and Sessions"
        , -- REVIEW: inferred; README.md:11 and :97 call it the shared memory layer for other agent systems, no doc classifies it
          kind = Ddd.SubdomainKind.Supporting
        , description = Some
            "Keeping what agents learn, where it applies, and which session produced it."
        }
      ]
    , contexts =
      [ -- evidence: README.md:3 and :12 (purpose); docs/adr/kioku-owns-memory-not-identity.md:48 (boundary)
        Ddd.BoundedContext::{
        , key = "kioku"
        , name = "Kioku"
        , purpose = Some
            "Remember what agents learn, where that knowledge applies, and which session produced it, and distill raw session evidence into memories, scenes and personas. Kioku owns memory data only: identity and authorization are decided by the host."
        , subdomain = Some "memory-and-sessions"
        , -- REVIEW: inferred; mori.dhall:23 says Experimental and README.md:97 "experimental infrastructure"
          status = Some Ddd.ContextStatus.Emerging
        }
      ]
    , aggregates =
      [ -- evidence: kioku-core/src/Kioku/Memory/Domain.hs:116 (commands), :288 (events), :332 (state machine);
        -- docs/user/concepts.md:5 (description)
        Ddd.Aggregate::{
        , key = "memory"
        , name = "Memory"
        , context = Some "kioku"
        , contextRef = Some kiokuContext
        , description = Some
            "One durable thing an agent has learned: a fact, pattern, preference, constraint or instruction, with the scope it applies to."
        , commands =
          [ "RecordMemory"
          , "SupersedeMemory"
          , "ArchiveMemory"
          , "UpdateMemoryTags"
          , "UpdateMemoryConfidence"
          , "MergeMemory"
          ]
        , events =
          [ "MemoryRecorded"
          , "MemorySuperseded"
          , "MemoryArchived"
          , "MemoryTagsUpdated"
          , "MemoryConfidenceUpdated"
          , "MemoryMerged"
          ]
        , invariants =
          [ -- Domain.hs:46; docs/adr/the-aggregate-enforces-the-partition.md:57
            "A memory belongs to the one memory space it was recorded in for its whole life, and a command naming another space is refused."
          , -- docs/user/concepts.md:44; Domain.hs:428
            "A superseded, merged or archived memory accepts no further changes."
          , -- docs/user/concepts.md:57; kioku-core/src/Kioku/Memory.hs:473
            "Recording an existing memory id again with the same content changes nothing; with different content it is a conflict."
          , -- docs/user/concepts.md:61; kioku-core/src/Kioku/Memory.hs:254
            "A memory that was already superseded or merged cannot be given a different successor."
          , -- docs/adr/the-aggregate-enforces-the-partition.md:67; checked when the command is accepted, Memory.hs:563
            "A memory can only supersede, be superseded by, or be merged into a memory that exists in the same memory space."
          , -- docs/adr/the-aggregate-enforces-the-partition.md:61; Memory.hs:157
            "A change made under a host's authorization is recorded under the principal it authorized, never under another one."
          ]
        }
      , -- evidence: kioku-core/src/Kioku/Session/Domain.hs:175 (commands), :398 (events), :445 (state machine);
        -- docs/user/concepts.md:138 (description)
        Ddd.Aggregate::{
        , key = "session"
        , name = "Session"
        , context = Some "kioku"
        , contextRef = Some kiokuContext
        , description = Some
            "One agent run or interactive conversation, with its focus, scope, turns, and links to the sessions it continues or was delegated from."
        , commands =
          [ "StartSession"
          , "CompleteSession"
          , "FailSession"
          , "AwaitInput"
          , "ResumeSession"
          , "RecordInteractiveSession"
          , "RecordTurn"
          ]
        , events =
          [ "SessionStarted"
          , "SessionCompleted"
          , "SessionFailed"
          , "SessionAwaiting"
          , "SessionResumed"
          , "InteractiveSessionRecorded"
          , "TurnRecorded"
          ]
        , invariants =
          [ -- Domain.hs:59; docs/adr/the-aggregate-enforces-the-partition.md:57
            "A session belongs to the one memory space it was started in, and a command naming another space is refused, even a forced resume."
          , -- docs/user/concepts.md:180 and :185; Domain.hs:522
            "Turns are recorded only while the session is running, and their indexes strictly increase."
          , -- docs/user/concepts.md:165; Domain.hs:564
            "A parked session is resumed only with the correlation key it parked on, unless the resume is explicitly forced."
          , -- docs/user/concepts.md:149
            "The deadline of a parked session is advisory: the session stays parked until it is resumed, completed or failed."
          , -- docs/user/concepts.md:160; Domain.hs:618
            "A completed, failed or interactive session accepts no further changes."
          , -- docs/user/concepts.md:174; checked when the session starts, kioku-core/src/Kioku/Session.hs:215
            "A session cannot be its own predecessor or its own parent."
          , -- docs/user/concepts.md:175; kioku-core/src/Kioku/Session.hs:176 and :231
            "A root session has delegation depth 0, and a delegated session has a depth from 1 to 64."
          ]
        }
      ]
    , processManagers =
      [ -- evidence: kioku-core/src/Kioku/Distill/Timer.hs:102 (events to timers);
        -- kioku-core/src/Kioku/Distill/Timer/Worker.hs:82 (handler); kioku-core/src/Kioku/Distill/L1.hs:185 (pass)
        -- REVIEW: inferred; classified as a process manager because it owns deadlines and a per-session watermark that later passes read, though it keeps no stream
        Ddd.ProcessManager::{
        , key = "kioku-l1-extract"
        , name = "Session distillation"
        , context = "kioku"
        , description = Some
            "Distills a session's evidence into memories: as the session goes, when it ends, and after it falls quiet. Each pass extracts atoms with a model and decides for each one whether to store, update, merge or skip it. Parking or resuming a session schedules nothing."
        , -- Timer.hs:102; kioku-core/src/Kioku/Distill/L1.hs:151 (watermark)
          durableState =
          [ "pending ramp, idle and final timers with their attempt counts"
          , "watermark: the highest turn index covered by a fully successful pass"
          ]
        , -- Timer.hs:142
          correlationKeys = [ "sessionId" ]
        , correlationRule = "One instance per session"
        , -- docs/adr/catalog-application-projections-not-framework-timers.md:45; L1.hs:222-230 (order of the writes)
          transactionBoundary =
            "A session event, its read-model rows and the timers it schedules commit together. Inside a pass each memory change and each recorded decision commits on its own, and the watermark advances only after all of them."
        , timers =
          [ -- Timer.hs:115 and :147
            Ddd.CoordinationTimer::{
            , key = "ramp"
            , name = "Ramp"
            , description = Some "Distills a long live session while it is running."
            , deadline =
                "Immediately after turns 1, 2, 4, 8, 16 and every 16th turn after that"
            , emits = distillSession
            }
          , -- Timer.hs:39 and :55
            Ddd.CoordinationTimer::{
            , key = "idle"
            , name = "Idle"
            , description = Some
                "One timer per session, pushed later by every recorded turn until it fires. It is not set again after it has fired."
            , deadline = "30 minutes after the session started or its last turn"
            , emits = distillSession
            }
          , -- Timer.hs:108
            Ddd.CoordinationTimer::{
            , key = "final"
            , name = "Final"
            , deadline = "Immediately when the session completes or fails"
            , emits = distillSession
            }
          ]
        , -- Timer.hs:52; L1.hs:419, :571 and :620; docs/user/distillation.md:85
          idempotencyStrategy =
            "Timer ids derive from the session and the trigger, so a repeated event schedules nothing new. A pass whose turns the watermark already covers is skipped before any model call. The memory id of an atom derives from the session and the atom text, so a repeated pass finds the memory it already recorded."
        , -- Timer/Outcome.hs:120 and :126; Timer/Worker.hs:60
          retryPolicy =
            "Transient failures retry after 30 seconds, doubling to at most 15 minutes, for 8 attempts in all"
        , -- docs/user/distillation.md:209; Timer/Worker.hs:96-119; docs/adr/host-owned-ai-execution.md:39
          deadLetterPolicy =
            "A malformed timer, a refused memory space or a permanent model failure is dead-lettered on its first attempt, and any timer after its eighth. The reason names the memory space. Work that needs an interactive session is parked the same way under its own reason."
        , -- docs/user/troubleshooting.md:297; docs/user/distillation.md:225
          repairProcedure =
            "Fix the cause, then distill the session by hand, ignoring the watermark. Parked interactive work is listed and resumed by an authorized operator."
        , -- docs/user/concepts.md:7; docs/adr/catalog-application-projections-not-framework-timers.md:72
          replayEvidence =
            "There is no coordinator stream. The session and memory streams are authoritative; rebuilding the read models restores neither pending timers nor the watermark."
        , consumes =
          [ event "SessionStarted"
          , event "InteractiveSessionRecorded"
          , event "TurnRecorded"
          , event "SessionCompleted"
          , event "SessionFailed"
          ]
        , -- L1.hs:547 and :487; an updated atom is also a new memory plus a merge (docs/user/distillation.md:71)
          emits = [ command "RecordMemory", command "MergeMemory" ]
        , implementation = Some
            "Kioku.Distill.Timer (scheduling), Kioku.Distill.Timer.Worker and Kioku.Distill.L1 (pass), Kioku.Distill.Timer.Deferred (resuming parked work); run by the kioku worker command or a host's own loop"
        , implementationRef = Some kiokuCore
        , flows = [ "session-distillation" ]
        }
      , -- evidence: kioku-core/src/Kioku/Distill/L2.hs:145 (events to timers), :237 (regeneration), :313 (handler)
        -- REVIEW: inferred; classified as a process manager because it owns a deadline and a source hash that later fires read, though it keeps no stream
        Ddd.ProcessManager::{
        , key = "kioku-l2-scene"
        , name = "Scene regeneration"
        , context = "kioku"
        , description = Some
            "Keeps the scene of a scope in step with its active memories, so that forgotten or downgraded content does not survive in it. When the last active memory is forgotten, the scene is deleted without a model call. A change of tags alone schedules nothing."
        , -- L2.hs:145; L2.hs:265 and :270 (source hash compared before the model call)
          durableState =
          [ "pending regeneration timers with their attempt counts"
          , "hash of the memories the current scene was written from"
          ]
        , -- L2.hs:215; kioku-core/src/Kioku/Distill/L3.hs:164
          correlationKeys = [ "memorySpaceId", "scope" ]
        , correlationRule = "One instance per scope within a memory space"
        , -- docs/adr/catalog-application-projections-not-framework-timers.md:45; L2.hs:302 and :259
          transactionBoundary =
            "A memory event, its read-model row and the timer it schedules commit together. The new or deleted scene and the request to regenerate the persona commit together. The workspace file is written afterwards on a best-effort basis."
        , timers =
          [ -- L2.hs:130
            Ddd.CoordinationTimer::{
            , key = "scene-regeneration"
            , name = "Scene regeneration"
            , deadline = "5 seconds after the memory change"
            , emits = regenerateScene
            }
          ]
        , -- L2.hs:160 and :201; docs/user/distillation.md:185
          idempotencyStrategy =
            "Timer ids derive from the memory space, the scope and the memory change. A scene whose source hash is unchanged is kept without a model call."
        , -- Timer/Outcome.hs:100 and :126; Timer/Worker.hs:60
          retryPolicy =
            "Transient failures retry after 30 seconds, doubling to at most 15 minutes, for 8 attempts in all"
        , -- Timer/Outcome.hs:52-95; docs/adr/host-owned-ai-execution.md:39
          deadLetterPolicy =
            "A malformed timer, a refused or mismatched memory space or a permanent model failure is dead-lettered on its first attempt, and any timer after its eighth. The reason names the memory space. Work that needs an interactive session is parked the same way under its own reason."
        , -- evidence for the parked case: docs/user/distillation.md:225
          -- REVIEW: inferred; docs/capabilities/distillation-timers.md:95 says nothing retries a dead timer, and L2.hs:145 shows that the next change schedules a new one
          repairProcedure =
            "Fix the cause; the next change to a memory in the scope, other than to its tags, schedules a new regeneration. Parked interactive work is listed and resumed by an authorized operator."
        , -- docs/user/concepts.md:54; L2.hs:430
          replayEvidence =
            "There is no coordinator stream. The memory streams are authoritative, and a scene is derived again from the active memories of its scope."
        , consumes =
          [ event "MemoryRecorded"
          , event "MemoryArchived"
          , event "MemorySuperseded"
          , event "MemoryMerged"
          , event "MemoryConfidenceUpdated"
          ]
        , emits = [ schedulePersonaRegeneration ]
        , implementation = Some
            "Kioku.Distill.L2 (scheduling and regeneration), Kioku.Distill.Timer.Worker (timer loop), Kioku.Distill.Timer.Deferred (resuming parked work); run by the kioku worker command or a host's own loop"
        , implementationRef = Some kiokuCore
        , flows = [ "scope-artifact-refresh" ]
        }
      , -- evidence: kioku-core/src/Kioku/Distill/L3.hs:127 (scheduling), :168 (regeneration), :233 (handler)
        -- REVIEW: inferred; classified as a process manager for the same reason as kioku-l2-scene, and kept apart from it because the code names and schedules it separately
        Ddd.ProcessManager::{
        , key = "kioku-l3-persona"
        , name = "Persona regeneration"
        , context = "kioku"
        , description = Some
            "Distills the scenes of a scope into its persona whenever a scene is rewritten or deleted. When no scene is left, the persona is deleted without a model call. It is started by scene regeneration and not by a domain event."
        , -- L3.hs:127; L3.hs:190 and :195 (source hash compared before the model call)
          durableState =
          [ "pending regeneration timers with their attempt counts"
          , "hash of the scenes the current persona was written from"
          ]
        , -- L3.hs:134 and :164
          correlationKeys = [ "memorySpaceId", "scope" ]
        , correlationRule = "One instance per scope within a memory space"
        , -- L2.hs:302 and :259; L3.hs:224
          transactionBoundary =
            "The timer commits together with the scene change that caused it. The persona commits on its own, and the workspace file is written afterwards on a best-effort basis."
        , timers =
          [ -- L3.hs:124
            Ddd.CoordinationTimer::{
            , key = "persona-regeneration"
            , name = "Persona regeneration"
            , deadline = "5 seconds after the scene change"
            , emits = regeneratePersona
            }
          ]
        , -- L3.hs:147; docs/user/distillation.md:185
          idempotencyStrategy =
            "Timer ids derive from the memory space, the scope and the due time. A persona whose source hash is unchanged is kept without a model call."
        , -- Timer/Outcome.hs:100 and :126; Timer/Worker.hs:60
          retryPolicy =
            "Transient failures retry after 30 seconds, doubling to at most 15 minutes, for 8 attempts in all"
        , -- Timer/Outcome.hs:52-95; docs/adr/host-owned-ai-execution.md:39
          deadLetterPolicy =
            "A malformed timer, a refused or mismatched memory space or a permanent model failure is dead-lettered on its first attempt, and any timer after its eighth. The reason names the memory space. Work that needs an interactive session is parked the same way under its own reason."
        , -- evidence for the parked case: docs/user/distillation.md:225
          -- REVIEW: inferred; docs/capabilities/distillation-timers.md:95 says nothing retries a dead timer, and L2.hs:302 shows that the next scene change schedules a new one
          repairProcedure =
            "Fix the cause; the next change to the scene of the scope schedules a new regeneration. Parked interactive work is listed and resumed by an authorized operator."
        , -- docs/user/concepts.md:54; L3.hs:332
          replayEvidence =
            "There is no coordinator stream. The memory streams are authoritative, and a persona is derived again from the current scenes of its scope."
        , consumes = [ schedulePersonaRegeneration ]
        , implementation = Some
            "Kioku.Distill.L3 (scheduling and regeneration), Kioku.Distill.Timer.Worker (timer loop), Kioku.Distill.Timer.Deferred (resuming parked work); run by the kioku worker command or a host's own loop"
        , implementationRef = Some kiokuCore
        , flows = [ "scope-artifact-refresh" ]
        }
      ]
    , reactors =
      [ -- evidence: kioku-core/src/Kioku/Memory/Embedding/Worker.hs:217 (handler), :585 (subscription to MemoryRecorded only)
        -- REVIEW: inferred; classified as a reactor because the stored vector and content hash only make a repeat harmless, and delivery retries belong to the subscription
        Ddd.Reactor::{
        , key = "kioku-memory-embedding"
        , name = "Memory embedding"
        , context = "kioku"
        , -- Worker.hs:217-234; kioku-core/src/Kioku/Worker/Failure.hs:62; Worker.hs:331 and
          -- kioku-cli/src/Kioku/Cli/Commands/Worker.hs:251 (backfill)
          description = Some
            "Makes a recorded memory findable by meaning. Provider and transient store failures are redelivered with a growing delay and dead-lettered after five deliveries; an unreadable event, a refused memory space or a mismatched embedding model is dead-lettered at once; a permanent store error stops the worker. A backfill at every worker start, or on request, embeds active memories whose vector is missing or out of date."
        , trigger = event "MemoryRecorded"
        , consumes = [ event "MemoryRecorded" ]
        , actions =
          [ "Compute an embedding of the memory's content with the configured model"
          , "Store the vector, the model name and the content hash with the memory"
          ]
        , -- Worker.hs:411 and :435
          idempotencyStrategy =
            "A memory that already has a vector for the same content hash is skipped, and the write names both the memory and its memory space"
        , implementation = Some
            "Kioku.Memory.Embedding.Worker; run by the kioku worker command"
        , implementationRef = Some kiokuCore
        , flows = [ "memory-embedding" ]
        }
      ]
    , mappings =
      [ -- evidence: docs/user/integrations.md:41 (rei's memory and session modules moved onto kioku);
        -- `mori registry dependents shinzui/kioku` (rei-core uses kioku-api and kioku-core)
        Ddd.ContextMapping::{
        , upstream = "kioku"
        , downstream = "mori://shinzui/rei"
        , pattern = hostPattern
        , notes = Some
            "Embedded library. Rei keeps memories per intention, per habit and user-wide in the rei namespace; its own agent scheduling stays in Rei."
        }
      , -- evidence: docs/user/integrations.md:60; `mori registry dependents shinzui/kioku` (mori-core, mori-cli).
        -- Named by project: mori's registered contexts, registry and automation-engine, do not mention agent execution.
        Ddd.ContextMapping::{
        , upstream = "kioku"
        , downstream = "mori://shinzui/mori"
        , pattern = hostPattern
        , notes = Some
            "Embedded library. Mori's agent runs keep learnings per repository, per repository group and organization-wide in the mori namespace."
        }
      , -- evidence: docs/user/integrations.md:80; `mori registry dependents shinzui/kioku` (four shikigami packages besides migrations)
        Ddd.ContextMapping::{
        , upstream = "kioku"
        , downstream = "mori://shinzui/shikigami"
        , pattern = hostPattern
        , notes = Some
            "Embedded library. Shikigami keeps memories per agent and system-wide in the shikigami namespace and reads them with hybrid recall."
        }
      , -- evidence: `mori registry dependents shinzui/kioku` (mori-kaizen uses kioku-api and kioku-core)
        -- REVIEW: inferred; the package dependency is the only evidence, no doc here says what mori-kaizen uses kioku for
        Ddd.ContextMapping::{
        , upstream = "kioku"
        , downstream = "mori://shinzui/mori-kaizen"
        , pattern = hostPattern
        , notes = Some "Embedded library, known from the declared package dependency."
        }
      , -- evidence: docs/user/distillation.md:16-23; docs/adr/host-owned-ai-execution.md:26;
        -- kioku-core/src/Kioku/AI/Runtime.hs:128 (programs); kioku-core/src/Kioku/Memory/Embedding.hs:67 (embeddings)
        Ddd.ContextMapping::{
        , upstream = modelProviders
        , downstream = "kioku"
        , -- REVIEW: inferred; typed programs validate every model answer into Kioku's own terms (kioku-core/src/Kioku/Distill/Extract.hs:51)
          pattern = Ddd.RelationshipPattern.AnticorruptionLayer
        , notes = Some
            "Completion and embedding calls through the Baikai and Shikumi libraries. The host chooses the models and grants each execution mode; nothing is enabled by default."
        }
      ]
    , flows =
      [ -- evidence: kioku-core/src/Kioku/Distill/Timer.hs:102; kioku-core/src/Kioku/Distill/L1.hs:185-231 and :423-499;
        -- docs/user/distillation.md:284
        Ddd.MessageFlow::{
        , key = "session-distillation"
        , name = "A recorded turn becomes memories"
        , description = Some
            "Run by session distillation. A session that starts, completes, fails or falls quiet takes the same path from its own event. Consolidation runs once per extracted atom; steps 8 and 9 happen only when the atom updates or absorbs existing memories, and a skipped atom ends at step 5. Every memory change then continues in scope-artifact-refresh."
        , steps =
          [ step 1 "RecordTurn" Ddd.MessageKind.Command host "kioku"
          , step 2 "TurnRecorded" Ddd.MessageKind.Event "kioku" "kioku"
          , step 3 "DistillSession" Ddd.MessageKind.Command "kioku" "kioku"
          , modelCall 4 "Extraction"
          , modelCall 5 "Consolidation"
          , step 6 "RecordMemory" Ddd.MessageKind.Command "kioku" "kioku"
          , step 7 "MemoryRecorded" Ddd.MessageKind.Event "kioku" "kioku"
          , step 8 "MergeMemory" Ddd.MessageKind.Command "kioku" "kioku"
          , step 9 "MemoryMerged" Ddd.MessageKind.Event "kioku" "kioku"
          ]
        }
      , -- evidence: kioku-core/src/Kioku/Distill/L2.hs:145 and :237; kioku-core/src/Kioku/Distill/L3.hs:168;
        -- docs/user/distillation.md:158-170 and :192
        Ddd.MessageFlow::{
        , key = "scope-artifact-refresh"
        , name = "A memory change refreshes the scene and persona of its scope"
        , description = Some
            "Run by scene regeneration, then persona regeneration. Archiving, superseding or merging a memory, or changing its confidence, takes the same path. When the scope has no active memory left, the scene and the persona are deleted and steps 4 and 7 do not happen."
        , steps =
          [ step 1 "RecordMemory" Ddd.MessageKind.Command host "kioku"
          , step 2 "MemoryRecorded" Ddd.MessageKind.Event "kioku" "kioku"
          , step 3 "RegenerateScene" Ddd.MessageKind.Command "kioku" "kioku"
          , modelCall 4 "Scene"
          , step
              5
              "SchedulePersonaRegeneration"
              Ddd.MessageKind.Command
              "kioku"
              "kioku"
          , step 6 "RegeneratePersona" Ddd.MessageKind.Command "kioku" "kioku"
          , modelCall 7 "Persona"
          ]
        }
      , -- evidence: kioku-core/src/Kioku/Memory/Embedding/Worker.hs:255 and :439
        Ddd.MessageFlow::{
        , key = "memory-embedding"
        , name = "A recorded memory is embedded"
        , description = Some
            "Run by memory embedding, independently of scope-artifact-refresh. Memories recorded by session distillation take the same path."
        , steps =
          [ step 1 "RecordMemory" Ddd.MessageKind.Command host "kioku"
          , step 2 "MemoryRecorded" Ddd.MessageKind.Event "kioku" "kioku"
          , modelCall 3 "MemoryEmbedding"
          ]
        }
      , -- evidence: kioku-api/src/Kioku/Api/Recall.hs:214 (RecallQuery); kioku-core/src/Kioku/Recall.hs:357 and :483;
        -- docs/user/concepts.md:198-214
        Ddd.MessageFlow::{
        , key = "hybrid-recall"
        , name = "A host recalls relevant memories"
        , description = Some
            "No coordinator is involved. Keyword recall, and hybrid recall without usable embeddings, skips step 2."
        , steps =
          [ step 1 "RecallQuery" Ddd.MessageKind.Query host "kioku"
          , modelCall 2 "QueryEmbedding"
          ]
        }
      ]
    , glossary =
      [ -- evidence: docs/user/concepts.md:7
        Ddd.GlossaryTerm::{
        , term = "Memory"
        , definition = "One durable thing an agent has learned."
        , context = Some "kioku"
        }
      , -- evidence: docs/user/concepts.md:74; docs/adr/namespace-is-not-a-security-boundary.md:47
        Ddd.GlossaryTerm::{
        , term = "Memory space"
        , definition =
            "The isolation partition that every memory and session belongs to and every command and query names. The host decides who may access it."
        , context = Some "kioku"
        }
      , -- evidence: docs/user/concepts.md:95; docs/adr/namespace-is-not-a-security-boundary.md:43
        Ddd.GlossaryTerm::{
        , term = "Namespace"
        , definition =
            "The label of the host a memory belongs to, such as rei or mori. It organizes memory and grants no access."
        , context = Some "kioku"
        }
      , -- evidence: docs/user/concepts.md:81-86
        Ddd.GlossaryTerm::{
        , term = "Scope"
        , definition =
            "Where a memory applies inside a memory space: a whole namespace, or one entity in it named by a kind and a reference."
        , context = Some "kioku"
        }
      , -- evidence: docs/user/recall.md:23
        Ddd.GlossaryTerm::{
        , term = "Global bucket"
        , definition =
            "The memories of a namespace that were recorded with no entity scope."
        , context = Some "kioku"
        }
      , -- evidence: docs/user/concepts.md:140
        Ddd.GlossaryTerm::{
        , term = "Session"
        , definition = "One agent run or interactive conversation."
        , context = Some "kioku"
        }
      , -- evidence: docs/user/concepts.md:180
        Ddd.GlossaryTerm::{
        , term = "Turn"
        , definition =
            "One piece of raw conversation recorded on a running session: its role, content, tool summary and token counts."
        , context = Some "kioku"
        }
      , -- evidence: docs/user/concepts.md:148
        Ddd.GlossaryTerm::{
        , term = "Awaiting session"
        , definition =
            "A session parked while its host waits for external input."
        , context = Some "kioku"
        }
      , -- evidence: docs/user/concepts.md:192
        Ddd.GlossaryTerm::{
        , term = "Continuation chain"
        , definition =
            "Sessions that repeat or continue the same work over time, each linked to the one before it."
        , context = Some "kioku"
        }
      , -- evidence: docs/user/concepts.md:194
        Ddd.GlossaryTerm::{
        , term = "Delegation lineage"
        , definition =
            "The links from a session to the child sessions it spawned, kept apart from the continuation chain."
        , context = Some "kioku"
        }
      , -- evidence: docs/user/concepts.md:200; docs/user/recall.md:3
        Ddd.GlossaryTerm::{
        , term = "Recall"
        , definition =
            "Finding the active memories most relevant to a query within a target."
        , context = Some "kioku"
        }
      , -- evidence: docs/user/recall.md:11
        Ddd.GlossaryTerm::{
        , term = "Recall target"
        , definition =
            "What a recall searches: one exact scope, or every scope in one namespace. It never widens the memory space."
        , context = Some "kioku"
        }
      , -- evidence: docs/user/distillation.md:3
        Ddd.GlossaryTerm::{
        , term = "Distillation"
        , definition =
            "Turning raw session evidence into compact context in layers: atoms, then scenes, then a persona."
        , context = Some "kioku"
        }
      , -- evidence: docs/user/distillation.md:11 and :51
        Ddd.GlossaryTerm::{
        , term = "Atom"
        , definition =
            "One concise, durable sentence extracted from session evidence, kept as a memory unless it is skipped."
        , context = Some "kioku"
        , aliases = [ "L1 atom" ]
        }
      , -- evidence: docs/user/distillation.md:63
        Ddd.GlossaryTerm::{
        , term = "Consolidation"
        , definition =
            "Deciding whether a newly extracted atom is stored, updates or merges existing memories, or is skipped."
        , context = Some "kioku"
        }
      , -- evidence: docs/user/distillation.md:121
        Ddd.GlossaryTerm::{
        , term = "Scene"
        , definition =
            "A readable summary of the active memories of one scope, with a title and a short narrative."
        , context = Some "kioku"
        , aliases = [ "L2 scene" ]
        }
      , -- evidence: docs/user/distillation.md:134
        Ddd.GlossaryTerm::{
        , term = "Persona"
        , definition =
            "The durable profile of who or what a scope is about, distilled from its scenes."
        , context = Some "kioku"
        , aliases = [ "L3 persona" ]
        }
      , -- evidence: docs/user/concepts.md:75; docs/adr/kioku-owns-memory-not-identity.md:51
        Ddd.GlossaryTerm::{
        , term = "Memory access context"
        , definition =
            "The host's decision that a principal may perform certain actions in one memory space. Kioku requires it and never derives it."
        , context = Some "kioku"
        }
      ]
    , verification = Some Ddd.Verification::{
      , lastReviewed = Some
          "2026-12-16 (bootstrapped from hand-written keiro code and docs, with no keiro-dsl specs; not yet reviewed)"
      , notes = Some
          "1 context, 2 aggregates, 3 process managers, 1 reactor, 5 mappings, 4 flows, 18 glossary terms; 16 REVIEW markers. Sources: kioku-core domain, distillation and embedding modules, README.md, docs/user/, docs/adr/, docs/capabilities/."
      }
    }
