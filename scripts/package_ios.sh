#!/bin/bash
#
# Build an unsigned iOS LumenDesk.app and wrap it as an AltStore / SideStore
# IPA. The archive is a zip whose only top-level entry is Payload/, and
# Payload/LumenDesk.app is a device (iphoneos) bundle, which is what those
# installers re-sign with the user's Apple ID.
#
# Version and build number follow scripts/package_macos.sh: the git tag (or
# --version) is the marketing version, and the commit count is the build
# number, both stamped onto xcodebuild so Info.plist matches the macOS DMG.
#
# Uses only Xcode and macOS tooling. See DISTRIBUTION.md.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

PROJECT="LumenDesk.xcodeproj"
SCHEME="LumenDesk"
APP_NAME="LumenDesk"
BUNDLE_ID="com.lumendesk.LumenDesk"
CONFIGURATION="Release"

VERSION="${VERSION:-}"
BUILD_NUMBER="${BUILD_NUMBER:-}"
OUTPUT_DIR="${OUTPUT_DIR:-$REPO_ROOT/dist}"
DERIVED_DATA="${DERIVED_DATA:-}"

usage() {
    cat <<'USAGE'
Usage: scripts/package_ios.sh [options]

Options:
  --version X.Y.Z     Marketing version. Defaults to the current git tag,
                      falling back to MARKETING_VERSION in the project.
  --build N           Build number. Defaults to the commit count.
  --output DIR        Where to write the IPA. Defaults to ./dist.
  --derived-data DIR  xcodebuild derived data path. Defaults to a temp dir.
  -h, --help          Show this message.
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version) VERSION="$2"; shift 2 ;;
        --build) BUILD_NUMBER="$2"; shift 2 ;;
        --output) OUTPUT_DIR="$2"; shift 2 ;;
        --derived-data) DERIVED_DATA="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

log() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
die() { printf '\033[31merror: %s\033[0m\n' "$*" >&2; exit 1; }

if ! xcodebuild -version >/dev/null 2>&1; then
    die "xcodebuild not found. iOS packaging needs Xcode on macOS."
fi

# ---------------------------------------------------------------------------
# Version resolution (same rules as package_macos.sh)
# ---------------------------------------------------------------------------

if [[ -z "$VERSION" ]]; then
    TAG="$(git describe --tags --exact-match 2>/dev/null || true)"
    if [[ -n "$TAG" ]]; then
        VERSION="${TAG#v}"
    else
        VERSION="$(xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
            -showBuildSettings -configuration "$CONFIGURATION" 2>/dev/null \
            | awk '/ MARKETING_VERSION = /{print $3; exit}')"
        if [[ -z "$VERSION" ]]; then
            VERSION="$(awk '/MARKETING_VERSION = /{gsub(/;/, "", $3); print $3; exit}' "$PROJECT/project.pbxproj")"
        fi
    fi
fi
[[ -n "$VERSION" ]] || die "Could not resolve a version. Pass --version."

if [[ -z "$BUILD_NUMBER" ]]; then
    BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
fi

# Workflows pass --output dist. Resolve it before any later cd, or the IPA
# lands under the staging directory instead of the repository dist folder.
mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
if [[ -n "$DERIVED_DATA" ]]; then
    mkdir -p "$DERIVED_DATA"
    DERIVED_DATA="$(cd "$DERIVED_DATA" && pwd)"
fi

log "LumenDesk $VERSION ($BUILD_NUMBER) — unsigned iOS IPA"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lumendesk-ios.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT

if [[ -z "$DERIVED_DATA" ]]; then
    DERIVED_DATA="$WORK_DIR/DerivedData"
fi

# ---------------------------------------------------------------------------
# Release build for a generic iOS device, unsigned
# ---------------------------------------------------------------------------

log "Building $CONFIGURATION for generic/platform=iOS"
xcodebuild \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration "$CONFIGURATION" \
    -destination "generic/platform=iOS" \
    -derivedDataPath "$DERIVED_DATA" \
    MARKETING_VERSION="$VERSION" \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    build

APP_PATH="$DERIVED_DATA/Build/Products/${CONFIGURATION}-iphoneos/$APP_NAME.app"
[[ -d "$APP_PATH" ]] || die "Build produced no $APP_PATH"

