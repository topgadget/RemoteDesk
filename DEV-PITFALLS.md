# 开发与发布踩坑清单（HDMP 定制版）

写给以后在这个仓库加功能的人。**每一条都是实际卡住过、且从代码上看不出来的东西。**
背景见 `REBRAND.md`（改造记录）与 `deploy/README.md`（部署手册）。

最近一次大改：2026-12-27 ~ 2026-12-31（标签页拖出成独立窗口、会话窗口内新建连接、
Windows 重装后离线、macOS 录屏权限、1.5.6 / 1.5.7 两次发布）。

---

## 一、桌面端是「每个窗口一个 Flutter engine」——数据不在本地

RustDesk 桌面端每个窗口是**独立的 Flutter engine / isolate**（`desktop_multi_window`）。
主窗口有的东西，**子窗口里没有**。这一条最容易把人卡半天：

| 东西 | 只有主窗口有 | 子窗口里的表现 | 正确做法 |
|---|---|---|---|
| `screen_retriever` 插件 | 是（它的 channel 是**静态变量**，后注册的窗口会顶掉前一个） | `MissingPluginException(No implementation found for method getCursorScreenPoint ...)` | 子窗口用 `DesktopMultiWindow.invokeMethod(kMainWindowId, kWindowEventGetCursorPos, ...)` 向主窗口要（主窗口的 handler 返回光标坐标） |
| peer 模型（recent / favorite / lan / ab / group） | 是（`gFFI.recentPeersModel` 等） | **空列表**（不是 null，是空的） | 同上，`kWindowEventGetPeers` 让主窗口把列表发过来 |

> 判断口诀：**「这个数据/插件在会话窗口里拿不到」→ 先问主窗口要。**
> 参考实现：`flutter/lib/desktop/pages/desktop_home_page.dart` 里
> `kWindowEventGetCursorPos` / `kWindowEventGetPeers` 两个分支。

## 二、tab 栏里的拖拽：手势竞技场 + 坐标系，两个坑

tab 栏是**可横向滚动的 ListView**：

1. **手势竞技场**：ListView 的横向拖动识别器（slop 18px）比 tab 上的 pan 识别器
   （slop 36px）先接受 → **tab 的 `onPanStart` 永远不触发**。
   → 要用 `Listener` 拿**原始指针事件**（不参与竞技场，一定收得到）；
   同时保留 upstream 那个空的 `onPanStart: (e) {}`，
   维持「拖 tab 时列表不滚动、窗口不跟着动」的上游行为。
2. **坐标系**：`PointerEvent.position` 是**相对控件**的（相对 tab 栏），
   不是相对窗口的 → 窗口原点会算错，「光标是否离开窗口」永远不成立。
   → 用 `GlobalKey` 拿到 RenderBox 再 `localToGlobal()` 换算成窗口坐标。

参考实现：`flutter/lib/utils/tab_detach.dart` 的 `DetachableTab`。

## 三、Dart 字符串插值的坑

```dart
'$windowId(),$key'        // ❌ 插的是「函数本身」→ "Closure: () => int from Function 'windowId':.()"
'${windowId()},$key'      // ✅ 插的是调用结果
```

> 这种错误**编译期不报错**，只在运行时日志里出现（`FormatException: Invalid radix-10 number`），
> 而且如果外面包了 `try/catch` 就完全静默。
> 对策：**凡是拼进消息的字段，都用一个小函数生成，并给它写单测钉住格式**
> （`flutter/test/tab_detach_widget_test.dart` 里就有这条用例）。

## 四、单测的盲区（这次三个 bug 全漏了）

只测**纯函数**（`shouldDetachTab`、`filterPeersByText` 这类）**测不出**：
- 窗口之间怎么拿数据（上面第一条）；
- 手势竞技场；
- 消息字符串的插值格式。

→ 补 **widget 测试**：用假的插件通道（`setMockMethodCallHandler`）+ 真实指针事件
（`tester.startGesture` / `moveBy`）驱动整条链路。
参考：`flutter/test/tab_detach_widget_test.dart`、`flutter/test/new_connection_dialog_test.dart`。

---

## 五、Windows：MSI 的自定义动作与配置项

- MSI 的 `Property` 可以来自 custom action（读取 `RemoteDesk2.toml` 之类）。
  我们的教训：`stop-service` 这个**运行时标记**被 MSI 读进去当成了「服务已装」的判断依据，
  于是**安装器干脆不创建服务** → 客户端既不注册 hbbs 也不发心跳 → 对端只看到「离线」。
  → **安装器不要用配置里的运行时标记决定装不装服务**；服务状态以 SCM 为准。
- MSI 序列里 `TryStopDeleteService`（删旧服务）排在 `CreateStartService`（建新服务）**之前**，
  改顺序前先 `msiexec /i <msi> /l*v log` 看真实动作顺序。
- 本机（开发机）**不是管理员**，`msiexec /i` 装不了 → 装完验证要请用户配合。

## 六、macOS：ad-hoc 签名会让 TCC 授权每次构建都失效

- 我们的 dmg 是 **`codesign --force --deep --sign -` 的 ad-hoc 签名**（没有开发者 TeamID）。
- macOS 的 TCC（屏幕录制 / 辅助功能）授权是**按二进制的 code signature** 记的
  → **换一次包签名就失效**，系统设置里可能还显示「开着的」，实际不生效。
