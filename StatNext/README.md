# StatNext (`Stat.app`)

Native Swift + C rewrite of macOS menu bar system monitor focused on ultra-low memory (~21–22 MB idle), minimal CPU/GPU/storage overhead, native macOS 26/27 Menu Bar & Bartender 7 compatibility, decoupled optional Fan Control, local OpenMetrics/Prometheus/OTLP/SSE API, and full user customization.

## Highlights

- **Ultra-Low Footprint**: ~21–22 MB idle `phys_footprint` (vs ~237 MB legacy, >90% reduction), 0 memory leaks, single 3.5 MB static binary (`Stat.app`).
- **Demand-Driven Coalesced Scheduler**: Zero polling for hidden/disabled modules; per-app CPU/RAM/Disk/Network (`libproc` + on-demand `nettop`) run only while relevant popovers are open.
- **Native macOS 26/27 Menu Bar Compatibility**: Zero private AppKit APIs (`externalItemContentPadding`, `NSStatusBarWindow` swizzling, or `Preferred Position` writes); offscreen Retina CoreGraphics `button.image`, non-removable default behavior (`[]`), stable `autosaveName` & accessibility identity (Bartender 7 safe).
- **Apple HIG UI & Full Customization**: Native non-activating `NSPopover`, compact vertical battery / line / bar / pie / dual-speed / multi-row custom clock widgets, adjustable dimensions, color modes, and Quick Launch shortcuts.
- **Decoupled Fan Control**: Core monitor is 100% read-only; privileged `StatFanHelper` XPC daemon (`SMAppService`) is optional and isolated with stale-sample automatic-mode failsafe.
- **Standard Local API & CLI (`statctl`)**: Optional `127.0.0.1` HTTP (Bearer auth) & Unix Domain Socket exposing `/v1/snapshot`, `/v1/stream` (SSE), `/metrics` (Prometheus / OpenMetrics 1.0), `/v1/otlp/metrics` (OTLP JSON), and `/openapi.json` (OpenAPI 3.1).

## Build, Test & Install (Apple Silicon, macOS 14+, Swift CLT)

```bash
cd StatNext

# Run all 35 unit & regression tests
swift test

# Build release binaries, generate AppIcon.icns, bundle & ad-hoc sign build/Stat.app
python3 Scripts/package-app.py

# Install to /Applications/Stat.app
rm -rf /Applications/Stat.app
ditto build/Stat.app /Applications/Stat.app
codesign --force --deep --sign - /Applications/Stat.app
open -a /Applications/Stat.app
```
