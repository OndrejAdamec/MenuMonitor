#!/bin/bash
# Package and verify a local universal installer; never publishes a release.
set -euo pipefail
export LC_ALL=C

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
APP_NAME="MenuMonitor"
IDENTITY="${CODESIGN_IDENTITY:--}"
OUTPUT=""
WORK=""
MOUNT_POINT=""
MOUNT_ATTEMPTED=0
DELIVERING=0

die() { printf 'Error: %s\n' "$*" >&2; exit 1; }
usage() {
    cat <<'USAGE'
Usage: bash package_dmg.sh [--output-dir NEW_DIRECTORY]

Creates a universal DMG, a .dmg.sha256 sidecar and BUILD-INFO.txt.
Default: dist/MenuMonitor-<plist version>-universal beside this script.
The destination must not exist; previous packages are never overwritten.

CODESIGN_IDENTITY=- (default): ad-hoc app; unsigned local DMG.
CODESIGN_IDENTITY='Developer ID Application: ...': sign app and DMG.
Developer ID signing requests an Apple secure timestamp (network required).
Neither mode notarizes, launches the app, runs tests or publishes anything.
USAGE
}
while [[ $# -gt 0 ]]; do
    case "$1" in
        --output-dir) [[ $# -ge 2 && -n "$2" ]] || die '--output-dir needs a path'; OUTPUT="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) die "Unknown argument: $1" ;;
    esac
done
[[ "$(uname -s)" == Darwin ]] || die 'DMG packaging requires macOS with Xcode / Swift 6.'
case "$IDENTITY" in
    -) SIGNING_MODE=ad-hoc; DMG_SIGNATURE='unsigned (local ad-hoc app mode)' ;;
    'Developer ID Application: '*) SIGNING_MODE=developer-id; DMG_SIGNATURE='Developer ID Application; verified' ;;
    *) die 'Use - or the full Developer ID Application certificate name.' ;;
esac
for tool in xcrun codesign plutil ditto hdiutil shasum cmp; do
    command -v "$tool" >/dev/null || die "Missing tool: $tool"
