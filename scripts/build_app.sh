#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

cd "$ROOT_DIR"

# Release version (CFBundleShortVersionString); the build number is the commit count.
VERSION="${LOKI_VERSION:-1.0.0}"
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
# A release (NOTARY_PROFILE set) needs its own version, the update key (without it, people
# who install it never get another update) and the crash-report DSN (env or Keychain, below).
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    [[ -n "${LOKI_VERSION:-}" ]] || { echo "ERROR: a release needs LOKI_VERSION (1.0.0 is already out)"; exit 1; }
    [[ -n "${SPARKLE_PUBLIC_KEY:-}" ]] || { echo "ERROR: a release needs SPARKLE_PUBLIC_KEY (ai_docs/release-process.md)"; exit 1; }
    [[ -n "${SENTRY_DSN:-}" ]] || security find-generic-password -s loki-sentry-dsn >/dev/null 2>&1 \
        || { echo "ERROR: a release needs SENTRY_DSN or the Keychain item loki-sentry-dsn"; exit 1; }
fi

# After a restart macOS mounts Xcode's Metal Toolchain at a new path, and a saved build
# plan that names the old one fails ("unable to spawn process …/metal"). Plans are rebuilt.
PLANS="$ROOT_DIR/.build/out/Intermediates.noindex/XCBuildData"
if [[ -d "$PLANS" ]] && METAL="$(xcrun -f metal 2>/dev/null)" \
    && ! grep -rqF --include=manifest.json "${METAL%/Metal.xctoolchain/*}" "$PLANS"; then
    rm -rf "$PLANS"
fi

echo "Building Loki in release mode..."
swift build -c release

BIN_PATH="$ROOT_DIR/.build/release/Loki"
APP_DIR="$ROOT_DIR/Loki.app"
MACOS_DIR="$APP_DIR/Contents/MacOS"
RESOURCES_DIR="$APP_DIR/Contents/Resources"

# Quit a Loki running from this bundle before replacing it. macOS can no longer
# match a running app to a bundle that changed on disk, and then silently drops
# the keys it posts: pastes stop landing until it is reopened.
if pgrep -f "^$MACOS_DIR/Loki\$" >/dev/null; then
    echo "Quitting the running Loki (reopen it after the build: open -g -j \"$APP_DIR\")..."
    osascript -e "tell application \"$APP_DIR\" to quit" >/dev/null 2>&1 || true
    for _ in {1..20}; do pgrep -f "^$MACOS_DIR/Loki\$" >/dev/null || break; sleep 0.25; done
    pkill -f "^$MACOS_DIR/Loki\$" || true
fi

echo "Creating macOS .app bundle..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR"
mkdir -p "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/Loki"
# The model process (Gemma on the GPU), started by Loki when needed.
cp "$ROOT_DIR/.build/release/LokiModel" "$MACOS_DIR/LokiModel"
# Keep symbols beside the build (crash reports), ship the binaries without them.
for exe in Loki LokiModel; do
    rm -rf "$ROOT_DIR/.build/$exe.dSYM"
    dsymutil "$ROOT_DIR/.build/release/$exe" -o "$ROOT_DIR/.build/$exe.dSYM"
    strip -x "$MACOS_DIR/$exe"
