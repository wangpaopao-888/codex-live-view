#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bundle="$PWD/build/Codex Live View.app"
mkdir -p "$bundle/Contents/MacOS"
if [[ "${1:-}" == "--universal" ]]; then
    slices="$(mktemp -d "${TMPDIR:-/tmp}/codex-liveview-slices.XXXXXX")"
    trap 'rm -rf "$slices"' EXIT
    swift build -c release --arch arm64
    arm_dir="$(swift build -c release --arch arm64 --show-bin-path)"
    cp "$arm_dir/CodexLiveView" "$slices/arm64"
    swift build -c release --arch x86_64
    intel_dir="$(swift build -c release --arch x86_64 --show-bin-path)"
    cp "$intel_dir/CodexLiveView" "$slices/x86_64"
    lipo -create "$slices/arm64" "$slices/x86_64" -output "$bundle/Contents/MacOS/CodexLiveView"
else
    swift build -c release
    cp .build/release/CodexLiveView "$bundle/Contents/MacOS/CodexLiveView"
fi
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>local.codex.liveview</string>
    <key>CFBundleName</key><string>Codex Live View</string>
    <key>CFBundleDisplayName</key><string>Codex Live View</string>
    <key>CFBundleExecutable</key><string>CodexLiveView</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
</dict></plist>
PLIST
codesign --force --sign - "$bundle"
printf '%s\n' "$bundle"
