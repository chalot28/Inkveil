# Inkveil

**Inkveil** is a cross-platform, offline-first, end-to-end encrypted note-taking app built with **Flutter**. It combines Zero-Knowledge local encryption, an isolated password Vault, lossless payload compression, a rich knowledge workspace, and an AI writing assistant—synced securely through a private **Cloudflare Worker** proxy backed by **Turso (libSQL)**.

## Key Features

- **End-to-End Encryption & Integrity**
  - Notes are compressed with **ZLib (DEFLATE level 9)** and tagged with a **SHA-256** integrity checksum **before** being encrypted with **XChaCha20-Poly1305** (24-byte nonce).
  - Master keys live in OS secure storage (`flutter_secure_storage`) and are zeroed from RAM when locked.
- **Strictly Local-Only Vault**
  - Stored in a separate encrypted SQLite database (`vault.db`) with its own dedicated 256-bit key.
  - Fail-closed lock guard (`local_auth` biometrics/PIN), screen protection, clipboard guard, **never synced to the cloud**, and **never exposed to AI**.
- **Rich Workspace & Knowledge Tools**
  - Rich text editor (`flutter_quill`), Wiki-links & interactive Knowledge Graph (`graphview`), Smart Folders, Duplicate Detector, and Time Machine revision history (`diff_match_patch`).
  - Math Notes evaluator, Sketch Canvas with shape & digital ink recognition (ML Kit), and Speech-to-Text.
- **AI Agent (Gemini & Groq)**
  - Supports tool calling (`search_notes`, `list_recent_notes`, `read_note`, `create_note`, `calculate_math`) with strict Vault/locked-note isolation (`AiContextFilter`).
  - Provider API keys are stored in OS Keychain/Keystore via `flutter_secure_storage` (never plaintext SQLite).
- **Offline-First & Hardened Cloud Sync**
  - Works completely offline using local SQLite (`sqflite` / `sqflite_common_ffi`).
  - Cloud sync routes through a private **Cloudflare Worker** proxy so database credentials never live inside the client app.

## Security & Sync Architecture

```text
Flutter App (Local SQLite)
  └─ Plaintext
       └─ ZLib-9 Compress + SHA-256 Integrity Header (z9:<sha256>:<base64>)
            └─ XChaCha20-Poly1305 AEAD Encryption
                 └─ HMAC-SHA256 App Signature + Timestamp + Single-Use Nonce + JWT
                      └─ Cloudflare Worker Proxy
                           ├─ Rejects unsigned/replayed requests
                           ├─ Verifies PBKDF2-SHA256 credentials & HS256 JWT
                           ├─ Enforces text-only policy (blocks embedded images)
                           ├─ Enforces 100 MiB/user quota from server-side DB totals
                           └─ Compact-and-replace upsert + expired tombstone cleanup -> Turso (libSQL)
```

## Technology Stack

- **Frontend:** Flutter (Android, iOS, Windows, Linux)
- **Local Storage:** `sqflite` / `sqflite_common_ffi` + `flutter_secure_storage`
- **Crypto & Compression:** `cryptography` (XChaCha20-Poly1305), `crypto` (HMAC-SHA256 / SHA-256), `dart:io` `ZLibCodec(level: 9)`
- **Cloud Sync Backend:** Private Cloudflare Worker proxy + Turso (libSQL)

## Getting Started

### Prerequisites

- Flutter SDK (`^3.10.1`)
- A running sync Worker endpoint (and its shared `APP_SIGNING_SECRET`)

### Install Dependencies

```bash
flutter pub get
```

### Run the App

Pass secrets via `--dart-define` rather than committing them to `.env` or source files:

```bash
flutter run \
  --dart-define=SYNC_WORKER_URL=https://your-worker.example.com \
  --dart-define=APP_SIGNING_SECRET=<your-app-signing-secret>
```

> **Note:** Never commit `.env`, `.dev.vars`, `google-services.json`, keystores, or private backend credentials to Git. They are excluded via `.gitignore`.

### Run Tests

```bash
flutter test
```

## Contributing

Contributions and bug reports are welcome. Please open an issue or pull request before making large architectural changes.
