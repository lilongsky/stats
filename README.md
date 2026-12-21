# Stat (`StatNext`)

超低内存占用的原生 Swift + C macOS 菜单栏系统监控重构版（兼容 macOS 26/27 原生菜单栏与 Bartender 7）。

Native Swift + C rewrite of the macOS menu bar system monitor focused on ultra-low memory (~21–22 MB idle), minimal CPU/GPU/storage overhead, native macOS 26/27 Menu Bar & Bartender 7 compatibility, decoupled optional Fan Control, local OpenMetrics/Prometheus/OTLP/SSE API, and full user customization.

## 分支说明 / Branches

- **`main`**（当前默认）：重构版 **StatNext**（SwiftPM + C 单二进制，零 Xcode 依赖）
- **`legacy/stats-compact`**：旧版 **Stats Compact** 归档分支（原 `codex/stats-compact`）
- **`legacy/upstream`**：上游原版 **exelban/stats** 快照（原 `master`）

## 性能对比 / Benchmarks (MacBook Air M4, macOS 27.3)

| 指标 / Metric | 旧版 `Stats Compact` | 新版 `Stat.app` (`main`) | 节省 / Reduction |
| --- | ---: | ---: | ---: |
| 常驻物理内存 (`phys_footprint`) | 237 MB | **21–22 MB** | **-90.7%** (~215 MB) |
| 峰值内存 (`phys_footprint_peak`) | 256 MB | **23 MB**（交互 ~36 MB） | **-86% ~ -91%** |
| 内存泄漏 (`leaks`) | 存在监听泄漏 | **0 leaks (0 B)** | 彻底消除 |
| 应用体积 (`.app`) | 14 MB | **3.5 MB** | **-75%** |

## 核心特性 / Highlights

- **Demand-Driven Coalesced Scheduler**: Zero polling for hidden/disabled modules; per-app CPU/RAM/Disk/Network (`libproc` + on-demand `nettop`) run only while relevant popovers are open.
- **Native macOS 26/27 Menu Bar Compatibility**: Zero private AppKit APIs (`externalItemContentPadding`, `NSStatusBarWindow` swizzling, or `Preferred Position` writes); offscreen Retina CoreGraphics `button.image`, non-removable default behavior (`[]`), stable `autosaveName` & accessibility identity (Bartender 7 safe).
- **Apple HIG UI & Full Customization**: Native non-activating `NSPopover`, compact vertical battery / line / bar / pie / dual-speed / multi-row custom clock widgets, adjustable dimensions, color modes, and Quick Launch shortcuts.
- **Decoupled Fan Control**: Core monitor is 100% read-only; privileged `StatFanHelper` XPC daemon (`SMAppService`) is optional and isolated with stale-sample automatic-mode failsafe.
- **Standard Local API & CLI (`statctl`)**: Optional `127.0.0.1` HTTP (Bearer auth) & Unix Domain Socket exposing `/v1/snapshot`, `/v1/stream` (SSE), `/metrics` (Prometheus / OpenMetrics 1.0), `/v1/otlp/metrics` (OTLP JSON), and `/openapi.json` (OpenAPI 3.1).

## 构建、测试与安装 / Build, Test & Install (Apple Silicon, macOS 14+, Swift CLT)

```bash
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
