# Inkveil — Technical Documentation (Client App)

> This document covers the architecture, algorithms, data storage, security controls, and engineering details of the **Inkveil Flutter client application** only. Backend/sync infrastructure details are intentionally excluded.

---

## Table of Contents

1. [Architecture Overview](#1-architecture-overview)
2. [Cryptography & Compression Pipeline](#2-cryptography--compression-pipeline)
3. [Local Data Storage & Schemas](#3-local-data-storage--schemas)
4. [Veil Keep Isolation & Fail-Closed Security](#4-veil-keep-isolation--fail-closed-security)
5. [Screen Security, Privacy Shield & Clipboard Guard](#5-screen-security-privacy-shield--clipboard-guard)
6. [Rich Text Editor, Embedded Tables & Templates](#6-rich-text-editor-embedded-tables--templates)
7. [Knowledge Engine (Wiki-Links, Graph, Smart Folders, Duplicates)](#7-knowledge-engine)
8. [Math Notes, Shape Recognizer & Handwriting Recognition](#8-math-notes-shape-recognizer--handwriting-recognition)
9. [AI Suite: Modes, Agent Tools, RAG & Hierarchical Live Indexer](#9-ai-suite-modes-agent-tools-rag--hierarchical-live-indexer)
10. [Offline Speech-to-Text & Meeting Recorder](#10-offline-speech-to-text--meeting-recorder)
11. [Account Lifecycle & Adaptive Smart Sync Scheduler](#11-account-lifecycle--adaptive-smart-sync-scheduler)
12. [Built-In VPN / Proxy Core Bridge](#12-built-in-vpn--proxy-core-bridge)
13. [Design System (Material 3 Expressive)](#13-design-system-material-3-expressive)
14. [Project Layout](#14-project-layout)
15. [Native Assets & Build Packaging](#15-native-assets--build-packaging)
16. [Testing & Static Analysis](#16-testing--static-analysis)

---

## 1. Architecture Overview

Inkveil follows a local-first, layered Flutter architecture:

```text
Screens & Overlays (lib/screens/, lib/widgets/)
  └─ State / Theme Providers (lib/providers/) & Controllers (lib/controllers/)
       └─ Domain Services & Engines (lib/services/)
            ├─ Crypto & Integrity  (EncryptionService, PayloadCodec, VaultPinService)
            ├─ Storage             (LocalDatabaseService, VaultService, FlutterSecureStorage)
            ├─ Knowledge & Editor  (WikiLinkParser, KnowledgeGraphBuilder, SmartFolderEngine,
            │                       DuplicateDetector, MathNotesParser, ShapeRecognizer,
            │                       HandwritingRecognitionService, ExportService)
            ├─ AI & Retrieval      (AiService, AiAgentTools, AiContextFilter,
            │                       RagIndexService, LiveIndexService)
            ├─ Speech & Audio      (SpeechService, VoskFfiBridge, SherpaFfiBridge,
            │                       MeetingRecorderService)
            ├─ Privacy & Network   (ScreenSecurityService, ClipboardGuard,
            │                       VpnService, VpnNativeBridge)
            └─ Sync & Lifecycle    (SmartSyncScheduler, SyncPolicy, CleanupService, AuthService)
                 └─ Native Layer (native/vosk, native/sherpa, native/whisper, native/vpn_core)
```

**Core design invariants:**
- **Zero-Knowledge local storage:** Plaintext keys never touch SQLite or SharedPreferences.
- **Fail-closed Veil Keep:** Every `VaultService` method enforces `_requireUnlocked()` and throws `VaultLockedException` when locked.
- **Unified data-isolation gate:** `AiContextFilter` and `SyncPolicy` prevent Veil Keep / locked / trashed data from leaking into AI, RAG, Knowledge Graph, Duplicate Detector, Export, or cloud sync.
- **Off-UI-thread heavy work:** PBKDF2 key derivation and Sherpa-ONNX decoding run in dedicated Dart isolates.

---

## 2. Cryptography & Compression Pipeline

### 2.1 Pre-Encryption Compression (`PayloadCodec`)
File: `lib/services/payload_codec.dart`

Because AEAD ciphertext is indistinguishable from random noise, compression **must** execute before encryption:

```text
plaintext (UTF-8)
  └─ SHA-256 digest -> integrityHex
  └─ ZLibCodec(level: 9).encode(rawBytes) -> base64
  └─ Output: z9:<sha256_hex>:<base64_compressed>
```

- On decompression, `PayloadCodec.decompress()` decodes the `z9:` payload, recomputes SHA-256 on the inflated bytes, and throws `FormatException` on any mismatch.
- Non-`z9:` payloads pass through unchanged for backward compatibility.
- Includes regex guards (`containsImageContent`) blocking `data:image/...;base64,`, Quill `{"insert":{"image":...}}`, and Markdown data URIs from text-only sync payloads.

### 2.2 AEAD Encryption (`EncryptionService`)
File: `lib/services/encryption_service.dart`

- **Cipher:** `XChaCha20-Poly1305` (256-bit key, 24-byte random nonce, 16-byte Poly1305 MAC).
- **Wire format (v2):** `v2:<base64(nonce[24] || mac[16] || ciphertext)>`.
- **Legacy compatibility:** Read-only decryption support for legacy v1 12-byte ChaCha20-Poly1305 ciphertexts.
- **Key storage:** Abstracted behind `SecureKeyStore` (`FlutterSecureStorageKeyStore` in production; in-memory store for isolated unit tests).
- **Key zeroization:** `lockMemoryKey()` overwrites `_cachedKeyBytes` with zeroes (`fillRange(0, len, 0)`) and drops the reference.
- **Recovery Key:** `exportRecoveryKey()` / `importRecoveryKey()` handle validated base64 32-byte keys.
- **Zero-Knowledge Key Wrapping (`kw1$`):**
  - `wrapMasterKeyWithPassword()` derives a 256-bit wrapping key using PBKDF2-SHA256 (100,000 iterations, random 16-byte salt, inside `Isolate.run`), then encrypts the master key with XChaCha20-Poly1305:
    ```text
    kw1$<iterations>$<base64_salt>$<base64(nonce || mac || ciphertext)>
    ```
  - `unwrapAndInstallMasterKeyWithPassword()` verifies parameters (`iterations >= 10000`), decrypts, validates 32-byte length, and installs into OS secure storage.

### 2.3 Password Hashing (`PasswordHasher`)
File: `lib/services/encryption_service.dart`

- PBKDF2-HMAC-SHA256, default `100,000` iterations, 16-byte random salt, 32-byte derived output.
- Format: `pbkdf2$<iterations>$<base64_salt>$<base64_derived>`.
- Constant-time byte comparison (`_constantTimeEquals`) to avoid timing side channels.
- Async helpers (`hashPasswordAsync`, `verifyPasswordAsync`, `deriveKeyBytesAsync`) execute via `Isolate.run`.

---

## 3. Local Data Storage & Schemas

### 3.1 Main Application Database (`LocalDatabaseService`)
File: `lib/services/local_database_service.dart`  
Engine: `sqflite` (Android/iOS) / `sqflite_common_ffi` (Windows/Linux/macOS)

| Table | Purpose | Key Columns |
| :--- | :--- | :--- |
| `notes` | Regular & soft-deleted notes | `id`, `title`, `content`, `encrypted_content`, `created_at`, `updated_at`, `is_synced`, `password`, `password_hash`, `deleted_at`, `is_favorite`, `is_pinned`, `is_vault`, `tags` (JSON array), `user_id` |
| `note_revisions` | Time Machine snapshots | `id`, `note_id`, `title`, `content`, `label`, `saved_at` |
| `chat_sessions` | AI chat threads | `id`, `title`, `created_at`, `user_id` |
| `chat_history` | AI messages (`ON DELETE CASCADE`) | `id`, `session_id`, `role`, `message`, `timestamp`, `model_used`, `image_path`, `user_id` |
| `ai_settings` | Non-secret AI preferences | `key`, `value`, `user_id` (composite PK) |

### 3.2 Isolated Veil Keep Database (`vault.db`)
File: `lib/services/vault_service.dart`

| Table | Purpose | Key Columns |
| :--- | :--- | :--- |
| `vault_items` | Encrypted Veil Keep entries | `id`, `title`, `username`, `password`, `notes`, `created_at`, `updated_at`, `user_id` |

Every field (`title`, `username`, `password`, `notes`) is individually encrypted with Veil Keep's dedicated 256-bit key before insertion.

### 3.3 OS Secure Storage (`flutter_secure_storage`)
Stores only sensitive credentials and keys:
- Main notes master key (`safe_note_v2_master_key`)
- Dedicated Veil Keep master key (`inkveil_vault_dedicated_master_key_v2`)
- Salted PBKDF2 Veil Keep fallback PIN hash (`inkveil_vault_pin_v1`)
- AI credentials (currently backed by `FlutterSecureStorage`; transitioning away from manual API key entry)

---

## 4. Veil Keep Isolation & Fail-Closed Security

Files: `lib/services/vault_service.dart`, `lib/services/vault_pin_service.dart`, `lib/services/biometric_service.dart`, `lib/services/sync_policy.dart`, `lib/services/ai_context_filter.dart`

- **Dedicated Key Isolation:** `VaultService` constructs its own `EncryptionService.withStorageKey(storageKey: vaultMasterKeyStorageKey)` instance, completely decoupled from the regular notes key.
- **Fail-Closed Lock Guard:** `_requireUnlocked()` throws `VaultLockedException` for `saveItem`, `getAllItemsEncrypted`, `getItemDecrypted`, `deleteItem`, `updateItem`, and `wipeVault`. Calling `decryptTitle()` while locked returns `'***'`.
- **Fallback PIN:** For devices without biometrics, `VaultPinService` stores only a `v1:` random-salted PBKDF2-HMAC-SHA256 hash (`100,000` iterations, 16-byte salt, 256-bit output) in `SecureKeyStore`.
- **Owner Scoping:** All queries filter by current `user_id` (or `IS NULL` when signed out).
- **Strict Non-Leakage Gates:**
  - `SyncPolicy.isNoteAllowedForCloudSync(note)` → returns `false` if `note.isVault`.
  - `AiContextFilter.isNoteAllowedForAi(note)` → returns `false` if `note.isVault || note.isLocked || note.deletedAt != null`.

---

## 5. Screen Security, Privacy Shield & Clipboard Guard

- **`ScreenSecurityService`** (`lib/services/screen_security_service.dart`)  
  Activates when either user preference "Block all screenshots" is ON **or** Veil Keep is unlocked:
  - **Android / iOS:** `screen_protector` (`FLAG_SECURE` / secure window layer).
  - **Windows:** `MethodChannel('inkveil/screen_security')` → `SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE)`.
  - **macOS:** `MethodChannel('inkveil/screen_security')` → `NSWindow.sharingType = .none`.
  - **Linux:** Relies on `PrivacyShieldOverlay` due to compositor API limits.
- **`PrivacyShieldOverlay`** (`lib/widgets/privacy_shield_overlay.dart`)  
  Banking-style blur overlay activated immediately on lifecycle loss of focus (`inactive`, `hidden`, `paused`). On Linux, additionally subscribes to GTK `notify::is-active`, `focus-out-event`, and `leave-notify-event` (under strict protection) so moving the pointer off-window obscures content before capture.
- **`ClipboardGuard`** (`lib/services/clipboard_guard.dart`)  
  Schedules a cancellable `Timer` (default `30s`) that overwrites the clipboard with an empty string after copying sensitive Veil Keep fields.

---

## 6. Rich Text Editor, Embedded Tables & Templates

- **Editor (`quill_editor_screen.dart`):** Stores content as **Quill Delta JSON**. Supports bold, italic, underline, strikethrough, H1–H3, bullet/numbered lists, alignment, font color, 5-color text highlighting, and inline comments.
- **Interactive Embedded Tables (`lib/widgets/quill_table_embed.dart`):**
  - Uses `Expando<String>` (`_legacyNodeIds`) so legacy tables without serialized IDs preserve stable widget keys across `TextLine.build()` rebuilds.
  - `TableInteractionGuard` coordinates pointer/focus/keyboard events so taps inside cells do not trigger `flutter_quill`'s transparent tap recognizer or steal focus back to the main document.
- **Note Templates (`lib/models/note_template.dart`):** Static preset catalog providing structured starter title, icon, tags, and Markdown/text body.
- **Time Machine (`lib/widgets/time_machine_sheet.dart`):** Renders revision history from `note_revisions` using `diff_match_patch` inline highlights and restores any selected snapshot.
- **Markdown Export (`lib/services/export_service.dart`):** Converts Quill Delta JSON or raw text to `.md` files with YAML frontmatter packed inside a `.zip` via `archive`. Automatically filters out Vault, locked, and trashed notes through `AiContextFilter`.

---

## 7. Knowledge Engine

- **Wiki-Links & Backlinks (`lib/services/wiki_link_parser.dart`):**
  - Matches `\[\[([^\[\]]+)\]\]`, deduplicates preserving order of appearance.
  - `findBacklinks()` performs case-insensitive title lookup across all active notes.
- **Knowledge Graph (`lib/services/knowledge_graph_builder.dart`, `lib/screens/knowledge_graph_screen.dart`):**
  - Builds a graph containing two edge types: `GraphEdgeKind.wikiLink` and `GraphEdgeKind.sharedTag`.
  - Filtered through `AiContextFilter` before node/edge construction. Rendered interactively with `graphview`.
- **Smart Folders (`lib/services/smart_folder_engine.dart`):**
  - Pure filter engine supporting `SmartFilterKind`: `all`, `pinned`, `favorites`, `hasLinks`, `vault` (Veil Keep), and `byTag(tag)`.
- **Duplicate Detector (`lib/services/duplicate_detector.dart`):**
  - Unicode-aware tokenization (`[^\p{L}\p{N}\s]+`, token length >= 2).
  - Computes **Jaccard similarity** against existing notes while excluding Veil Keep, locked, and trashed notes.
- **Background Cleanup (`lib/services/cleanup_service.dart`):**
  - Automatically purges soft-deleted notes older than `30` days (configurable via `days`).

---

## 8. Math Notes, Shape Recognizer & Handwriting Recognition

- **Math Notes Parser (`lib/services/math_notes_parser.dart`):**
  - Evaluates lines ending with `=`.
  - Extracts arithmetic tokens (`+ - * / ( )`) and numbers with optional Vietnamese shorthand multipliers: `k` (`1,000`), `tr` / `m` (`1,000,000`).
  - Ignores descriptive text labels and skips lines without an operator/unit (so prose like `Hello =` does not trigger).
- **Shape Recognizer (`lib/services/shape_recognizer.dart`):**
  - Recognizes `freehand`, `line`, `circle`, `oval`, `rectangle`, and `triangle`.
  - Uses path-length ratios, normalized ellipse fitting, and **Ramer-Douglas-Peucker (RDP)** polygon simplification.
- **Handwriting Recognition (`lib/services/handwriting_recognition_service.dart`):**
  - Stores platform-agnostic `(x, y, timestampMs)` stroke points (`HandwritingPoint`).
  - Runs offline inference via `google_mlkit_digital_ink_recognition` and returns top candidates with platform-support guards.

---

## 9. AI Suite: Modes, Agent Tools, RAG & Hierarchical Live Indexer

### 9.1 AI Service & Modes (`lib/services/ai_service.dart`)
- Providers: **Gemini** and **Groq** (manual API key entry is being replaced by a new access mechanism; credentials are never stored in plaintext SQLite).
- Modes (`AiMode`): `chat`, `solve`, `solveAdvanced`, `summary`, `noteExpert`, `translate`, `companion`, `suggest`.

### 9.2 AI Agent Tool Harness (`lib/services/ai_agent_tools.dart`)
Sandboxed function-calling definitions and pure executors (all read/search operations pass through `AiContextFilter`):
- `search_notes(query)` — keyword or `#tag` lookup
- `list_recent_notes` — recent unlocked notes
- `read_note` — read content of a permitted note
- `create_note` — draft/create a new note
- `calculate_math` — evaluate arithmetic expressions

### 9.3 Local RAG Index (`lib/services/rag_index_service.dart`)
- Chunks unlocked, non-vault notes into `RagChunk` records (`noteId`, `title`, `text`, `termFreq`, `tokenCount`).
- Computes relevance scores normalized relative to the top match (`0.0 -> 1.0`).

### 9.4 Hierarchical Live Indexer & Action Planning (`lib/services/live_index_service.dart`, `lib/widgets/live_index_panel.dart`)
Designed to minimize token spend while turning long writing sessions and meeting notes into structured plans and navigable indexes:
- **Tier-0 local chunking + FNV-1a hash cache:** Unchanged boxes cost `0` tokens (`IndexBoxState.clean`).
- **Diff threshold:** Minor edits (`< 22%` delta) never trigger re-indexing.
- **Smart Flush:** Waits for `>= 120` dirty words + natural pause (`5s`) + cooldown (`25s`), with a `500`-word hard cap so non-stop dictation stays current.
- **Multi-box batching:** Labels up to `6` dirty boxes in a single request (1 shared system prompt).
- **Tier-1 labeled boxes (`IndexBox`):** Stores `label`, `gist`, `tags`, `todos`, `contentHash`, and character offsets (`startOffset`, `endOffset`).
- **Tier-2 super-boxes:** Aggregates `> 12` Tier-1 boxes into chapter maps to scale to 500k-word+ notes.
- **Lazy retrieval:** Filters compact metadata locally (`~25–40` tokens/box) and opens only the top `3–5` relevant raw boxes.
- **Interactive Planning UI (`LiveIndexPanel`):**
  - Integrated into `QuillEditorScreen` with four filter modes: `all`, `todos` (`Cần làm`), `outline`, and `chapters`.
  - Extracts action items (`IndexedTodoItem`, tracking `fromAi` source) for immediate planning.
  - **One-tap checklist insertion** (`_insertTodoFromIndex`) inserts any extracted to-do directly into the note as a checklist line.
  - **Jump-to-offset navigation** (`onJumpToOffset`) scrolls straight to the corresponding passage in the editor.
  - Paired with the inline AI **To-do** editor action to convert freeform text into structured checklists.

---

## 10. Offline Speech-to-Text & Meeting Recorder

- **Real-Time / Dictation Speech (`lib/services/speech_service.dart`):**
  1. **Sherpa-ONNX Zipformer** (`lib/services/sherpa_ffi_bridge.dart`): Decodes utterance PCM buffers in a dedicated background Dart isolate (`_sherpaWorkerIsolate`), keeping UI responsive (~29x faster than real-time on CPU).
  2. **Vosk** (`lib/services/vosk_ffi_bridge.dart`): Native FFI bridge using the bundled `vosk-model-small-vn` model.
  3. **Fallback:** Platform `speech_to_text` plugin.
- **100% Offline Meeting Recorder (`lib/services/meeting_recorder_service.dart`):**
  - Captures 16 kHz mono WAV locally via `arecord`.
  - Transcribes locally with bundled `whisper.cpp` CLI (`native/whisper/whisper-cli`).
  - Archives audio locally as compressed Opus/OGG via `ffmpeg` (~15 MB/hour).

---

## 11. Account Lifecycle & Adaptive Smart Sync Scheduler

- **Authentication (`lib/services/auth_service.dart`):**
  - Offline usage is supported without signing in (`user_id = null`).
  - On login/register, `_migrateOrphanData(userId)` transfers local orphan records across `notes`, `chat_sessions`, `chat_history`, and `ai_settings`.
  - Supports Google Sign-In and 3-option logout (Cancel / Logout only / Delete all local user data).
- **Smart Sync Policy (`lib/services/smart_sync_scheduler.dart`):**
  Pure, unit-tested decision engine preventing excessive sync requests:
  - `skipUnchanged` — SHA-256 hash deduplication (e.g., typing then deleting a character triggers 0 requests).
  - `skipBelowThreshold` / `skipCooldown` — respects minimum edit delta and cooldown window.
  - `thresholdReached` — flushes immediately when edit delta exceeds threshold after cooldown.
  - `idleAfterEdit` — flushes after editing pause.
  - `maxDirtyAge` — guarantees periodic checkpoint syncs during continuous sessions.
  - `exitFlush` / `manualSave` — always flushes on note exit or explicit save.

---

## 12. Built-In VPN / Proxy Core Bridge

Files: `lib/services/vpn_service.dart`, `lib/services/vpn_native_bridge.dart`, `lib/screens/vpn_settings_screen.dart`, `lib/widgets/vpn_status_badge.dart`

- Supports four modes (`VpnMode`): `tailscale`, `socks5`, `httpProxy`, and `direct`.
- Native Go core sources live under `native/vpn_core/` (`main.go`, `proxy_core.go`, `android_net.go`); compiled binaries (`libinkveil_vpn.so`, `inkveil_vpn.dll`, etc.) and local Tailscale state are gitignored.

---

## 13. Design System (Material 3 Expressive)

File: `lib/theme/m3e_tokens.dart`

- **Surfaces:** OLED dark (`#0D0F14` / `#161A23` / `#1E2430`) and light (`#F7F8FC` / `#FFFFFF` / `#EEF1F8`).
- **Semantic Accents:**
  - AI Assistant: Indigo (`#6366F1`) → Violet (`#8B5CF6`) gradient.
  - Veil Keep State: Emerald (`#10B981`, locked/safe) and Amber (`#F59E0B`, unlocked).
- Typography via `google_fonts`, motion via `flutter_animate`, custom loading indicator (`m3e_loading_indicator.dart`).

---

## 14. Project Layout

```text
note_app/
├── lib/
│   ├── controllers/        # highlight_controller.dart
│   ├── models/             # note, note_revision, note_template, live_index_models, user, vault_item
│   ├── providers/          # theme_provider.dart
│   ├── screens/            # 11 screens (notes, quill editor, sketch, graph, AI, archive,
│   │                       # favorites, login, main navigation, settings, VPN settings)
│   ├── services/           # 38 domain services & native FFI bridges
│   ├── theme/              # m3e_tokens.dart
│   └── widgets/            # 18 reusable widgets & overlays
├── assets/
│   ├── icon/               # Branding icons & wordmark
│   ├── models/             # Bundled vosk-model-small-vn
│   └── prompts/            # live_index_prompts.json
├── native/
│   ├── sherpa/             # c-api.h, sherpa_bridge.c, lib/, models/
│   ├── vosk/               # vosk_api.h, libvosk.so
│   ├── whisper/            # whisper-cli, models/ (*.bin gitignored)
│   └── vpn_core/           # Go proxy/VPN core & build scripts
├── installers/             # Windows Inno Setup scripts
└── test/                   # 25 automated test files
```

---

## 15. Native Assets & Build Packaging

- **Whisper models:** `native/whisper/models/*.bin` (e.g., `ggml-small-q5_1.bin`, ~181 MB) are excluded from Git due to GitHub's 100 MB limit. Place the model locally before running offline Whisper transcription.
- **VPN binaries:** Run `native/vpn_core/build_linux.sh` or `build_android.sh` locally to compile native libraries.
- **Release builds:**
  ```bash
  flutter build apk --release
  flutter build linux --release
  flutter build windows --release
  ```
- **Windows installer:** Compile `installers/installer_script.iss` with Inno Setup to output `installers/Output/InkveilSetup.exe`.

---

## 16. Testing & Static Analysis

```bash
flutter test
flutter analyze
```

Test suites (`test/`, 25 files) cover:
- Cryptography & key storage (`security_crypto_test.dart`, `encryption_integration_test.dart`, `payload_codec_test.dart`)
- Veil Keep & AI isolation (`vault_pin_service_test.dart`, `vault_strict_isolation_test.dart`, `note_vault_ai_isolation_test.dart`)
- Knowledge & editor engines (`engines_test.dart`, `v2_advanced_engines_test.dart`, `quill_table_embed_test.dart`, `shape_recognizer_test.dart`, `handwriting_service_test.dart`)
- AI, RAG & scheduler (`ai_agent_harness_test.dart`, `rag_index_service_test.dart`, `smart_sync_scheduler_test.dart`)
- Speech & meeting recorder (`speech_service_test.dart`, `vosk_ffi_smoke_test.dart`, `sherpa_ffi_smoke_test.dart`, `meeting_recorder_service_test.dart`)
- VPN & UI (`vpn_service_test.dart`, `vpn_native_bridge_integration_test.dart`, `vpn_status_badge_test.dart`, `widget_test.dart`)

---

## License

This software is **Source-Available — All Rights Reserved**. See [LICENSE](LICENSE) for details.
