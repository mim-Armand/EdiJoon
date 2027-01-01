#!/bin/zsh
# Sign both local apps with stable designated requirements
# across rebuilds, without granting audio input to the editor.
set -eu
app=${1:?Pass the built EdiJoon.app path}
recorder="${app:h}/EdiJoon Recorder.app"
resources="${0:A:h:h}/Resources"
identity=${EDIJOON_MAC_SIGN_IDENTITY:-}
if [[ -z "$identity" ]]; then
    available=$(security find-identity -v -p codesigning)
    identities=(${(f)"$(print -r -- "$available" | awk '/"Apple Development: / { print $2 }')"})
    if (( ${#identities} > 1 )); then
        echo "Set EDIJOON_MAC_SIGN_IDENTITY to the hash of one Apple Development identity." >&2
        exit 1
    fi
    identity=${identities[1]:--}
fi
if [[ "$identity" == - ]]; then
    echo "Ad hoc build. Recording requires a matching Apple Development identity." >&2
fi
codesign --force --sign "$identity" --timestamp=none --options runtime --entitlements "$resources/Recorder.entitlements" "$recorder"
codesign --force --sign "$identity" --timestamp=none --options runtime --entitlements "$resources/EdiJoon-macOS.entitlements" "$app"
for bundle in "$app" "$recorder"; do
    codesign --verify --deep --strict "$bundle"
    codesign -dv "$bundle" 2>&1 | grep -q 'flags=.*runtime'
    if [[ "$identity" != - ]]; then
        codesign -dr - "$bundle" 2>&1 | grep -q '^designated => identifier .*anchor apple'
    fi
done
audio_input_entitlement() {
    codesign -d --entitlements - --xml "$1" 2>/dev/null |
        xmllint --xpath 'name(/plist/dict/key[text()="com.apple.security.device.audio-input"]/following-sibling::*[1])' -
}
editor_input=$(audio_input_entitlement "$app")
recorder_input=$(audio_input_entitlement "$recorder")
if [[ -n "$editor_input" || "$recorder_input" != true ]]; then
    echo "Audio input must be limited to EdiJoon Recorder." >&2
    exit 1
fi
