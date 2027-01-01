#!/bin/zsh
# Sign local prototypes inside out. A non-hardened ad hoc signature can
# allow a duplex output device to negotiate microphone access at playback.
set -eu
app=${1:?Pass the built EdiJoon.app path}
recorder="$app/Contents/XPCServices/Recorder.xpc"
resources="${0:A:h:h}/Resources"
codesign --force --sign - --options runtime --entitlements "$resources/Recorder.entitlements" "$recorder"
codesign --force --sign - --options runtime --entitlements "$resources/EdiJoon-macOS.entitlements" "$app"
codesign --verify --deep --strict "$app"
for bundle in "$app" "$recorder"; do
    codesign -dv "$bundle" 2>&1 | grep -q 'flags=.*runtime'
done
audio_input_entitlement() {
    codesign -d --entitlements - --xml "$1" 2>/dev/null |
        xmllint --xpath 'name(/plist/dict/key[text()="com.apple.security.device.audio-input"]/following-sibling::*[1])' -
}
editor_input=$(audio_input_entitlement "$app")
recorder_input=$(audio_input_entitlement "$recorder")
if [[ -n "$editor_input" || "$recorder_input" != true ]]; then
    echo "Audio input must be limited to the embedded Recorder service." >&2
    exit 1
fi
