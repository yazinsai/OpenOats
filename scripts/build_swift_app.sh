#!/usr/bin/env bash
set -euo pipefail

# Build macOS .app for OpenOats (Swift)
# Usage:
#   ./scripts/build_swift_app.sh
#
# For CI / explicit identity:
#   CODESIGN_IDENTITY="Developer ID Application: ..." ./scripts/build_swift_app.sh
#
# For smoke checks without code signing or installation:
#   SKIP_SIGN=1 SKIP_INSTALL=1 ./scripts/build_swift_app.sh
#
# To build and sign into dist/OpenOats.app without replacing /Applications/OpenOats.app:
#   SKIP_INSTALL=1 ./scripts/build_swift_app.sh
#
# The bundle version is derived from the latest git tag; override explicitly with:
#   APP_VERSION=1.82.0 ./scripts/build_swift_app.sh
#
# For notarization:
#   APPLE_ID="name@example.com"
#   APPLE_TEAM_ID="TEAMID123"
#   APPLE_APP_PASSWORD="xxxx-xxxx-xxxx-xxxx"

cd "$(dirname "$0")/.."
ROOT_DIR="$(pwd)"
SWIFT_DIR="$ROOT_DIR/OpenOats"
APP_NAME="OpenOats"
BUNDLE_ID="com.openoats.app"
SKIP_SIGN="${SKIP_SIGN:-0}"
SKIP_INSTALL="${SKIP_INSTALL:-0}"

echo "=== Building $APP_NAME (Swift) ==="

# Build release binaries: the app and the `oats` CLI it runs Processing in
cd "$SWIFT_DIR"
swift build -c release 2>&1
BINARY_PATH=".build/release/OpenOats"
OATS_PATH=".build/release/oats"

for binary in "$BINARY_PATH" "$OATS_PATH"; do
  if [[ ! -f "$binary" ]]; then
    echo "Build failed: binary not found at $binary"
    exit 1
  fi
done

echo "Binary built: $BINARY_PATH"

# Create .app bundle
APP_DIR="$ROOT_DIR/dist/$APP_NAME.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"
mkdir -p "$APP_DIR/Contents/Frameworks"

# Copy binaries
cp "$BINARY_PATH" "$APP_DIR/Contents/MacOS/OpenOats"
cp "$OATS_PATH" "$APP_DIR/Contents/MacOS/oats"

# Make the SwiftPM-built executable behave like a normal app bundle by
# teaching dyld to search the app's embedded Frameworks directory.
APP_BINARY="$APP_DIR/Contents/MacOS/OpenOats"
if ! otool -l "$APP_BINARY" | grep -Fq "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_BINARY"
  echo "Added app Frameworks rpath to executable"
fi

# Copy Info.plist
cp "$SWIFT_DIR/Sources/OpenOats/Info.plist" "$APP_DIR/Contents/Info.plist"

# Stamp the bundle version into the built app. The source Info.plist carries a
# placeholder version; release builds overwrite it from the tag in CI
# (release-dmg.yml). Mirror that for local builds by deriving the version from the
# latest git tag (override with APP_VERSION=...). Without this, local builds report
# the stale placeholder and Sparkle prompts to update on every launch.
if [[ -z "${APP_VERSION:-}" ]]; then
  TAG="$(git -C "$ROOT_DIR" describe --tags --abbrev=0 2>/dev/null || true)"
  APP_VERSION="${TAG#v}"
