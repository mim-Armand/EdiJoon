#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
if [[ -z "${EDIJOON_SCRATCH:-}" ]]; then
    if [[ -x "$HOME/.local/bin/dev-scratch" ]]; then
        EDIJOON_SCRATCH="$("$HOME/.local/bin/dev-scratch")"
    else
        EDIJOON_SCRATCH="$(mktemp -d)"
    fi
fi
job="$EDIJOON_SCRATCH"
export TMPDIR="$job/" CLANG_MODULE_CACHE_PATH="$job/modules" SWIFTPM_MODULECACHE_OVERRIDE="$job/modules"
mkdir -p "$job/modules" "$job/cache"
args=(--scratch-path "$job/swiftpm" --cache-path "$job/cache")
mode="${1:-build}"
case "$mode" in
    test) swift test "${args[@]}";;
    build|render|timelines|fusions)
        swift build "${args[@]}"
        bin="$(swift build "${args[@]}" --show-bin-path)"
        if [[ $mode == timelines || $mode == fusions ]]; then
            shift
            "$bin/EdiJoon" "--$mode" "$PWD/Design/$mode" "$@"
        elif [[ $mode == render ]]; then
            shift
            "$bin/EdiJoon" --render "$PWD/Design/shots" "$@"
        else
            echo "$bin/EdiJoon"
        fi;;
    bundle|ios)
        target=macOS
        destination='platform=macOS'
        if [[ $mode == ios ]]; then target=iOS; destination='generic/platform=iOS Simulator'; fi
        xcodebuild -quiet -project EdiJoon.xcodeproj -scheme "EdiJoon_$target" \
          -configuration Release -destination "$destination" -derivedDataPath "$job/$target" \
          CODE_SIGNING_ALLOWED=NO build
        if [[ $mode == bundle ]]; then
            ditto "$job/macOS/Build/Products/Release/EdiJoon.app" "$PWD/EdiJoon.app"
            codesign --force --sign - "$PWD/EdiJoon.app"
            codesign --verify --deep --strict "$PWD/EdiJoon.app"
        fi;;
    *) echo 'Use build, fusions, timelines, render, bundle, ios or test.'; exit 1;;
esac
