<div align="center">

<img src="assets/icon/inkveil_wordmark.png" alt="Inkveil" width="260" />

### Private, Offline-First Notes. Encrypted on Your Device.

**Inkveil** is a cross-platform note-taking and personal knowledge app built with **Flutter**. Write freely with rich text, tables, math, sketches, offline voice transcription, and an AI assistant—while keeping your secrets locked inside a strictly local, encrypted Vault.

![Version](https://img.shields.io/badge/version-1.1.0-blue)
![Flutter](https://img.shields.io/badge/Flutter-%5E3.10.1-02569B?logo=flutter&logoColor=white)
![Platforms](https://img.shields.io/badge/platforms-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20Linux%20%7C%20macOS-lightgrey)
![License](https://img.shields.io/badge/license-Source--Available%20%7C%20All%20Rights%20Reserved-critical)

[Key Highlights](#key-highlights) • [Privacy Promise](#privacy-promise) • [Quick Start](#quick-start) • [Technical Docs](TECHNICAL_DOCS.md) • [License](LICENSE)

</div>

---

## Key Highlights

- **Write Without Limits** — Full rich text editor (`flutter_quill`) with 5-color highlighting, inline comments, interactive embedded tables, ready-to-use templates, and **Time Machine** version history with visual diffs.
- **Think in Connections** — Link notes with `[[Wiki-Links]]`, explore your ideas visually in an interactive **Knowledge Graph**, filter automatically with **Smart Folders**, and catch overlap with **Duplicate Detection**.
- **Math, Sketch & Handwriting** — Evaluate inline math expressions ending in `=` (including Vietnamese shorthand like `2.2tr + 800k =`), draw on a freehand **Sketch Canvas** with automatic shape snapping ("Draw & Hold"), and convert handwriting to text offline.
- **100% Offline Voice & Meeting Notes** — Dictate offline using **Vosk** or **Sherpa-ONNX**, or record and transcribe meetings completely offline with **Whisper**.
- **Smart AI Companion (Optional)** — Connect your own **Gemini** or **Groq** API key to chat, summarize, translate, solve problems, run note tools, and live-index long documents—with API keys kept safely in your OS Keychain/Keystore.
- **Built-In Privacy & Vault** — Store passwords and sensitive entries inside an isolated, biometric/PIN-protected **Vault** that **never leaves your device** and is **never visible to AI**. Protected by screenshot blocking, automatic blur on focus loss, and a 30-second clipboard auto-clear.
- **No Lock-In, No Forced Sign-In** — Use Inkveil completely offline without creating an account. Export your regular notes anytime to standard Markdown (`.md`) inside a `.zip` archive (ready for Obsidian or VS Code).

---

## Privacy Promise

| Data | Encrypted | Stays Local Only | Visible to AI |
| :--- | :---: | :---: | :---: |
| **Regular Notes** | Yes (`XChaCha20-Poly1305`) | Offline-first (optional sync) | Yes |
| **Locked / Trashed Notes** | Yes | Offline-first | **No** |
| **Password Vault** | Yes (dedicated key) | **Always** | **No** |
| **AI API Keys** | OS Keychain / Keystore | **Always** | N/A |

---

## Quick Start

### Requirements
- Flutter SDK `^3.10.1`
- Platform SDKs for your target OS (Android Studio, Visual Studio C++, or Linux GTK toolchain)

### Install & Run

```bash
flutter pub get
flutter run
```

> To enable AI features, open **Settings** inside the app and add your own Gemini or Groq API key.

---

## Documentation

- **[TECHNICAL_DOCS.md](TECHNICAL_DOCS.md)** — In-depth technical documentation covering the client architecture, cryptography & compression pipeline, local SQLite schema, Vault isolation, AI Agent / RAG / Live Indexer, offline speech FFI bridges, screen security, and build/testing guides.

---

## License

Inkveil is released as **Source-Available — All Rights Reserved**.  
The source code is publicly viewable for transparency, security inspection, and learning, **not** for copying, redistribution, or commercial use. See [LICENSE](LICENSE) for full terms.
