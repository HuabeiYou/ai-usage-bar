#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
source_dir="$PWD"
app="$HOME/Applications/AI Usage.app"
build_dir="$(mktemp -d "$source_dir/.build.XXXXXX")"
trap 'rm -rf "$build_dir"' EXIT
staged_app="$build_dir/AI Usage.app"

mkdir -p "$staged_app/Contents/MacOS" "$staged_app/Contents/Resources" "$(dirname "$app")"
cp Info.plist "$staged_app/Contents/Info.plist"
if [[ -d assets ]]; then
    cp assets/*.png "$staged_app/Contents/Resources/"
    if [[ -f assets/AppIcon.icns ]]; then
        cp assets/AppIcon.icns "$staged_app/Contents/Resources/AppIcon.icns"
    fi
fi

xcrun swiftc -swift-version 6 -parse-as-library -O -lsqlite3 \
    -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$build_dir/ModuleCache" \
    Sources/*.swift -o "$staged_app/Contents/MacOS/AIUsageBar"
codesign --force -s - "$staged_app"
codesign --verify --strict "$staged_app"

if [[ -e "$app" ]]; then
    # Quit the installed copy and wait for its process to exit before replacing it.
    binary="$app/Contents/MacOS/AIUsageBar"
    if pgrep -qf "$binary"; then
        running_bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null || echo 'io.github.huabeiyou.ai-usage-bar')"
        /usr/bin/osascript -e "tell application id \"$running_bundle_id\" to quit" 2>/dev/null || true
        for _ in {1..50}; do
            pgrep -qf "$binary" || break
            sleep 0.1
        done
        if pgrep -qf "$binary"; then
            echo "AI Usage is still running; quit it and re-run" >&2
            exit 1
        fi
    fi
    mv "$app" "$build_dir/previous.app"
fi

if ! mv "$staged_app" "$app"; then
    if [[ -e "$build_dir/previous.app" ]]; then
        mv "$build_dir/previous.app" "$app"
    fi
    exit 1
fi
printf 'Built and signed %s\n' "$app"
