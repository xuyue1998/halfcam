# SpektraLab

HALF CAM 的显影只走 SpektraLab C ABI（`spk_engine.h`）。可恢复的错误按格重试；只有通过校验的全尺寸正片才计入完成，不回退 LUT。

## English

Development in HALF CAM uses only the SpektraLab C ABI (`spk_engine.h`). Transient errors are retried per frame. Only a validated full print counts as complete. There is no LUT fallback.

### What this build does

- Licence: GPL-3.0 (`LICENSE`) plus CC BY-SA 4.0 film-profile notice (`LICENSE-SPEKTRAFILM.txt`)
- Swift bridge: `HalfCam/Film/SpektraEngine.swift`
- Input: Apple ProRAW when the device supports it; JPEG / HEIC linearized fallback (`Ingest.swift`)
- One frame, one 4032 ingest: `spk_open` → `spk_solve("both")` → `spk_reprint("live")` for the thumb → release live → `spk_reprint("full")` for the print, then stamp
- Loading a roll still chooses film only; paper comes from `FilmCatalog.spkPaper`

### Building the engine into the app

1. Run `./scripts/build-spektra-ios.sh` to build the arm64 static archives and Metal libraries for `iphoneos` and `iphonesimulator`.
2. Xcode bundles the shared data from `HalfCam/Resources/engine/` and selects the Metal library from `vendor/spektralab/ios/$(PLATFORM_NAME)/`.
3. Keep `SPEKTRA_ENGINE=1` (already set in this project)
4. Point Header Search Paths at `vendor/spektralab/include`

`row_stride_px` is in pixels. Loading a roll can opportunistically call `spk_warm_up`. A failed preview is replaceable: recovery renders the full tier and derives the thumbnail from that print.

The iOS backend calls `hc_spk_commit` at each GPU flush. Always link the matching `HalfCam/Film/SpektraBridge.m`. With the pinned sources and existing archives, `bash scripts/build-spektra-ios.sh --gpu-only` updates just the Metal backend in both archives without rebaking profiles or shaders.

Fetch a pinned SpektraLab commit with `./scripts/fetch-spektralab.sh`.

Use `bash scripts/build-spektra-ios.sh --metal-link-only` to make `MTLCopyAllDevices` optional in existing device and simulator archives for iOS 17. The patch is in `vendor/spektralab/patches/ios-metal-availability.patch`.

---

## 中文

HALF CAM 显影只走 SpektraLab C ABI（`spk_engine.h`）。单格错误隔离，暂时不可用的引擎可重建，不回退 LUT。

### 现在这版能做什么

- 许可证：GPL-3.0（`LICENSE`）+ CC BY-SA 4.0 胶片配置声明（`LICENSE-SPEKTRAFILM.txt`）
- Swift 桥：`HalfCam/Film/SpektraEngine.swift`
- 输入：设备支持则拍 Apple ProRAW；JPEG / HEIC 线性化回退（`Ingest.swift`）
- 一格一次 4032 ingest：`spk_open` → `spk_solve("both")` → `spk_reprint("live")` 出缩略图 → 释放 live → `spk_reprint("full")` 出正片并 stamp
- 装卷仍只选胶片；相纸用 `FilmCatalog.spkPaper`

### 把真引擎编进来

1. 运行 `./scripts/build-spektra-ios.sh`，为 `iphoneos` 和 `iphonesimulator` 构建 arm64 静态库与各自的 Metal 着色器库。
2. Xcode 打包 `HalfCam/Resources/engine/` 中的共用数据，并从 `vendor/spektralab/ios/$(PLATFORM_NAME)/` 选用对应平台的着色器库。
3. 保持 `SPEKTRA_ENGINE=1`（本工程已打开）
4. Header Search Path 指向 `vendor/spektralab/include`

注意：`row_stride_px` 单位是像素。装卷时按运行状态预热。重试时只渲染 full，缩略图可从正片恢复。

`vendor/spektralab/patches/ios-foreground-metal.patch` 在每次 Metal 提交前调用 `HalfCam/Film/SpektraBridge.m` 的 `hc_spk_commit`，校验本次任务所属的前台周期。升级需要同时更新桥接代码和两套静态库。已有静态库、源代码与构建环境匹配时，可执行 `bash scripts/build-spektra-ios.sh --gpu-only` 只更新两套库中的 `metal_gpu.o`。不要混用旧库和新桥接。

用 `./scripts/fetch-spektralab.sh` 拉取钉死的 SpektraLab commit。

执行 `bash scripts/build-spektra-ios.sh --metal-link-only`，可将已有真机和模拟器静态库中 iOS 17 缺少的 `MTLCopyAllDevices` 改为可选链接。对应补丁位于 `vendor/spektralab/patches/ios-metal-availability.patch`。
