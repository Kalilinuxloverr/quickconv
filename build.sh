#!/bin/sh
# Builds build/QuickConv.app (Apple chip + Intel, macOS 14+) and build/QuickConv.dmg to share.
set -e
cd "$(dirname "$0")"

# Static ffmpeg for both chips (ffmpeg.martin-riedl.de), checksum-verified and merged into one universal binary.
if [ ! -x vendor/bin/ffmpeg ]; then
  tmp=$(mktemp -d)
  for arch in arm64 amd64; do
    loc=""
    for _ in 1 2 3; do
      loc=$(curl -fsIL "https://ffmpeg.martin-riedl.de/redirect/latest/macos/$arch/release/ffmpeg.zip" | grep -i '^location' | tail -1 | awk '{print $2}' | tr -d '\r')
      [ -n "$loc" ] && break
      sleep 2
    done
    curl -fsSL -o "$tmp/$arch.zip" "https://ffmpeg.martin-riedl.de$loc"
    curl -fsSL -o "$tmp/$arch.sha256" "https://ffmpeg.martin-riedl.de$loc.sha256"
    [ "$(shasum -a 256 "$tmp/$arch.zip" | cut -c1-64)" = "$(cut -c1-64 "$tmp/$arch.sha256")" ] || { echo "Prüfsumme falsch: $arch"; exit 1; }
    mkdir -p "$tmp/$arch" && unzip -oq "$tmp/$arch.zip" -d "$tmp/$arch"
  done
  mkdir -p vendor/bin
  lipo -create "$tmp/arm64/ffmpeg" "$tmp/amd64/ffmpeg" -output vendor/bin/ffmpeg
  rm -rf "$tmp"
fi

swift build -c release --arch arm64 --arch x86_64
BIN=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)
APP=build/QuickConv.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN/QuickConv" "$APP/Contents/MacOS/"
cp vendor/bin/ffmpeg "$APP/Contents/Helpers/"
cp Info.plist "$APP/Contents/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
codesign --force --sign - "$APP/Contents/Helpers/ffmpeg"
codesign --force --sign - "$APP"

# Disk image to share: the app plus a shortcut to the Applications folder.
DMG=build/QuickConv.dmg
stage=$(mktemp -d)
cp -R "$APP" "$stage/"
ln -s /Applications "$stage/Programme"
hdiutil create -volname QuickConv -srcfolder "$stage" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$stage"
echo "Fertig: $APP und $DMG"
