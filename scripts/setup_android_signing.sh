#!/usr/bin/env bash
set -euo pipefail

# Generates a single permanent Android release keystore for Inkveil so
# in-place APK upgrades never fail with certificate mismatch errors.
# IMPORTANT: Never commit the generated .jks file or key.properties to Git.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ANDROID_DIR="$APP_DIR/android"
KEYSTORE_PATH="$ANDROID_DIR/app/upload-keystore.jks"
KEY_PROPS_PATH="$ANDROID_DIR/key.properties"
ALIAS="${INKVEIL_KEY_ALIAS:-inkveil-release}"

if [ -f "$KEYSTORE_PATH" ]; then
  echo "Keystore already exists at: $KEYSTORE_PATH"
  echo "Refusing to overwrite it (overwriting breaks updates for existing users)."
  exit 1
fi

if ! command -v keytool >/dev/null 2>&1; then
  echo "Error: keytool not found. Install a JDK (e.g. OpenJDK 17) first."
  exit 1
fi

read -rsp "Enter new keystore password (min 6 chars): " STORE_PASS
echo
read -rsp "Confirm keystore password: " STORE_PASS_CONFIRM
echo
if [ "$STORE_PASS" != "$STORE_PASS_CONFIRM" ] || [ "${#STORE_PASS}" -lt 6 ]; then
  echo "Error: Passwords do not match or are shorter than 6 characters."
  exit 1
fi

read -rsp "Enter key password (press Enter to reuse keystore password): " KEY_PASS
echo
if [ -z "$KEY_PASS" ]; then
  KEY_PASS="$STORE_PASS"
fi

mkdir -p "$(dirname "$KEYSTORE_PATH")"
keytool -genkeypair -v \
  -keystore "$KEYSTORE_PATH" \
  -storetype PKCS12 \
  -keyalg RSA \
  -keysize 2048 \
  -validity 10000 \
  -alias "$ALIAS" \
  -storepass "$STORE_PASS" \
  -keypass "$KEY_PASS"

cat > "$KEY_PROPS_PATH" <<EOF
storePassword=$STORE_PASS
keyPassword=$KEY_PASS
keyAlias=$ALIAS
storeFile=upload-keystore.jks
EOF
chmod 600 "$KEYSTORE_PATH" "$KEY_PROPS_PATH"

echo
echo "=== DONE ==="
echo "Local files created (already gitignored):"
echo "  - $KEYSTORE_PATH"
echo "  - $KEY_PROPS_PATH"
echo
echo "Add these 4 secrets to GitHub Repository -> Settings -> Secrets and variables -> Actions:"
echo "  ANDROID_KEY_ALIAS         = $ALIAS"
echo "  ANDROID_KEYSTORE_PASSWORD = (the password you entered)"
echo "  ANDROID_KEY_PASSWORD      = (the key password you entered)"
echo "  ANDROID_KEYSTORE_BASE64   = output of:"
echo "    base64 -w 0 \"$KEYSTORE_PATH\""
echo
echo "IMPORTANT: Back up upload-keystore.jks and passwords safely."
echo "Existing phones running a DEBUG-signed APK must uninstall once before installing"
echo "the first release-signed APK. Every update after that will install smoothly in-place."
