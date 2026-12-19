# SafeNote - Secure & Synchronized Note Application

SafeNote is a modern, secure, and offline-first note-taking application built with Flutter. It utilizes XChaCha20 encryption for data security and syncs seamlessly across devices using a Turso (SQLite) backend.

## Features

*   **End-to-End Encryption**: Notes are encrypted using XChaCha20-Poly1305 before leaving your device. Your data remains private, even on the server.
*   **Rich Text Editor**: powered by `flutter_quill`, supporting formatting, lists, and more.
*   **Seamless Sync**: Real-time synchronization with Turso (libSQL) database.
*   **Offline-First**: Works completely offline. Changes are synced automatically when connectivity is restored.
*   **Cross-Platform**: Built with Flutter for a consistent experience on all platforms (Windows, Android, iOS).
*   **Password Protection**: Lock individual notes with a password for an extra layer of security.

## Technology Stack

*   **Frontend**: [Flutter](https://flutter.dev/)
*   **Database**: [sqflite](https://pub.dev/packages/sqflite) (Local), [Turso](https://turso.tech/) (Remote)
*   **Encryption**: [cryptography](https://pub.dev/packages/cryptography) (XChaCha20)
*   **State Management**: Native Flutter `setState` & `services` pattern.

## Setup & Installation

### Prerequisites
*   [Flutter SDK](https://docs.flutter.dev/get-started/install) installed.
*   A [Turso](https://turso.tech/) account and database.

### 1. Configure the Environment
Create a `.env` file in the root directory (or update `lib/services/turso_service.dart` directly if not using env vars) with your credentials:

```bash
# Turso Database Configuration
TURSO_DB_URL=libsql://your-database-name.turso.io
TURSO_AUTH_TOKEN=your-auth-token
```

### 2. Run the Application
```bash
# Get dependencies
flutter pub get

# Run on Windows
flutter run -d windows

# Run on Android/iOS
flutter run -d <device-id>
```

## Security Architecture

1.  **Local Storage**: Notes are stored in a local SQLite database for instant access.
2.  **Encryption**: When syncing, the content of the note is encrypted. The title remains visible for searchability (optional configuration).
3.  **Sync**: Encrypted data is transmitted to the remote Turso database.

## Contributing

Contributions are welcome! Please open an issue or submit a pull request for any improvements or bug fixes.

---
*Built with Flutter and Turso*
# Inkveil
