<div align="center">

<p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/icon/inkveil_wordmark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/icon/inkveil_wordmark_light.png" />
    <img src="assets/icon/inkveil_wordmark_light.png" alt="Inkveil" height="92" align="absmiddle" />
  </picture>&nbsp;&nbsp;&nbsp;&nbsp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/icon/inkveil_logo_color.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/icon/inkveil_logo_color_light.png" />
    <img src="assets/icon/inkveil_logo_color_light.png" alt="Inkveil Logo" height="108" align="absmiddle" />
  </picture>
</p>

### Private, Offline-First Notes. Encrypted on Your Device.

**Inkveil** is a cross-platform note-taking and personal knowledge app built with **Flutter**. Write freely with rich text, tables, math, sketches, offline voice transcription, and an AI assistant—while keeping your secrets locked inside **Veil Keep**, a strictly local, encrypted space.

![Version](https://img.shields.io/badge/version-1.1.0-blue)
![CI](https://github.com/chalot28/Inkveil/actions/workflows/ci.yml/badge.svg)
![Flutter](https://img.shields.io/badge/Flutter-%5E3.10.1-02569B?logo=flutter&logoColor=white)
![Platforms](https://img.shields.io/badge/platforms-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20Linux%20%7C%20macOS-lightgrey)
![License](https://img.shields.io/badge/license-Source--Available%20%7C%20All%20Rights%20Reserved-critical)

[Key Highlights](#key-highlights) • [Privacy Promise](#privacy-promise) • [Quick Start](#quick-start) • [Technical Docs](TECHNICAL_DOCS.md) • [Contributing](CONTRIBUTING.md) • [Security](SECURITY.md) • [License](LICENSE)

</div>

---

## Key Highlights

- **Write Without Limits** — Full rich text editor (`flutter_quill`) with 5-color highlighting, inline comments, interactive embedded tables, ready-to-use templates, and **Time Machine** version history with visual diffs.
- **Think in Connections** — Link notes with `[[Wiki-Links]]`, explore your ideas visually in an interactive **Knowledge Graph**, filter automatically with **Smart Folders**, and catch overlap with **Duplicate Detection**.
- **Math, Sketch & Handwriting** — Evaluate inline math expressions ending in `=` (including Vietnamese shorthand like `2.2tr + 800k =`), draw on a freehand **Sketch Canvas** with automatic shape snapping ("Draw & Hold"), and convert handwriting to text offline.
- **100% Offline Voice & Meeting Notes** — Dictate offline using **Vosk** or **Sherpa-ONNX**, or record and transcribe meetings completely offline with **Whisper**.
- **Planning & Live Indexing** — Real-time **Live Index Panel** turns long notes and meetings into structured outlines, chapters, and extracted action items. Filter by **All / To-dos / Outline / Chapters**, jump straight to any section, and insert extracted tasks as interactive checklists with one tap.
- **Smart AI Companion (Optional)** — Chat, summarize, translate, solve problems, generate action checklists, and run note tools with optional AI assistance.
- **Built-In Privacy & Veil Keep** — Store passwords and sensitive entries inside **Veil Keep**, an isolated, biometric/PIN-protected space that **never leaves your device** and is **never visible to AI**. Protected by screenshot blocking, automatic blur on focus loss, and a 30-second clipboard auto-clear.
- **No Lock-In, No Forced Sign-In** — Use Inkveil completely offline without creating an account. Export your regular notes anytime to standard Markdown (`.md`) inside a `.zip` archive (ready for Obsidian or VS Code).

---

## Privacy Promise

| Data | Encrypted | Stays Local Only | Visible to AI |
| :--- | :---: | :---: | :---: |
| **Regular Notes** | Yes (`XChaCha20-Poly1305`) | Offline-first (optional sync) | Yes |
| **Locked / Trashed Notes** | Yes | Offline-first | **No** |
| **Veil Keep** | Yes (dedicated key) | **Always** | **No** |
| **AI Credentials** | OS Keychain / Keystore | **Always** | N/A |

---

## Quick Start

### Requirements
- Flutter SDK `^3.10.1`
- Platform SDKs for your target OS (Android Studio, Visual Studio C++, or Linux GTK toolchain)

### Install & Run

```bash
mkdir -p assets && touch assets/.env
flutter pub get
flutter run
```

---

## Documentation

- **[TECHNICAL_DOCS.md](TECHNICAL_DOCS.md)** — Client architecture, cryptography & compression pipeline, local SQLite schema, Veil Keep isolation, AI / RAG / Live Indexer, offline speech bridges, screen security, and build/testing guides.

---

## License

Inkveil is released as **Source-Available — All Rights Reserved**.  
The source code is publicly viewable for transparency, security inspection, and learning, **not** for copying, redistribution, or commercial use. See [LICENSE](LICENSE) for full terms.
