# Guest App 合并参数逐项编辑验证

目标：在同一张合并操作卡片内添加多个项目，并逐项选择上方参数结果；用户已授权可行时修改、验证、Release 打包并交付 iCloud。

已知失败：生产 [IntentFile] 行内参数仅显示一个整体输入 token。不能以数组 schema 或编译成功代替实际 UI 验证。

验证顺序：

1. 官方文档和本机已安装操作对照：文件数组展开区仍是整体输入；字符串数组展开区显示逐项添加控件。
2. 用临时同源原型比较原版、文件数组展开区、可选无默认值的字符串数组展开区。不改用户现有快捷指令。
3. 在 iPhone 模拟器的真实 Shortcuts UI 验证新增多项、选择两个前序 IntentFile 输出、运行后合并 JSON 正确。若不可行，不把替代流程冒充原需求。
4. 可行时保留上游单参数文件和下游输出文件格式，仅调整合并输入的系统编辑类型与摘要布局；增加文本输入、空列表、非法 JSON、重复键及真实 perform 回归。
5. 完整测试、构建/静态分析、独立复核；使用实际构建值展开签名权限，验证全部 Mach-O、IPA 重新解包后的深度签名与动作 metadata，随后交付并确认 iCloud 上传。

清理约束：不增加 Entity 持久化协议、不增加另一套执行框架、不用固定数量字段伪装动态“＋”；不修改无关路由和执行桥接。保留必要兼容，删除已证实无效的 UI 提示。

## 实施记录（2026-11-30）

- `MergeGuestArgumentsIntent` 的输入由 `[IntentFile]` 改为 `[String]`（默认空数组），移除文件类型限制；输出仍为 JSON `IntentFile`，上游「Guest App 参数」和下游「Guest App 快捷指令」格式不变。
- `GuestShortcutArguments.mergeText` 逐项按 JSON 词典解析（去首尾空白与 BOM），保留“后添加覆盖同名键”；`mergeData` 同步增强，空项、非 UTF-8、非词典均按行号报错。
- 回归：`bash Tests/run-tests.sh` 169 通过（80 + 52 + 12 + 25）。
- iOS 构建：`xcodebuild -project LiveContainer.xcodeproj -scheme LaunchAppExtension -configuration Debug -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build` BUILD SUCCEEDED。生成元数据中 `parameters` 为 `array`，`memberValueType` 为 `primitive.typeIdentifier = 0`（String），默认值 `[]`。
- 未验证（需真机）：编辑器中的「＋」逐项添加、逐项选择魔法变量、运行后合并结果；以及 iOS 26.2.1 中字符串数组输入可能被清空（FB21808619）的实际表现。当前环境无法驱动模拟器里的快捷指令编辑器（无 UI 自动化/辅助功能通道），不以元数据或编译通过代替 UI 验证。

## 交付记录（2026-11-30 16:12，最新）

- 交付目录：`~/Library/Mobile Documents/com~apple~CloudDocs/LC-SS-shortcuts/2026-11-30_16-12-35_merge-string-param/`，含 `LiveContainer.ipa`、`LiveContainer+SideStore.ipa`、`SHA256SUMS.txt`。
- 构建：Release 归档（`0fbcaee+working-tree`）；ad-hoc 签名，权限按各 target 的 entitlements 用实际构建值展开。
- 校验：两个 IPA 重新解包后 `codesign --verify --deep --strict` 通过；Mach-O 数量 11 / 15；`__TEXT,__text` 与签名前一致；动作元数据为「Guest App 快捷指令」与可空 String「参数」，合并参数为 String 数组；SideStore 变体含 widget、ALTAppGroups 与 URL scheme。
- 说明：`2026-11-30_16-01-29_merge-string-param` 为同一轮较早构建，动作名仍是旧的「执行应用操作」，已被本目录取代。
- 真机 UI 验证（「＋」逐项添加、魔法变量逐项选择、运行结果）仍未完成。

## 交互调整（2026-11-30 16:12）

- 「执行应用操作」更名为「Guest App 快捷指令」；相关描述与互相引用同步更新。
- 其「传给操作的参数」改为「参数」，类型由 `IntentFile?` 改为 `String?`，快捷键编辑器中可直接输入或选择变量，不再弹出文件选择器。
- 新增 `GuestShortcutArguments.readText` 读取 JSON 文本参数，并提供空值、空白、BOM、非法文本回归。

## 审查修复记录（2026-11-30 16:35）

