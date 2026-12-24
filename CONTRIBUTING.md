# Contributing to Inkveil

Thank you for your interest in contributing to **Inkveil**! Every bug report, feature idea, UI polish, documentation improvement, and pull request helps make Inkveil better.

> **Note on Licensing:** Inkveil is **Source-Available (All Rights Reserved)** — see [LICENSE](LICENSE). Before submitting a pull request, note that by contributing you grant the maintainer permission to include and distribute your contribution in Inkveil. Contributors are credited in release notes.

---

## Ways to Contribute

- **Bug Reports:** Found a crash, UI glitch, or encryption/UX edge case? Open a bug report using our template.
- **Feature Proposals:** Suggest improvements or new note-taking / privacy workflows.
- **Code Contributions:** Fix bugs, improve cross-platform polish (Android, iOS, Windows, Linux, macOS), optimize performance, or add tests.
- **Documentation & Translations:** Improve guides, inline docs, or UI copy (Vietnamese / English).

---

## Development Setup

### Prerequisites
- **Flutter SDK** `^3.10.1`
- Platform toolchain for your target OS (Android Studio, Visual Studio C++, or Linux GTK dev libraries)

### Clone & Run

```bash
git clone https://github.com/chalot28/Inkveil.git
cd Inkveil
mkdir -p assets && touch assets/.env
flutter pub get
flutter run
```

> **Note on Native Assets:** Large Whisper `.bin` models and compiled VPN core binaries are excluded from Git (see `.gitignore`). The app builds and tests run cleanly without them.

---

## Pull Request Workflow

1. **Discuss first** for large features or architectural changes by opening an issue.
2. **Fork** the repository and create a branch from `main`:
   ```bash
   git checkout -b feat/your-feature-name
   ```
3. **Keep changes focused** — one logical change per PR.
4. **Follow project invariants** (see [TECHNICAL_DOCS.md](TECHNICAL_DOCS.md)):
   - Never expose Veil Keep, locked, or trashed notes to AI, RAG, Knowledge Graph, Duplicate Detector, or Export.
   - Never commit secrets (`.env`, API keys, keystores, `google-services.json`) or large binary models (`*.bin`).
   - Do not add plaintext storage for master keys, PINs, or AI provider API keys.
5. **Run checks locally** before opening a PR:
   ```bash
   flutter analyze
   flutter test
   ```
6. **Use Conventional Commits** for commit messages and PR titles:
   - `feat:` new user-facing feature
   - `fix:` bug fix
   - `docs:` documentation only
   - `test:` adding or updating tests
   - `refactor:` code change that neither fixes a bug nor adds a feature
   - `chore:` tooling, CI, or maintenance

---

## Code of Conduct

All contributors are expected to follow our [Code of Conduct](CODE_OF_CONDUCT.md).
