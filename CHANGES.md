# 变更清单（相对 Erosion 上游）

## 新增

- `Erosion/Tweaks/CallSilence/CallSilenceSupport.swift`
- `Erosion/Tweaks/CallSilence/CallSilenceEngine.swift`
- `Erosion/Tweaks/CallSilence/CallSilenceView.swift`
- `Erosion/Resources/CallSilence/StartDisclosureWithTone.m4a`
- `Erosion/Resources/CallSilence/StopDisclosure.caf`
- `tools/AirliftSilence/`（原版桌面工具 + 静音资源，保留）
- `tools/verify_ipa.py`（ipa 结构与资源哈希校验）
- `build_ipa.sh`（macOS 一条命令出无签名 ipa）
- `.github/workflows/build-ipa.yml`（GitHub Actions 出 ipa）
- `Erosion.xcodeproj/xcshareddata/xcschemes/Erosion.xcscheme`（共享 scheme，CI 需要）
- `docs/upstream/`（两上游 README / LICENSE）

## 修改

- `Erosion/Tweaks/TweaksView.swift`：新增 “Call Services” 分组 → “Call Recording Silence”
- `Erosion/Tweaks/Other/OperationsView.swift`：页面顶部新增同一入口
- `README.md`：替换为融合版说明（原 Erosion README 移至 `docs/upstream/`）

## 未改动

- `worse_query.m/.h`、`pathleak.m/.h`、`WriteHelpers.swift`、entitlements
- 桌面工具逻辑（27.2+ 的 AirTraffic 路径仍是修补状态，融合版不再依赖它）

## 关键实现点

1. 沙盒扩展覆盖整个 `/var/mobile/Library/CallServices`，页面所有读写都在
   `withAccess {}` 的短生命周期句柄内完成，退出即 `worse_query_release`。
2. 写入用 `writeFileAtomically`（O_RDWR 同 inode + ftruncate + 失败回滚），
   失败再退到 `writeFileTemp`（replaceItemAt），两条路都做回读校验。
3. 备份前置：无有效原版备份不允许静音；已有静音文件不会被误当成“原版”备份。
4. 兼容性判定：26.x 受限、27.0–27.2.1 可用、27.3 beta 1 可用、27.3 beta 2+ 阻断。
5. 资源查找兜底：Xcode 可能把文件夹压平，`bundledURL` 会在 bundle 内枚举同名文件。

## 工程文件改动（为出 ipa 必须）

> 上游 `project.pbxproj` 把系统库写成了绝对 SDK 路径 `.../iPhoneOS26.2.sdk/...`，
> 换任何其它 Xcode（例如 CI 上的 Xcode 27.x，SDK 27.1）都会找不到文件而链接失败。

- `libarchive.tbd`：`path = Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS26.2.sdk/usr/lib/libarchive.tbd; sourceTree = DEVELOPER_DIR`
  → `path = usr/lib/libarchive.tbd; sourceTree = SDKROOT`
- `MobileCoreServices.framework`：同理由 26.2 SDK 绝对路径 → `System/Library/Frameworks/MobileCoreServices.framework` + `SDKROOT`
- 新增共享 scheme `Erosion.xcodeproj/xcshareddata/xcschemes/Erosion.xcscheme`（CI 的 `-scheme Erosion` 需要）
- 新增 `build_ipa.sh` / `.github/workflows/build-ipa.yml` / `tools/verify_ipa.py`