- 全链路改为文本：`SetGuestArgumentIntent` 与 `MergeGuestArgumentsIntent` 的输出由 `IntentFile` 改为 JSON 文本（`ReturnsValue<String>`，新增 `GuestShortcutArguments.jsonString`）。动作元数据核对：两者 `outputType` 均为 `primitive.typeIdentifier = 0`；「Guest App 快捷指令」的「参数」为可选 String，`resolvableInputTypes` 已含 String 与 String 数组，上一步结果可直连。
- 术语统一为「快捷指令」：动作卡片参数、实体类型显示名、摘要、错误文案、默认文件名（`快捷指令参数.json`）。错误文案改为「参数需要一段 JSON 词典文本，例如 {"键名": 值}。」；未知键改为「所选快捷指令没有这个参数：<键>」。
- `promptMissing`：只询问可编辑字段（`.unavailable` 交给 finalize 报准确错误）；每次询问前清空同类型共享槽位（`IntentParameter.wrappedValue = nil`），避免复用上一次答案。
- 必填文本：`finalize` 对必填 `.text` 拒绝纯空白字符串。
- 清理：删除死代码 `read(_:IntentFile?)` 与未使用的 `UniformTypeIdentifiers` 导入；BOM 统一为只去前导 BOM（值内部的 BOM 保留）；新增 `testJSONTextRoundTripAndBOM`、空串必填、未知键等回归。
- 回归：`bash Tests/run-tests.sh` 179 通过（90 + 52 + 12 + 25）。
- 仍未真机验证：编辑器内动作链直连、运行时多同类型字段的重复询问、iOS 26.2.1 字符串数组清空（FB21808619）。旧快捷指令中已配置的 IntentFile 参数需重新选择为新文本参数，否则可能按默认值执行。

## 交付记录（2026-11-30 16:37，最新）

- 交付目录：`~/Library/Mobile Documents/com~apple~CloudDocs/LC-SS-shortcuts/2026-11-30_16-37-12_merge-string-param/`，含 `LiveContainer.ipa`、`LiveContainer+SideStore.ipa`、`SHA256SUMS.txt`。
- SHA256：`c507f74814e642724380de692c8f366a4863b0a82239ef9089f57abbd114f37c  LiveContainer.ipa`；`4a561683b2c31a463809b43afe8d55b88d46f731f23474a6a354ed89ef30c7f7  LiveContainer+SideStore.ipa`。`shasum -a 256 -c` 通过。
- 校验：两个 IPA 的 `codesign --verify --deep --strict` 通过；Mach-O 数量 11 / 15 与预期一致；`__TEXT,__text` 与签名前一致；IPA 内元数据确认动作标题「Guest App 快捷指令」、参数「参数」为 String，Set/Merge 输出均为 String（typeIdentifier 0），Merge 输入仍为 String 数组；SideStore 变体含 widget、ALTAppGroups 与 URL scheme。
- `LCVersionInfo`：`Release (feat/dynamic-shortcut-bridge/0fbcaee+working-tree, 2026-11-30_16-37-12)`。
- 该目录取代 16:01 与 16:12 两个旧目录；旧目录未删除，仅保留作对照。

## 字典式参数调研（2026-11-30 16:44）

- 问题：选择快捷指令后，能否在卡片里动态生成多行「选项（字段）+ 选项值」。
- 结论：iOS 17–27 的 AppIntents 不支持。`@Parameter` 与卡片结构在编译期写进 metadata；`ParameterSummaryBuilder` 只有 `buildExpression`/`buildBlock`，无循环/分支/数组构建；`When` 的比较值只能是编译期常量（hasValue/常量相等/常量集合/常量大小/实体常量 ID），无法遍历运行时字段集合；不存在 Dictionary 参数类型（SDK swiftinterface 中 `Dictionary` 计数为 0）；`@Property` 不产生编辑控件，实体数组行只能选现成实体；`requestValue` 是运行时弹窗，不是编辑器行。
- 可行替代（按推荐顺序）：
  1. `[String]` 数组：Run 动作新增「参数列表」，每项选择一个前序「Guest App 参数」动作的输出，`perform` 内合并；原生「＋」增删行、每行可插变量，可废弃「Guest App 合并参数」。注意 iOS 26.2 字符串数组输入被清空反馈 FB21808619，规避方式：数组参数设为可选且不设 `default: []`。
  2. 固定 2–3 组「键下拉 + 值」槽位（query 依赖所选快捷指令，`When` 常量链渐显）：唯一能行内键下拉，但行数固定、卡片臃肿。
  3. 保留 JSON 文本参数作兜底。
  4. `键=值` 文本数组不推荐（键要手打）。

