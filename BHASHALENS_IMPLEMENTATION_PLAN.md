# BhashaLens Implementation Plan

**Status:** Planning only  
**Scope:** Flutter app, online and offline translation, AI-assisted language features, Android first, Windows after validation  
**Implementation status:** No implementation work should begin until the owner asks to start a phase.

## 1. Purpose

This plan turns the proposed BhashaLens architecture into an execution order based on the current repository. The app already has a substantial Flutter UI, translation services, local storage, Firebase integration, camera and voice flows, and an experimental custom TFLite translation engine. The work is therefore to validate and finish the core paths, not to rebuild the application from scratch.

The first release should make a narrow set of translation workflows dependable. Broader language coverage, Windows parity, and custom offline model distribution follow only after their technical prerequisites have been demonstrated.

## 2. Current Repository Baseline

The following is based on repository inspection; the presence of a screen or service does not mean its complete workflow is production-ready.

| Area | Existing foundation | Planning implication |
| --- | --- | --- |
| Flutter application | Home, text, camera, voice, explain, assistant, history, saved items, settings, and onboarding screens exist. | Audit actual end-to-end behavior before adding duplicate screens or replacing the app structure. |
| State and navigation | Provider and custom route generation are used. | Continue with these for now. Do not migrate to Riverpod or GoRouter without a specific need. |
| Local data | SQLite, preferences, encrypted storage, history, and saved translation services exist. | Keep the current storage layer while validating persistence and failure behavior. Drift is not currently used. |
| Online AI and identity | Gemini integration, Firebase Auth, and Firestore integration exist. | Verify security and deployed behavior. Gemini credentials in a client app must not be treated as secret. |
| Offline translation | ML Kit translation and language model management exist. | Use this as the current offline baseline while the custom model is evaluated. |
| Custom translation | A TFLite engine and translation abstraction exist. Repository documentation says model files and production inference/tokenization are incomplete. | Treat it as experimental until a real model produces validated translations on target hardware. |
| Model downloads | The existing offline model screen manages ML Kit language models. | A versioned, resumable, checksum-verified downloader for custom models remains separate work. |
| Backend | Firebase project configuration is present; Cloud Function files are starter scaffolding. Recent Git history records AWS removal. | Do not plan on AWS services being available. No Sarvam integration was found in the inspected app. |
| Windows | Flutter Windows scaffolding exists. | Validate each required feature and runtime on Windows before claiming support or parity. |

Useful current references:

- [Flutter app entry point and dependency wiring](bhashalens_app/lib/main.dart)
- [Translation engine implementation notes](bhashalens_app/TRANSLATION_ENGINE_IMPLEMENTATION.md)
- [Translation engine overview](bhashalens_app/TRANSLATION_ENGINE_README.md)
- [Flutter dependencies](bhashalens_app/pubspec.yaml)

### Working tree note

At the time this plan was prepared, there were uncommitted edits in `main.dart`, translation services, generated plugin files, dependency files, and a new text-analysis pipeline and test. Review and preserve those edits before implementation begins. Do not assume they are disposable or part of a clean baseline.

## 3. Product and Architecture Decisions to Carry Forward

1. **Start with Android.** Keep Windows as a later validation target unless desktop release becomes an immediate requirement.
2. **Start with a narrow offline language scope.** Prove English, Hindi, and Marathi directions before claiming broad offline language support.
3. **Keep the Flutter application lightweight.** Do not bundle large translation, OCR, or speech weights in the base app.
4. **Keep the present app architecture.** Continue using Provider, custom routing, and SQLite until a measured limitation justifies a migration.
5. **Keep inference behind one Dart-facing abstraction.** Platform-specific runtime details should not leak into UI features.
6. **Retain ML Kit as the current offline translation baseline.** Replace or augment it only when a custom model has passed the proof-of-concept gate below.
7. **Do not select both TFLite and ONNX as production paths by default.** Compare the current TFLite direction with the proposed IndicTrans2/ONNX option, then choose based on demonstrated quality, compatibility, size, memory, and latency.
8. **Do not claim the 60 MB base-app target until measured.** Runtime libraries and native dependencies contribute to release size even when model weights are downloaded separately.
9. **Make online AI credential handling production-safe.** A secret embedded in a Flutter client cannot be protected from users. Before production, route requests through an authenticated backend or use another provider-supported secure design.
10. **Make support claims match tested behavior.** Keep online support, offline support, model availability, and platform compatibility explicit for each language and workflow.

