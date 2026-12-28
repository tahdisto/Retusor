#!/bin/bash
# Builds the app the way it's released and packs it into dist/, which git ignores. The file goes to the release on GitHub.
set -euo pipefail
cd "$(dirname "$0")/.."

# Archiving leaves out what only a debugger needs, with the paths of whoever builds it.
rm -rf build/Retusor.xcarchive
xcodebuild -project Retusor.xcodeproj -scheme Retusor -destination 'generic/platform=macOS' \
    -derivedDataPath build/release -archivePath build/Retusor.xcarchive -quiet archive
app=build/Retusor.xcarchive/Products/Applications/Retusor.app
codesign --verify --deep --strict "$app"
if codesign --display --entitlements - "$app" 2>/dev/null | grep -q get-task-allow; then
    echo "Debuggers could attach to this app, so it isn't packed" >&2
    exit 1
fi
if grep -rqaF "$HOME" "$app"; then
    echo "Paths of this Mac are in the app, so it isn't packed" >&2
    exit 1
fi

file="dist/Retusor-$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist").zip"
mkdir -p dist
rm -f "$file"
# This keeps the signature sound, which other ways of packing may not.
ditto -c -k --keepParent "$app" "$file"
echo "$file: $(du -h "$file" | cut -f1 | tr -d ' ')"
shasum -a 256 "$file"
