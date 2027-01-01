#!/bin/zsh
# Use a stable app identity for sandbox storage and recording permissions.
set -eu
app=${1:?Pass the built EdiJoon.app path}
resources="${0:A:h:h}/Resources"
if [[ -e "$app/Contents/Helpers/EdiJoon Recorder.app" ]]; then
    echo "Old recorder found. Rebuild EdiJoon with a fresh EDIJOON_SCRATCH directory." >&2
    exit 1
fi
identity=${EDIJOON_MAC_SIGN_IDENTITY:-}
if [[ -z "$identity" ]]; then
    available=$(security find-identity -v -p codesigning)
    identities=(${(f)"$(print -r -- "$available" | awk '/"Apple Development: / && !seen[$2]++ { print $2 }')"})
    if (( ${#identities} > 1 )); then
        echo "Set EDIJOON_MAC_SIGN_IDENTITY to the hash of one Apple Development identity." >&2
        exit 1
    fi
    identity=${identities[1]:--}
fi
if [[ "$identity" == - ]]; then
    echo "Ad hoc build. Use an Apple Development identity for testing persistent permissions." >&2
fi
codesign --force --sign "$identity" --timestamp=none --options runtime --entitlements "$resources/EdiJoon-macOS.entitlements" "$app"
codesign --verify --deep --strict "$app"
codesign -dv "$app" 2>&1 | grep -q 'flags=.*runtime'
if [[ "$identity" != - ]]; then
    team=$(codesign -dv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')
    [[ -n "$team" && "$team" != "not set" ]] || exit 1
    codesign -dr - "$app" 2>&1 | grep -q '^designated => identifier .*anchor apple'
fi
for key in app-sandbox device.audio-input device.microphone device.camera files.user-selected.read-write files.bookmarks.app-scope; do
    value=$(codesign -d --entitlements - --xml "$app" 2>/dev/null |
        xmllint --xpath "name(/plist/dict/key[text()='com.apple.security.$key']/following-sibling::*[1])" -)
    if [[ "$value" != true ]]; then
        echo "Missing Mac entitlement com.apple.security.$key." >&2
        exit 1
    fi
done