fi
if [[ -n "$APP_VERSION" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $APP_VERSION" "$APP_DIR/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $APP_VERSION" "$APP_DIR/Contents/Info.plist"
  echo "Set bundle version to $APP_VERSION"
else
  echo "Warning: no git tag found and APP_VERSION unset; bundle keeps placeholder version"
fi

# The Google OAuth client secret (GoogleOAuthClient.swift). Without it the app hides the Google account.
if [[ -n "${GOOGLE_CLIENT_SECRET:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Add :GoogleClientSecret string $GOOGLE_CLIENT_SECRET" "$APP_DIR/Contents/Info.plist"
fi

# Copy app icon
ICON_PATH="$SWIFT_DIR/Sources/OpenOats/Assets/AppIcon.icns"
if [[ -f "$ICON_PATH" ]]; then
  cp "$ICON_PATH" "$APP_DIR/Contents/Resources/AppIcon.icns"
  echo "App icon copied"
fi

# Copy Sparkle framework
SPARKLE_ARTIFACT_DIR="$SWIFT_DIR/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64"
SPARKLE_FW=$(find "$SPARKLE_ARTIFACT_DIR" -name "Sparkle.framework" -type d 2>/dev/null | head -1)
if [[ -n "$SPARKLE_FW" ]]; then
  cp -R "$SPARKLE_FW" "$APP_DIR/Contents/Frameworks/"
  echo "Sparkle.framework copied"
else
  echo "Warning: Sparkle.framework not found in build artifacts"
fi

# Copy SPM resource bundles (needed by swift-transformers for tokenizer fallback configs)
COPIED_BUNDLES=0
while IFS= read -r -d '' bundle; do
  bundle_name="$(basename "$bundle")"
  destination="$APP_DIR/Contents/Resources/$bundle_name"
  rm -rf "$destination"
  cp -R "$bundle" "$destination"
  COPIED_BUNDLES=$((COPIED_BUNDLES + 1))
done < <(find -L "$SWIFT_DIR/.build/release/" -maxdepth 1 -name "*.bundle" -type d -print0)
if [[ $COPIED_BUNDLES -gt 0 ]]; then
  echo "Copied $COPIED_BUNDLES SPM resource bundle(s)"
else
  echo "Warning: no SPM resource bundles found under $SWIFT_DIR/.build"
fi

# Add PkgInfo
echo -n "APPL????" > "$APP_DIR/Contents/PkgInfo"

echo "App bundle created: $APP_DIR"

if [[ "$SKIP_SIGN" == "1" ]]; then
  echo "Skipping code signing"
else
  # Auto-detect signing identity if not set
  if [[ -z "${CODESIGN_IDENTITY:-}" ]]; then
    CODESIGN_IDENTITY=$(security find-identity -v -p codesigning | grep "Developer ID Application" | head -1 | sed 's/.*"\(.*\)"/\1/' || true)
    if [[ -z "$CODESIGN_IDENTITY" ]]; then
      CODESIGN_IDENTITY=$(security find-identity -v -p codesigning | grep "Apple Development" | head -1 | sed 's/.*"\(.*\)"/\1/' || true)
    fi
  fi

  # Sign the app
  if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
    ENTITLEMENTS="$SWIFT_DIR/Sources/OpenOats/OpenOats.entitlements"
    echo "Signing with: $CODESIGN_IDENTITY"

    # Sign Sparkle components inside-out (innermost first)
    SPARKLE_FW_BUNDLE="$APP_DIR/Contents/Frameworks/Sparkle.framework"
    if [[ -d "$SPARKLE_FW_BUNDLE" ]]; then
      # Sign XPC service executables, then their bundles
      for xpc in "$SPARKLE_FW_BUNDLE"/Versions/B/XPCServices/*.xpc; do
        if [[ -d "$xpc" ]]; then
          codesign --force --options runtime --sign "$CODESIGN_IDENTITY" --timestamp "$xpc/Contents/MacOS/$(basename "${xpc%.xpc}")"
          codesign --force --options runtime --sign "$CODESIGN_IDENTITY" --timestamp "$xpc"
        fi
      done

      # Sign Autoupdate helper
      AUTOUPDATE="$SPARKLE_FW_BUNDLE/Versions/B/Autoupdate"
      if [[ -f "$AUTOUPDATE" ]]; then
        codesign --force --options runtime --sign "$CODESIGN_IDENTITY" --timestamp "$AUTOUPDATE"
      fi

      # Sign Updater.app
      UPDATER_APP="$SPARKLE_FW_BUNDLE/Versions/B/Updater.app"
      if [[ -d "$UPDATER_APP" ]]; then
        codesign --force --options runtime --sign "$CODESIGN_IDENTITY" --timestamp "$UPDATER_APP/Contents/MacOS/Updater"
        codesign --force --options runtime --sign "$CODESIGN_IDENTITY" --timestamp "$UPDATER_APP"
      fi

      # Sign the framework dylib, then the framework bundle
      codesign --force --options runtime --sign "$CODESIGN_IDENTITY" --timestamp "$SPARKLE_FW_BUNDLE/Versions/B/Sparkle"
      codesign --force --options runtime --sign "$CODESIGN_IDENTITY" --timestamp "$SPARKLE_FW_BUNDLE"
    fi

    # Sign the Processing child (no entitlements: it never touches the mic or the Keychain)
    codesign --force --options runtime --sign "$CODESIGN_IDENTITY" --timestamp "$APP_DIR/Contents/MacOS/oats"

    # Sign the main app bundle
    codesign --force --options runtime \
      --sign "$CODESIGN_IDENTITY" \
      --entitlements "$ENTITLEMENTS" \
      --timestamp \
      "$APP_DIR"

    echo "Code signing complete"
    codesign -vvv "$APP_DIR"
    codesign --verify --deep --strict "$APP_DIR"
    # Notarization rejects executables without the hardened runtime
    for executable in OpenOats oats; do
      signature="$(codesign -dv "$APP_DIR/Contents/MacOS/$executable" 2>&1)"
      if [[ "$signature" != *"(runtime)"* ]]; then
        echo "Hardened runtime missing on Contents/MacOS/$executable"
        exit 1
      fi
    done
  else
    echo "Warning: No signing identity found. App will be unsigned."
  fi
fi

if [[ "$SKIP_INSTALL" == "1" ]]; then
  echo "Skipping installation to /Applications"
else
  # Replace, not merge: files left from an older bundle break its code signature.
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP_DIR" /Applications/
  echo "Installed to /Applications/$APP_NAME.app"
fi

echo "=== Build complete ==="
