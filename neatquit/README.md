# 智能退出

英文品牌名统一为 `Neat Quit`；Xcode scheme、工程路径与 Bundle ID 统一使用 `NeatQuit`。历史安装包文件名中的 `SmartClose` 仅用于兼容旧下载链接。

应用会根据 macOS 首选语言显示中文或英文界面：中文显示“智能退出”，英文显示“Neat Quit”。

> 从 1.3.5 及更早版本升级：Bundle ID 已由 `com.yinzhenyu.smartclose` 改为 `fun.bgm.neatquit`。自动更新不会跨 Bundle ID 迁移，请手动下载新版本覆盖安装一次。

一个 macOS 菜单栏 App：点击窗口左上角的红色关闭按钮时，如果这是该 App 最后一个标准窗口，就请求该 App 正常退出；否则保留原本的关闭窗口行为。即使被点击的窗口所属 App 当时不是前台 App，也按同样规则处理。规则列表支持两种互斥模式：排除模式下列表中的 App 始终只关闭窗口，仅包含模式下只有列表中的 App 会自动退出。内置默认例外名单覆盖聊天 / 协作、网盘与同步、输入法与键盘工具、菜单栏工具、代理与 VPN 等习惯常驻后台的常见应用，可按需增删。

## 构建与运行

运行需要 macOS 13+，构建需要 Xcode 26+。在本目录执行；如果“智能退出”已在运行，请先从菜单栏退出旧实例：

构建并生成可拖入“应用程序”的 DMG：

```sh
./package-dmg.sh
```

产物为 `build/智能退出.dmg`。脚本会在 DMG 暂存副本上尝试移除 `com.apple.quarantine`，不会修改构建目录中的 `.app`。下载后的 DMG 仍可能被浏览器或 macOS 标记隔离；若首次打开被拦截，可将 App 拖到“应用程序”后执行：

```sh
xattr -rd com.apple.quarantine "/Applications/智能退出.app"
```

该操作只适用于确认来源可信的未签名 App，也不会代替开发者签名或公证。

## GitHub Release

推送格式为 `v主版本.次版本.修订版本` 的标签（例如 `v1.2.2`）会自动在 GitHub Actions 的 macOS runner 上构建 DMG，并创建对应的 GitHub Release，附件名称为 `NeatQuit-v1.2.2.dmg`。应用版本取自标签（去掉 `v`），构建号取自 GitHub Actions 运行编号；生成 DMG 前会校验应用内的两个版本值，不一致则终止发布。重新运行同一标签的工作流会替换该 Release 中的 DMG 附件。

```sh
git tag v1.2.2
git push origin v1.2.2
```

本地不带参数打包时使用 Xcode 工程中的默认版本（`MARKETING_VERSION` 和 `CURRENT_PROJECT_VERSION`）。也可以指定发布标签和构建号：

```sh
./package-dmg.sh v1.2.2 6
```

打 tag 后 CI 会用 Developer ID 证书签名，并完成 Apple 公证（notarize + staple）：Release 里的 DMG 下载后**双击即可打开**，不需要再移除隔离属性（前提是仓库 Secrets 已按 [docs/ci-signing.md](../docs/ci-signing.md) 配好）。本地不设签名环境变量直接跑 `./package-dmg.sh` 时仍是 ad-hoc 签名，首次打开可能需要按上面的说明移除隔离属性。

```sh
xcodebuild -project NeatQuit.xcodeproj -scheme NeatQuit -configuration Release -derivedDataPath build build
open "build/Build/Products/Release/智能退出.app"
```

构建产物位于项目内的 `build/Build/Products/Release/智能退出.app`，`build/` 已被 Git 忽略。也可以在 Xcode 中打开 `NeatQuit.xcodeproj`，选择 `NeatQuit` scheme 运行。

### 调试运行

`debug-run.sh` 会构建 Debug 版、用 Developer ID 签名、退出正在运行的实例（Debug 版与正式版共用 Bundle ID 和偏好设置）、替换 `/Applications/智能退出.app`，再从“应用程序”启动：

```sh
./debug-run.sh           # 签名构建、安装到 /Applications 并启动
./debug-run.sh --pro     # 临时写入 license.legacyPro=1，跳过 Pro 门禁
./debug-run.sh --logs    # 启动后实时输出 os_log（Ctrl-C 停止）
./debug-run.sh --no-sign # 改用 ad-hoc 签名（会丢失辅助权限授权）
```

默认使用与正式版相同的 Developer ID Application 证书和 Team ID，签名要求（designated requirement）与正式版一致，TCC 通常会把测试版视为同一个 App，从而继承已有的辅助功能 / 输入监控授权。因为每次都覆盖 `/Applications` 中的版本，调试期间“应用程序”里运行的就是刚构建的 Debug 版，需要时用正式包重新安装即可恢复。

