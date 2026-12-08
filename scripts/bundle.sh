#!/bin/zsh
# Builds build/magicos.app (release), signs it with a stable identity, optionally installs + launches.
#   scripts/bundle.sh            → build/magicos.app
#   scripts/bundle.sh --install  → also copy to ~/Applications and (re)start
# Signing identity: $SIGN_IDENTITY, else "Apple Development: …", else "magicos Local Signing".
set -euo pipefail
cd "${0:A:h}/.."

swift build -c release --product MagicApp 2>&1 | grep -v -e xcrun -e "XCTest paths" -e '^\s*$' || true
BIN=$(swift build -c release --show-bin-path 2>/dev/null)
[[ -x "$BIN/MagicApp" ]] || { echo "Build fehlgeschlagen"; exit 1; }

APP=build/magicos.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/MagicApp" "$APP/Contents/MacOS/magicos"
cp Resources/Info.plist "$APP/Contents/"
# SwiftPM resource bundles (KeyboardShortcuts localizations). SwiftPM 5.10 looks for them next to
# the .app (not allowed when signing), then falls back to the build dir — which exists for a local build.
cp -R "$BIN"/*.bundle "$APP/Contents/Resources/" 2>/dev/null || true

IDENTITY="${SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  IDENTITY=$(security find-identity -p codesigning | grep -o '"Apple Development: [^"]*"' | head -1 | tr -d '"' || true)
fi
if [[ -z "$IDENTITY" ]] && security find-certificate -c "magicos Local Signing" >/dev/null 2>&1; then
  IDENTITY="magicos Local Signing"
fi
if [[ -z "$IDENTITY" ]]; then
  echo "⚠︎ Kein Zertifikat gefunden → ad-hoc signiert. Berechtigungen gehen bei jedem Build verloren."
  echo "  Einmalig ausführen: scripts/create-signing-cert.sh"
  IDENTITY="-"
fi
codesign --force --sign "$IDENTITY" --identifier local.magicos "$APP"
echo "✓ $APP signiert mit: $IDENTITY"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x magicos 2>/dev/null && sleep 0.5 || true
  mkdir -p ~/Applications
  rm -rf ~/Applications/magicos.app
  cp -R "$APP" ~/Applications/
  open ~/Applications/magicos.app
  echo "✓ Installiert und gestartet: ~/Applications/magicos.app"
fi
