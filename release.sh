#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
source_dir="$PWD"

if [[ -n "$(git status --porcelain --untracked-files=all -- Sources Info.plist assets 2>/dev/null)" && "${ALLOW_DIRTY:-0}" != 1 ]]; then
    echo "Uncommitted or untracked files in Sources/, Info.plist or assets/; commit them first (or set ALLOW_DIRTY=1)." >&2
    exit 1
fi

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
sign_identity="${SIGN_IDENTITY:--}"
dist_dir="$source_dir/dist"
build_dir="$(mktemp -d "$source_dir/.build.XXXXXX")"
trap 'rm -rf "$build_dir"' EXIT

staged_app="$build_dir/AI Usage.app"
mkdir -p "$staged_app/Contents/MacOS" "$staged_app/Contents/Resources" "$dist_dir"
cp Info.plist "$staged_app/Contents/Info.plist"

if [[ -d assets ]]; then
    cp assets/*.png "$staged_app/Contents/Resources/"
    if [[ -f assets/AppIcon.icns ]]; then
        cp assets/AppIcon.icns "$staged_app/Contents/Resources/AppIcon.icns"
    fi
fi

echo "Building arm64..."
xcrun swiftc -swift-version 6 -parse-as-library -O -lsqlite3 \
    -target arm64-apple-macosx14.0 -module-cache-path "$build_dir/ModuleCache-arm64" \
    Sources/*.swift -o "$build_dir/AIUsageBar-arm64"

echo "Building x86_64..."
xcrun swiftc -swift-version 6 -parse-as-library -O -lsqlite3 \
    -target x86_64-apple-macosx14.0 -module-cache-path "$build_dir/ModuleCache-x86_64" \
    Sources/*.swift -o "$build_dir/AIUsageBar-x86_64"

lipo -create -output "$staged_app/Contents/MacOS/AIUsageBar" \
    "$build_dir/AIUsageBar-arm64" \
    "$build_dir/AIUsageBar-x86_64"

codesign --force -s "$sign_identity" "$staged_app"
codesign --verify --strict "$staged_app"

zip_name="AI-Usage-v${version}-macos-universal.zip"
zip_path="$dist_dir/$zip_name"
rm -f "$zip_path" "$zip_path.sha256"

ditto -c -k --sequesterRsrc --keepParent "$staged_app" "$zip_path"
(cd "$dist_dir" && shasum -a 256 "$zip_name" > "$zip_name.sha256")

# Keep the Homebrew cask in step with the artifact just built.
cask="$source_dir/packaging/homebrew/ai-usage.rb"
if [[ -f "$cask" ]]; then
    sha="$(cut -d' ' -f1 "$zip_path.sha256")"
    sed -i '' -E \
        -e "s/^(  version )\"[^\"]*\"/\1\"$version\"/" \
        -e "s/^(  sha256 )\"[0-9a-f]*\"/\1\"$sha\"/" \
        "$cask"
    if grep -q "^  version \"$version\"" "$cask" && grep -q "^  sha256 \"$sha\"" "$cask"; then
        echo "Updated $cask (version $version, sha256 $sha)"
    else
        echo "Warning: could not update version/sha256 in $cask; edit it by hand." >&2
    fi
fi

echo "Architectures: $(lipo -archs "$staged_app/Contents/MacOS/AIUsageBar")"
echo "Artifact: $zip_path"
cat "$zip_path.sha256"
