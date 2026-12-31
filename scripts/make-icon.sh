#!/bin/bash
# Makes Resources/AppIcon.icns from Sources/Pluginsert/Logo.swift. Only needed when the logo changes.
set -euo pipefail
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"; mkdir -p "$TMP/AppIcon.iconset" Resources
# Logo.swift without its SwiftUI view, which needs the rest of the app.
sed '/^struct LogoView/,$d' Sources/Pluginsert/Logo.swift > "$TMP/Logo.swift"
cat > "$TMP/main.swift" <<'SWIFT'
import AppKit
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let size = points * scale
        // Apple's icon grid: an 824-point tile in 1024, with 185-point corners.
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try! Logo.png(size, margin: CGFloat(size) * 100 / 1024, corner: CGFloat(size) * 185 / 1024)
            .write(to: URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name))
    }
}
SWIFT
swiftc "$TMP/Logo.swift" "$TMP/main.swift" -o "$TMP/make"
"$TMP/make" "$TMP/AppIcon.iconset"
iconutil -c icns "$TMP/AppIcon.iconset" -o Resources/AppIcon.icns
echo "Made Resources/AppIcon.icns"
