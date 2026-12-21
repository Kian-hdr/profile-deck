#!/bin/bash
# Build and notarize a local direct-download release. This script never publishes.
set -euo pipefail
cd "$(dirname "$0")/.."

: "${PROFILE_DECK_SIGNING_IDENTITY:?Set an installed Developer ID Application identity}"
: "${PROFILE_DECK_NOTARY_PROFILE:?Name an existing notarytool Keychain profile}"
: "${PROFILE_DECK_RELEASE_OUTPUT_DIR:?Choose a new output directory outside the repository}"
: "${PROFILE_DECK_UPDATE_CHANNEL:?Choose stable or testing}"
product_key=$(sed -n "s/^[[:space:]]*PROFILE_DECK_UPDATE_PUBLIC_ED_KEY: '\([^']*\)'$/\1/p" project.yml | head -1)
: "${product_key:?The product Sparkle public key must be configured in project.yml}"
export PROFILE_DECK_UPDATE_PUBLIC_ED_KEY="${PROFILE_DECK_UPDATE_PUBLIC_ED_KEY:-$product_key}"
test "$PROFILE_DECK_UPDATE_PUBLIC_ED_KEY" = "$product_key" || {
  echo 'Changing the product verification key requires a separate signed key migration.' >&2; exit 2;
}
export PROFILE_DECK_UPDATE_KEY_ACCOUNT="${PROFILE_DECK_UPDATE_KEY_ACCOUNT:-space.exlumina.profiledeck}"
: "${PROFILE_DECK_RELEASE_NOTES:?Choose a prepared release-notes Markdown file}"
case "$PROFILE_DECK_UPDATE_CHANNEL" in
  stable|testing) ;;
  *) echo 'Update channel must be stable or testing.' >&2; exit 2 ;;
esac
[[ -s "$PROFILE_DECK_RELEASE_NOTES" && -f "$PROFILE_DECK_RELEASE_NOTES" ]] || {
  echo 'Release notes must be an existing non-empty UTF-8 Markdown file.' >&2
  exit 2
}
python3 -c 'import base64,os; assert len(base64.b64decode(os.environ["PROFILE_DECK_UPDATE_PUBLIC_ED_KEY"], validate=True)) == 32, "Invalid public EdDSA key"'
feed_url="https://raw.githubusercontent.com/Kian-hdr/profile-deck/updates/$PROFILE_DECK_UPDATE_CHANNEL/appcast.xml"
test ! -e "$PROFILE_DECK_RELEASE_OUTPUT_DIR" || {
  echo 'Release output already exists; choose a new directory.' >&2
  exit 2
}
test -z "$(git status --porcelain)" || {
  echo 'Release source must be a clean, identified commit.' >&2
  exit 2
}

source_commit=$(git rev-parse HEAD)
version=$(sed -n 's/^[[:space:]]*MARKETING_VERSION: //p' project.yml | head -1)
build=$(sed -n 's/^[[:space:]]*CURRENT_PROJECT_VERSION: //p' project.yml | head -1)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[0-9]+$ ]] || {
  echo 'Release version/build are invalid.' >&2
  exit 2
}

out=$PROFILE_DECK_RELEASE_OUTPUT_DIR
work="$out/work"
mkdir -p "$work" "$out"
xcodegen generate
xcodebuild -project ProfileDeck.xcodeproj -scheme ProfileDeck \
  -configuration Release -archivePath "$work/ProfileDeck.xcarchive" \
  -derivedDataPath "$work/DerivedData" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$PROFILE_DECK_SIGNING_IDENTITY" \
  PROFILE_DECK_UPDATE_FEED_URL="$feed_url" \
  PROFILE_DECK_UPDATE_PUBLIC_ED_KEY="$PROFILE_DECK_UPDATE_PUBLIC_ED_KEY" \
  ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS=--timestamp \
  archive > "$out/archive.log" 2>&1

app="$out/Profile Deck.app"
ditto --norsrc "$work/ProfileDeck.xcarchive/Products/Applications/Profile Deck.app" "$app"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")" = "$version"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")" = "$build"
python3 - "$app/Contents/Info.plist" "$feed_url" <<'VALIDATE_CONFIGURATION'
import os, plistlib, sys
with open(sys.argv[1], 'rb') as file:
    info = plistlib.load(file)
assert info['SUFeedURL'] == sys.argv[2], 'Unexpected packaged feed'
assert info['SUPublicEDKey'] == os.environ['PROFILE_DECK_UPDATE_PUBLIC_ED_KEY'], 'Unexpected packaged public key'
for name in ('SURequireSignedFeed', 'SUVerifyUpdateBeforeExtraction', 'SUEnableAutomaticChecks'):
    assert info[name] is True, f'{name} must be enabled'
for name in ('SUAllowsAutomaticUpdates', 'SUAutomaticallyUpdate', 'SUEnableSystemProfiling', 'SUEnableJavaScript'):
    assert info[name] is False, f'{name} must be disabled'
assert info['SUSignedFeedFailureExpirationInterval'] == 0
VALIDATE_CONFIGURATION
sparkle_tools="$work/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin"
for tool in generate_keys generate_appcast sign_update; do
  test -x "$sparkle_tools/$tool" || { echo "Sparkle package tool unavailable: $tool" >&2; exit 3; }