调试完成后可执行 `defaults delete fun.bgm.neatquit license.legacyPro` 恢复授权状态。

如需安装正式版，直接构建 Release 并复制到“应用程序”：

```sh
ditto "build/Build/Products/Release/智能退出.app" "/Applications/智能退出.app"
open "/Applications/智能退出.app"
```

首次运行后，在菜单栏点击“智能退出”，按提示到系统设置授予“辅助功能”权限。未授权时，“启用智能退出”和“⌘W 智能退出”会显示为灰色；点击会提示授权，不会更改开关状态。App 检测到授权后会自动重新启动并开启监听；如果系统未能启动新实例，当前实例会直接尝试开启监听。菜单中可以暂停、管理应用规则、将当前 App 加入规则、设置登录时启动，并通过“关于智能退出”查看版本、权限说明及项目仓库链接。

菜单栏中的“⌘W 智能退出”可单独开启，默认关闭。开启后快捷键仍先由目标 App 正常处理；只有原本聚焦的是最后一个标准窗口，且该 App 的窗口已关闭或从屏幕消失时，才请求它正常退出。这样也能处理 Discord 一类将窗口隐藏、但仍保留辅助功能窗口对象的 App。关闭浏览器普通标签页、保存对话框阻止关闭或窗口信息不可读取时不会额外退出。若系统要求输入监控权限，菜单会显示授权入口；键盘监听无法启动时，鼠标关闭按钮功能仍可继续工作。

## 定时退出应用

菜单中的「定时退出应用」用于在指定倒计时结束后主动退出某个 App，与「关窗即退」并列，但**不共用名单**：

- 目标是创建时显式指定的单个 App，只能从当前正在运行的普通应用中选择，倒计时从创建时刻开始。
- 不读取「应用规则」的排除列表、仅包含列表或模式：即使目标在例外列表里，到点也会退出；「仅包含」模式也不会限制可选目标。
- 到点只发起正常退出请求，不强制终止。目标 App 弹存盘对话框时会被标记为「未退出」，可在子菜单里手动重试。
- 超过计划时刻 5 分钟内会补跑；超过 5 分钟（包括睡眠跨过、应用重启后才恢复）直接丢弃并写一条日志，不会一次性退出多个 App。
- 「启用智能退出」是全局总开关：关闭时会先确认，确认后取消全部待执行定时任务；关闭期间无法创建新的定时任务。
- 倒计时只在菜单打开期间刷新，不新增常驻定时器。定时退出应用属于 Pro 功能。

## 磁盘弹出

菜单中的「磁盘弹出」是可移除磁盘的唯一入口：没有待执行规则时点击直接打开面板；有规则时展开待执行清单、「添加弹出规则…」与「全部取消」。它与定时退出应用之间用分隔线隔开，没有可弹出磁盘时整段消失。

面板集中管理该磁盘的所有弹出操作：

- 磁盘下拉与「立即弹出」：立即弹出不创建规则，失败时提示磁盘仍被占用。
- 触发方式二选一：**倒计时后弹出**（从创建时刻起算）或**闲置超时后弹出**（连续无读写达到阈值）。同一磁盘只保留一条规则，切换方式会覆盖原规则。
- 时长预设 5 / 15 / 30 / 60 / 120 分钟与自定义输入；闲置方式下它表示「连续多久没有读写」。
- 「当前规则」行显示该磁盘已有的方式与剩余时间，可直接取消。

行为边界：

- 目标单位是**物理磁盘**：一块 U 盘上即使有多个分区（例如 Ventoy 与 VTOYEFI），面板里也只出现一块。
- 显示名取主卷名（可浏览、非只读、容量最大的卷），回退到整盘媒体名。
- 弹出通过系统 `diskutil eject` 卸载并弹出整盘，处理 APFS 容器、多卷盘与磁盘映像。**不强制弹出**。
- 闲置判定读取整盘累计读写计数，只在存在闲置规则时采样；任何读写都会重新计时。
- 闲置失败先顺延（视为仍在使用），连续 3 次无读写的失败才标记「未弹出」；倒计时失败仍立即标记。
- 睡眠唤醒与应用重启都会重置闲置计时，不会在掀盖或重启瞬间弹盘。
- 无法读取活动计数的磁盘，面板中的闲置选项置灰，只能使用倒计时。
- 磁盘被拔出时规则自动消失；倒计时超过计划时刻 5 分钟丢弃，闲置规则没有过期窗口。
- 第一次为某块磁盘创建任务时，应用会先说明原因，再请求「可移除宗卷」访问授权；允许后到点才能无人值守弹出。取消说明或拒绝授权时都不会创建规则。
- 磁盘弹出属于 Pro 功能，同样受「启用智能退出」总开关控制。

