#!/bin/bash
# Prepare the public, guest-only staging beta. Upload is a separate, explicit step.
set -euo pipefail

if [[ $# != 2 || ! "$1" =~ ^(check|archive|upload)$ ]]; then
    echo "Usage: bash scripts/testflight.sh check|archive|upload /path/to/GitTok.xcarchive" >&2
    exit 2
fi
mode=$1
archive=$2
[[ "$archive" == /* ]] || archive="$PWD/$archive"
cd "$(dirname "$0")/.."
app="$archive/Products/Applications/GitTok.app"
info="$app/Info.plist"
staging=https://gittok-api-staging.onrender.com

if [[ "$mode" != upload ]]; then
    if [[ -e "$archive" ]]; then
        echo "Choose a new archive path to preserve the existing build." >&2
        exit 1
    fi
    signing=(-allowProvisioningUpdates)
    if [[ "$mode" == check ]]; then
        signing=(CODE_SIGNING_ALLOWED=NO)
    fi
    # Local developer builds can override the API and enable Clerk. The public
    # beta has no auth origin, passkey domain or generation credentials.
    xcodebuild -project GitTok.xcodeproj -scheme GitTok -configuration Release \
        -destination 'generic/platform=iOS' -archivePath "$archive" \
        -derivedDataPath "${GITTOK_DERIVED_DATA:-.local/TestFlight/DerivedData}" \
        -onlyUsePackageVersionsFromResolvedFile "${signing[@]}" \
        GITTOK_PUBLIC_BASE_URL="$staging" CLERK_PUBLISHABLE_KEY= GITTOK_AUTH_ORIGIN= \
        GITTOK_WALKTHROUGH_ENABLED=NO GITTOK_WALKTHROUGH_BASE_URL= \
        GITTOK_WALKTHROUGH_DEPLOYMENT= CODE_SIGN_ENTITLEMENTS= archive
fi

verify_setting() {
    local actual
    actual=$(plutil -extract "$1" raw -o - "$info")
    if [[ "$actual" != "$2" ]]; then
        echo "Unexpected $1 in the staging archive." >&2
        exit 1
    fi
}
verify_setting CFBundleIdentifier dev.gittok.ios
verify_setting CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconName AppIcon
verify_setting GITTOK_PUBLIC_BASE_URL "$staging"
verify_setting GITTOK_WALKTHROUGH_ENABLED NO
for setting in GITTOK_WALKTHROUGH_BASE_URL GITTOK_WALKTHROUGH_DEPLOYMENT GITTOK_AUTH_ORIGIN CLERK_PUBLISHABLE_KEY; do
    verify_setting "$setting" ""
done
if [[ "$mode" == check ]]; then
    echo "Verified unsigned staging archive at $archive"
    exit 0
fi
codesign --verify --deep --strict "$app"
if [[ "$mode" == upload ]]; then
    xcodebuild -exportArchive -archivePath "$archive" -allowProvisioningUpdates \
        -exportOptionsPlist Config/TestFlightExport.plist -exportPath "$(mktemp -d)"
else
    echo "Verified signed staging archive at $archive"
fi
