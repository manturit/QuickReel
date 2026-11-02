#!/bin/bash
# Builds build/QuickReel.app (release) and signs it.
#
# Signing uses a self-signed certificate kept in a project-local keychain
# (build/signing.keychain-db). A stable identity means the Screen Recording,
# Camera and Microphone permissions you grant survive rebuilds; with plain
# ad-hoc signing macOS would ask again after every build.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/QuickReel.app"
IDENTITY="QuickReel Local Signing"
KEYCHAIN="$PWD/build/signing.keychain-db"
KEYCHAIN_PASS="quickreel-local"

mkdir -p build
echo "▸ Compiling (release)…"
swift build -c release --product QuickReel
swift build -c release --product SelfTest

if [ ! -f build/AppIcon.icns ]; then
  echo "▸ Rendering icon…"
  swiftc -O scripts/make_icon.swift -o build/make_icon
  build/make_icon build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi

echo "▸ Assembling $APP…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/QuickReel "$APP/Contents/MacOS/QuickReel"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

if [ ! -f "$KEYCHAIN" ]; then
  echo "▸ Creating local signing identity…"
  TMP="$(mktemp -d)"
  cat > "$TMP/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $IDENTITY
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -out "$TMP/id.p12" -passout pass:"$KEYCHAIN_PASS" -name "$IDENTITY"
  security create-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
  security set-keychain-settings "$KEYCHAIN"
  security unlock-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
  security import "$TMP/id.p12" -k "$KEYCHAIN" -P "$KEYCHAIN_PASS" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KEYCHAIN_PASS" "$KEYCHAIN" >/dev/null
  rm -rf "$TMP"
fi

echo "▸ Signing…"
security unlock-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
HASH="$(security find-identity -p codesigning "$KEYCHAIN" | awk -v id="\"$IDENTITY\"" '$3" "$4" "$5 == id {print $2; exit}')"
# codesign only finds identities in the keychain search list, so add the project
# keychain for the duration of the signature and always put the list back.
ORIGINAL_KEYCHAINS=()
while IFS= read -r line; do
  line="${line#"${line%%[![:space:]]*}"}"; line="${line%\"}"; line="${line#\"}"
  [ -n "$line" ] && ORIGINAL_KEYCHAINS+=("$line")
done < <(security list-keychains -d user)
restore_keychains() { security list-keychains -d user -s "${ORIGINAL_KEYCHAINS[@]}"; }
trap restore_keychains EXIT
security list-keychains -d user -s "${ORIGINAL_KEYCHAINS[@]}" "$KEYCHAIN"
if [ -z "$HASH" ] || ! codesign --force --sign "$HASH" --timestamp=none "$APP" 2>build/codesign.log; then
  echo "  (local identity unavailable — falling back to ad-hoc signing; see build/codesign.log)"
  codesign --force --sign - "$APP"
fi
restore_keychains
trap - EXIT
codesign --verify --verbose=1 "$APP"
echo "✓ Built $APP"
