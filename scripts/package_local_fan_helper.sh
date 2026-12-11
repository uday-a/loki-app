#!/usr/bin/env bash
# Called from the Swift package root. All outputs are in the build or bundle directories.
set -euo pipefail
installed_helper=$1
HELPER_PATH=$2
SIGN_IDENTITY=$3
APP_REQ=$4
TOOL_REQ=$5
HELPER_ID=com.uday.loki.fan-helper
DAEMON_PLIST="Resources/$HELPER_ID.plist"
LOCAL_METADATA="$PWD/.build/fan-helper-packaging"
mkdir -p "$LOCAL_METADATA"
cp "$DAEMON_PLIST" "$LOCAL_METADATA/Helper-launchd.plist"
plutil -remove BundleProgram "$LOCAL_METADATA/Helper-launchd.plist"
plutil -remove AssociatedBundleIdentifiers "$LOCAL_METADATA/Helper-launchd.plist"

build_local_helper() {
    local info="$LOCAL_METADATA/Helper-Info-$1.plist"
    cat > "$info" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$HELPER_ID</string>
<key>CFBundleVersion</key><string>$1</string>
<key>SMAuthorizedClients</key><array><string>$APP_REQ</string></array>
</dict></plist>
PLIST
    swift build -c release --product LokiFanHelper \
        -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$info" \
        -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __launchd_plist -Xlinker "$LOCAL_METADATA/Helper-launchd.plist"
    cp ".build/release/LokiFanHelper" "$HELPER_PATH"
    codesign -s "$SIGN_IDENTITY" --force --options runtime --identifier "$HELPER_ID" "$HELPER_PATH"
}

# Rebuild from source with the approved tool's version. A changed code
# directory (including the embedded launch policy) needs a newer SMJobBless version.
installed_version=""
if [[ -f "$installed_helper" ]] && codesign --verify --strict -R="$TOOL_REQ" "$installed_helper"; then
    installed_version=$(launchctl plist __TEXT,__info_plist "$installed_helper" | awk -F '"' '$2 == "CFBundleVersion" {print $4}')
    [[ "$installed_version" =~ ^[1-9][0-9]{0,10}$ ]] || { echo "Invalid installed fan helper version" >&2; exit 1; }
fi
build_local_helper "${installed_version:-1}"
if [[ -n "$installed_version" ]]; then
    helper_digest() {
        codesign --display --verbose=4 "$1" 2>&1 | awk -F= '/^CDHash=/ {print $2; found=1} END {if (!found) exit 1}'
    }
    installed_digest=$(helper_digest "$installed_helper")
    rebuilt_digest=$(helper_digest "$HELPER_PATH")
    if [[ "$rebuilt_digest" != "$installed_digest" ]]; then
        if (( installed_version == 99999999999 )); then
            echo "Cannot increment installed fan helper version" >&2
            exit 1
        fi
        build_local_helper "$((installed_version + 1))"
    fi
fi