INFO_PLIST="$APP_PATH/Info.plist"
[[ -f "$INFO_PLIST" ]] || die "Built app is missing Info.plist"
[[ -f "$APP_PATH/$APP_NAME" ]] || die "Built app is missing the $APP_NAME executable"

plist_raw() {
    /usr/libexec/PlistBuddy -c "Print :$1" "$INFO_PLIST" 2>/dev/null || true
}

BUILT_BUNDLE_ID="$(plist_raw CFBundleIdentifier)"
BUILT_VERSION="$(plist_raw CFBundleShortVersionString)"
BUILT_BUILD="$(plist_raw CFBundleVersion)"
BUILT_PLATFORM="$(plist_raw DTPlatformName)"
BUILT_EXECUTABLE="$(plist_raw CFBundleExecutable)"

[[ "$BUILT_BUNDLE_ID" == "$BUNDLE_ID" ]] || die "CFBundleIdentifier is '$BUILT_BUNDLE_ID', expected $BUNDLE_ID"
[[ "$BUILT_VERSION" == "$VERSION" ]] || die "CFBundleShortVersionString is '$BUILT_VERSION', expected $VERSION"
[[ "$BUILT_BUILD" == "$BUILD_NUMBER" ]] || die "CFBundleVersion is '$BUILT_BUILD', expected $BUILD_NUMBER"
[[ "$BUILT_EXECUTABLE" == "$APP_NAME" ]] || die "CFBundleExecutable is '$BUILT_EXECUTABLE', expected $APP_NAME"
[[ "$BUILT_PLATFORM" == "iphoneos" ]] || die "DTPlatformName is '$BUILT_PLATFORM', expected iphoneos (device, not simulator)"

if [[ -d "$APP_PATH/Contents" ]]; then
    die "Built bundle looks like a macOS app (Contents/). Need the iOS layout."
fi

# AltStore and SideStore re-sign whatever is in the IPA. Drop leftover signing
# bits from the unsigned build so the installer starts from a clean bundle.
rm -rf "$APP_PATH/_CodeSignature" "$APP_PATH/embedded.mobileprovision"

# ---------------------------------------------------------------------------
# IPA: zip of Payload/LumenDesk.app
# ---------------------------------------------------------------------------

log "Packaging IPA"
STAGE_DIR="$WORK_DIR/ipa"
mkdir -p "$STAGE_DIR/Payload"
# ditto preserves bundle metadata; --norsrc keeps AppleDouble files out of
# the zip, which some sideload installers reject.
ditto --norsrc "$APP_PATH" "$STAGE_DIR/Payload/$APP_NAME.app"

mkdir -p "$OUTPUT_DIR"
IPA_PATH="$OUTPUT_DIR/$APP_NAME.ipa"
rm -f "$IPA_PATH"
(
    cd "$STAGE_DIR"
    # --keepParent stores Payload/ as the zip root, which is the IPA layout.
    ditto -c -k --norsrc --keepParent Payload "$IPA_PATH"
)

[[ -f "$IPA_PATH" ]] || die "Failed to write $IPA_PATH"

# Confirm the archive is what AltStore / SideStore open: Payload/<App>.app
# at the root, with Info.plist and the executable inside.
ZIP_LIST="$WORK_DIR/ipa-list.txt"
zipinfo -1 "$IPA_PATH" | sed '/^$/d' > "$ZIP_LIST"
grep -qx "Payload/$APP_NAME.app/Info.plist" "$ZIP_LIST" \
    || die "IPA is missing Payload/$APP_NAME.app/Info.plist"
grep -qx "Payload/$APP_NAME.app/$APP_NAME" "$ZIP_LIST" \
    || die "IPA is missing Payload/$APP_NAME.app/$APP_NAME"
if grep -qvE "^Payload(/|$)" "$ZIP_LIST"; then
    die "IPA has entries outside Payload/. AltStore and SideStore expect Payload/<App>.app."
fi

SHA_PATH="$IPA_PATH.sha256"
shasum -a 256 "$IPA_PATH" | awk '{print $1}' > "$SHA_PATH"

log "Done"
printf '  %s\n' "$IPA_PATH"
printf '  version %s (%s)\n' "$VERSION" "$BUILD_NUMBER"
printf '  sha256 %s\n' "$(cat "$SHA_PATH")"
printf '  %s\n' "$SHA_PATH"