- 升级后要让客户重新授权；必要时
  `tccutil reset ScreenCapture cn.hdmp.remotedesk` /
  `tccutil reset Accessibility cn.hdmp.remotedesk` 后重新允许，
  并**完全退出 app 再打开**（权限在进程启动时读缓存）。
- 根治：开发者证书（TeamID 不变）或**固定的自签证书**，授权就能跨版本保留。
- 客户端侧也要兜底：采集失败时主动 `CGRequestScreenCaptureAccess()` 弹一次框
  （`src/server/video_service.rs` 的 `request_screen_recording_permission`）。

## 七、macOS：采集失败的两个已知坑

- macOS 15 把 `CGDisplayStream` 标为 **obsoleted**（内部转 ScreenCaptureKit）：
  - 上游 #16402：建流成功但**全黑**；
  - 上游 #15364：macOS **26** 才查「responsible process」（launchd 拉起的进程没有录屏权限）——
    我们客户机是 15.8，**这条不适用**；
  - Apple 论坛有 `CGDisplayStreamCreate` 在 macOS 15 返回 nil 的报告。
- 采集尺寸：`Display::width()` = 逻辑分辨率 × scale。16" 2019 默认 HiDPI 是 1792x1120
  → 请求 **3584x2240**，超过面板原生的 3072x1920 → **可能**被 WindowServer 拒绝
  （这是假设，未在真机上证实）。1.5.7 加了「失败后退回逻辑分辨率再试一次」的兜底。

> 采集失败时**先看日志里的这三行**（1.5.7 起才有）：
> `CGDisplayStreamCreateWithDispatchQueue returned null ...` /
> `CGDisplayStreamStart failed ...: <CGError>` /
> `the screen recording permission is not granted`。

## 八、本机构建与打包

- `build.py` 最后一步是 `os.rename` 到 `remotedesk-<ver>-install.exe`，
  **目标已存在会失败**（Windows 不覆盖）→ 先把旧的挪走。
- `res/msi/preprocess.py` **必须带 `--app-name RemoteDesk`**（默认 RustDesk 找不到
  `RustDesk.exe` 会直接退出），还要带 `-v <版本>`。
- `build-msi.ps1` 结尾会 `git checkout -- res/msi` → **会把没提交的 msi 改动丢掉**，
  改 msi 源码要先提交。
- **本机没有 macOS 编译链**：`cargo check --target x86_64-apple-darwin` 会在 `ring`
  上失败（C 编译器缺失）→ **macOS 专属代码只能靠 CI 验证**，改完先跑一遍 CI 再发。
- `libs/hbb_common` 是 submodule（改它成本高）→ 客户端专属代码放 `libs/base`。
- Flutter 原生 bridge（`generated_bridge.dart` / `bridge_generated.rs`）是 **CI codegen 生成的**，
  本地不要跑 codegen（AGENTS.md 有说明）；新增 FFI 时 CI 会生成，
  但**本地 Windows 构建会缺这个函数** → 优先用现有的 Dart↔Rust 通道，不要新增 FFI。

## 九、CI

- `build-crossplatform.yml` 的 macOS aarch64 用 `runs-on: macos-26`，
  这个 runner 标签**反复排队超时被取消**（12-28、12-30 各发生，12-30 那天 re-run 了 5 次）。
  → 用 workflow 的 **「Re-run failed jobs」** 重跑，**不要为此改 workflow**（用户明确要求不动它）。
- macOS x86_64 那个 job 偶尔会 **runner 掉线**（"lost communication with the server"）→ 同样 re-run。
- 一个 job 大约 45~60 分钟。

## 十、发布流程（脚本都在 `C:\Users\YCS-11400\AppData\Local\Temp\opencode\`）

| 脚本 | 作用 |
|---|---|
| `build-full.ps1` | Windows 完整版（cargo → flutter → `build.py --portable --flutter`） |
| `build-msi.ps1` | MSI（本地 WiX，`preprocess.py` + MSBuild） |
| `build-host-only.ps1` | Windows 仅被控端版 |
| `fetch-artifacts.ps1` | 下载 CI 产物 |
| `deploy-157.sh` | 装 9 个产物 + 备份下线旧版本 + 校验 sha256 |
| `verify-downloads.sh` | 核对下载页上的 9 条与磁盘一致 |
| `msi-seq.ps1` | 读 MSI 的 InstallExecuteSequence（改条件前先看它） |
| `which-version.ps1` | 看本机装的是哪个版本 |

要点：

- 产物文件名带版本号 → **每次换版本，9 个直链全变**（下载页地址不变 ✓）。
- 旧版本的文件**必须备份后从下载目录移除**，否则页面会列 18 个。
- 下载页的「版本 x.y.z」是从文件名解析的 ✓，api-server 不用改。
- `hbbs` / `hbbr` / api 服务**发布过程中不要动**（发布前后各确认一次 pid 和 NRestarts）。

---

## 十一、待办 / 已知遗留

- **macOS 采集尺寸被拒**的假设还没在真机上证实（1.5.7 加了降级重试兜底）。
  在那台 16" mac（macOS 15.8）上装 1.5.7 验证一次；有画面就说明假设成立。
- macOS 15 的 `CGDisplayStream` obsoleted → 可能出现「有画面但全黑」，
  上游的兜底是 PR #16464（`CGWindowListCreateImage` 采集器 + 3 秒健康探测），
  我们**没搬**（要改 5 个文件、250 行，本机编不了，风险高）。
- MSI 的 Manufacturer 还是上游的 "Purslane Tech Pte. Ltd."。
- `hbb_common` 是 submodule，客户端专属代码应放 `libs/base`。
