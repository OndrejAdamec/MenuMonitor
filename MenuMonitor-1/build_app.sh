#!/bin/bash
# Build a universal app on macOS. Compatible with the system Bash 3.2.
set -euo pipefail
export LC_ALL=C

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
APP_NAME="MenuMonitor"
APP_BUNDLE="$ROOT/$APP_NAME.app"
IDENTITY="${CODESIGN_IDENTITY:--}"
STAGING=""
BACKUP=""
OUTPUT_LOCK=""
LOCK_HELD=0

die() { printf 'Error: %s\n' "$*" >&2; exit 1; }
usage() {
    cat <<'USAGE'
Usage: bash build_app.sh [--output PATH/MenuMonitor.app]

Build Release arm64 and x86_64 slices, merge, sign and verify the app.
The default output is MenuMonitor.app beside this script. An existing app
with the same bundle identifier is replaced only after verification.

CODESIGN_IDENTITY defaults to '-' (local ad-hoc signature).
To use a certificate, set the full 'Developer ID Application: ...' name.
No notarization or upload is performed. Developer ID signing requests an
Apple secure timestamp and therefore needs network access.
USAGE
}
while [[ $# -gt 0 ]]; do
    case "$1" in
        --output) [[ $# -ge 2 && -n "$2" ]] || die '--output needs a path'; APP_BUNDLE="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) die "Unknown argument: $1" ;;
    esac
done
[[ "$(uname -s)" == Darwin ]] || die 'A macOS host with Xcode / Swift 6 is required.'
case "$IDENTITY" in
    -) SIGNING_MODE=ad-hoc ;;
    'Developer ID Application: '*) SIGNING_MODE=developer-id ;;
    *) die 'Use - or the full Developer ID Application certificate name.' ;;
esac
for tool in xcrun codesign plutil ditto; do
    command -v "$tool" >/dev/null || die "Missing tool: $tool"
done
SWIFT="$(xcrun --find swift)"
LIPO="$(xcrun --find lipo)"
PLIST="$ROOT/MenuMonitor-Info.plist"
plutil -lint "$PLIST"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$PLIST")" == "$APP_NAME" ]] || die 'Unexpected CFBundleExecutable.'

case "$APP_BUNDLE" in /*) ;; *) APP_BUNDLE="$PWD/$APP_BUNDLE" ;; esac
APP_BUNDLE="${APP_BUNDLE%/}"
[[ "$(basename "$APP_BUNDLE")" == "$APP_NAME.app" ]] || die 'Output must be named MenuMonitor.app.'
PARENT="$(dirname "$APP_BUNDLE")"
mkdir -p "$PARENT"
PARENT="$(cd "$PARENT" && pwd -P)"
APP_BUNDLE="$PARENT/$APP_NAME.app"
validate_output() {
    [[ ! -L "$APP_BUNDLE" ]] || die 'Refusing to replace an app symlink.'
    if [[ -e "$APP_BUNDLE" ]]; then
        [[ -d "$APP_BUNDLE" && -f "$APP_BUNDLE/Contents/Info.plist" ]] || die 'Output exists and is not an app bundle.'
        [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_BUNDLE/Contents/Info.plist")" == "$BUNDLE_ID" ]] || die 'Existing app has a different bundle identifier.'
    fi
}

cleanup() {
    local status=$?
    trap - EXIT
    if [[ -n "$BACKUP" && -e "$BACKUP" ]]; then
        if [[ ! -e "$APP_BUNDLE" && ! -L "$APP_BUNDLE" ]]; then
            if ! mv "$BACKUP" "$APP_BUNDLE"; then
                printf 'Could not restore the previous app; it remains at %s\n' "$BACKUP" >&2
                exit 1
            fi
        else
            printf 'Previous app retained at %s; output changed during installation.\n' "$BACKUP" >&2
            exit 1
        fi
    fi
    [[ -z "$STAGING" ]] || rm -rf "$STAGING"
    if [[ "$LOCK_HELD" == 1 ]]; then rmdir "$OUTPUT_LOCK"; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
OUTPUT_LOCK="$PARENT/.MenuMonitor-build.lock"
mkdir "$OUTPUT_LOCK" || die "Output is locked: $OUTPUT_LOCK (another build or an interrupted run)."
LOCK_HELD=1
validate_output
STAGING="$(mktemp -d "$PARENT/.MenuMonitor-build.XXXXXX")"
STAGED_APP="$STAGING/$APP_NAME.app"
mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Resources"

# Resolve each product using the same options as its build. SwiftPM's output
# directory layout is toolchain-dependent; do not hardcode .build/.../release.
for arch in arm64 x86_64; do
    build_args=(--package-path "$ROOT" --configuration release --product "$APP_NAME"
                --arch "$arch" --scratch-path "$STAGING/build-$arch")
    "$SWIFT" build "${build_args[@]}"
    bin_dir="$("$SWIFT" build "${build_args[@]}" --show-bin-path)"
    executable="$bin_dir/$APP_NAME"
    [[ -x "$executable" ]] || die "Missing executable for $arch: $executable"
    [[ "$("$LIPO" -archs "$executable")" == "$arch" ]] || die "Unexpected architecture in $arch build."
    cp "$executable" "$STAGING/$APP_NAME-$arch"
done

ditto "$PLIST" "$STAGED_APP/Contents/Info.plist"
UNIVERSAL="$STAGED_APP/Contents/MacOS/$APP_NAME"
"$LIPO" -create "$STAGING/$APP_NAME-arm64" "$STAGING/$APP_NAME-x86_64" -output "$UNIVERSAL"
chmod 755 "$UNIVERSAL"
"$LIPO" "$UNIVERSAL" -verify_arch arm64 x86_64
architectures="$("$LIPO" -archs "$UNIVERSAL")"
[[ "$architectures" == 'arm64 x86_64' || "$architectures" == 'x86_64 arm64' ]] || die "Unexpected universal architectures: $architectures"
plutil -lint "$STAGED_APP/Contents/Info.plist"

# Sign after the final lipo/plist operation. There is no nested third-party
# code in this package; --deep is used for verification, not signing.
if [[ "$SIGNING_MODE" == developer-id ]]; then
    codesign --force --sign "$IDENTITY" --options runtime --timestamp "$STAGED_APP"
else
    codesign --force --sign - --timestamp=none "$STAGED_APP"
fi
codesign --verify --deep --strict --all-architectures --verbose=2 "$STAGED_APP"
for arch in arm64 x86_64; do
    details="$(codesign --display --verbose=4 --arch "$arch" "$STAGED_APP" 2>&1)"
    printf '%s\n' "$details"
    if [[ "$SIGNING_MODE" == developer-id ]]; then
        [[ "$details" == *'Authority=Developer ID Application:'* ]] || die "Missing Developer ID signature for $arch."
    else
        [[ "$details" == *'Signature=adhoc'* ]] || die "Missing ad-hoc signature for $arch."
    fi
done

# Keep the previous app until all builds/checks pass; restore it if the final
# move fails. Staging is on the output filesystem, so these moves are renames.
validate_output
if [[ -e "$APP_BUNDLE" ]]; then
    BACKUP="$STAGING/previous.app"
    mv "$APP_BUNDLE" "$BACKUP"
fi
mv "$STAGED_APP" "$APP_BUNDLE"
BACKUP=""
printf 'Built and verified %s (arm64 + x86_64, %s; not notarized).\n' "$APP_BUNDLE" "$SIGNING_MODE"
