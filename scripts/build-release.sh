#!/bin/sh
# Build a Release Calli.app signed with the Developer ID Application identity.
#
#   scripts/build-release.sh            build into .build-release/
#   scripts/build-release.sh --install  also copy it to /Applications/Calli.app
#
# CALLI_SIGN_IDENTITY and CALLI_TEAM override the signing identity and team.
# The result is signed with hardened runtime and a secure timestamp, but it is
# not notarized, so a copy downloaded on another Mac will be stopped by Gatekeeper.
set -eu

cd "$(dirname "$0")/.."

IDENTITY="${CALLI_SIGN_IDENTITY:-Developer ID Application}"
TEAM="${CALLI_TEAM:-MAK855QGSV}"
APP=".build-release/Build/Products/Release/Calli.app"
BUNDLE_ID="com.promethevslabs.calli"

xcodebuild \
    -project Calli.xcodeproj \
    -scheme Calli \
    -configuration Release \
    -derivedDataPath .build-release \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY="$IDENTITY" \
    DEVELOPMENT_TEAM="$TEAM" \
    ENABLE_HARDENED_RUNTIME=YES \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    OTHER_CODE_SIGN_FLAGS=--timestamp \
    build

codesign --verify --deep --strict --verbose=2 "$APP"

# A plain build injects get-task-allow (debugger attach), which notarization refuses.
if codesign -d --entitlements - --xml "$APP" 2>/dev/null | grep -q "get-task-allow"; then
    echo "Release signature still carries get-task-allow" >&2
    exit 1
fi

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Contents/Info.plist")
echo "Built Calli $VERSION ($BUILD) at $APP"

if [ "${1:-}" = "--install" ]; then
    DEST="/Applications/Calli.app"
    if [ -e "$DEST" ]; then
        EXISTING=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$DEST/Contents/Info.plist" 2>/dev/null || true)
        if [ "$EXISTING" != "$BUNDLE_ID" ]; then
            echo "Refusing to replace $DEST: its bundle id is '$EXISTING', not $BUNDLE_ID" >&2
            exit 1
        fi
    fi

    # Copy next to the destination and verify it before touching the installed
    # app, so a failed copy never leaves /Applications without a working Calli.
    STAGED="/Applications/.Calli.app.new.$$"
    BACKUP="/Applications/.Calli.app.old.$$"
    rm -rf "$STAGED"
    trap 'rm -rf "$STAGED"' EXIT
    ditto "$APP" "$STAGED"
    codesign --verify --deep --strict "$STAGED"

    if [ -e "$DEST" ]; then
        mv "$DEST" "$BACKUP"
    fi
    if ! mv "$STAGED" "$DEST"; then
        [ -e "$BACKUP" ] && mv "$BACKUP" "$DEST"
        echo "Install failed; kept the previous $DEST" >&2
        exit 1
    fi
    rm -rf "$BACKUP"
    echo "Installed $DEST"
fi