## 方案 A 实施记录（2026-11-30 17:05）

- 用户选择方案 A：不再要求先走「Guest App 合并参数」，把数组合并直接并入「Guest App 快捷指令」。
- `RunGuestActionIntent`：`parameters` 由 `String?` 改为 `[String]?`，标题「参数列表」，不设 `default: []`（规避 FB21808619）；`perform` 改用新增的 `GuestShortcutArguments.mergeOptionalText`（nil 或空数组 = 不传参数，非空逐项合并 JSON 文本）。
- 动作描述改为「点『参数列表』下方的『＋』逐项添加前面『Guest App 参数』的结果，顺序即参数顺序」；「Guest App 合并参数」动作保留，未删除，供旧快捷指令与超过卡片容量的场景使用。
- 新增 `testMergeOptionalText`（nil、空数组、多项覆盖、保留前项）；`bash Tests/run-tests.sh` 183 通过（94 + 52 + 12 + 25）。
- 待验证：归档产物中「参数列表」是否为 String 数组、编辑器是否为逐项行/「＋」、单参数与多参数实际执行；真机 UI 仍未验证。

## 交付记录（2026-11-30 17:05，方案 A）

- 交付目录：`~/Library/Mobile Documents/com~apple~CloudDocs/LC-SS-shortcuts/2026-11-30_17-05-26_run-array-param/`，含 `LiveContainer.ipa`、`LiveContainer+SideStore.ipa`、`SHA256SUMS.txt`。
- SHA256：`4f70fa69d33e360fb3175ac0561169841ae9c5a87e0a41b82aeb173989246235  LiveContainer.ipa`；`c278e9bd8b64ca69ad74ab79fd6032e02d33bbc6b4a258c4d0b668fc1f7110f7  LiveContainer+SideStore.ipa`。
- 校验：两个 IPA `codesign --verify --deep --strict` 通过；Mach-O 11/15 与预期一致；`__TEXT,__text` 未变；元数据确认「Guest App 快捷指令」的「参数列表」为可选 String 数组（member typeIdentifier 0），Merge 仍为 String 数组；SideStore 变体含 widget、ALTAppGroups、URL scheme。
- `LCVersionInfo`：`Release (feat/dynamic-shortcut-bridge/0fbcaee+working-tree, 2026-11-30_17-05-26)`。
- 取代 16:37 交付；旧目录仍保留。真机 UI（参数列表逐行「＋」、选变量、执行）仍未验证。

## 参数列表校验修复（2026-11-30 17:15）

- 问题：`mergeOptionalText` 只解析合并、不校验字段归属；跨 App/动作的参数键会被静默忽略、同名键会被后项覆盖，类型错误还会被 runner 强转。同一变量重复两行则只是同一个词典合并两次，另一个字段静默缺失。
- `GuestShortcutArguments.mergeForAction(_:fields:)` 取代 `mergeOptionalText`：逐项 trim/去前导 BOM、解析 JSON、检查键是否属于当前动作、按字段 coerce；未知键报「参数列表的第 N 项包含不属于当前快捷指令的参数：<键>。请检查是否选错了应用或快捷指令。」；空项、非法 JSON、类型错误均带行号；跨项重复键报「第 N 项与第 M 项都设置了「<标签>」，同一个参数只放一项。」
- `RunGuestActionIntent.perform` 改用 `mergeForAction`；描述改为「每项设置一个字段，同一个字段只放一项」并明确「一个动作只对应一个应用的一个快捷指令；多个应用请分别添加动作」；删除误导的「顺序即参数顺序」。
- 测试：新增 `testMergeForActionValidation`（nil/空、逐项 coerce、跨动作未知键、跨项重复键、非法 JSON、空项、类型错误）；`bash Tests/run-tests.sh` 188 通过（99 + 52 + 12 + 25）。

## 交付记录（2026-11-30 17:16，参数列表校验）

- 交付目录：`~/Library/Mobile Documents/com~apple~CloudDocs/LC-SS-shortcuts/2026-11-30_17-16-29_run-param-validation/`，含 `LiveContainer.ipa`、`LiveContainer+SideStore.ipa`、`SHA256SUMS.txt`。
- SHA256：`17b393515e841258f270cfbe3300015690e28b51a85b1ee3cafe4cd5d30b4457  LiveContainer.ipa`；`d8feb9db3e3fe065aca733fbc9a356e9f37ba49c61f09d36cc1f38db3a6623bd  LiveContainer+SideStore.ipa`；`shasum -a 256 -c` 通过。
- 校验：两个 IPA `codesign --verify --deep --strict` 通过；Mach-O 11/15 与预期一致；`__TEXT,__text` 与签名前一致；元数据确认「参数列表」仍为可选 String 数组（member typeIdentifier 0）、Merge 仍为 String 数组；SideStore 变体含 widget/ALTAppGroups/URL scheme；`LCVersionInfo` 为 `Release (feat/dynamic-shortcut-bridge/0fbcaee+working-tree, 2026-11-30_17-16-29)`。
- 取代 17:05 交付；旧目录仍保留。真机验证待做：参数列表逐行「＋」与变量选择、跨动作字段报错、重复键报错、iOS 26.2.1 数组清空反馈。