## 4. Phased Execution Roadmap

Each phase has a deliverable and a gate. Work should proceed in this order because later phases depend on earlier results.

### Phase 0 — Baseline Audit and Scope

**Goal:** establish what works today and define the first release support matrix.

**Tasks**

1. Review the current working tree and identify which uncommitted edits are active work.
2. Walk through the app on Android and record each core workflow as working, partial, prototype, or unavailable.
3. Define first-release support for:
   - Online text translation
   - Offline text translation
   - Camera OCR followed by translation
   - Voice input and spoken output
   - Explain, simplify, and assistant modes
   - History, saved items, authentication, and sync
4. Set the initial offline language and direction list. The proposed proof set is English → Marathi, Marathi → English, Hindi → Marathi, and English → Hindi.
5. Record a release-build size baseline and the Android devices used for performance checks.
6. Identify provider credentials and cloud services actually configured; remove unsupported assumptions from future implementation tasks.

**Deliverable:** a concise support matrix plus a list of known gaps and current working-tree changes.

**Exit gate:** the initial release scope is written down, and every claimed existing feature has been checked against its real workflow.

### Phase 1 — Offline Translation Engine Proof of Concept

**Goal:** prove whether a custom model is viable before spending effort on a production model manager or full integration.

**Tasks**

1. Compare two candidates: completing the current TFLite direction or evaluating IndicTrans2 exported to ONNX. Keep ML Kit as the fallback baseline.
2. Confirm model provenance and license, tokenizer requirements, model inputs and outputs, generation behavior, and supported language directions.
3. Run the model in its original or reference environment and establish sample outputs for the four proof translation directions.
4. Export or prepare one model for the candidate runtime, then compare its outputs against the reference implementation.
5. Benchmark on representative Android hardware:
   - Downloaded model size
   - App size with runtime included
   - Cold model load time
   - Translation latency for short and medium inputs
   - Peak memory use
   - Output quality, including native-speaker review
6. Build a small Flutter integration prototype that loads a real locally stored model and completes inference.
7. Record model failures, unsupported directions, and device constraints rather than filling in estimates.

**Deliverable:** a short decision report with measured results and one chosen custom-model/runtime path, or a decision to defer custom inference and retain ML Kit.

**Exit gate:** real model inference succeeds in Flutter on target Android hardware and meets agreed quality, memory, and latency thresholds. If it does not, revise the offline model strategy before continuing.

### Phase 2 — Dependable Text Translation Slice

**Goal:** make text translation a complete, predictable product workflow across the supported online and offline paths.

**Tasks**

1. Centralize supported language metadata and direction capability so the UI, router, and engines cannot disagree.
2. Define routing rules for online, ML Kit, and custom inference (if Phase 1 passes), including user preference and network failure behavior.
3. Make the selected backend and offline availability visible in the result state.
4. Ensure a custom engine is selected only when a valid model for that direction is installed and ready.
5. Complete validation and error behavior for empty input, same-language requests, unsupported directions, timeouts, model load failures, and network loss.
6. Keep caching, history, and saved-result behavior consistent across translation backends.
7. Review Gemini credential handling and implement a production-safe request path before public release.
8. Avoid leaking user text or credentials in logs and error reporting.

**Deliverable:** end-to-end text translation with clear online/offline status, consistent persistence, and defined failure behavior.

**Exit gate:** the supported text translation matrix works online and in airplane mode where promised, and backend selection is correct and observable.

### Phase 3 — Custom Model Distribution and Lifecycle

**Dependency:** begin only if Phase 1 selects a custom model path.

**Goal:** install and manage custom model packages safely and reliably.

**Tasks**

1. Define a versioned manifest with model identifier, runtime/format, language directions, file list, file sizes, and SHA-256 checksums.
2. Implement download to a temporary location, resumable transfer, retry/cancel behavior, and progress reporting based on actual bytes.
3. Verify checksums and required files before marking a package installed.
4. Handle updates atomically so an incomplete update cannot replace a working model.
5. Support package removal and show storage usage.
6. Load only the model needed for the current request and release resources according to measured memory constraints.
7. Keep ML Kit model management distinct in the UI and architecture from custom package management.

**Deliverable:** a model manager integrated with the translation settings and inference abstraction.

**Exit gate:** interrupted, incomplete, or corrupt packages are rejected; verified packages remain usable after restart and without a network connection.

### Phase 4 — Complete Camera and Voice Workflows

