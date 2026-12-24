# Inkveil

**Inkveil** is a cross-platform, offline-first, end-to-end encrypted note-taking app built with **Flutter**. It combines Zero-Knowledge local encryption, an isolated password Vault, lossless payload compression, a rich knowledge workspace, offline speech transcription, and an AI writing assistant—synced securely through a private **Cloudflare Worker** proxy backed by **Turso (libSQL)**.

![Version](https://img.shields.io/badge/version-1.1.0-blue)
![Flutter](https://img.shields.io/badge/Flutter-%5E3.10.1-02569B?logo=flutter&logoColor=white)
![Platforms](https://img.shields.io/badge/platforms-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20Linux-lightgrey)
![Encryption](https://img.shields.io/badge/encryption-XChaCha20--Poly1305-2EA043)

---

## Table of Contents

- [Key Features](#key-features)
- [Security & Sync Architecture](#security--sync-architecture)
- [Privacy & Threat Model](#privacy--threat-model)
- [Technology Stack](#technology-stack)
- [Project Structure](#project-structure)
- [Getting Started](#getting-started)
- [Configuration Reference](#configuration-reference)
- [Offline Speech Models & Native Assets](#offline-speech-models--native-assets)
- [Building & Packaging](#building--packaging)
- [Testing](#testing)
- [Troubleshooting](#troubleshooting)
- [Contributing](#contributing)
- [Security Reporting](#security-reporting)
- [License](#license)

---

## Key Features

- **End-to-End Encryption & Integrity**
  - Notes are compressed with **ZLib (DEFLATE level 9)** and tagged with a **SHA-256** integrity checksum **before** being encrypted with **XChaCha20-Poly1305** (24-byte nonce).
  - Master keys live in OS secure storage (`flutter_secure_storage`) and are zeroed from RAM when locked.
  - Supports Zero-Knowledge password-wrapped master key export/import (`kw1$...`) for multi-device sync, plus Recovery Key backup.
- **Strictly Local-Only Vault**
  - Stored in a separate encrypted SQLite database (`vault.db`) with its own dedicated 256-bit key.
  - Fail-closed lock guard (`local_auth` biometrics/PIN), screen protection (`screen_protector`), clipboard guard, **never synced to the cloud**, and **never exposed to AI**.
- **Rich Workspace & Knowledge Tools**
  - Rich text editor (`flutter_quill`), Wiki-links & interactive Knowledge Graph (`graphview`), Smart Folders, Duplicate Detector, and Time Machine revision history (`diff_match_patch`).
  - Math Notes evaluator, Sketch Canvas with shape & digital ink recognition (`google_mlkit_digital_ink_recognition`), and Speech-to-Text.
- **AI Agent (Gemini & Groq)**
  - Supports tool calling (`search_notes`, `list_recent_notes`, `read_note`, `create_note`, `calculate_math`) with strict Vault/locked-note/trash isolation (`AiContextFilter`).
  - Provider API keys are stored in OS Keychain/Keystore via `flutter_secure_storage` (never plaintext SQLite).
- **Offline-First & Hardened Cloud Sync**
  - Works completely offline using local SQLite (`sqflite` / `sqflite_common_ffi`).
  - Cloud sync routes through a private **Cloudflare Worker** proxy so database credentials never live inside the client app.
- **Privacy & Network Tools**
  - Optional built-in native Go VPN core integration (platform binaries are excluded from Git).

---

## Security & Sync Architecture

```text
Flutter App (Local SQLite)
  └─ Plaintext
       └─ ZLib-9 Compress + SHA-256 Integrity Header (z9:<sha256>:<base64>)
            └─ XChaCha20-Poly1305 AEAD Encryption (v2:)
                 └─ HMAC-SHA256 App Signature + Timestamp + Single-Use Nonce + JWT
                      └─ Cloudflare Worker Proxy (private)
                           ├─ Rejects unsigned / expired / replayed requests
                           ├─ Verifies PBKDF2-SHA256 credentials & HS256 JWT
                           ├─ Enforces text-only policy (blocks embedded images)
                           ├─ Enforces 100 MiB/user quota from server-side DB totals
                           └─ Compact-and-replace upsert + expired tombstone cleanup -> Turso (libSQL)
```

### Data Isolation Matrix

| Data Type | Storage | Encrypted | Synced to Cloud | Accessible by AI |
| :--- | :--- | :---: | :---: | :---: |
| Regular notes | Local SQLite (`notes`) | Yes (XChaCha20-Poly1305) | Yes (text-only) | Yes |
| Locked / Trashed notes | Local SQLite (`notes`) | Yes | Yes (encrypted) | **No** |
| Password Vault items | Isolated `vault.db` | Yes (dedicated 256-bit key) | **No** | **No** |
| AI provider API keys | OS Keychain / Keystore | OS-protected | **No** | N/A |
| Master key & JWT | OS Keychain / Keystore | OS-protected | Wrapped only (`kw1$...`) | **No** |

---

## Privacy & Threat Model

- **Zero-Knowledge Sync:** The Worker and Turso database only store compressed ciphertext and server-side quota metadata—never plaintext note contents or Vault records.
- **Text-Only Cloud Policy:** Requests carrying binary/image MIME types, `data:image/...` URIs, or embedded image JSON markers are rejected by the Worker (`400`/`415`).
- **Client App Signing Secret:** `APP_SIGNING_SECRET` is passed at build time via `--dart-define` to deter casual abuse/spam. Because it ships inside a client binary, it should **not** be treated as a confidential server secret; user authentication and authorization are enforced by per-user PBKDF2-SHA256 credentials and short-lived HS256 JWTs.

---

## Technology Stack

- **Frontend:** Flutter (Android, iOS, Windows, Linux)
- **Local Storage:** `sqflite`, `sqflite_common_ffi`, `flutter_secure_storage`, `shared_preferences`
- **Crypto & Compression:** `cryptography` (XChaCha20-Poly1305), `crypto` (HMAC-SHA256 / SHA-256), `dart:io` `ZLibCodec(level: 9)`
- **Editor & Knowledge Tools:** `flutter_quill`, `flutter_markdown`, `graphview`, `diff_match_patch`
- **Speech & ML:** `speech_to_text`, `google_mlkit_digital_ink_recognition`, native FFI bridges (Vosk, Sherpa-ONNX, Whisper)
- **Cloud Sync Backend:** Private Cloudflare Worker proxy + Turso (libSQL)

---

## Project Structure

```text
note_app/
├── lib/
│   ├── controllers/        # Editor & highlight controllers
│   ├── models/             # Note, VaultItem, User, Revision, Template models
│   ├── providers/          # App state (theme, etc.)
│   ├── screens/            # UI screens (notes, editor, sketch, graph, AI, VPN, settings)
│   ├── services/           # Crypto, PayloadCodec, Sync, WorkerApiClient, Vault, AI, Speech
│   └── widgets/            # Reusable UI components
├── assets/
│   ├── icon/               # App branding icons
│   ├── models/             # Bundled Vosk Vietnamese small model
│   └── prompts/            # Prompt templates
├── native/
│   ├── sherpa/             # Sherpa-ONNX FFI bridge & models
│   ├── vosk/               # Vosk native library & headers
│   ├── whisper/            # Whisper CLI & local models (*.bin gitignored)
│   └── vpn_core/           # Go VPN core source (build artifacts gitignored)
├── installers/             # Windows Inno Setup installer scripts
└── test/                   # Unit, crypto, isolation, and widget tests (25 suites)
```

---

## Getting Started

### Prerequisites

- **Flutter SDK** (`^3.10.1`)
- **Platform toolchains** for your target OS:
  - Android: Android Studio / SDK
  - Linux: `clang`, `cmake`, `ninja-build`, `pkg-config`, `libgtk-3-dev`
  - Windows: Visual Studio (C++ Desktop workload) + optional Inno Setup for installer packaging
- A running **Inkveil sync Worker** endpoint and its shared `APP_SIGNING_SECRET`

### Install Dependencies

```bash
flutter pub get
```

### Run the App

Pass configuration via `--dart-define` rather than committing secrets to `.env` or source files:

```bash
flutter run \
  --dart-define=SYNC_WORKER_URL=https://your-worker.example.com \
  --dart-define=APP_SIGNING_SECRET=<your-app-signing-secret>
```

> **Note:** Never commit `.env`, `.dev.vars`, `google-services.json`, `GoogleService-Info.plist`, keystores, or private backend (`worker/`) credentials to Git. They are excluded via `.gitignore`.

---

## Configuration Reference

| Variable | Passed Via | Required | Description |
| :--- | :--- | :---: | :--- |
| `SYNC_WORKER_URL` | `--dart-define` | Yes (for sync) | Base URL of your private Cloudflare Worker proxy |
| `APP_SIGNING_SECRET` | `--dart-define` | Yes (for sync) | Shared HMAC-SHA256 signing key configured on the Worker |

AI provider keys (Gemini / Groq) are configured in-app under **Settings** and stored locally in OS secure storage (`flutter_secure_storage`).

---

## Offline Speech Models & Native Assets

Inkveil integrates offline speech-to-text bridges (`vosk`, `sherpa`, `whisper`). Because large binary models exceed GitHub's 100 MB file size limit, **Whisper `.bin` models are excluded from Git**:

- `native/whisper/models/*.bin` (e.g. `ggml-small-q5_1.bin`, ~181 MB) is listed in `.gitignore`.
- To enable local Whisper transcription, download/place your quantized GGML model manually into `native/whisper/models/` on your development machine.
- Compiled VPN core binaries (`libinkveil_vpn.so`, `inkveil_vpn.dll`, etc.) are also excluded from Git; build them locally using the scripts in `native/vpn_core/`.

---

## Building & Packaging

### Android

```bash
flutter build apk --release \
  --dart-define=SYNC_WORKER_URL=https://your-worker.example.com \
  --dart-define=APP_SIGNING_SECRET=<your-app-signing-secret>
```

### Linux

```bash
flutter build linux --release \
  --dart-define=SYNC_WORKER_URL=https://your-worker.example.com \
  --dart-define=APP_SIGNING_SECRET=<your-app-signing-secret>
```

### Windows (+ Inno Setup Installer)

```bash
flutter build windows --release \
  --dart-define=SYNC_WORKER_URL=https://your-worker.example.com \
  --dart-define=APP_SIGNING_SECRET=<your-app-signing-secret>
```

Then compile `installers/installer_script.iss` with Inno Setup to generate `installers/Output/InkveilSetup.exe`. See `installers/BUILD_INSTALLER.md` for details.

---

## Testing

Run the full test suite (crypto, Vault isolation, AI context filter, payload codec, sync scheduler, speech, and widget tests):

```bash
flutter test
```

Run static analysis:

```bash
flutter analyze
```

---

## Troubleshooting

- **Git push rejected (`GH001: Large files detected`):**
  Ensure large Whisper models (`native/whisper/models/*.bin`) are ignored in `.gitignore` and never committed. If one was already committed locally before pushing, remove it from unpushed history with `git filter-branch` or `git-filter-repo` (or track it with Git LFS).
- **Auth/Sync fails with missing `APP_SIGNING_SECRET`:**
  Make sure you run or build the app with `--dart-define=APP_SIGNING_SECRET=...` matching the secret configured in your Worker.
- **Sync fails with `401` / `403` / `409`:**
  Check device system clock drift (signatures expire after 5 minutes), confirm the nonce isn't replayed, and re-authenticate if your JWT has expired (default TTL: 7 days).

---

## Contributing

1. Open an issue to discuss large architectural or security-related changes.
2. Create a feature branch from `main`.
3. Ensure `flutter test` passes and no secrets, build outputs, or large binary models are staged.
4. Submit a clear pull request describing your changes.

---

## Security Reporting

If you discover a security vulnerability in Inkveil, please **do not** open a public issue. Report it privately to the repository maintainer via GitHub Security Advisories or direct contact with reproduction steps.

---

## License

No license file is currently included in this repository. All rights are reserved until a `LICENSE` file is added.