## 日期/列表/文件/实体参数支持（2026-11-30 17:44）

- 目标：让「Guest App 快捷指令」除文本/整数/数字/布尔/选项外，也能传递日期、列表、文件、实体四类参数；补上运行时桥接与回归。
- 目录解析（`GuestShortcutCatalog.resolveKind`）：`valueType.entity.wrapper.typeName` → `.entity`；`valueType.array.wrapper.memberValueType` → `.array(member:)`，成员不可编辑时标记 unavailable（「列表中的项目需要在应用内填写…」）；`intents` typeIdentifier 12 → `.file`；`primitive.typeIdentifier 8` → `.date`。`Kind` 改为 indirect enum 并新增四个分支，`isEditable` = 非 unavailable；`RuntimeValueSpec` 新增 `file`/`array(element:)`/`entity(typeName:)`，`bridgeDescriptor` 同步输出。
- 文本归一（`GuestShortcutArguments.coerce(_:kind:label:)`）：`.date` 接受 Date、epoch 秒、RFC3339 文本，输出带毫秒 UTC 文本；`.array` 接受 `[Any]` 或 JSON 列表文本，逐项 coerce，错误带「第 N 项」；`.file` 接受 base64 文本、`data:...;base64,...` 或 `{base64,filename,typeIdentifier}`，输出同构词典（默认 `input.bin`/`public.data`）；`.entity` 接受文本或数字，输出字符串 id。
- 日期解析坑：`ISO8601DateFormatter` 无法解析「带毫秒 + 数字偏移」（如 `2026-11-30T17:00:00.500+08:00`）。`GuestShortcutArguments.parseISO8601` 与 `ShortcutBridgeRunner.parseBridgeDate` 均改为优先 `try? Date(text, strategy: .iso8601)`，保留原 formatter / epoch 兜底。
- 运行时桥接（`TweakLoader/ShortcutBridgeRunner.swift`）：`convertValue` 支持 Date、IntentFile、`[T]`（逐项递归，新增 `BridgeArrayType` 协议）、AppEntity（`defaultQuery` + `EntityStringQuery.entities(matching:)` 优先，再 `entities(for:)`）；`populateParameter`/`convertValue` 改 async；新增 `parseBridgeDate`、`makeBridgeIntentFile`、`resolveBridgeEntity(Query)`、`queryBridgeStringEntities`。
- 运行时坑：`guard let converted = await convertValue(...) as? P.Value` 对 Optional 目标类型会把 nil 转换当成成功赋值，吞掉错误（无效日期被静默置 nil）。改为先解包 Any 再 cast，失败抛「参数「<key>」无法转换为目标类型 …」。
- 追问（`GuestShortcutPromptHelper`）：新增「日期」槽位；每次 `requestValue` 前清空同类共享槽位；`.url`/`.array`/`.entity` 走文本槽 + coerce；`.file` 提示在「参数列表」里填 Base64。
- 测试：`Tests/GuestShortcutTests.swift` 夹具加 when(日期)/tags([文本])/matrix([不可编辑])/doc(文件)/owner(实体)，新增 `testDateArrayFileAndEntityCoercion`（epoch/偏移/毫秒/无效文本/数组逐项失败/文件 base64 与 data URL/实体 id/合并）；`Tests/ShortcutBridgeRuntimeTests.swift` 的 `execute` 加 `parameters` 形参，新增 RuntimeDate/Array/File 三个 echo intent 与断言。`bash Tests/run-tests.sh` 231 通过（132 + 62 + 12 + 25）。
- 未覆盖：真机验证日期/文件/实体在快捷指令编辑器中的表现；iOS 26.2.1 数组清空（FB21808619）仍待反馈。

## 交付记录（2026-11-30 17:44，日期/列表/文件/实体参数）

