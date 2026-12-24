# Inkveil

**Inkveil** is a cross-platform, offline-first, end-to-end encrypted note-taking app built with **Flutter**. It combines Zero-Knowledge local encryption, an isolated password Vault, lossless payload compression, a rich knowledge workspace, offline speech transcription, and an AI writing assistant—with optional encrypted cloud sync.

![Version](https://img.shields.io/badge/version-1.1.0-blue)
![Flutter](https://img.shields.io/badge/Flutter-%5E3.10.1-02569B?logo=flutter&logoColor=white)
![Platforms](https://img.shields.io/badge/platforms-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20Linux-lightgrey)
![Encryption](https://img.shields.io/badge/encryption-XChaCha20--Poly1305-2EA043)

---

## Table of Contents

- [Key Features](#key-features)
- [Privacy & Data Isolation](#privacy--data-isolation)
- [Technology Stack](#technology-stack)
- [Project Structure](#project-structure)
- [Getting Started](#getting-started)
- [Offline Speech Models & Native Assets](#offline-speech-models--native-assets)
- [Building & Packaging](#building--packaging)
- [Testing](#testing)
- [Contributing](#contributing)
- [Security Reporting](#security-reporting)
- [License](#license)

---

## Key Features

- **End-to-End Encryption & Integrity**
  - Notes are compressed with **ZLib (DEFLATE level 9)** and tagged with a **SHA-256** integrity checksum **before** being encrypted with **XChaCha20-Poly1305** (24-byte nonce).
  - Master keys live in OS secure storage (`flutter_secure_storage`) and are zeroed from RAM when locked.
  - Supports Recovery Key backup/restore and encrypted master key wrapping for multi-device use.
- **Strictly Local-Only Vault**
  - Stored in a separate encrypted SQLite database (`vault.db`) with its own dedicated 256-bit key.
  - Fail-closed lock guard (`local_auth` biometrics/PIN), screen protection (`screen_protector`), clipboard guard, **never synced to the cloud**, and **never exposed to AI**.
- **Rich Workspace & Knowledge Tools**
  - Rich text editor (`flutter_quill`), Wiki-links & interactive Knowledge Graph (`graphview`), Smart Folders, Duplicate Detector, and Time Machine revision history (`diff_match_patch`).
  - Math Notes evaluator, Sketch Canvas with shape & digital ink recognition (`google_mlkit_digital_ink_recognition`), and Speech-to-Text.
- **AI Agent (Gemini & Groq)**
  - Supports tool calling (`search_notes`, `list_recent_notes`, `read_note`, `create_note`, `calculate_math`) with strict Vault/locked-note/trash isolation (`AiContextFilter`).
  - Provider API keys are configured in-app and stored in OS Keychain/Keystore via `flutter_secure_storage` (never plaintext SQLite).
- **Offline-First Design**
  - Works completely offline using local SQLite (`sqflite` / `sqflite_common_ffi`).
- **Privacy & Network Tools**
  - Optional built-in native Go VPN core integration (platform binaries are excluded from Git).

---

## Privacy & Data Isolation

| Data Type | Storage | Encrypted | Synced | Accessible by AI |
| :--- | :--- | :---: | :---: | :---: |
| Regular notes | Local SQLite (`notes`) | Yes (XChaCha20-Poly1305) | Optional (encrypted, text-only) | Yes |
| Locked / Trashed notes | Local SQLite (`notes`) | Yes | Optional (encrypted) | **No** |
| Password Vault items | Isolated `vault.db` | Yes (dedicated 256-bit key) | **No** | **No** |
| AI provider API keys | OS Keychain / Keystore | OS-protected | **No** | N/A |
| Master key | OS Keychain / Keystore | OS-protected | Wrapped only | **No** |

---

## Technology Stack

- **Frontend:** Flutter (Android, iOS, Windows, Linux)
- **Local Storage:** `sqflite`, `sqflite_common_ffi`, `flutter_secure_storage`, `shared_preferences`
- **Crypto & Compression:** `cryptography` (XChaCha20-Poly1305), `crypto` (HMAC-SHA256 / SHA-256), `dart:io` `ZLibCodec(level: 9)`
- **Editor & Knowledge Tools:** `flutter_quill`, `flutter_markdown`, `graphview`, `diff_match_patch`
- **Speech & ML:** `speech_to_text`, `google_mlkit_digital_ink_recognition`, native FFI bridges (Vosk, Sherpa-ONNX, Whisper)

---

## Project Structure

```text
note_app/
├── lib/
│   ├── controllers/        # Editor & highlight controllers
│   ├── models/             # Note, VaultItem, User, Revision, Template models
│   ├── providers/          # App state (theme, etc.)
│   ├── screens/            # UI screens (notes, editor, sketch, graph, AI, VPN, settings)
│   ├── services/           # Crypto, PayloadCodec, Local DB, Sync, Vault, AI, Speech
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
└── test/                   # Unit, crypto, isolation, and widget tests
```

---

## Getting Started

### Prerequisites

- **Flutter SDK** (`^3.10.1`)
- **Platform toolchains** for your target OS:
  - Android: Android Studio / SDK
  - Linux: `clang`, `cmake`, `ninja-build`, `pkg-config`, `libgtk-3-dev`
  - Windows: Visual Studio (C++ Desktop workload) + optional Inno Setup for installer packaging

### Install Dependencies

```bash
flutter pub get
```

### Run the App

```bash
flutter run
```

To use AI features, add your Gemini or Groq API key in-app under **Settings** (stored securely in your OS Keychain/Keystore).

> **Note:** Never commit `.env`, `google-services.json`, `GoogleService-Info.plist`, keystores, or other local secrets to Git. They are excluded via `.gitignore`.

---

## Offline Speech Models & Native Assets

Inkveil integrates offline speech-to-text bridges (`vosk`, `sherpa`, `whisper`). Because large binary models exceed GitHub's 100 MB file size limit, **Whisper `.bin` models are excluded from Git**:

- `native/whisper/models/*.bin` (e.g. `ggml-small-q5_1.bin`, ~181 MB) is listed in `.gitignore`.
- To enable local Whisper transcription, place your quantized GGML model manually into `native/whisper/models/` on your development machine.
- Compiled VPN core binaries (`libinkveil_vpn.so`, `inkveil_vpn.dll`, etc.) are also excluded from Git; build them locally using the scripts in `native/vpn_core/`.

---

## Building & Packaging

### Android

```bash
flutter build apk --release
```

### Linux

```bash
flutter build linux --release
```

### Windows (+ Inno Setup Installer)

```bash
flutter build windows --release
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
