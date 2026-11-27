#!/bin/sh
# Builds build/PhonakMix.app (menu bar only, no Dock icon).
set -e
cd "$(dirname "$0")"
APP=build/PhonakMix.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Universal binaries (Apple silicon + Intel), macOS 14+.
universal() {  # universal <output> <swiftc args...>
  out=$1; shift
  for arch in arm64 x86_64; do
    swiftc -O -target $arch-apple-macos14 "$@" -o "build/$(basename "$out").$arch"
  done
  lipo -create "build/$(basename "$out").arm64" "build/$(basename "$out").x86_64" -output "$out"
  rm "build/$(basename "$out").arm64" "build/$(basename "$out").x86_64"
}
universal "$APP/Contents/MacOS/PhonakMix" -parse-as-library Sources/*.swift
# aidman: the samurai frames in cli/samurai.txt are compiled in as a string.
mkdir -p build/cli
cp cli/aidman.swift build/cli/main.swift
{ printf 'let samuraiSource = #"""\n'; cat cli/samurai.txt; printf '"""#\n'; } > build/cli/SamuraiFrames.swift
universal "$APP/Contents/MacOS/aidman" build/cli/main.swift build/cli/SamuraiFrames.swift
cp Resources/init-R.txt Resources/init-L.txt "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.phonakmac.PhonakMix</string>
  <key>CFBundleName</key><string>Phonak Mix</string>
  <key>CFBundleExecutable</key><string>PhonakMix</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSBluetoothAlwaysUsageDescription</key><string>Connects to your hearing aids to set the surroundings/media mix and read battery levels.</string>
</dict>
</plist>
EOF
codesign --force -s - "$APP/Contents/MacOS/aidman"
codesign --force -s - "$APP"
echo "built $(pwd)/$APP"

# Install to ~/Applications so the login item points at a stable location.
if [ "$1" = "install" ]; then
  pkill -x PhonakMix 2>/dev/null && sleep 1 || true
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/PhonakMix.app"
  cp -R "$APP" "$HOME/Applications/"
  open "$HOME/Applications/PhonakMix.app"
  # `aidman` terminal command: link it into a user-writable directory on PATH.
  AIDMAN="$HOME/Applications/PhonakMix.app/Contents/MacOS/aidman"
  for dir in /opt/homebrew/bin /usr/local/bin "$HOME/.local/bin"; do
    if [ -d "$dir" ] && [ -w "$dir" ]; then ln -sf "$AIDMAN" "$dir/aidman"; echo "linked $dir/aidman"; break; fi
  done
  echo "installed and launched $HOME/Applications/PhonakMix.app"
fi