- 交付目录：`~/Library/Mobile Documents/com~apple~CloudDocs/LC-SS-shortcuts/2026-11-30_17-43-47_run-typed-param-support/`，含 `LiveContainer.ipa`、`LiveContainer+SideStore.ipa`、`SHA256SUMS.txt`。
- SHA256：`b36dff18fd80165d22e17710891f25bebf00c3b4d2b3de2b57ac5160280e52d7  LiveContainer.ipa`；`ccc6304261b94ea64cc1a0f66eaa57abfb75dbdfbe0c7d01452595c3ab03025c  LiveContainer+SideStore.ipa`；`shasum -a 256 -c` 通过。
- 校验：两个 IPA `codesign --verify --deep --strict` 通过；Mach-O 11/15 与预期一致；`__TEXT,__text` 与签名前逐二进制一致；entitlements 无未展开 `$()`、keychain 组 128 个；元数据确认「Guest App 快捷指令」标题与「日期（primitive 8）/参数列表（String 数组）/应用与快捷指令（实体）」、Merge 输入仍为 String 数组；SideStore 变体含 widget、SideStoreApp/OpenSSL/SideStoreSupport、ALTAppGroups、第三 URL scheme、`Open SideStore` 开关、`16SideStoreSupport…` 元数据修正。
- `LCVersionInfo`：`Release (feat/dynamic-shortcut-bridge/0fbcaee+working-tree, 2026-11-30_17-43-47)`。
- 取代 17:16 交付；旧目录仍保留。真机验证待做：日期选择器、文件参数（只能走 Base64）、实体按名称/编号解析。

## 上游合并代价收缩（2026-11-30 20:30）

- 目标：保留快捷指令全部功能，把修改上游文件的数量和行数压到最小；快捷指令不依赖多任务窗口。
- 回退（恢复上游原文）：`MultitaskSupport/AppSceneViewController.h/.m`、`DecoratedAppSceneViewController.h/.m`、`MultitaskAppWindow.swift`、`LiveContainerSwiftUI/App/AppDelegate.swift`、`LiveContainerSwiftUI/Utilities/LCUtils.m`。副作用：多任务不再支持指定副本启动，但 4 参选择子恢复原签名，第三方 hook ABI 不再被破坏。
- 拆分：把 scope 感知启动器从 `LaunchAppExtension/LaunchAppIntent.swift` 移到新文件 `LaunchAppExtension/GuestAppLauncher.swift`（含 `GuestShortcutLaunchError`）；上游 intent 文件恢复原文，不再冲突。`GuestShortcutBridge` 仍调用 `GuestAppLauncher.launch(url:)`。
- 补丁面从 12 个上游文件、约 250 行降到 10 个、约 200 行，且最大的 183 行冲突源（LaunchAppIntent）消失。
- 新增守卫脚本：
  - `scripts/verify.sh`：231 项宿主测试 + `LaunchAppExtension`/`LiveContainer` 两个 scheme 的 iOS Debug 构建。
  - `scripts/check-upstream.sh`：拉取 upstream、报告 ahead/behind、当前补丁面、`git merge-tree` 冲突预演（有冲突退出 1）。
- 新增文档 `docs/UPSTREAM-MERGE.md`：原则、10 个文件改动说明、同步流程、冲突约定、发布校验清单。
- 验证：`scripts/verify.sh` 全绿；`scripts/check-upstream.sh` 显示 upstream 基点为 `f7965ef…`、无冲突。
- 未做：重新打包 IPA（宿主/扩展逻辑改动，需新一轮 Release 归档与签名验证）；真机 smoke。

## 三维代码审查与「合并参数」动作移除（2026-11-30 20:47）

- 审查方式：三个只读子审查，分别覆盖「正确性/边界」「安全/失败处理」「可维护性/上游合并成本」，均对照 `main` 基线阅读 diff。
- 处理结论：
  - 移除 `MergeGuestArgumentsIntent`（「Guest App 合并参数」）。Run 动作的「参数列表」已原生逐项合并，合并动作冗余；删除其文件、`Tests/run-tests.sh` 源列表、相关 3 个测试函数，以及仅供它使用的 `mergeData`/`mergeText` 与 22 项断言。`SetGuestArgumentIntent` 描述不再引用它。
  - 修复 P1：勾选“缺少必填项时询问”后，日期槽返回原生 `Date`，`JSONSerialization` 遇到 `Date` 会抛 ObjC 异常（`try` 捕不到，扩展进程终止）。`GuestShortcutPromptHelper` 现在对日期返回值统一 `coerce` 成 ISO 8601 文本。
  - 修复路径校验：`LCShortcutBridgeAppURLs` 的 folder 校验改为无条件（原先 scope 为 nil 时跳过，`bundle-name=../..` 可穿出 `Applications/`）；`GuestAppLauncher` 要求 `bundle-name`/`container-folder-name` 是单一路径组件；`LCBootstrap` 在把 container 名拼进 `Data/Application/` 前拒绝 `..`、`.` 与嵌套路径。
  - 防御性修复：窄整型（Int8/16/32）注入改范围检查，避免 `NSNumber.int8Value` 静默截断；AppIntents 实际不允许声明这些参数类型，故无可触发路径。
  - 文档修正：回退文件数按 7 个表述；`check-upstream.sh` 首次运行会添加 `upstream` 远端的副作用写明。
