#!/bin/bash
# Builds the app the way it's released and packs it into a disk image in dist/, which git ignores. The file goes to the release
# on GitHub.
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

disk="Retușor"
file="dist/Retusor-$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist").dmg"
work=$(mktemp -d)
clean() {
    trap '' INT TERM
    # Whatever of ours is still attached, mounted or not.
    hdiutil info 2>/dev/null | awk -v work="$work/" '/^image-path/ { ours = index($0, work) } ours && /^\/dev\// { print $1; ours = 0 }' |
        xargs -n 1 hdiutil detach -quiet -force || true
    rm -rf "$work"
}
trap clean EXIT
# Says why it fails, but not each time that it's deprecated.
image() { hdiutil "$@" >/dev/null 2> >(grep -v deprecated >&2); }
mkdir -p dist "$work/disk" "$work/mounted"
rm -f "$file"

# What the window shows, and hidden, how it looks.
ditto "$app" "$work/disk/Retusor.app"
ln -s /Applications "$work/disk/Applications"
swiftc -O -swift-version 5 tools/disk-image/window.swift -o "$work/window"
"$work/window" "$work/disk" "$disk"
cp "$app/Contents/Resources/AppIcon.icns" "$work/disk/.VolumeIcon.icns"
# Its successor, diskutil image create from, leaves .DS_Store out.
image create -volname "$disk" -srcfolder "$work/disk" -fs APFS -format UDRW "$work/writable.dmg"
image attach -nobrowse -mountpoint "$work/mounted" "$work/writable.dmg"
xcrun SetFile -a C "$work/mounted" # The disk has an icon of its own.
rm -rf "$work/mounted/.fseventsd"
image detach "$work/mounted"
image convert "$work/writable.dmg" -format ULMO -o "$work/finished.dmg"

# What people get is what was put in.
image attach -readonly -nobrowse -mountpoint "$work/mounted" "$work/finished.dmg"
diff -r --no-dereference --exclude .fseventsd "$work/disk" "$work/mounted"
if ! xcrun GetFileInfo -a "$work/mounted" | grep -q C; then
    echo "The disk image has lost its icon" >&2
    exit 1
fi
codesign --verify --deep --strict "$work/mounted/Retusor.app"
if grep -rqaF "$HOME" "$work/mounted"; then
    echo "Paths of this Mac are in the disk image" >&2
    exit 1
fi
image detach "$work/mounted"
mv "$work/finished.dmg" "$file"

echo "$file: $(du -h "$file" | cut -f1 | tr -d ' ')"
shasum -a 256 "$file"
