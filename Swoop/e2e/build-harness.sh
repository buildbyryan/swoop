#!/bin/bash
# Build the E2E harness app + input driver (ad-hoc bundles, unsandboxed).
set -euo pipefail
cd "$(dirname "$0")"

# Driver CLI
swiftc -O Driver/main.swift -o swoop-driver
echo "driver built"

# Harness app bundle
mkdir -p Harness.app/Contents/MacOS
# Absolute source path: the harness finds its payload and log folder through #filePath, and a
# relative path there resolves against wherever the app is launched from ("/" under `open`),
# so the log silently went nowhere (found 2026-09-25).
swiftc -O "$PWD/Harness/main.swift" -o Harness.app/Contents/MacOS/Harness
cat > Harness.app/Contents/Info.plist <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>Harness</string>
    <key>CFBundleIdentifier</key><string>app.useswoop.swoop.e2e-harness</string>
    <key>CFBundleName</key><string>SwoopE2EHarness</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict>
</plist>
EOF
codesign --force --sign - Harness.app
echo "harness built"