- 验证：`Tests/run-tests.sh` 106+62+12+28 = 208 项全过；`scripts/verify.sh` 两 scheme 构建通过；Release appex 元数据只剩 `RunGuestActionIntent`、`SetGuestArgumentIntent`、上游 `LaunchAppIntent`。
- 记录未修项（后续加固）：桥接请求/响应无 HMAC 互信（共享 app group 内可被同组 guest 篡改，架构级）；`open-url` 未限制 scheme；base64/响应体无大小上限；日志与快照明文记录参数值；`bundlePath` 仅前缀校验；实体多结果取第一个；书签解析失败不回退第二个候选。

## 审查后加固（2026-11-30 20:48）

- 日期数值：`GuestShortcutArguments` 与 `ShortcutBridgeRunner` 新增 `normalizedUNIXSeconds`（|v| ≥ 100_000_000_000 视为毫秒），修复 epoch 毫秒被当秒。
- 参数与响应上限：新增 32MB 常量；请求 JSON、单个文件参数、响应体、二进制输出均受限；响应声明 `kind=file` 但缺 `.bin` 时显式失败（不再静默成功）。
- 日志脱敏：`GuestShortcutArguments.redactedParameters/redactedSummary` + `describeValue`；扩展快照、请求日志、guest 输出摘要只记类型/长度（`string(n)`、`text(N chars)`、`url(scheme)`），不再落明文参数与结果。
- 输入校验：数组里的 `null` 显式报「第 N 项为空」；文件名取 `lastPathComponent`；`open-url` 限制 16KB 且拒绝 `file/javascript/data/vbscript/about`；`bundlePath` 标准化后必须位于主 bundle 内，否则回「动作所在位置无效。」。
- 资源防护：请求目录最多扫描 64 个文件；超限请求文件直接忽略；`writeBinary` 原子写 + 失败时写 failure envelope；实体查询只在恰好 1 条结果时接受，多结果视为无法解析。
- 书签回退：`GuestShortcutBackgroundRunner`、`GuestShortcutLogger` 依次尝试 `LCShortcutLogDocBookmark`、`LCLaunchExtensionPrivateDocBookmark`，坏书签不再遮蔽第二个。
- 其它：`SetGuestArgumentIntent` 写入 trim 后的文本，日志只记 key/类型；`finalize` 默认值解析失败时 `NSLog` 记录 key（不含值）。
- 测试：新增毫秒时间戳、数组 `null`、「日志不含明文」、响应缺二进制四条断言；`Tests/run-tests.sh` 113 + 62 + 12 + 28 = 215 全过；`scripts/verify.sh` 两 scheme 构建通过。
- 未修（架构级）：请求/响应 HMAC 互信需要跨进程共享 secret，而同一 app group 内任何 guest 都可读落盘 secret，后台扫描路径也拿不到启动 URL 里的 nonce；需 keychain access group 或协议重设计。

## 交付记录（2026-11-30 20:51，审查加固版）

- 基于 `247fefe` 的干净工作树重新归档；`LCVersionInfo` = `Release (feat/dynamic-shortcut-bridge/247fefe, 2026-11-30_20-51-19)`。
- 交付目录：`~/Library/Mobile Documents/com~apple~CloudDocs/LC-SS-shortcuts/2026-11-30_20-51-19_run-security-hardening/`，含 `LiveContainer.ipa`、`LiveContainer+SideStore.ipa`、`SHA256SUMS.txt`。
- SHA256：`cf25f91759967ab8d7a263884f429fd38d99ee38045642bd485ff3aeeae0944b  LiveContainer.ipa`；`fbdc88f654c5e70bd3f87f74489cecc44bd2b36bc104452b8a788529973c729e  LiveContainer+SideStore.ipa`；`shasum -a 256 -c` 通过。
- 校验：`scripts/verify.sh` 全绿（215 项测试 + 两 scheme 构建）；两个 IPA `codesign --verify --deep --strict` 通过；Mach-O 11/15；`__TEXT,__text` 签名前后一致；entitlements 无未展开变量、keychain 组 128；SideStore 变体内容与元数据 fixup 通过；快捷指令元数据只剩 `RunGuestActionIntent`（日期/参数列表/实体）、`SetGuestArgumentIntent` 与上游 `LaunchAppIntent`，合并动作已不存在。
- 仍未做：真机运行验证（设备离线、本机无签名身份）；请求/响应 HMAC 互信（架构级，见上一节）。