**Goal:** finish the existing camera and voice paths on top of the dependable text translation slice.

#### Camera

1. Complete capture and gallery import.
2. Run OCR for explicitly supported scripts and languages.
3. Let users review and edit recognized text before translation.
4. Connect OCR output to the same text translation service and history behavior.
5. Validate printed text, signs, and photographed documents in realistic lighting and orientation.

#### Voice

1. Complete permission, microphone, recording/listening, and transcript states.
2. Translate the transcript through the shared translation service.
3. Speak the result with TTS where a suitable voice is available.
4. Declare offline ASR and TTS availability per language and device. Do not imply that a platform speech package guarantees offline recognition.
5. Validate interruption, silence, recognition failure, and unavailable voice behavior.

**Deliverable:** usable camera-to-translation and voice-to-translation workflows with clear supported-language behavior.

**Exit gate:** both workflows pass their defined online/offline cases on supported Android devices, or clearly report when a capability requires connectivity.

### Phase 5 — Explain, Simplify, Assistant, and Data Workflows

**Goal:** complete secondary AI and account features without compromising the core translation experience.

**Tasks**

1. Finalize online explain and simplify behavior, including response validation, failure states, and user-facing limitations.
2. Complete assistant conversations and define what history is stored locally or remotely.
3. Review Firebase Auth and Firestore behavior, access rules, sign-out, account deletion, and sync failure handling.
4. Make local history and saved items useful when the user is signed out or offline.
5. Treat offline explanation as a separately scoped feature; do not present templates or rules as equivalent to generative contextual analysis.
6. Align product documentation and UI labels with the actual online/offline capability matrix.

**Deliverable:** reliable secondary workflows with explicit network and account behavior.

**Exit gate:** each feature has defined behavior for offline use, authentication state, service errors, and persisted user data.

### Phase 6 — Windows and Release Readiness

**Goal:** validate platform support and prepare an honest release.

**Tasks**

1. Confirm that the selected inference runtime and all required plugins build and operate on Windows.
2. Validate model storage, download lifecycle, and inference on Windows independently from Android.
3. Check camera, voice, OCR, TTS, auth, local storage, and AI paths individually; document platform differences.
4. Re-measure Android release download/install size after runtime integration and optimize based on the measured breakdown.
5. Exercise offline translation after installation with airplane mode enabled, including app restart and model corruption cases.
6. Evaluate quality against the reference checkpoint and native-speaker review; use automated metrics such as BLEU or chrF as supporting evidence only.
7. Update README, setup instructions, release notes, and supported-language claims to match verified behavior.

**Deliverable:** platform support matrix and release checklist with measured results.

**Exit gate:** every advertised release workflow has been verified on named devices/platforms, and unsupported features are labeled accurately.

## 5. Release Acceptance Criteria

| Area | Acceptance condition |
| --- | --- |
| Base app size | Measured from a release build; target is agreed after the runtime size experiment. |
| Offline translation | Supported directions work after required resources are installed, with airplane mode enabled. |
| Model integrity | Incomplete or checksum-invalid custom packages cannot be used. |
| Translation quality | Compared with the reference implementation and reviewed by native speakers for supported directions. |
| Memory and latency | Measured on representative devices and within thresholds agreed after Phase 1. |
| Routing | Uses only available backends and reports the backend/result state accurately. |
| OCR | Tested on representative printed and photographed text for each claimed script/language. |
| Speech | Offline capability and voice availability are stated per supported language/device. |
| Persistence | History and saved items behave correctly when offline, signed out, and after restart. |
| Security | No production secret is relied on as hidden inside the client app. User data access rules are verified. |
| Windows | Feature support is claimed only for workflows actually tested there. |

## 6. Suggested First Work Session

When implementation is authorized, start with Phase 0 only:

1. Review the current uncommitted changes and preserve the active work.
2. Walk the Android app’s text translation path from UI through routing and persistence.
3. Write the first-release support matrix and identify concrete blockers.
4. Capture the release-size baseline and list the Android test device(s).
5. Present the Phase 0 findings before beginning Phase 1.

No code changes are part of this planning document. Start implementation only after an explicit request to begin.

## 7. Schedule Guidance

The earlier eight-week estimate assumes two developers and a successful model conversion. Use it only as a rough planning window. Phase 1 is a technical gate, so model/runtime results may extend or change the schedule. Estimate the remaining phases after the Phase 0 audit and Phase 1 measurements rather than promising all language and platform support upfront.