应用包名称为 `智能退出.app`。应用程序图标使用 `NeatQuit/AppIcon.icon`，其中 `Assets/icon-default.png` 为默认外观，`Assets/icon-dark.png` 为深色外观；macOS 26+ 按系统图标外观设置选择。旧系统保留 `NeatQuit/Assets.xcassets/AppIcon.appiconset` 中的默认图标。菜单栏模板图标仍位于 `NeatQuit/Assets.xcassets`。不要运行旧版 `Assets/GenerateIcons.swift`，它会覆盖当前图标。

此工程没有启用 App Sandbox，因为沙盒应用无法通过 `NSRunningApplication.terminate()` 请求其他 App 退出。向普通用户分发时，需在 Xcode 配置开发者签名并对 App 进行公证。

## 行为边界

- 支持红色关闭按钮和可选的 `⌘W`，不处理应用菜单里的“退出”。
- 标题栏自绘、辅助功能里拿不到关闭按钮的 App（例如网易云音乐）：点击后复查窗口是否消失，消失就按关窗处理。
- 无法确定点击目标、窗口类型、标准窗口数量或辅助功能信息时，点击由目标 App 原样处理。
- 退出使用正常退出请求，目标 App 的未保存文档提示由目标 App 自己处理。
- 部分 App 的辅助功能元素不完整，可能保持系统默认的关闭窗口行为。

跨 Space 和全屏窗口的判定依据、诊断命令及后续稳定性改进顺序，见 [窗口退出判定计划](window-detection-plan.md)。

## 规则存储与升级

应用规则的排除 / 仅包含两套列表、规则模式、总开关与 `⌘W` 开关都保存在 `UserDefaults`，偏好域就是 Bundle ID `fun.bgm.neatquit`：

- 应用内更新（Sparkle）和覆盖安装都不改变 Bundle ID，所以规则、许可证与定时任务在升级后保持不变。
- 内置默认名单（当前 58 条：历史名单 + 常驻后台应用 + Messages / Terminal）只在三种情况下生效：全新安装播种、旧版自动播种列表的一次性升级、用户点击「重置为默认规则」并确认。升级不会改动用户编辑过的列表：只有当前列表恰好等于旧版自动播种的默认集合（23 或 25 条，说明用户从未改过）时，才会一次性换成当前默认名单并写入 `rules.defaultsRevision` 标记；用户自定义过的列表（包括空列表）逐字节保持不变。
- 1.3.5 及更早版本的 Bundle ID 是 `com.yinzhenyu.smartclose`，1.3.6 起改为 `fun.bgm.neatquit`，偏好域随之切换。当时没有跨域迁移，这批用户升级后看到的是内置默认列表，自定义规则、开关与旧版 Pro 都读不到。
- 现在启动时会做一次旧域迁移：当前域还没保存过规则，或保存的还是旧版首次启动自动播种的默认列表（不是用户手动编辑的）时，从 `com.yinzhenyu.smartclose` 域导入 `applicationRules`，并补齐 `applicationQuitRules`、`ruleMode`、`enabled`、`keyboardEnabled` 等当前域缺失的键。用户已编辑过的列表（包括空列表）不会被覆盖。
- 这批用户当年应保留旧版 Pro 授权：旧域有使用痕迹、且当前域没有 `license.key`、没有 `license.legacyPro` 时，补写 `license.legacyPro`；已有许可证或已恢复过的不覆盖。
- 迁移完成后写入 `rules.migratedFromLegacyDomain` 标记，只执行一次；迁移前的存储内容无法解码时不会搬运坏数据。
- 「应用规则」窗口提供「重置为默认规则」：排除模式恢复内置默认名单（58 条），仅包含（黑名单）模式清空为空列表；操作前会二次确认。这是用户主动应用内置默认名单的入口（另有全新安装播种与旧版默认列表的一次性升级）。
- 存储内容无法解码时（例如被外部工具写坏），原始数据会先备份到 `applicationRules.unreadable` / `applicationQuitRules.unreadable` 并记录系统日志，然后才回退默认列表；备份不会被自动删除。

## 应用名称显示

「应用规则」列表里的名字跟随系统语言，不直接用 `.app` 的文件名：