## Guest 小组件（2026-11-30 21:35）

- 需求：系统「小组件」里直接看到 Guest 列表并点击启动，减少快捷指令的录入成本。
- 架构：新增 `GuestWidget` WidgetKit 扩展（静态快照，非配置型）；宿主把可见 Guest 列表写入 app group 的 `LiveContainer/GuestWidgetApps.json`，小组件读取后渲染 small/medium/large 三档，点击用 `LINK` 打开 `livecontainer://livecontainer-launch?bundle-name=…&bundle-scope=…&container-folder-name=…`。
- 新增文件：`GuestWidget/GuestWidget.swift`、`GuestWidget/Info.plist`、`GuestWidget/GuestWidget.entitlements`、`xcconfigs/GuestWidget.xcconfig`、`LiveContainerSwiftUI/Utilities/GuestWidgetSync.swift`。
- 上游文件改动：`LiveContainerSwiftUI/Views/AppList/LCAppListView.swift` 增加 4 行（`onAppear` 与 `.onChange(of: sharedModel.apps)` 调用 `GuestWidgetSync.update`）；`LiveContainer.xcodeproj/project.pbxproj` 新增 GuestWidget target（同步文件夹 + 嵌入 `Embed Foundation Extensions`，UUID 前缀 `AA00000000000000000000xx`，约 143 行），工程文件不再保持“零改动”。
- 快照契约：`{"apps":[{"folder","name","scope","container"}]}`；`scope` 为 `private/shared`；`container` 可空；只导出可见 app（隐藏 app 不写入）。
- 构建/打包：`xcodebuild -scheme GuestWidget`、`-scheme LiveContainer` 均成功；打包脚本增加 `GuestWidget.appex` 的 entitlements 展开与签名分支，Mach-O 期望数改为 base 12 / SideStore 16；校验脚本增加 appex 元数据断言（`com.kdt.livecontainer.GuestWidget` + `com.apple.widgetkit-extension`）。
- 已知限制：小组件内容在宿主打开/列表变化时刷新（`WidgetCenter.reloadAllTimelines`），系统仍可能按自己的节奏延迟；app group 未授权时静默不显示。

## 交付记录（2026-11-30 21:34，Guest 小组件版）

- 基于 `270a2c1` 的干净工作树归档；`LCVersionInfo` = `Release (feat/dynamic-shortcut-bridge/270a2c1, 2026-11-30_21-34-19)`。
- 交付目录：`~/Library/Mobile Documents/com~apple~CloudDocs/LC-SS-shortcuts/2026-11-30_21-34-19_run-guest-widget/`，含 `LiveContainer.ipa`、`LiveContainer+SideStore.ipa`、`SHA256SUMS.txt`。
- SHA256：`65a365bfd828804da7e22828dc72becd557c0460a117c771486bff7c917caa9e  LiveContainer.ipa`；`b491aed98bc0195269af1955377d2846619e962fa92f1ed2d54246dc70ca92e6  LiveContainer+SideStore.ipa`；`shasum -a 256 -c` 通过。
- 校验：`Tests/run-tests.sh` 113+62+12+28 = 215 全过；两个 IPA `codesign --verify --deep --strict` 通过；Mach-O base 12 / SideStore 16；`__TEXT,__text` 签名前后一致；entitlements 无未展开变量；`GuestWidget.appex` 元数据 `com.kdt.livecontainer.GuestWidget` + `com.apple.widgetkit-extension`；快捷指令元数据仍只有三个动作。
- 已推送 `e79d958..270a2c1`。

## Guest 小组件：正在播放镜像（2026-11-30 22:45）

