# AirliftSilence × Erosion 融合版

把 [AirliftSilence](https://github.com/YiHoooong/AirliftSilence) 的「通话录音提示音静音」
能力搬进 [Erosion](https://github.com/jailbreakdotparty/Erosion) 的 iOS App，做成设备端
tweak：**iOS 27.2.1 可用，不需要电脑，不经过 AirTraffic。**

## 为什么原版不支持 27.2.1

| 项目 | 用到的漏洞 | 在 27.2.1 的状态 |
|---|---|---|
| AirliftSilence（桌面） | AirTraffic 资产移动路径处理 (CVE-2026-112612) | **已修补**（27.2 final 24B119 起），设备会静默拒绝 move |
| Erosion（iOS App） | `worse_query` 沙盒扩展（App Group → 任意路径） | **可用**（27.0 – 27.2.1，27.3 beta 1 也可用） |

原版 AirliftSilence 的替换流程依赖 AirTraffic：先把旧文件 move 到 Media，再通过重定位的
链接写回新文件。27.2 给这条路径加了校验，整条链路失效。

融合版改为在设备内完成同样的事：

1. `worse_query` 用 Erosion 的 App Group 拿到 `CallServices` 的沙盒扩展；
2. 直接就地覆盖两个提示音文件（`writeFileAtomically`：同 inode、保留属主/权限、失败回滚）；
3. 写完立刻回读、逐字节 + SHA-256 校验；
4. 原版先备份到 App 的 `Documents/CallSilenceBackup/original/`，恢复同样校验。

所以 27.2.1 的限制只存在于桌面 AirTraffic 路径，与设备端实现无关。

## 功能

- **备份原版**：把设备上当前的两个文件抓进 App 沙盒，记录大小与 SHA-256。
- **静音两个提示音**：写入 AirliftSilence 自带的静音音频并回读校验。
- **恢复原版**：用校验过的备份覆盖回去。
- **导入原版备份**：设备若已被别的工具静音、本地没有真原版，可从完整备份 / IPSW 提取原文件导入。
- **导出当前设备文件**：打包 zip 走分享面板。
- 每次静音前额外留一份 `pre-silence-<时间>/` 快照，误操作也能取回。

被替换的文件（与 AirliftSilence 完全一致）：

| 文件 | 设备路径 | 静音文件 |
|---|---|---|
| `StartDisclosureWithTone.m4a` | `/var/mobile/Library/CallServices/Greetings/default/` | AAC 单声道，1.834 s（与 AirliftSilence 内置文件逐字节一致） |
| `StopDisclosure.caf` | 同上 | PCM s16le 48 kHz 单声道，1.770 s（逐字节一致） |

内置资源 SHA-256：

```
StartDisclosureWithTone.m4a  efcde5b82b4ec6e9716e34622350dfed288142cbe4692d216141f347c8369580  (1455 B)
StopDisclosure.caf           c8ccb2c43e24cdd8ffb49bc33b6c523003158685d312cbb2c835d81ecbe8349e  (170021 B)
```

## 入口

Erosion → Tweaks → **Call Recording Silence**（也放在 File Operations 顶部）。

页面会显示当前系统判定、两个文件的实际大小/SHA/状态（原版 / 静音 / 被改动）、备份是否有效。

## 支持矩阵

| 系统 | 设备端融合版 | 说明 |
|---|---|---|
| iOS 26.0 – 26.7.x | 可用（受限） | `worse_query` 可用；Erosion 本身在 26.x 属于受限支持 |
| iOS 27.0 – 27.2.1 | 可用 | 本条即本次融合要解决的版本 |
| iOS 27.3 beta 1 (24C5037i) | 可用 | `worse_query` 尚未修补 |
| iOS 27.3 beta 2 (24C5049d) 及更高 | 不可用 | `worse_query` 已修补，`CallServices` 无法申请扩展 |

判定逻辑在 `Erosion/Tweaks/CallSilence/CallSilenceSupport.swift` 的 `CallSilenceCompat.verdict()`。

## 构建

Xcode 26+，打开 `Erosion.xcodeproj`，`Erosion` scheme，真机 Release。

- 部署目标 26.0，工程使用 `PBXFileSystemSynchronizedRootGroup`，新增的 Swift 文件与
  `Erosion/Resources/CallSilence/*` 会自动进入 target，无需手动改 pbxproj。
- 必须用自己的开发者账号重签，并保留 `Erosion/Erosion.entitlements` 里的
  `com.apple.security.application-groups`；App Group 是 `worse_query` 的前提。
- 越狱无关；用 AltStore / Sideloadly / 自签工具安装即可。

命令行出 ipa（macOS）：

```bash
./ipabuild.sh
```

## 出 ipa

工程里已经带了两条出包路径，都不需要手动改工程。

### 1) 本机 Mac（最快，3 分钟）

```bash
cd AirliftSilence-Erosion
chmod +x build_ipa.sh
./build_ipa.sh            # -> Erosion-unsigned.ipa
```

脚本做的事：检查 iPhoneOS SDK ≥ 26 → `xcodebuild` Release 无签名构建
（`CODE_SIGNING_ALLOWED=NO`）→ 清掉 `_CodeSignature` / `embedded.mobileprovision`
→ 校验两个静音资源确实进了 bundle → 打成 `Payload/Erosion.app` 的 zip。

需要 App Group 的有效 entitlements 时（`worse_query` 依赖它），先 `brew install ldid`，再：

```bash
SIGN_WITH_ENTITLEMENTS=1 ./build_ipa.sh
```

产物 `Erosion-unsigned.ipa` 用 Sideloadly / AltStore / ESign 拿你自己的证书签装即可。

### 2) GitHub Actions（手边没 Mac 时）

`.github/workflows/build-ipa.yml` 已就绪：

1. 把本目录推到自己的仓库；
2. Actions → **Build unsigned IPA** → Run workflow（runner 默认 `macos-26`，该镜像带 iOS 27.x SDK，向下兼容 26.0 部署目标）；
3. 跑完在 Artifacts 里下载 `Erosion-unsigned-ipa`；
4. 打 `v*` tag 会自动附加到 Release。

workflow 会先自动挑选装有 iOS ≥ 26 SDK 的 Xcode（`macos-26` 上是 Xcode 27.x + iOS 27.x SDK），
再跑同一个 `build_ipa.sh`，最后用 `tools/verify_ipa.py` 校验 ipa 结构、Info.plist、
可执行文件以及两个静音资源的 SHA-256。

### 真机安装与 App Group

`worse_query` 需要 `com.apple.security.application-groups`。用免费 Apple ID 自签时，
Sideloadly 默认会保留 `.entitlements` 里的 App Group 声明；付费/企业证书则需在
开发者后台为 App Group 注册并在 profile 中启用。安装后首次启动若提示
“Using default App Group”，说明 App Group 没生效，本功能的沙盒扩展也会失败。

## 回滚

三层保护，按需使用：

1. App 内 **从备份恢复原版** → 覆盖 + 回读校验。
2. 设备上文件被改坏 → 用 **导入原版备份** 装入从 iTunes/Finder 完整备份或 IPSW 提取的原文件再恢复。
3. 完全不想用 App → iOS 更新 / DFU 恢复会带回系统原文件；`pre-silence-*` 快照也能在
   App 的 `Documents/CallSilenceBackup/snapshots/` 里找到。

## 目录

```
Erosion/Tweaks/CallSilence/
  CallSilenceSupport.swift   目标清单、兼容性判定、SHA-256
  CallSilenceEngine.swift    备份/静音/恢复/导入/导出（worse_query + 原子写 + 回读校验）
  CallSilenceView.swift      SwiftUI 页面
Erosion/Resources/CallSilence/
  StartDisclosureWithTone.m4a
  StopDisclosure.caf
tools/AirliftSilence/        原版桌面工具（保留，27.0–27.2 beta 仍可用）
docs/upstream/               两个上游项目的 README 与许可证
```

## 来源与许可

- AirliftSilence — MIT (Johnny Franks / YiHoooong)，静音音频与替换语义来自该项目
- Erosion — GPL-3.0 (jailbreak.party)，`worse_query` / `pathleak` 与 App 骨架来自该项目
- 上游 README 与许可证原样保留在 `docs/upstream/`

融合后的整体按 **GPL-3.0** 分发（Erosion 的传染性许可），`tools/AirliftSilence` 目录保留 MIT。

## 注意

- 开始/结束提示音是播放给通话双方的，替换后对方不再听到录音提示；是否录制、是否告知，
  由使用者自己决定并承担后果。
- 只在自有设备上操作；系统更新可能随时把文件换回原版，重新执行一次即可。
- 若替换后通话界面仍听到提示音，先在 Erosion 首页点一次 Respring（callservicesd 可能缓存了音频）。
