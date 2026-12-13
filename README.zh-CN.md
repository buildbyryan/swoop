<p align="right"><a href="README.md">English</a></p>

<h1 align="center">Swoop</h1>

<p align="center"><strong>免费、开源的 Yoink 替代品，macOS 拖拽暂存架。</strong><br>
拖着文件往屏幕边缘走，Swoop 会滑出来接住它；切换到目标应用，再从架子上拖走。在全屏应用、多个桌面和一堆窗口之间搬文件，不用再按着鼠标满屏找目标。</p>

<p align="center">
  <img src="docs/media/swoop-loop-zh.gif" width="880" alt="拖着文件到屏幕边缘，Swoop 的架子滑出来接住它，换个应用再拖出去">
</p>

## 安装

**1. 下载 DMG**：到 [最新 Release](https://github.com/buildbyryan/swoop/releases/latest) 下载，打开后把 Swoop 拖进应用程序文件夹。第一次打开时 macOS 要你确认一次，见下面的 [首次打开](#首次打开)。

**2. 从源码构建**：见 [构建](#构建)。

系统要求：macOS 14 Sonoma 或更新。通用二进制，Apple 芯片和 Intel 都支持。

界面目前只有英文。

## 首次打开

第一次打开 Swoop 时，macOS 会提示无法验证这个应用，不让它打开。

- **为什么会弹警告。** Swoop 没有加入苹果的付费开发者计划，所以没有经过苹果公证，系统第一次打开时会拦一下。
- **代码全部公开。** 你可以自己看，也可以照 [构建](#构建) 一节从源码编译。
- **不联网。** Swoop 的沙盒里没有申请网络权限，系统不允许它连接任何地方。可以自己核对：`codesign -d --entitlements - /Applications/Swoop.app`。
- **核对下载的安装包。** 每个 Release 页面都写着 DMG 的 SHA-256，和 `shasum -a 256 ~/Downloads/Swoop-1.0.0.dmg` 的输出对一下。

照下面做一次就行：

1. 在应用程序文件夹里打开 Swoop，macOS 提示无法验证这个应用时点 **完成**。
2. 打开 **系统设置 → 隐私与安全性**（macOS 27 里这一项叫 **隐私与安全**），往下滚到 **安全性**。
3. 在关于 Swoop 的那行提示旁边点 **仍要打开**（有的 macOS 版本要先在那里点一下 **打开**）。这个按钮只在你尝试打开 Swoop 之后约一小时内出现；不见了的话，再打开一次 Swoop，然后回到这里。
4. 按提示输入登录密码，点 **好**。如果 macOS 再弹一次警告，点 **打开**。

只需要做这一次。Swoop 在菜单栏里，不在 Dock 上：打开以后到菜单栏里找它的图标。第一次打开时，架子还会带着一张欢迎卡滑出来。

或者在终端里跑一次：

```bash
xattr -dr com.apple.quarantine /Applications/Swoop.app
```

这条命令做的事：从网上下载的文件会被 macOS 打上一个“隔离”标记，Gatekeeper 靠它决定首次打开前要不要拦。命令把 Swoop 和它里面文件上的这个标记去掉，不改任何系统设置，只影响这一个应用。要是不放心下载来的二进制，可以自己从源码编译：发布用的 DMG 就是用这份源码跑 `scripts/release.sh` 打出来的，临时签名，没有任何额外步骤。

## 它能做什么

- **自己滑出来。** 拖着文件往屏幕右边缘走，架子就出来接你（想用下边缘：设置 → Shelf position）。三档灵敏度决定要拖多远才出现。不想它自动出现可以关掉，用 **⌥⌘S** 手动呼出。
- **不抢键盘焦点。** 架子滑出来时，你正在打字的窗口照样有焦点。拖着文件在架子上方停一下再松手，Swoop 会短暂变成当前应用，松手的同时就把焦点还回去。想用 ⌥⌘S 呼出架子后直接按空格预览，可以在设置里打开 **Take the keyboard when I summon the shelf**。
- **能拖的都收。** 文件和文件夹、一次多个、图片和选中的文字、网址、以及 file promise 类拖拽：从 Safari 或 Chrome 拖出的图、照片 App 里的照片、邮件 App 的附件。拖文件时架子会自己滑出来；拖文字和网址时，请拖到菜单栏图标上，或者先按 ⌥⌘S。
- **放下，再拖走。** 把卡片拖进目标位置，它就从架子上消失。先点一下卡片再拖，只拖走这一张；也可以 ⌘ 点选（或 ⇧ 点选）几张一起拖。改主意了，用 Recall Last Removed 找回来。
- **整架带走。** 架上有好几张卡片时，不点选直接拖其中一张，整架一起走。
- **想留的锁住。** 锁住的卡片拖出后仍然留在架上；页脚一键全锁。
- **空格预览。** 点一下卡片，按空格用 Quick Look 看，方向键在卡片间移动。
- **重启后还在。** 架子内容随启动恢复。已有的文件只存引用、不复制，往架子上拖不会多出一份；本来不是文件的内容（浏览器里的图和链接、照片、邮件附件、文字）会在 Swoop 自己的文件夹里存成一个文件。
- **菜单栏图标也能投放。** 从任何地方直接拖到菜单栏图标上，不用去找边缘。
- **访达集成。** 在访达里选中文件 → 服务 → Add selected files to Swoop（中文系统里可能显示为“添加选定文件到 Swoop”）。
- **像系统自带的。** macOS 26 上用系统的 Liquid Glass（14 和 15 上用系统毛玻璃），跟随深浅色模式，尺寸按屏幕大小缩放。缩略图上有文件类型角签，卡片落架带一下轻弹，装不下时列表两端渐隐、滚动就能看到其余的。
- **接住了会告诉你。** 拖拽到达架子时触控板轻震一下（默认开，设置里可关）。
- **不打扰。** 沙盒应用，不要辅助功能或输入监控权限，不用注册账号，没有引导向导。**Swoop 不联网**，沙盒里连网络权限都没申请。

## Swoop 和 Yoink 的区别

只列事实，截至 2026 年 12 月。Yoink 是定义了这个品类的软件，做得很好；Swoop 存在的原因是我想要一个免费、开源的版本。

| | Swoop | [Yoink](https://eternalstorms.at/yoink/mac/) |
|---|---|---|
| 价格 | 免费 | 8.99 美元买断 |
| 源码 | GPL-3.0，在 GitHub 上 | 闭源 |
| 最低系统 | macOS 14 Sonoma | macOS 12 Monterey |
| 获取渠道 | GitHub Releases | Mac App Store、官网、Setapp |
| 架子出现方式 | 拖向边缘时自动出现，按距离分三档灵敏度；或 ⌥⌘S | 拖拽开始时、靠近边缘时或在光标处出现；快捷键 |
| 文件、文件夹、文字、图片、网址 | 支持 | 支持 |
| File promise（浏览器图片、照片、邮件附件） | 支持 | 支持 |
| 拖出后自动移除 | 是，可按卡片锁定保留 | 是，可按单项锁定保留 |
| Quick Look | 支持 | 支持 |
| 多显示器 | 只在主显示器（有意为之，见下文） | 支持 |
| iPad / iPhone 版 | 无 | 有 |
| 剪贴板历史、Handoff、分享扩展 | 无 | 有 |
| Apple 签名与公证 | 无 | 有 |

## 几个你可能会问的设计决定

- **架子只住主显示器。** 两块屏、架子哪块都可能出现的话，很容易搞不清该在哪松手。Swoop 只用主显示器的一条边——默认右边缘，设置里可以换成下边缘——其他显示器上什么都不做。这是有意的，不是 bug。
- **只随屏幕放大，不缩小。** 所有尺寸按笔记本屏调好，大屏上按比例放大。把投放目标缩得比调好的尺寸更小会真的丢拖放，因为拖拽过程中你看不见目标，所以没有缩小。
- **没有 AI 功能、没有云、没有同步。** 暂存架应该即时、可预期。

## 构建

需要 Xcode 26 或更新（架子用了 `NSGlassEffectView`，要 macOS 26 SDK），以及 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）。

```bash
git clone https://github.com/buildbyryan/swoop.git
cd swoop/Swoop
xcodegen generate
xcodebuild -project Swoop.xcodeproj -scheme Swoop -configuration Release -derivedDataPath .build build
open .build/Build/Products/Release/
```

Debug 配置会编出一个叫 Swoop Dev 的独立应用，有自己的 bundle identifier 和容器，改代码时不影响正在用的正式版。

### 测试

在仓库根目录运行：

```bash
Swoop/e2e/headless/run-headless.sh
```

在一个临时文件夹里跑无头探针（存储、持久化、面板状态机、锁定语义、投放优先级），结尾应出现 `== ALL PROBES PASS ==`。`Swoop/e2e/` 下用于视觉审查的出图脚本需要 `Swoop/e2e/payload/` 里的样例文件，里面附带了合成的示例文件。缺素材时，有的脚本会跳过那一段，有的直接报 FAIL 退出，拿到图先确认内容是不是你要的。

## 参与

欢迎提 issue 和 PR。改架子尺寸前有两件事值得知道：面板既是你看的东西，也是你投放的靶子，两者会打架。截图里看着没问题的改动，可能在边缘悄悄丢掉拖放。当前每个数字的理由都写在旁边的代码注释里，改数字时请把注释一起改。

## 关于

我是 Mac 上的重度文档用户，窗口多，文件要到处丢，就缺一个暂存的地方。Swoop 就是这么来的，代码用 AI 工具写的。

Built by Ryan (https://x.com/Ryan_AINote).

## 许可

Copyright (C) 2026 buildbyryan

Swoop 是自由软件：你可以按自由软件基金会发布的 GNU 通用公共许可证第 3 版（仅第 3 版，GPL-3.0-only）的条款再分发和修改它。本软件不附带任何担保，包括适销性或特定用途适用性的默示担保。全文见 [LICENSE](LICENSE)，以英文原文为准。第三方组件的声明见 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)。