- 已安装的 App 读它自己的 `<语言>.lproj/InfoPlist.strings`，按「`CFBundleDisplayName` → `CFBundleName` → 主 `Info.plist` → 文件名」回退。所以中文系统上 `/Applications/NeteaseMusic.app` 显示为「网易云音乐」，而不是英文的 `NeteaseMusic`；系统语言切换成英文时再显示回 `NetEaseMusic`。
- 未安装的内置名单 App 用内置的中英文映射名，用户自建的规则仍显示原始 Bundle ID（按应用名匹配的旧规则保持原值）。

## CrossOver（Wine）应用

装了 CrossOver 的话，CrossOver 里的 Windows 程序也会纳入「关窗即退出」；没装时这段逻辑不会启动（不装通知观察者、不开定时器）。

- 可见窗口归 CrossOver 生成的原生宿主 App：`~/Applications/CrossOver/<bottle>/<程序>.app`，Bundle ID 形如 `com.codeweavers.CrossOverHelper.<bottle 指纹>.<程序指纹>`。wine 进程自己只有 500×500 的隐藏消息窗口，所以窗口统计按宿主进程做，并滤掉隐藏窗口、菜单栏条和淡出中的窗口。
- Wine 窗口的辅助功能树是空壳（`subrole` 是 `AXUnknown`、没有关闭按钮），点红点和 `⌘W` 都识别不到；这里改成轮询窗口「是否还存在」（不是「是否可见」）：连续三次采样（约 1.5 秒）窗口都不见了，才判定「最后一个窗口已关闭」。用存在性而不是可见性，是因为 Steam 的大屏模式、全屏到独立 Space 的窗口都不可见但确实还在，按可见性判会误杀。CrossOver 的宿主 App 常常在关窗约 1 秒后自己退出，赶在判定之前，所以宿主先消失、wine 进程还活着时也按关窗处理。
- 窗口列表里要排除 Wine 每个进程固定的 500×500 隐藏消息窗口、菜单栏条（高 30/39）和淡出中的窗口（alpha 0）；被最小化的窗口仍存在于列表中，因此最小化不会触发退出。
- 规则照常生效：黑白名单匹配的就是宿主 App（例如 Steam 的 Bundle ID / 名称），在「应用规则」里「添加 App」选中 `~/Applications/CrossOver/Steam/Steam.app` 即可；被列为例外的 CrossOver App 不会被自动退出。窗口里的 Windows 程序（`steam.exe`、`steamwebhelper.exe`）没有独立的 macOS 身份，只能随宿主一起被管理。
- 退出粒度是「这个 App」：只结束环境里 `CX_LAUNCHER_BUNDLE_NAME` 与 `CX_BOTTLE` 都相同的 wine 进程，不碰同一 bottle 里的其他程序，也不会误伤另一个 bottle 里的同名启动器。它们全部被 launchd 收养（ppid 都是 1），没有父子关系可用，所以按 CrossOver 自己写进环境的这两个标记分组。
- 被最小化到 Dock 的窗口（`AXMinimized`）和 `⌘H` 隐藏的 App 都不算关窗。
- `⌘W` 同样适用：CrossOver 的窗口没有 macOS 的关闭语义（Wine 把 `⌘` 映射成 `Ctrl`，行为取决于那个 Windows 程序），所以在 CrossOver App 里按 `⌘W` 会直接退出该 App；例外名单里的 App 照常不处理。
- wine 进程没有正常退出通道（`terminate()` 对宿主无效、`wineserver -k` 按 bottle 生效），实际是 SIGTERM 后超时 SIGKILL。

## 规则测试

在仓库根目录运行：

```sh
./scripts/test.sh
```

脚本会编译全部调度源文件并运行 `neatquit/build/Tests/neatquit-rules-test`。从 `neatquit/` 目录运行时用 `../scripts/test.sh`。

## 许可证与付费（1.4.0 起）

Neat Quit 采用「免费 + Pro 买断」：

- 免费版：红色关闭按钮智能退出、登录时启动、菜单栏开关
- Pro：⌘W 智能退出、应用规则（排除 / 仅包含模式）、定时退出应用、磁盘弹出
- 新用户首次启动获得 7 天全功能试用
- 1.3.6 及更早版本中用过 ⌘W、例外列表或主开关的用户，升级后自动保留 Pro

授权使用 Creem 的 License Key，客户端只访问 `https://bgm.fun/license-api/`，Creem API key 仅保存在服务端。服务端代码在 `bgm.fun` 仓库的 `license-api/`。

```sh
curl -s https://bgm.fun/license-api/health
```

本地联调可把 API 地址临时指向本地服务：

```sh
defaults write fun.bgm.neatquit license.apiBase http://127.0.0.1:3100
```

发版时版本号取自 tag，例如 `v1.4.0`；构建号由 CI 运行编号决定。
