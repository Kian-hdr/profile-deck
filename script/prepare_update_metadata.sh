#!/bin/bash
# Prepare a local signed Sparkle appcast candidate after release_direct.sh
# finishes notarization and stapling. No upload or feed publication occurs.
set -euo pipefail
[[ "$#" == 5 ]] || { echo 'Usage: prepare_update_metadata.sh output-dir sparkle-tools version build feed-url' >&2; exit 2; }
out=$1
sparkle_tools=$2
version=$3
build=$4
feed_url=$5
: "${PROFILE_DECK_UPDATE_CHANNEL:?Missing update channel}"
: "${PROFILE_DECK_UPDATE_KEY_ACCOUNT:?Missing existing Sparkle Keychain account}"
: "${PROFILE_DECK_RELEASE_NOTES:?Missing release notes}"
case "$PROFILE_DECK_UPDATE_CHANNEL" in
  stable) release_tag="v$version" ;;
  testing) release_tag="v$version-testing.$build" ;;
  *) echo 'Invalid update channel.' >&2; exit 2 ;;
esac
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[0-9]+$ ]]
[[ "$feed_url" == "https://raw.githubusercontent.com/Kian-hdr/profile-deck/updates/$PROFILE_DECK_UPDATE_CHANNEL/appcast.xml" ]]
zip="Profile-Deck-$version-arm64.zip"
archive="$out/$zip"
notes="$out/work/$(basename "$zip" .zip).md"
candidate="$out/update-candidate"
mkdir "$candidate"
# Preserve all existing feed entries. A network failure must never be mistaken
# for a first release, and an absent feed requires an explicit first-feed run.
previous="$out/work/previous-appcast.xml"
http_status=$(curl --silent --show-error --location --max-time 60 --proto '=https' \
  --proto-redir '=https' --output "$previous" --write-out '%{http_code}' "$feed_url")
case "$http_status" in
  200)
    "$sparkle_tools/sign_update" --account "$PROFILE_DECK_UPDATE_KEY_ACCOUNT" --verify "$previous"
    cp "$previous" "$candidate/appcast.xml"
    ;;
  404)
    [[ "${PROFILE_DECK_INITIAL_UPDATE_FEED:-}" == true ]] || {
      echo 'Feed is absent. Explicitly set PROFILE_DECK_INITIAL_UPDATE_FEED=true for its first qualification.' >&2; exit 3;
    }
    ;;
  *) echo "Could not read existing update feed (HTTP $http_status)." >&2; exit 3 ;;
esac
python3 - "$PROFILE_DECK_RELEASE_NOTES" <<'PYTHON'
import pathlib, sys
assert pathlib.Path(sys.argv[1]).read_text(encoding='utf-8').strip(), 'Release notes must contain UTF-8 text'
PYTHON
cp "$PROFILE_DECK_RELEASE_NOTES" "$notes"
cp "$notes" "$candidate/$(basename "$notes")"
cp "$archive" "$candidate/$zip"
url_prefix="https://github.com/Kian-hdr/profile-deck/releases/download/$release_tag/"
"$sparkle_tools/generate_appcast" --account "$PROFILE_DECK_UPDATE_KEY_ACCOUNT" \
  --download-url-prefix "$url_prefix" --link 'https://github.com/Kian-hdr/profile-deck/releases' \
  --embed-release-notes --maximum-versions 0 --maximum-deltas 0 \
  "$candidate"
feed="$candidate/appcast.xml"
"$sparkle_tools/sign_update" --account "$PROFILE_DECK_UPDATE_KEY_ACCOUNT" --verify "$feed"
signature=$(python3 - "$feed" "$previous" "$http_status" "$archive" "$url_prefix$zip" "$version" "$build" <<'PYTHON'
import base64, pathlib, sys, xml.etree.ElementTree as ET
candidate, previous, status, archive, url, version, build = sys.argv[1:]
ns = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'

def read_items(path):
    root = ET.parse(path).getroot()
    result = {}
    for item in root.findall('./channel/item'):
        enclosure = item.find('enclosure')
        if enclosure is None:
            continue
        number = item.findtext(ns + 'version') or enclosure.get(ns + 'version')
        assert number and number.isdigit(), 'Malformed existing build number'
        key = (number, enclosure.get('url'))
        assert key not in result, 'Duplicate update entry'
        result[key] = (item, enclosure)
    return result

items = read_items(candidate)
old = read_items(previous) if status == '200' else {}
assert all(int(number) < int(build) for number, _ in old), 'Build must increase for this channel'
assert old.keys() <= items.keys(), 'Existing update versions were omitted'
for key, (_, enclosure) in old.items():
    retained = items[key][1]
    for attribute in ('url', 'length', ns + 'edSignature'):
        assert retained.get(attribute) == enclosure.get(attribute), 'Existing update artifact metadata changed'
assert (build, url) in items, 'Versioned download entry is missing'
item, enclosure = items[(build, url)]
assert item.findtext(ns + 'shortVersionString') == version, 'Unexpected public app version'
assert item.findtext(ns + 'hardwareRequirements') == 'arm64', 'Apple silicon requirement missing'
assert item.findtext(ns + 'minimumSystemVersion', '').split('.')[0] == '26', 'Unexpected minimum macOS version'
assert item.findtext('description', '').strip(), 'Embedded release notes missing'
assert int(enclosure.get('length', '-1')) == pathlib.Path(archive).stat().st_size, 'Archive length does not match'
signature = enclosure.get(ns + 'edSignature', '')
assert len(base64.b64decode(signature, validate=True)) == 64, 'Invalid EdDSA signature'
print(signature)
PYTHON
)
"$sparkle_tools/sign_update" --account "$PROFILE_DECK_UPDATE_KEY_ACCOUNT" --verify "$archive" "$signature"
cmp "$archive" "$candidate/$zip"
(cd "$candidate" && shasum -a 256 appcast.xml "$zip" > SHA256SUMS)
printf '%s\n' "$url_prefix$zip" > "$candidate/DOWNLOAD_URL"
printf '%s\n' "$feed_url" > "$candidate/FEED_URL"
echo "Signed update metadata candidate verified locally: $feed"
