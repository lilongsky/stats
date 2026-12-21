#!/usr/bin/env python3
"""Package StatNext into a standalone ad-hoc signed macOS .app bundle (zero Xcode dependency)."""
import plistlib
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD_DIR = ROOT / "build"
APP_BUNDLE = BUILD_DIR / "Stat.app"


def run(cmd, cwd=ROOT):
    print("+", " ".join(str(x) for x in cmd), flush=True)
    subprocess.run([str(x) for x in cmd], cwd=cwd, check=True)


def generate_icns(dest_icns: Path):
    """Render a crisp minimal iconset directly via AppKit/CoreGraphics in Swift (no large PNG assets)."""
    with tempfile.TemporaryDirectory(prefix="stat-icon-") as tmp:
        iconset = Path(tmp) / "AppIcon.iconset"
        iconset.mkdir()
        swift_src = Path(tmp) / "gen_icon.swift"
        swift_src.write_text(f"""
import AppKit
import CoreGraphics

let outDir = "{iconset}"
let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]

for (name, px) in sizes {{
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    let s = CGFloat(px)

    // Rounded macOS squircle background
    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let path = CGPath(roundedRect: rect, cornerWidth: s * 0.22, cornerHeight: s * 0.22, transform: nil)
    cg.saveGState()
    cg.addPath(path)
    cg.clip()
    let colors = [
        CGColor(red: 0.11, green: 0.15, blue: 0.24, alpha: 1.0),
        CGColor(red: 0.06, green: 0.36, blue: 0.62, alpha: 1.0),
    ] as CFArray
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0])!
    cg.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: s, y: s), options: [])
    cg.restoreGState()

    // Crisp minimalist pulse / gauge wave
    let wave = CGMutablePath()
    let pts: [(CGFloat, CGFloat)] = [
        (0.20, 0.46), (0.33, 0.46), (0.41, 0.70), (0.50, 0.28), (0.59, 0.58), (0.68, 0.46), (0.80, 0.46)
    ]
    wave.move(to: CGPoint(x: pts[0].0 * s, y: pts[0].1 * s))
    for p in pts.dropFirst() {{
        wave.addLine(to: CGPoint(x: p.0 * s, y: p.1 * s))
    }}
    cg.addPath(wave)
    cg.setStrokeColor(CGColor(red: 0.96, green: 0.98, blue: 1.0, alpha: 0.95))
    cg.setLineWidth(max(1.5, s * 0.065))
    cg.setLineCap(.round)
    cg.setLineJoin(.round)
    cg.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    let png = rep.representation(using: .png, properties: [:])!
    try! png.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
}}
""")
        run(["swift", swift_src])
        run(["iconutil", "-c", "icns", iconset, "-o", dest_icns])


def main():
    # 1. Release build (arm64, -O, single static Swift executable)
    run(["swift", "build", "-c", "release", "--product", "Stat"])
    run(["swift", "build", "-c", "release", "--product", "statctl"])
    run(["swift", "build", "-c", "release", "--product", "StatFanHelper"])

    bin_dir = Path(subprocess.check_output(["swift", "build", "-c", "release", "--show-bin-path"], cwd=ROOT, text=True).strip())

    # 2. Assemble clean bundle in staging directory
    BUILD_DIR.mkdir(exist_ok=True)
    if APP_BUNDLE.exists():
        shutil.rmtree(APP_BUNDLE)

    contents = APP_BUNDLE / "Contents"
    macos = contents / "MacOS"
    resources = contents / "Resources"
    helpers = contents / "Library/HelperTools"
    daemons = contents / "Library/LaunchDaemons"
    for d in (macos, resources, helpers, daemons):
        d.mkdir(parents=True, exist_ok=True)

    shutil.copy2(bin_dir / "Stat", macos / "Stat")
    shutil.copy2(bin_dir / "statctl", macos / "statctl")
    shutil.copy2(bin_dir / "StatFanHelper", helpers / "StatFanHelper")

    # Strip local debug symbols to shrink bundle size
    for binary in (macos / "Stat", macos / "statctl", helpers / "StatFanHelper"):
        run(["strip", "-x", binary])

    # 3. Info.plist
    info = {
        "CFBundleDevelopmentRegion": "en",
        "CFBundleExecutable": "Stat",
        "CFBundleIconFile": "AppIcon",
        "CFBundleIdentifier": "eu.exelban.StatNext",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": "Stat",
        "CFBundleDisplayName": "Stat",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": "4.0.0",
        "CFBundleVersion": "1000",
        "LSMinimumSystemVersion": "14.0",
        "LSUIElement": True,
        "NSHighResolutionCapable": True,
        "NSBluetoothAlwaysUsageDescription": "Stat reads paired Bluetooth device battery levels when the Bluetooth module is enabled.",
        "NSBluetoothPeripheralUsageDescription": "Stat reads paired Bluetooth device battery levels when the Bluetooth module is enabled.",
        "NSLocationUsageDescription": "Stat optionally reads the connected Wi-Fi network name (SSID) when inspecting Network details.",
        "NSLocationWhenInUseUsageDescription": "Stat optionally reads the connected Wi-Fi network name (SSID) when inspecting Network details.",
        "NSLocationAlwaysAndWhenInUseUsageDescription": "Stat optionally reads the connected Wi-Fi network name (SSID) when inspecting Network details.",
        "NSHumanReadableCopyright": "MIT License — Optimized StatNext rewrite",
    }
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))

    # 4. LaunchDaemon plist for SMAppService one-click optional Fan Control
    daemon_plist = {
        "Label": "eu.exelban.StatNext.FanHelper",
        "BundleProgram": "Contents/Library/HelperTools/StatFanHelper",
        "MachServices": {
            "eu.exelban.StatNext.FanHelper": True,
        },
        "KeepAlive": False,
        "ProcessType": "Interactive",
    }
    (daemons / "eu.exelban.StatNext.FanHelper.plist").write_bytes(plistlib.dumps(daemon_plist))

    # 5. Programmatic compact AppIcon.icns
    generate_icns(resources / "AppIcon.icns")

    # 6. Ad-hoc sign embedded tools individually (without app entitlements), then sign main bundle with Location entitlement.
    entitlements_path = ROOT / "Scripts" / "Stat.entitlements"
    run(["codesign", "--force", "--sign", "-", macos / "statctl"])
    run(["codesign", "--force", "--sign", "-", helpers / "StatFanHelper"])
    run(["codesign", "--force", "--sign", "-", "--entitlements", entitlements_path, APP_BUNDLE])
    run(["codesign", "--verify", "--deep", "--strict", APP_BUNDLE])

    # 7. Size report
    total = subprocess.check_output(["du", "-sh", str(APP_BUNDLE)], text=True).strip()
    print(f"\n=== PACKAGED: {total} ===")
    for p in sorted(APP_BUNDLE.rglob("*")):
        if p.is_file() and "_CodeSignature" not in p.parts:
            print(f"  {p.stat().st_size:>10} B  {p.relative_to(APP_BUNDLE)}")


if __name__ == "__main__":
    main()
