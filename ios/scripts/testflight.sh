#!/usr/bin/env bash
#
# Archive FA Tools and upload it to TestFlight.
#
#   ./ios/scripts/testflight.sh              # bump build, archive, export, upload
#   ./ios/scripts/testflight.sh --no-upload  # archive + export the .ipa only
#   BUILD=42 ./ios/scripts/testflight.sh     # pin an explicit build number
#
# Team: Finegold Alexander Architects Inc. (RK8R946HCK) — the info@faainc.com account.
#
# Auth for the upload step, pick one:
#   1. App Store Connect API key (preferred, non-interactive):
#        export ASC_KEY_ID=XXXXXXXXXX
#        export ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
#        # and put AuthKey_$ASC_KEY_ID.p8 in ~/.appstoreconnect/private_keys/
#   2. Apple ID + app-specific password:
#        export ASC_APPLE_ID=info@faainc.com
#        export ASC_APP_PASSWORD=xxxx-xxxx-xxxx-xxxx

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PROJECT="$REPO_ROOT/ios/FA Tools/FA Tools.xcodeproj"
SCHEME="FA Tools"
TEAM_ID="RK8R946HCK"
EXPORT_OPTIONS="$REPO_ROOT/ios/ExportOptions.plist"
BUILD_DIR="$REPO_ROOT/ios/build"
ARCHIVE="$BUILD_DIR/FA Tools.xcarchive"
EXPORT_DIR="$BUILD_DIR/export"

UPLOAD=1
REUSE_ARCHIVE=0
for arg in "$@"; do
	case "$arg" in
		--no-upload) UPLOAD=0 ;;
		# Skip straight to export+upload using the archive already in ios/build.
		# Signing happens at export, not archive, so a signing failure never
		# requires paying for a second full Release build.
		--reuse-archive) REUSE_ARCHIVE=1 ;;
		*) echo "!! unknown flag: $arg"; exit 2 ;;
	esac
done

# Monotonic build number. Every TestFlight upload needs a build number higher
# than the last one for the same marketing version; seconds-since-epoch is
# always increasing and never needs state committed to the repo.
BUILD="${BUILD:-$(date +%s)}"

# Pass the API key to xcodebuild too, not just to altool. Without it,
# -allowProvisioningUpdates falls back to the Apple ID signed into Xcode and can
# block on an interactive prompt; with it, xcodebuild can create the Apple
# Distribution certificate and App Store profile unattended.
PROVISION_AUTH=()
if [[ -n "${ASC_KEY_ID:-}" && -n "${ASC_ISSUER_ID:-}" ]]; then
	ASC_KEY_PATH="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8}"
	if [[ -f "$ASC_KEY_PATH" ]]; then
		PROVISION_AUTH=(
			-authenticationKeyPath "$ASC_KEY_PATH"
			-authenticationKeyID "$ASC_KEY_ID"
			-authenticationKeyIssuerID "$ASC_ISSUER_ID"
		)
	else
		echo "!! ASC_KEY_ID is set but $ASC_KEY_PATH is missing; falling back to the Xcode-signed-in account."
	fi
fi

echo "==> Scheme:  $SCHEME"
echo "==> Team:    $TEAM_ID (Finegold Alexander Architects Inc.)"

if [[ "$REUSE_ARCHIVE" -eq 1 ]]; then
	[[ -d "$ARCHIVE" ]] || { echo "!! --reuse-archive: no archive at $ARCHIVE"; exit 1; }
	# The build number is baked into the archive at archive time, so $BUILD is
	# irrelevant here — report what's actually in the archive, not what we'd
	# have stamped on a fresh one.
	BUILD="$(plutil -extract ApplicationProperties.CFBundleVersion raw "$ARCHIVE/Info.plist")"
	echo "==> Build:   $BUILD (from existing archive)"
	echo "==> Reusing existing archive (skipping build)."
	rm -rf "$EXPORT_DIR"
else

echo "==> Build:   $BUILD"

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

echo "==> Archiving…"
xcodebuild archive \
	-project "$PROJECT" \
	-scheme "$SCHEME" \
	-configuration Release \
	-destination 'generic/platform=iOS' \
	-archivePath "$ARCHIVE" \
	DEVELOPMENT_TEAM="$TEAM_ID" \
	CURRENT_PROJECT_VERSION="$BUILD" \
	CODE_SIGN_STYLE=Automatic \
	-allowProvisioningUpdates ${PROVISION_AUTH[@]+"${PROVISION_AUTH[@]}"}

fi

echo "==> Exporting .ipa…"
xcodebuild -exportArchive \
	-archivePath "$ARCHIVE" \
	-exportOptionsPlist "$EXPORT_OPTIONS" \
	-exportPath "$EXPORT_DIR" \
	-allowProvisioningUpdates ${PROVISION_AUTH[@]+"${PROVISION_AUTH[@]}"}

IPA="$(find "$EXPORT_DIR" -name '*.ipa' -maxdepth 1 | head -1)"
[[ -n "$IPA" ]] || { echo "!! no .ipa produced in $EXPORT_DIR"; exit 1; }
echo "==> Built: $IPA"

if [[ "$UPLOAD" -eq 0 ]]; then
	echo "==> --no-upload: stopping before TestFlight."
	exit 0
fi

echo "==> Validating…"
if [[ -n "${ASC_KEY_ID:-}" && -n "${ASC_ISSUER_ID:-}" ]]; then
	AUTH=(--apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID")
elif [[ -n "${ASC_APPLE_ID:-}" && -n "${ASC_APP_PASSWORD:-}" ]]; then
	AUTH=(--username "$ASC_APPLE_ID" --password "$ASC_APP_PASSWORD")
else
	echo "!! No App Store Connect credentials found."
	echo "   Set ASC_KEY_ID + ASC_ISSUER_ID, or ASC_APPLE_ID + ASC_APP_PASSWORD."
	echo "   The .ipa is ready at: $IPA"
	exit 1
fi

xcrun altool --validate-app -f "$IPA" -t ios "${AUTH[@]}"

echo "==> Uploading to TestFlight…"
xcrun altool --upload-app -f "$IPA" -t ios "${AUTH[@]}"

echo "==> Done. Build $BUILD is processing in App Store Connect."