- 需求：用户希望小组件像 Spotify 自己的小组件那样显示并控制正在播放的内容。系统无法原样托管 Guest App 的 widget 扩展（扩展须在安装期由系统注册，且小组件进程与 Guest 数据/钥匙串隔离），因此改为「媒体镜像」：LC 自己的小组件显示并控制当前 Guest 的播放。
- 实现：
  - `LiveContainerSwiftUI/Utilities/NowPlayingMonitor.swift`：宿主每 2 秒轮询 `MPNowPlayingInfoCenter`（Guest 与宿主同进程），变化时把曲目/歌手/专辑/时长/进度/速率与封面 JPEG 写入 app group 的 `LiveContainer/NowPlaying.json`、`NowPlayingArtwork.jpg`，并 `WidgetCenter.reloadAllTimelines()`。
  - `GuestWidget/PlaybackIntents.swift`：`AudioPlaybackIntent`（iOS 16+），同时编译进宿主与 widget target；用 `dlopen` 调私有 `MRMediaRemoteSendCommand`（toggle=2、next=4、previous=5）。编译进主 app 才能让按钮在宿主进程执行。
  - `GuestWidget/GuestWidget.swift`：新增 now playing 模型与文件读取；small 为封面+标题+暂停键，medium/large 为封面卡片+控制；iOS 17+ 才显示 `Button(intent:)`，以下只显示信息；app group 读取增加 Debug 后缀候选（`group…SideStore.AAAAA11111`）。
  - `LiveContainerSwiftUI/Views/AppList/LCAppListView.swift`：`onAppear` 调用 `NowPlayingMonitor.shared.start()`。
  - `LiveContainer.xcodeproj/project.pbxproj`：`GuestWidget/PlaybackIntents.swift` 加入宿主 Sources（`AA…0E/0F`）。
- 验证：`xcodebuild -scheme GuestWidget` 与 `-scheme LiveContainer`（Debug，generic iOS）均 `BUILD SUCCEEDED`；宿主 `Metadata.appintents` 含 `LiveContainer.GuestWidgetTogglePlaybackIntent`（`openAppWhenRun=false`、AudioStarting 协议），widget appex 元数据含 Toggle/Next/Previous 三个意图。
- 限制：私有 MediaRemote 不可上架；真机未验证（设备离线、本机无签名身份）；封面与进度只在宿主进程存活时更新；未重新打包 IPA。

## Guest 小组件：可配置「运行 Guest 动作」（2026-11-30 23:30）

- 需求演化：用户确认系统无法原样托管 Guest 的 widget/Live Activity，只接受「选择 Guest App + 动作 + 参数 → 运行」这种 Scriptable 式配置。新增 iOS 17+ 的 `AppIntentConfiguration` 小组件。
- 数据面：
  - 新增 `LiveContainerSwiftUI/Utilities/GuestWidgetCatalog.swift`：扩展 `GuestShortcutCatalog.swift` 的宿主侧副本（纯 Foundation），用于解析每个 Guest 的 `Metadata.appintents`。
  - `GuestWidgetSync` 快照升级：每个 app 增加 `bundleIdentifier` 与 `actions`（intent 标识、bundlePath、mangled/fully-qualified type name、openAppWhenRun、hasDeclaredOutput、字段 id/label/是否必填/类型）。
- 配置面：`GuestWidget/GuestWidget.swift` 增加 `GuestWidgetRunIntent`（`AppEntity` + `EntityQuery` 动态选项：应用/动作/参数 JSON）、`GuestWidgetRunProvider`、`GuestWidgetRunView`；动作 id 以 `appID/` 前缀校验是否属于所选应用；点击 `Link` 指向 `livecontainer://widget-run?app=…&action=…&params=<base64>`。
- 执行面：新增 `LiveContainerSwiftUI/Utilities/GuestWidgetRunner.swift`：校验快照中的 app/action/container、计算 Guest 容器路径（private 用 `Documents/Data/Application/<uuid>`，shared 用 app group 的同级路径）、写 `LiveContainer/ShortcutBridge/requests/<uuid>.json`（`requiresForeground=true`，参数为空时用空字典），返回带 `open-url=livecontainer-shortcut://execute?requestId=…` 的启动 URL。`LCTabView.dispatchURL` 识别 `widget-run` 后把该 URL 塞进 `sharedModel.deepLink`，沿既有启动链路拉起 Guest，由 TweakLoader 执行。
- 验证：`GuestWidget` 与 `LiveContainer` Debug 构建均 `BUILD SUCCEEDED`；`scripts/verify.sh` all green（215 项测试 + 两 scheme）；widget 元数据含 `GuestWidgetRunIntent`、`GuestWidgetAppEntity`/`GuestWidgetActionEntity` 与两个 query，`isDiscoverable=false` 不进入快捷指令动作列表。
- 限制：配置表单只能选应用/动作/参数 JSON，没有逐字段动态表单；真机未验证；宿主侧目录解析是扩展 catalog 的复制，升级上游时两处需同步。