done
cp "$ROOT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
cp "$ROOT_DIR/Sources/Loki/Resources/GoogleG.png" "$RESOURCES_DIR/GoogleG.png"
# Grammar rules (scripts/build_grammar_data.sh makes them).
ditto "$ROOT_DIR/Resources/Grammar" "$RESOURCES_DIR/Grammar"
# Open-source notices (Settings › About Loki): models and grammar, then every
# package's licence and NOTICE. swift-syntax only builds macros; it isn't shipped.
{
    cat "$ROOT_DIR/Resources/Acknowledgements.txt"
    for pkg in "$ROOT_DIR"/.build/checkouts/*/; do
        name=$(basename "$pkg"); [[ "$name" == swift-syntax ]] && continue
        for f in "$pkg"LICENSE* "$pkg"LICENCE* "$pkg"COPYING* "$pkg"NOTICE*; do
            [[ -f "$f" ]] && printf '\n\n==== %s · %s ====\n\n' "$name" "$(basename "$f")" && cat "$f"
        done
    done
} > "$RESOURCES_DIR/Acknowledgements.txt"
# Swift package resources, found in Contents/Resources: MLX's GPU shaders
# (mlx-swift_Cmlx.bundle; building them needs Xcode's Metal Toolchain:
# xcodebuild -downloadComponent MetalToolchain) and tokenizer fallbacks. Only bundles
# the programs name (their Bundle.module accessor): .build keeps stale ones from
# earlier builds, and those must not ship.
PROGRAM_STRINGS=$(strings "$MACOS_DIR/Loki" "$MACOS_DIR/LokiModel")
for bundle in "$ROOT_DIR"/.build/release/*.bundle; do
    grep -qF "$(basename "$bundle" .bundle)" <<< "$PROGRAM_STRINGS" || continue
    ditto "$bundle" "$RESOURCES_DIR/$(basename "$bundle")"
done
[[ -s "$RESOURCES_DIR/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib" ]] \
    || { echo "ERROR: MLX shaders missing; install the Metal Toolchain and rebuild"; exit 1; }

# Sparkle (app updates). Loki isn't sandboxed, so Sparkle's XPC services are
# not needed and are left out.
SPARKLE_DIR="$APP_DIR/Contents/Frameworks/Sparkle.framework"
mkdir -p "$APP_DIR/Contents/Frameworks"
ditto "$ROOT_DIR/.build/release/Sparkle.framework" "$SPARKLE_DIR"
rm -rf "$SPARKLE_DIR/Versions/B/XPCServices" "$SPARKLE_DIR/XPCServices"
# A dependency uses Swift Span; macOS 14 and 15 lack its back-deploy library.
SPAN_LIB="$(xcrun --find swift | xargs dirname)/../lib/swift-6.2/macosx/libswiftCompatibilitySpan.dylib"
cp "$SPAN_LIB" "$APP_DIR/Contents/Frameworks/"
# Update feed: the appcast attached to the latest release of the public
# uday-a/loki-app repo (the source stays private for now).
APPCAST_URL="${LOKI_APPCAST_URL:-https://github.com/uday-a/loki-app/releases/latest/download/appcast.xml}"

cat << PLIST > "$APP_DIR/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>Loki</string>
    <key>CFBundleDisplayName</key>
    <string>Loki</string>
    <key>CFBundleIdentifier</key>
    <string>com.uday.loki</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleExecutable</key>
    <string>Loki</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>DTSDKName</key>
    <string>macosx26.2</string>
    <key>DTPlatformVersion</key>
    <string>26.2</string>
    <key>LSUIElement</key>
    <true/>
    <key>SUFeedURL</key>
    <string>$APPCAST_URL</string>
    <key>SUEnableAutomaticChecks</key>
    <true/>
    <key>SUAutomaticallyUpdate</key>
    <true/>
    <key>LSMultipleInstancesProhibited</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Loki uses the microphone for local on-device voice dictation.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Loki uses on-device speech recognition to transcribe your voice locally.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>Loki asks Finder to move an app you uninstall to the Trash, and asks for your password to set up Closed-Lid Mode.</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>com.uday.loki</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>loki</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST
# Release builds only: the EdDSA public key that verifies downloaded updates
# (from Sparkle's generate_keys). Without it the app never checks for updates.
if [[ -n "${SPARKLE_PUBLIC_KEY:-}" ]]; then
    plutil -insert SUPublicEDKey -string "$SPARKLE_PUBLIC_KEY" "$APP_DIR/Contents/Info.plist"
fi
# Crash reports (Sentry project uday-dx/loki) only in builds with a DSN: SENTRY_DSN,
# else the Keychain item loki-sentry-dsn (the maintainer's Mac). Anyone else's build
# has neither and sends nothing; SENTRY_DSN= (empty) also turns it off (CrashReporter.swift).
SENTRY_DSN="${SENTRY_DSN-$(security find-generic-password -s loki-sentry-dsn -w 2>/dev/null || true)}"
if [[ -n "$SENTRY_DSN" ]]; then
    plutil -insert SentryDSN -string "$SENTRY_DSN" "$APP_DIR/Contents/Info.plist"
fi
# Upload the symbols so Sentry shows function names and lines. Token: SENTRY_AUTH_TOKEN,
# else the Keychain item loki-sentry-auth-token (organization token, org:ci). None: skipped.
SENTRY_AUTH_TOKEN="${SENTRY_AUTH_TOKEN:-$(security find-generic-password -s loki-sentry-auth-token -w 2>/dev/null || true)}"
if [[ -n "$SENTRY_DSN" && -n "$SENTRY_AUTH_TOKEN" ]]; then
    (cd "$ROOT_DIR/.build" && rm -f dsyms.zip && zip -qr dsyms.zip Loki.dSYM LokiModel.dSYM)
    # Header through stdin, so the token isn't in the process list.
    if printf 'Authorization: Bearer %s\n' "$SENTRY_AUTH_TOKEN" | curl -sf -o /dev/null -H @- \
        -F "file=@$ROOT_DIR/.build/dsyms.zip" https://us.sentry.io/api/0/projects/uday-dx/loki/files/dsyms/; then
        echo "Uploaded debug symbols to Sentry"
    else
        echo "warning: couldn't upload debug symbols to Sentry"
    fi
fi

# Sign with the hardened runtime on every build, so local builds run under the
# same rules as a release. Default: the stable local keychain identity, so the
# macOS Accessibility (TCC) grant survives rebuilds. For a release set
# CODESIGN_IDENTITY="Developer ID Application: …" (adds a secure timestamp).
ENTITLEMENTS="$ROOT_DIR/Resources/Loki.entitlements"
SIGN_IDENTITY="${CODESIGN_IDENTITY:-GemmaWriter Dev}"
HELPER_ID="com.uday.loki.fan-helper"
DAEMON_PLIST="$ROOT_DIR/Resources/$HELPER_ID.plist"
HELPER_PATH="$MACOS_DIR/LokiFanHelper"
SIGN_FLAGS=(--force --options runtime)
# Match the exact selected identity; local development certificates may be self-signed.
SIGN_HASH=$(security find-identity -p codesigning | awk -F '"' -v identity="$SIGN_IDENTITY" '$2 == identity { split($1, a, /[[:space:]]+/); print a[3]; exit }')
if [[ -n "$SIGN_HASH" && "$SIGN_IDENTITY" != "Developer ID Application:"* && "$SIGN_IDENTITY" != "Apple Development:"* ]]; then
    # The SDK's SMAppService distribution path needs a notarized app. SMJobBless
    # installs a root-owned, mutually signature-checked helper for local builds.
    HELPER_DIR="$APP_DIR/Contents/Library/LaunchServices"
    HELPER_PATH="$HELPER_DIR/$HELPER_ID"
    mkdir -p "$HELPER_DIR"
    APP_REQ="identifier \"com.uday.loki\" and certificate leaf = H\"$SIGN_HASH\""
    TOOL_REQ="identifier \"$HELPER_ID\" and certificate leaf = H\"$SIGN_HASH\""
    plutil -insert SMPrivilegedExecutables -xml "<dict><key>$HELPER_ID</key><string>$TOOL_REQ</string></dict>" "$APP_DIR/Contents/Info.plist"
    bash "$SCRIPT_DIR/package_local_fan_helper.sh" "/Library/PrivilegedHelperTools/$HELPER_ID" \
        "$HELPER_PATH" "$SIGN_IDENTITY" "$APP_REQ" "$TOOL_REQ"
else
    mkdir -p "$APP_DIR/Contents/Library/LaunchDaemons"
    cp "$DAEMON_PLIST" "$APP_DIR/Contents/Library/LaunchDaemons/"
    cp "$ROOT_DIR/.build/release/LokiFanHelper" "$HELPER_PATH"
fi
if [[ -n "$SIGN_HASH" ]]; then
    echo "Signing with identity: $SIGN_IDENTITY"
    [[ "$SIGN_IDENTITY" == "Developer ID Application:"* ]] && SIGN_FLAGS+=(--timestamp)
else
    echo "WARNING: identity '$SIGN_IDENTITY' not found; falling back to ad-hoc signing."
    echo "         Fan control requires a signed build."
    SIGN_IDENTITY=-
fi
if [[ -z "${TOOL_REQ:-}" ]]; then
    codesign -s "$SIGN_IDENTITY" "${SIGN_FLAGS[@]}" --identifier "$HELPER_ID" "$HELPER_PATH"
fi
# Sparkle's helpers first (inside out), then the framework, then the app.
for item in "$SPARKLE_DIR/Versions/B/Autoupdate" "$SPARKLE_DIR/Versions/B/Updater.app" "$SPARKLE_DIR" \
            "$APP_DIR/Contents/Frameworks/libswiftCompatibilitySpan.dylib"; do
    codesign -s "$SIGN_IDENTITY" "${SIGN_FLAGS[@]}" "$item"
done
codesign -s "$SIGN_IDENTITY" "${SIGN_FLAGS[@]}" --identifier com.uday.loki.model "$MACOS_DIR/LokiModel"
if [[ "$SIGN_IDENTITY" != "Developer ID Application:"* && "$SIGN_IDENTITY" != "Apple Development:"* ]]; then
    # A self-signed or ad-hoc identity has no Team ID, so the hardened runtime
    # refuses to load Sparkle.framework. Local builds only; releases keep
    # library validation.
    LOCAL_ENTITLEMENTS="$ROOT_DIR/.build/Loki.local.entitlements"
    cp "$ENTITLEMENTS" "$LOCAL_ENTITLEMENTS"
    /usr/libexec/PlistBuddy -c "Add :com.apple.security.cs.disable-library-validation bool true" "$LOCAL_ENTITLEMENTS"
    ENTITLEMENTS="$LOCAL_ENTITLEMENTS"
fi
codesign -s "$SIGN_IDENTITY" "${SIGN_FLAGS[@]}" --entitlements "$ENTITLEMENTS" "$APP_DIR"
codesign --verify --strict --verbose=2 "$APP_DIR"
if [[ -n "${TOOL_REQ:-}" ]]; then
    codesign --verify --strict -R="$TOOL_REQ" "$HELPER_PATH"
    codesign --verify --strict -R="$APP_REQ" "$APP_DIR"
fi

# Notarize only when asked. One-time setup (you type the credentials, they stay
# in your keychain):  xcrun notarytool store-credentials loki-notary --key … --key-id … --issuer …
# then:  CODESIGN_IDENTITY="Developer ID Application: …" NOTARY_PROFILE=loki-notary ./scripts/build_app.sh
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    [[ "$SIGN_IDENTITY" == Developer\ ID* ]] || { echo "ERROR: notarizing needs a Developer ID identity"; exit 1; }
    ZIP="$ROOT_DIR/.build/Loki-$VERSION.zip"
    ditto -c -k --keepParent "$APP_DIR" "$ZIP"
    echo "Submitting to Apple notary service..."
    xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP_DIR"
    spctl --assess --type execute --verbose=2 "$APP_DIR"
    rm "$ZIP" && ditto -c -k --keepParent "$APP_DIR" "$ZIP"
    echo "Notarized download: $ZIP"
fi

echo "Successfully built Loki.app at: $APP_DIR"
echo "To run it: open $APP_DIR"