done
# This lookup reads the existing public key only; never generate or export keys here.
key=$("$sparkle_tools/generate_keys" --account "$PROFILE_DECK_UPDATE_KEY_ACCOUNT" -p)
test "$key" = "$PROFILE_DECK_UPDATE_PUBLIC_ED_KEY" || {
  echo 'The approved public key does not match the existing Sparkle Keychain account.' >&2
  exit 3
}
# Xcode can retain upstream ad-hoc signatures in Sparkle's helper binaries.
# Re-sign Mach-O leaves, then nested bundles, then the outer application.
while IFS= read -r item; do
  description=$(/usr/bin/file -b "$item")
  if [[ "$description" == Mach-O* ]]; then
    codesign --force --options runtime --timestamp \
      --preserve-metadata=identifier,entitlements,requirements \
      --sign "$PROFILE_DECK_SIGNING_IDENTITY" "$item" >> "$out/signing.log" 2>&1
  fi
done < <(/usr/bin/find "$app/Contents" -type f -print | /usr/bin/sort -r)
while IFS= read -r bundle; do
  codesign --force --options runtime --timestamp \
    --preserve-metadata=identifier,entitlements,requirements \
    --sign "$PROFILE_DECK_SIGNING_IDENTITY" "$bundle" >> "$out/signing.log" 2>&1
done < <(/usr/bin/find "$app/Contents" -type d \
  \( -name '*.framework' -o -name '*.xpc' -o -name '*.appex' -o -name '*.app' \) -print \
  | /usr/bin/awk '{ print length($0), $0 }' | /usr/bin/sort -rn | /usr/bin/cut -d' ' -f2-)
codesign --force --options runtime --timestamp \
  --preserve-metadata=identifier,entitlements,requirements \
  --sign "$PROFILE_DECK_SIGNING_IDENTITY" "$app" >> "$out/signing.log" 2>&1
codesign --verify --deep --strict --verbose=2 "$app" > "$out/app-signature.log" 2>&1
updater="$app/Contents/Frameworks/Sparkle.framework/Versions/Current/Autoupdate"
if [[ -f "$updater" ]]; then
  for arch in $(lipo -archs "$updater"); do
    metadata=$(codesign --display --verbose=4 --arch "$arch" "$updater" 2>&1)
    if [[ "$metadata" != *"Authority=Developer ID Application:"* || "$metadata" != *"Timestamp="* ]]; then
      echo "Sparkle Autoupdate lacks a timestamped Developer ID signature for $arch." >&2
      exit 3
    fi
  done
fi

ditto -c -k --keepParent "$app" "$work/app-notary.zip"
xcrun notarytool submit "$work/app-notary.zip" \
  --keychain-profile "$PROFILE_DECK_NOTARY_PROFILE" --wait --output-format json \
  > "$out/app-notary.json"
app_id=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["status"]=="Accepted", d; print(d["id"])' "$out/app-notary.json")
xcrun notarytool log "$app_id" --keychain-profile "$PROFILE_DECK_NOTARY_PROFILE" "$out/app-notary-log.json" >/dev/null
xcrun stapler staple "$app" >/dev/null
xcrun stapler validate "$app" >/dev/null
codesign --verify --deep --strict "$app"
spctl --assess --type execute --verbose=4 "$app"

zip="$out/Profile-Deck-$version-arm64.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
mkdir -p "$work/dmg-root"
ditto --norsrc "$app" "$work/dmg-root/Profile Deck.app"
ln -s /Applications "$work/dmg-root/Applications"
cp LICENSE THIRD_PARTY_NOTICES "$work/dmg-root/"
dmg="$out/Profile-Deck-$version-arm64.dmg"
hdiutil create -volname "Profile Deck $version" -srcfolder "$work/dmg-root" -format UDZO "$dmg" > "$out/dmg-create.log" 2>&1
codesign --timestamp --sign "$PROFILE_DECK_SIGNING_IDENTITY" "$dmg"
codesign --verify --strict "$dmg"
xcrun notarytool submit "$dmg" \
  --keychain-profile "$PROFILE_DECK_NOTARY_PROFILE" --wait --output-format json \
  > "$out/dmg-notary.json"
dmg_id=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["status"]=="Accepted", d; print(d["id"])' "$out/dmg-notary.json")
xcrun notarytool log "$dmg_id" --keychain-profile "$PROFILE_DECK_NOTARY_PROFILE" "$out/dmg-notary-log.json" >/dev/null
xcrun stapler staple "$dmg" >/dev/null
xcrun stapler validate "$dmg" >/dev/null
hdiutil verify "$dmg" > "$out/dmg-verify.log" 2>&1
spctl --assess --type open --context context:primary-signature --verbose=4 "$dmg"

source_zip="$out/Profile-Deck-$version-source.zip"
git archive --format=zip --prefix="Profile-Deck-$version/" --output="$source_zip" "$source_commit"
(cd "$out" && shasum -a 256 "$(basename "$dmg")" "$(basename "$zip")" "$(basename "$source_zip")" > SHA256SUMS)
printf '%s\n' "$source_commit" > "$out/SOURCE_COMMIT"
# Metadata is generated only from the final notarized/stapled update ZIP.
# The candidate stays local until distribution and installed-upgrade qualification.
./script/prepare_update_metadata.sh "$out" "$sparkle_tools" "$version" "$build" "$feed_url"
test "$(git rev-parse HEAD)" = "$source_commit"
test -z "$(git status --porcelain)"
echo "Signed, notarized local release prepared: $out"
echo 'Validate the DMG and upgrade path; the signed appcast candidate remains local pending artifact publication and readback.'
