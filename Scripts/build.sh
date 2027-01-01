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
                # Never overlay an older bundle. In particular, build 9
                # included a now-obsolete XPC service in the editor.
                dest="${EDIJOON_BUNDLE_DIR:-$PWD}"
                mkdir -p "$dest"
                apps=("EdiJoon Recorder.app" "EdiJoon.app")
                stage=$(mktemp -d "$dest/.EdiJoon-stage.XXXXXXXX")
                for name in "${apps[@]}"; do
                    ditto "${app:h}/$name" "$stage/$name"
                    codesign --verify --deep --strict "$stage/$name"
                done
                for name in "${apps[@]}"; do
                    if [[ -e "$dest/$name" ]]; then
                        mv "$dest/$name" "$stage/Previous $name"
                    fi
                    mv "$stage/$name" "$dest/$name"
                done
                if ! rmdir "$stage" 2>/dev/null; then
                    echo "Previous local apps preserved in $stage"
                fi
            else
                echo "$app/Contents/MacOS/EdiJoon"
            fi
        fi;;
    *) echo 'Use build, render, bundle, ios or test.'; exit 1;;
esac
