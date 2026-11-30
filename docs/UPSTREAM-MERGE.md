# 上游合并策略

目标：功能完整保留，同时让同步 `LiveContainer/LiveContainer` 上游的代价最小。

## 架构原则

1. **上游文件只放胶水**：新逻辑一律放新文件；上游文件里只保留必要的调用点。
2. **不碰工程文件**：`project.pbxproj`、`Info.plist` 保持上游原样。`LaunchAppExtension`、`TweakLoader`、`ShareExtension` 都是 Xcode 16 的同步文件夹（`PBXFileSystemSynchronizedRootGroup`，`project.pbxproj:300/306/307`），新增 `.swift`/`.m` 文件拷进去即可编译。
3. **执行层在 guest dylib**：`ShortcutBridgeRunner` 等运行在 `TweakLoader.dylib`，不进入宿主 UI。
4. **一个文件一个语义**：每个上游文件的改动尽量收敛成单个 hunk 组，方便 `git rerere` 自动复用冲突解法。
5. **上游 launcher 改动不再进入上游文件**：scope 感知的启动逻辑在 `LaunchAppExtension/GuestAppLauncher.swift`（上游 `LaunchAppIntent.swift` 的副本改造）。上游若改 launcher，只同步这个新文件。

## 当前补丁面（10 个上游文件，约 200 行）

| 文件 | 改动 | 原因 | 上游冲突风险 |
|---|---|---|---|
| `LiveContainer/LCBootstrap.m` | `invokeAppMain` 增加 scope；按 scope 找 bundle；读取 `selectedAppScope` / `LCLaunchExtensionBundleScope`；运行实例转发时带 `bundle-scope`/`open-url`；LiveProcess 下使用 `lcRootBundlePath` | 冷启动与转发路径必须知道启动的是哪一份副本 | 高（上游 12 个月 38 次提交） |
| `LiveContainer/LCSharedUtils.h/.m` | 新增 `findBundleWithBundleId:scope:isSharedAppOut:`，旧方法转调；`launchToGuestAppWithURL:` 解析 `bundle-scope` 并写 `selectedAppScope` | 按 `private/shared` 精确找 bundle | 中 |
| `TweakLoader/UIKit+GuestHooks.m` | 桥接回调 URL 分发；启动链接 scope 透传；转发链接附加参数 | guest 侧回调（`livecontainer-shortcut://`）与 scope 传递 | 中高（12 个月 21 次提交） |
| `LiveProcess/main.m` | 透传 `selectedAppScope`（1 行） | 无头执行时保留副本身份 | 低 |
| `LaunchAppExtension/LaunchAppExtension-Bridging-Header.h` | 引入 `../TweakLoader/ShortcutBridgeTransport.h` | Swift 侧使用桥接身份常量 | 低 |
| `LiveContainerSwiftUI/Models/LCAppModel.swift` | 启动时写 `LCLaunchExtensionBundleScope` / `selectedAppScope`；容器找不到时抛错 | 前台启动与扩展冷启动共享副本身份 | 中 |
| `LiveContainerSwiftUI/Views/AppList/LCAppListView.swift` | 深链解析 `bundle-scope`；`launchAppWithBundleId` 按 scope 过滤 | LC 已运行时接收快捷指令启动链接 | 中（12 个月 23 次提交） |
| `LiveContainerSwiftUI/Utilities/LCUtilsExtensions.swift` | JIT 接力时写 `LCLaunchExtensionBundleScope`（2 处共 2 行） | 换实例启用 JIT 时仍指向同一副本 | 低 |
| `LiveContainerSwiftUI/Views/LCTabView.swift` | 首次进入时写 `LCShortcutLogDocBookmark`（4 行） | 扩展进程写 `ShortcutLogs` 需要目录书签 | 低 |

已回退、不再出现在补丁面（共 7 个文件）：

- `LiveContainerSwiftUI/MultitaskSupport/` 下 5 个：`AppSceneViewController.h/.m`、`DecoratedAppSceneViewController.h/.m`、`MultitaskAppWindow.swift`。快捷指令不使用多任务窗口；回退后旧的 4 参选择子恢复原签名，第三方 hook（微珠）的 ABI 不再被破坏。
- `LiveContainerSwiftUI/App/AppDelegate.swift`、`LiveContainerSwiftUI/Utilities/LCUtils.m`：只服务于多任务 scope。
- `LaunchAppExtension/LaunchAppIntent.swift`：恢复为上游原文；scope 感知的启动器位于 `GuestAppLauncher.swift`。

## 同步流程

```sh
git fetch upstream main
git rebase upstream/main
bash scripts/verify.sh        # 231 项宿主测试 + 扩展/宿主两个 scheme 构建
bash scripts/check-upstream.sh # 预检冲突与补丁面
```

`scripts/check-upstream.sh` 在首次运行时会自动添加名为 `upstream` 的远端（`https://github.com/LiveContainer/LiveContainer.git`），之后只做 fetch。输出包括：

- `ahead/behind` 与上游待吸收提交数；
- 我们当前修改的上游文件清单与总改动量；
- `git merge-tree --write-tree --name-only` 的无工作区冲突预演；有冲突时退出码为 1。

上游当前基点：`f7965ef83fe281f008de180c2ac4a90f093451f9`（与 fork `main` 一致）。

## 冲突处理约定

1. 先看冲突 hunk 的语义，只修最小面；不要把逻辑搬回上游文件来“消”冲突。
2. 上游接口变化时，优先在新增文件里加适配层，让上游文件里的调用点保持 1–2 行。
3. 解决后跑 `scripts/verify.sh`，再按原流程打包：Release archive → ad-hoc 签名 → 双 IPA → `codesign --verify --deep --strict` → Mach-O/entitlement/元数据校验。
4. 每个上游文件的冲突解法尽量留成一次 rebase，配合 `git config rerere.enabled true` 复用。

## 已知取舍

- 上游的「Launch App」动作保持原样，不识别 `bundle-scope`；我们的三个「Guest App」动作走 `GuestAppLauncher`。
- 多任务窗口不再支持“指定副本启动”（恢复上游行为），快捷指令功能不受影响。
- `GuestAppLauncher.swift` 与上游 launcher 存在逻辑重复，这是为隔离上游改动有意为之。

## 发布校验清单

- `bash Tests/run-tests.sh` 全通过；
- `LaunchAppExtension`、`LiveContainer` 两个 scheme 均 `BUILD SUCCEEDED`；
- IPA 内 Mach-O 数量基版 11、SideStore 版 15；
- `codesign --verify --deep --strict` 通过，entitlements 无未展开 `$()`；
- 动作元数据含「Guest App 快捷指令」、日期/列表/文件/实体字段；
- `LCVersionInfo` 带提交与构建时间。