done
LIPO="$(xcrun --find lipo)"
SWIFT="$(xcrun --find swift)"
SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
PLIST="$ROOT/MenuMonitor-Info.plist"
plutil -lint "$PLIST"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
MINIMUM_OS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PLIST")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die 'Version must have three numeric components.'
[[ "$BUILD_NUMBER" =~ ^[0-9]+([.][0-9]+)*$ ]] || die 'Invalid build number.'
NAME="$APP_NAME-$VERSION-universal"
[[ -n "$OUTPUT" ]] || OUTPUT="$ROOT/dist/$NAME"
case "$OUTPUT" in /*) ;; *) OUTPUT="$PWD/$OUTPUT" ;; esac
OUTPUT="${OUTPUT%/}"
[[ ! -e "$OUTPUT" && ! -L "$OUTPUT" ]] || die "Output already exists: $OUTPUT (choose a new --output-dir)."
PARENT="$(dirname "$OUTPUT")"
mkdir -p "$PARENT"
PARENT="$(cd "$PARENT" && pwd -P)"
OUTPUT="$PARENT/$(basename "$OUTPUT")"

cleanup() {
    local status=$?
    trap - EXIT
    if [[ "$MOUNT_ATTEMPTED" == 1 ]]; then
        if ! hdiutil detach "$MOUNT_POINT"; then
            printf 'Could not detach %s; work retained at %s. Detach it before removing that directory.\n' "$MOUNT_POINT" "$WORK" >&2
            exit 1
        fi
    fi
    if [[ "$DELIVERING" == 1 ]]; then
        printf 'Delivery incomplete; inspect %s and remaining files at %s.\n' "$OUTPUT" "$WORK" >&2
        exit 1
    fi
    [[ -z "$WORK" ]] || rm -rf "$WORK"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
WORK="$(mktemp -d "$PARENT/.MenuMonitor-dmg.XXXXXX")"
IMAGE_ROOT="$WORK/image"
ARTIFACTS="$WORK/artifacts"
MOUNT_POINT="$WORK/mounted"
mkdir -p "$IMAGE_ROOT" "$ARTIFACTS" "$MOUNT_POINT"

# Building into staging leaves the developer's existing MenuMonitor.app alone.
CODESIGN_IDENTITY="$IDENTITY" bash "$ROOT/build_app.sh" --output "$WORK/$APP_NAME.app"
ditto "$WORK/$APP_NAME.app" "$IMAGE_ROOT/$APP_NAME.app"
ln -s /Applications "$IMAGE_ROOT/Applications"
DMG="$ARTIFACTS/$NAME.dmg"
hdiutil create -volname "$APP_NAME $VERSION" -srcfolder "$IMAGE_ROOT" -fs HFS+ -format UDZO "$DMG"
if [[ "$SIGNING_MODE" == developer-id ]]; then
    codesign --force --sign "$IDENTITY" --timestamp --identifier local.menu-monitor.dmg "$DMG"
    codesign --verify --strict --verbose=2 "$DMG"
    dmg_details="$(codesign --display --verbose=4 "$DMG" 2>&1)"
    [[ "$dmg_details" == *'Authority=Developer ID Application:'* ]] || die 'DMG is not signed with Developer ID Application.'
fi
hdiutil verify "$DMG"

# Verify the actual payload from the read-only image, including the bundle
# seal for every slice. codesign consistency is not Gatekeeper acceptance.
MOUNT_ATTEMPTED=1
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$MOUNT_POINT" "$DMG"
MOUNTED_APP="$MOUNT_POINT/$APP_NAME.app"
MOUNTED_BIN="$MOUNTED_APP/Contents/MacOS/$APP_NAME"
[[ -d "$MOUNTED_APP" && ! -L "$MOUNTED_APP" && -x "$MOUNTED_BIN" ]] || die 'DMG app payload is missing.'
[[ -L "$MOUNT_POINT/Applications" && "$(readlink "$MOUNT_POINT/Applications")" == /Applications ]] || die 'DMG Applications link is invalid.'
plutil -lint "$MOUNTED_APP/Contents/Info.plist"
cmp "$WORK/$APP_NAME.app/Contents/Info.plist" "$MOUNTED_APP/Contents/Info.plist"
cmp "$WORK/$APP_NAME.app/Contents/MacOS/$APP_NAME" "$MOUNTED_BIN"
"$LIPO" "$MOUNTED_BIN" -verify_arch arm64 x86_64
architectures="$("$LIPO" -archs "$MOUNTED_BIN")"
[[ "$architectures" == 'arm64 x86_64' || "$architectures" == 'x86_64 arm64' ]] || die "Unexpected DMG architectures: $architectures"
codesign --verify --deep --strict --all-architectures --verbose=2 "$MOUNTED_APP"
for arch in arm64 x86_64; do
    codesign --display --verbose=4 --arch "$arch" "$MOUNTED_APP" > "$WORK/signature-$arch.txt" 2>&1
done
hdiutil detach "$MOUNT_POINT"
MOUNT_ATTEMPTED=0

# Hash only the final DMG bytes. Use its basename so the sidecar is portable.
(
    cd "$ARTIFACTS"
    shasum -a 256 "$NAME.dmg" > "$NAME.dmg.sha256"
    shasum -a 256 -c "$NAME.dmg.sha256"
)
SOURCE_COMMIT=unknown
SOURCE_STATE='unknown (source archive or git unavailable)'
if command -v git >/dev/null && git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    SOURCE_COMMIT="$(git -C "$ROOT" rev-parse HEAD)"
    if [[ -z "$(git -C "$ROOT" status --porcelain --untracked-files=normal)" ]]; then
        SOURCE_STATE=clean
    else
        SOURCE_STATE='modified or untracked files present; commit alone does not identify this build'
    fi
fi
{
    printf 'MenuMonitor universal package\nVersion: %s\nBuild: %s\nMinimum macOS: %s\n' "$VERSION" "$BUILD_NUMBER" "$MINIMUM_OS"
    printf 'Built at (UTC): %s\nHost: %s / %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$(sw_vers -productVersion)" "$(uname -m)"
    printf 'Source commit: %s\nSource state: %s\nSDK: %s\n' "$SOURCE_COMMIT" "$SOURCE_STATE" "$SDK_PATH"
    "$SWIFT" --version
    printf '\nApp signing mode: %s\nDMG signature: %s\n' "$SIGNING_MODE" "$DMG_SIGNATURE"
    printf 'Verified: exact arm64 + x86_64 slices, all-architecture app signature, hdiutil verify, read-only mounted payload, SHA-256 sidecar.\n'
    printf 'Notarization: not performed. Gatekeeper assessment: not performed.\n'
    printf 'Unit tests and GUI/hardware tests: not run by this script.\n'
    printf '\narm64 signature:\n'; cat "$WORK/signature-arm64.txt"
    printf '\nx86_64 signature:\n'; cat "$WORK/signature-x86_64.txt"
} > "$ARTIFACTS/BUILD-INFO.txt"

# mkdir reserves a new destination atomically. Plain mv to a path that appeared
# during the build could otherwise nest artifacts inside an existing directory.
mkdir "$OUTPUT" || die "Output appeared during build: $OUTPUT"
DELIVERING=1
mv "$DMG" "$OUTPUT/$NAME.dmg"
mv "$ARTIFACTS/$NAME.dmg.sha256" "$OUTPUT/$NAME.dmg.sha256"
mv "$ARTIFACTS/BUILD-INFO.txt" "$OUTPUT/BUILD-INFO.txt"
DELIVERING=0
printf 'Created and verified %s/%s.dmg\nSHA-256: %s/%s.dmg.sha256\nBuild record: %s/BUILD-INFO.txt\n' "$OUTPUT" "$NAME" "$OUTPUT" "$NAME" "$OUTPUT"
