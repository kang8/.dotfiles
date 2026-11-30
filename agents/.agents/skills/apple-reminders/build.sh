#!/usr/bin/env bash
# Compile apple-reminders into ~/.local/bin when the source is newer than the binary.
set -Eeuo pipefail

src="$(cd "$(dirname "$0")" && pwd)/apple-reminders.swift"
out="${HOME}/.local/bin/apple-reminders"

[[ -x "$out" && "$out" -nt "$src" && "${1:-}" != "--force" ]] && exit 0

# EventKit needs a usage string in the binary's Info.plist before macOS shows the prompt.
plist="$(mktemp -t apple-reminders-plist)"
trap 'rm -f "$plist"' EXIT
cat > "$plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>io.github.kang8.apple-reminders</string>
  <key>CFBundleName</key><string>apple-reminders</string>
  <key>NSRemindersFullAccessUsageDescription</key><string>Read and write reminders as JSON for agents.</string>
  <key>NSRemindersUsageDescription</key><string>Read and write reminders as JSON for agents.</string>
</dict>
</plist>
EOF

mkdir -p "$(dirname "$out")"
swiftc -O "$src" -o "$out" \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$plist"
echo "built $out"
