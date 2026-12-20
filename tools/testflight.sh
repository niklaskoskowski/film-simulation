#!/usr/bin/env bash
# Release-Build archivieren und zu App Store Connect (TestFlight) hochladen.
#   ./tools/testflight.sh            → Build-Nummer = JJMMTTHHMM (immer aufsteigend)
#   BUILD=42 ./tools/testflight.sh   → eigene Build-Nummer
# Anmeldung: App-Store-Connect-API-Key aus $ASC_KEY_DIR (AuthKey_<ID>.p8 + asc_issuer_id), sonst die
# Apple-ID in Xcode. ASC_KEY_DIR kann in tools/testflight.local (nicht im Repo) gesetzt werden.
set -euo pipefail
cd "$(dirname "$0")/.."

[ -f tools/testflight.local ] && . tools/testflight.local
ASC_KEY_DIR="${ASC_KEY_DIR:-$HOME/.config/appstoreconnect}"
BUILD="${BUILD:-$(date +%y%m%d%H%M)}"
OUT="build/release"
ARCHIVE="$OUT/FilmPhysics-$BUILD.xcarchive"
mkdir -p "$OUT"

xcodegen >/dev/null

# API-Key (falls vorhanden) statt Xcode-Konto – unabhängig von abgelaufenen Anmeldungen
AUTH=()
KEY=$(ls "$ASC_KEY_DIR"/AuthKey_*.p8 2>/dev/null | head -n 1 || true)
if [ -n "$KEY" ] && [ -f "$ASC_KEY_DIR/asc_issuer_id" ]; then
  KEY_ID=$(basename "$KEY" .p8); KEY_ID=${KEY_ID#AuthKey_}
  AUTH=(-authenticationKeyPath "$KEY" -authenticationKeyID "$KEY_ID"
        -authenticationKeyIssuerID "$(tr -d '[:space:]' < "$ASC_KEY_DIR/asc_issuer_id")")
  echo "▸ Anmeldung per API-Key $KEY_ID"
fi

echo "▸ Archiviere Build $BUILD …"
xcodebuild archive \
  -project FilmPhysics.xcodeproj -scheme FilmPhysics -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  -derivedDataPath build/DD \
  -allowProvisioningUpdates ${AUTH[@]+"${AUTH[@]}"} \
  CURRENT_PROJECT_VERSION="$BUILD" \
  | tee "$OUT/archive.log" | grep -E "error:|ARCHIVE (SUCCEEDED|FAILED)" || true
[ -d "$ARCHIVE" ] || { echo "Archiv fehlgeschlagen – siehe $OUT/archive.log"; exit 1; }

cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>E7B7LV4G2Y</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST

echo "▸ Lade zu App Store Connect hoch …"
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportOptionsPlist "$OUT/ExportOptions.plist" \
  -exportPath "$OUT/export-$BUILD" \
  -allowProvisioningUpdates ${AUTH[@]+"${AUTH[@]}"} \
  | tee "$OUT/upload.log" | grep -E "error:|EXPORT (SUCCEEDED|FAILED)|Upload|uploaded" || true

grep -q "EXPORT SUCCEEDED" "$OUT/upload.log" || { echo "Upload fehlgeschlagen – siehe $OUT/upload.log"; exit 1; }
echo "✓ Build $BUILD hochgeladen. Nach der Verarbeitung (≈ 10–30 min) erscheint er in TestFlight."
