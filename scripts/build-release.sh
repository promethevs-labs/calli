#!/bin/sh
# Build a Release Calli.app signed with the Developer ID Application identity.
#
#   scripts/build-release.sh                       build into .build-release/
#   scripts/build-release.sh --notarize            also notarize and staple it
#   scripts/build-release.sh --notarize --install  then copy it to /Applications
#
# CALLI_SIGN_IDENTITY and CALLI_TEAM override the signing identity and team.
# The app is signed with hardened runtime and a secure timestamp. Without
# --notarize, a copy downloaded on another Mac is stopped by Gatekeeper.
#
# Notarization uses the team's App Store Connect API key, the same one
# lagom-studio/off-the-phone uses for TestFlight. The key file stays at
# ~/.appstoreconnect/private_keys/AuthKey_<KEYID>.p8 (or under
# $API_PRIVATE_KEYS_DIR, as for altool) and is never read, copied or printed
# here: this script passes notarytool its path plus the key ID and issuer ID,
# which are identifiers, not secrets. CALLI_NOTARY_KEY_ID and
# CALLI_NOTARY_ISSUER override them. `passkey show asc` lists the keys on this
# Mac by ID and `passkey doctor` checks their permissions.
set -eu

cd "$(dirname "$0")/.."

IDENTITY="${CALLI_SIGN_IDENTITY:-Developer ID Application}"
TEAM="${CALLI_TEAM:-MAK855QGSV}"
APP=".build-release/Build/Products/Release/Calli.app"
BUNDLE_ID="com.promethevslabs.calli"
NOTARY_KEY_ID="${CALLI_NOTARY_KEY_ID:-P3VHYCSWKN}"
NOTARY_ISSUER="${CALLI_NOTARY_ISSUER:-91aefe4d-1257-43a8-8376-24943a38a5b0}"
NOTARY_KEY="${API_PRIVATE_KEYS_DIR:-$HOME/.appstoreconnect/private_keys}/AuthKey_$NOTARY_KEY_ID.p8"

NOTARIZE=0
INSTALL=0
for arg in "$@"; do
    case "$arg" in
        --notarize) NOTARIZE=1 ;;
        --install) INSTALL=1 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done

if [ "$NOTARIZE" = 1 ] && [ ! -f "$NOTARY_KEY" ]; then
    echo "No App Store Connect API key at $NOTARY_KEY (passkey show asc lists the keys found)" >&2
    exit 1
fi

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

if [ "$NOTARIZE" = 1 ]; then
    ZIP=".build-release/Calli-$VERSION-$BUILD.zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"

    echo "Submitting to Apple's notary service (usually 1 to 5 minutes)"
    RESULT=$(xcrun notarytool submit "$ZIP" \
        --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER" \
        --wait --output-format plist)
    STATUS=$(printf '%s' "$RESULT" | plutil -extract status raw -o - -)
    SUBMISSION=$(printf '%s' "$RESULT" | plutil -extract id raw -o - -)
    echo "Notary status: $STATUS ($SUBMISSION)"
    if [ "$STATUS" != "Accepted" ]; then
        xcrun notarytool log "$SUBMISSION" \
            --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER" >&2 || true
        exit 1
    fi

    # Stapling attaches Apple's ticket to the app so it opens offline.
    xcrun stapler staple "$APP"
    xcrun stapler validate "$APP"
    spctl --assess --type execute --verbose=2 "$APP"
    rm -f "$ZIP"
fi

if [ "$INSTALL" = 1 ]; then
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
