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
    render)
        swift build "${args[@]}"
        bin="$(swift build "${args[@]}" --show-bin-path)"
        "$bin/EdiJoon" --render "$PWD/Design/Tandem";;
    build|bundle|ios)
        target=macOS
        destination='platform=macOS'
        if [[ $mode == ios ]]; then target=iOS; destination='generic/platform=iOS Simulator'; fi
        xcodebuild -quiet -project EdiJoon.xcodeproj -scheme "EdiJoon_$target" \
          -configuration Release -destination "$destination" -derivedDataPath "$job/$target" \
          CODE_SIGNING_ALLOWED=NO build
        if [[ $target == macOS ]]; then
            app="$job/macOS/Build/Products/Release/EdiJoon.app"
            Scripts/sign-mac.sh "$app"
            if [[ $mode == bundle ]]; then
                # Publish one complete bundle without merging obsolete files
                # or modifying any standalone recorder from an older build.
                dest="${EDIJOON_BUNDLE_DIR:-$PWD}"
                mkdir -p "$dest"
                stage=$(mktemp -d "$dest/.EdiJoon-stage.XXXXXXXX")
                ditto "$app" "$stage/EdiJoon.app"
                codesign --verify --deep --strict "$stage/EdiJoon.app"
                if [[ -e "$dest/EdiJoon.app" ]]; then
                    mv "$dest/EdiJoon.app" "$stage/Previous EdiJoon.app"
                fi
                mv "$stage/EdiJoon.app" "$dest/EdiJoon.app"
                if ! rmdir "$stage" 2>/dev/null; then
                    echo "Previous local app preserved in $stage"
                fi
            else
                echo "$app/Contents/MacOS/EdiJoon"
            fi
        fi;;
    *) echo 'Use build, render, bundle, ios or test.'; exit 1;;
esac
