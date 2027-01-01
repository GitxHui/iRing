<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/hero-zh-dark.svg" />
    <img src="docs/media/hero-zh-light.svg" width="820" alt="iRing for macOS：⌥ / 中键 = 切屏 + 分屏 + 缩放 + Dock。在光标处，掌控每一个窗口。" />
  </picture>
</p>

<p align="center"><strong>简体中文</strong> | <a href="README.en.md">English</a></p>

<p align="center">
  <a href="#影片"><img src="docs/media/nav/zh-film.svg" alt="影片" /></a>
  <a href="#核心功能"><img src="docs/media/nav/zh-features.svg" alt="核心功能" /></a>
  <a href="#更多细节"><img src="docs/media/nav/zh-details.svg" alt="更多细节" /></a>
  <a href="#下载与安装"><img src="docs/media/nav/zh-install.svg" alt="下载安装" /></a>
  <a href="#常见问题"><img src="docs/media/nav/zh-faq.svg" alt="常见问题" /></a>
</p>

<p align="center">
  <a href="https://github.com/GitxHui/iRing/releases/download/v0.1.0-beta.13/iRing-v0.1.0-beta.13-macOS-arm64.dmg"><img src="docs/media/btn-download-zh.svg" alt="下载 macOS Beta（.dmg）" /></a>
  <br />
  <a href="https://gitxhui.github.io/iRing/?lang=zh">官网</a> | <a href="#下载与安装">Homebrew</a> | <a href="https://github.com/GitxHui/iRing/releases/download/v0.1.0-beta.13/iRing-v0.1.0-beta.13-macOS-arm64.zip">ZIP</a><br />
  <sub>免费公测 | macOS 15+ | Apple 芯片 | <a href="https://github.com/GitxHui/iRing/releases/tag/v0.1.0-beta.13">Beta 13 版本说明</a></sub>
</p>

<p align="center">
  <a href="https://github.com/GitxHui/iRing/releases"><img src="https://img.shields.io/github/v/release/GitxHui/iRing?include_prereleases&label=Beta&style=flat-square&color=0A84FF" alt="最新版本" /></a>
  <a href="https://github.com/GitxHui/iRing/releases"><img src="https://img.shields.io/github/downloads/GitxHui/iRing/total?style=flat-square&color=8E8E93&label=%E4%B8%8B%E8%BD%BD" alt="下载量" /></a>
  <a href="https://github.com/GitxHui/iRing/stargazers"><img src="https://img.shields.io/github/stars/GitxHui/iRing?style=flat-square&color=8E8E93&label=Stars" alt="Stars" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-iRing%20Community%20License%201.0-8E8E93?style=flat-square" alt="iRing Community License 1.0" /></a>
</p>

<br />

<p align="center">
  <img src="docs/media/film/hero-zh.webp" width="820" alt="iRing 精华演示：光标处绽放的圆环、⌥ 与鼠标中键两种入口、四分屏与边缘 Dock" />
  <br />
  <sub>用快捷圆环、光标 Dock 和边缘 Dock 切换应用、分屏和调整窗口大小。</sub>
</p>

<p align="center"><img src="docs/media/divider.svg" width="820" alt="" /></p>

## 为什么是 iRing

<table>
  <tr>
    <td width="33%" valign="top">
      <h3>Loop 快捷圆环</h3>
      <sub>按住左 <b>⌥</b> 或鼠标<b>中键</b>，指向应用后松开。按 <b>Tab</b> 切换到分屏环，滚动可调整窗口大小。</sub>
    </td>
    <td width="33%" valign="top">
      <h3>光标 Dock 与边缘 Dock</h3>
      <sub>按 <code>⌥ + 空格</code> 在指针旁打开光标 Dock。边缘 Dock 可拖到任意位置固定，两个 Dock 可以使用不同的应用列表。</sub>
    </td>
    <td width="33%" valign="top">
      <h3>智能无按键分屏与全屏</h3>
      <sub>拖窗靠边即吸附（<code>18%</code> 四角四分 + <code>64%</code> 左右二分），顶进菜单栏呼出<b>果味 Liquid Glass 顶部分屏栏</b>与 <b>100% 原生全屏</b>（支持双击顶部栏一键还原），兼顾空侧补位与成型分屏防覆盖保护。</sub>
    </td>
  </tr>
</table>

<p align="center"><img src="docs/media/divider.svg" width="820" alt="" /></p>

## 影片

<p align="center">
  <a href="https://github.com/GitxHui/iRing/releases/download/v0.1.0-beta.2/iRing-film-zh.mp4"><img src="docs/media/film/poster-zh.jpg" width="720" alt="观看 60 秒 iRing 宣传片（有声）" /></a>
  <br />
  <sub><a href="https://github.com/GitxHui/iRing/releases/download/v0.1.0-beta.2/iRing-film-zh.mp4">60 秒发布会版（有声）</a> | <a href="https://github.com/GitxHui/iRing/releases/download/v0.1.0-beta.2/iRing-promo-vertical-zh.mp4">抖音 / 小红书竖版</a></sub>
</p>

<p align="center"><img src="docs/media/divider.svg" width="820" alt="" /></p>

## 核心功能

### 1. Loop 快捷圆环：双入口切换、分屏与无级缩放

键盘用户按住左 **⌥**，鼠标用户按住**中键**，同一个快捷圆环立刻在光标处绽放。还可在设置中一键将键盘切为「长按 **⌥** 分屏 + **⌥ Tab** 切应用」，或将鼠标触发重映射为侧键。

<p align="center"><img src="docs/media/film/entries-zh.webp" width="720" alt="两种入口：按住 ⌥ 或鼠标中键，打开同一个圆环" /></p>

- **极速应用切换**：指向目标图标松手即切换（支持 **18 褶手风琴折扇** 等出场动效与星芒粒子）；当屏幕存在单侧分屏空槽位时，圆环预览与切换会自动以第一优先级补齐该空槽位。

<p align="center"><img src="docs/media/film/switch-zh.webp" width="720" alt="指向应用后松手完成切换" /></p>

- **8 向分屏环** 在圆环内按 **Tab** 预览分屏位置。指向四边平分，指向四角四分，回到中心最大化。

<p align="center"><img src="docs/media/film/tile-zh.webp" width="720" alt="依次演示二分屏、四分屏与全屏，松手前先预览" /></p>

- **45%～100% 连续缩放**：圆环打开时双指上下滑动触控板或滚动鼠标滚轮，实时调节当前选中窗口比例，松手立即应用。

<p align="center"><img src="docs/media/film/resize-zh.webp" width="720" alt="双指滑动连续缩放窗口" /></p>

### 2. 光标 Dock 与边缘 Dock

<p align="center"><img src="docs/media/film/island-zh.webp" width="720" alt="边缘 Dock 展开、数字键直达与拖到屏幕边缘吸附" /></p>

- **边缘 Dock** 停靠在刘海旁、屏幕四边，也可以拖到屏幕任意位置，收起后仍可查看未读红点。拖出图标即可预览分屏位置。
- 在「设置 → Dock」中，边缘 Dock 可以与光标 Dock 共用应用列表，也可以自选应用，再按「运行中」「未启动」或「全部」筛选。
- **光标 Dock** 按 `⌥ + 空格` 或按住中键轻点右键，在指针旁切换应用。按 `Q` 退出选中的应用。
- **图标布局** 默认上排显示运行中的应用，下排显示尚未打开的常驻应用。按 `↑ / ↓` 切换行，也可在「设置 → Dock」改成单行。
- 尚未打开的应用图标会变暗，指针移上去后恢复原色。

### 3. 智能无按键分屏、果味顶部分屏栏与 100% 全屏双击还原

无需记住任何快捷键，日常直接鼠标拖窗即可流畅分屏：

- **精确防误触边缘吸附**：拖窗靠近左右边缘（比例适配宽屏）或探出边缘时弹出落点预览；仅左右上下角各 **18%** 区域触发 `1/4` 四分屏，中间 **64%** 稳定留给左右 `1/2` 二分屏；拖拽中滚动滚轮可在 `1/2` 与 `2/3` 之间原地切换。
- **果味 Liquid Glass 顶部分屏栏与防误触机制**：将窗口拖窗光标主动顶进菜单栏顶部居中区（`±220pt`，最顶边 `40ms` 瞬开，菜单栏下沿悬停 `140ms` 触发，日常往上微挪窗口彻底零误触），滑出 **5 张 16:10 迷你屏幕布局卡**（左右二分 / 2:1 / **100% 原生全屏** / 1+2 三分 / 2×2 四分）。
- **100% 原生全屏与双击标题栏还原**：拖入顶部分屏栏中心卡即可进入与系统绿色按钮一致的 **100% 原生全屏空间**；想要退出时，**双击窗口顶部标题栏空白处即可一键退出全屏并还原原本窗口大小**，无需再去左上角瞄准绿色按钮。
- **双行 / 单行分屏引导条与第一优先级补位**：窗口贴边分屏后，空侧槽位自动弹出极简 Liquid Glass 分屏引导条（支持点选运行中窗口、下行暗影未启动应用或一键呼出圆环）；空侧有缺口时，通过 Dock 、圆环或双击标题栏切换其他应用会优先补齐空槽位。
- **桌面成型分屏保护与中缝 `↔` 联调**：当桌面已经成型 `1/2+1/2`、`2/3+1/3`、`1+2` 或 `2×2` 分屏时，新开或切入其他应用保持原生独立窗口开启，不自动补槽位也不覆盖当前分屏（残留旧半屏几何的后台窗还会自动居中浮动脱离）；并排双窗悬停中缝即可拖动 `↔` 手柄实时调节两窗比例。

<p align="center"><img src="docs/media/divider.svg" width="820" alt="" /></p>

## 更多细节

<p align="center"><img src="docs/media/film/details-zh.webp" width="720" alt="更多细节：多屏、两种外观、粒子与动效、双语" /></p>

<table>
  <tr>
    <td width="50%" valign="top"><b>多屏友好与跨屏投递</b><br /><sub>切换应用默认保留所在屏幕，不打断副屏查阅资料；从 Dock 拖出图标或用快捷键 <code>⌃ + ⌥ + →</code> 即可跨屏投递并分屏。</sub></td>
    <td width="50%" valign="top"><b>Liquid Glass 与低眩光夜间光学</b><br /><sub>支持「跟随系统 / 浅色 / 夜间」外观切换，边缘 Dock、光标 Dock、分屏栏、引导条与红点角标统一高精度夜间校准。</sub></td>
  </tr>
  <tr>
    <td width="50%" valign="top"><b>快捷键与鼠标</b><br /><sub>逐项录入快捷键和鼠标按键。有冲突时会显示提醒。</sub></td>
    <td width="50%" valign="top"><b>动效与反馈</b><br /><sub>快速、标准、舒缓三档，默认标准。过渡动画和静音可独立开关。</sub></td>
  </tr>
  <tr>
    <td width="50%" valign="top"><b>五步入门</b><br /><sub>跟着动画试用圆环、Dock 和分屏。可在「设置 → 通用」重新体验。</sub></td>
    <td width="50%" valign="top"><b>双语界面与原生权限最小化</b><br /><sub>切换自由开关、界面完整支持简体中文与英语，支持开机自启动，仅申请辅助功能权限，零联网采集。</sub></td>
  </tr>
</table>

<p align="center"><img src="docs/media/divider.svg" width="820" alt="" /></p>

## 快速上手

1. [下载 iRing Beta 13](https://github.com/GitxHui/iRing/releases/download/v0.1.0-beta.13/iRing-v0.1.0-beta.13-macOS-arm64.dmg)，将 **iRing.app** 拖入「应用程序」。
2. 打开 iRing，按引导开启辅助功能权限。可以跟随五步动画练习，也可以跳过。
3. 按住左 **⌥** 或鼠标**中键**打开快捷圆环，按 **⌥ + 空格** 打开光标 Dock。拖动窗口到屏幕边缘或顶部菜单栏，预览分屏位置。

**操作速查**

| 操作 | 键盘 / 触控板 | 鼠标 / 拖窗 |
| --- | --- | --- |
| 打开快捷圆环 | 按住左 **⌥**（可一键互换为 `⌥ + Tab`） | 按住**中键** |
| 切换应用 | 圆环指向目标松开 **⌥** | 圆环指向目标松开**中键** |
| 8 向分屏环 | 圆环内双指左右滑动、按 **Tab** 或轻点触控板 | 可单独绑定侧键或改用环内右键 |
| 无按键拖拽分屏 | — | 拖窗靠左 / 右边二分（中间 `64%`），四角 **18%** 四分 |
| 顶部分屏栏与全屏 | 拖入后可选 5 种布局 | 拖窗光标顶进屏幕顶边菜单栏；**双击全屏顶部标题栏可一键还原** |
| 召唤光标 Dock | **`⌥ + Space`** | **`按住中键 + 轻点右键`**（或独立侧键） |
| 无级缩放 | 圆环打开时双指上下滑动 | 圆环打开时滚动滚轮 |

<details>
<summary><b>全部快捷键与进阶手势</b></summary>
<br />

| 操作 | 默认方式与说明 |
| --- | --- |
| 切应用 | 按住左 **⌥** 或鼠标中键，指向应用后松手（支持 `⌥ + 1~9` 或自定义修饰键 + 数字直达） |
| 圆环分屏 | 按住 **⌥** 时按 **Tab**（可与切应用一键互换）、双指左右滑动或轻点触控板，进入 8 向分屏与全屏环 |
| 无按键贴边分屏 | 拖窗靠左 / 右边缘即触发预览；拖拽中滚轮切 `1/2` 与 `2/3`；贴边后可在空侧引导条直接补齐 |
| 顶部分屏栏与 100% 全屏 | 拖窗顶进菜单栏居中部呼出 5 卡片布局栏；拖入中心全屏卡进入原生全屏，**双击标题栏空白处一键还原** |
| 双窗口中缝联调 | 两窗并排分屏后，鼠标悬停中缝出现 `↔` 手柄，左右拖动即时联动调整双窗宽度 |
| 缩放窗口 | 圆环打开时双指上下滑动触控板，或滚动鼠标滚轮（`45%~100%`） |
| 召唤光标 Dock | **⌥ + Space** 或 **按住中键 + 轻点右键**（滑选切换、`Q` 键瞬退、`↑ / ↓` 切行、拖出 9 区分屏） |
| 边缘 Dock 跨屏移动 | **⌃ + ⌥ + →**，或直接按住边缘 Dock 空白区域拖拽至另一块屏幕 |
| 显示 / 隐藏边缘 Dock | 默认关闭，可在「设置 → 快捷键与鼠标」中录入 |

</details>

<p align="center"><img src="docs/media/divider.svg" width="820" alt="" /></p>

## 与同类工具

<table align="center">
  <thead>
    <tr>
      <th align="left"></th>
      <th><b>iRing</b></th>
      <th>Loop</th>
      <th>Rectangle</th>
      <th>AltTab</th>
      <th>macOS 自带</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td align="left">光标处圆环切应用与预览</td>
      <td align="center">✅</td>
      <td align="center"><sub>—</sub></td>
      <td align="center"><sub>—</sub></td>
      <td align="center">✅</td>
      <td align="center"><sub>—</sub></td>
    </tr>
    <tr>
      <td align="left">切换、8 向分屏与无级缩放在同一圆环</td>
      <td align="center">✅</td>
      <td align="center"><sub>—</sub></td>
      <td align="center"><sub>—</sub></td>
      <td align="center"><sub>—</sub></td>
      <td align="center"><sub>—</sub></td>
    </tr>
    <tr>
      <td align="left">无按键边缘分屏 + 顶部布局栏 + 引导条补位</td>
      <td align="center">✅</td>
      <td align="center"><sub>部分</sub></td>
      <td align="center">✅</td>
      <td align="center"><sub>—</sub></td>
      <td align="center"><sub>基础</sub></td>
    </tr>
    <tr>
      <td align="left">100% 原生全屏支持双击标题栏还原</td>
      <td align="center">✅</td>
      <td align="center"><sub>—</sub></td>
      <td align="center"><sub>—</sub></td>
      <td align="center"><sub>—</sub></td>
      <td align="center"><sub>—</sub></td>
    </tr>
    <tr>
      <td align="left">边缘 Dock 与光标 Dock</td>
      <td align="center">✅</td>
      <td align="center"><sub>—</sub></td>
      <td align="center"><sub>—</sub></td>
      <td align="center"><sub>—</sub></td>
      <td align="center"><sub>—</sub></td>
    </tr>
    <tr>
      <td align="left">免费使用，源码公开</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center"><sub>—</sub></td>
    </tr>
  </tbody>
</table>

<p align="center"><sub>各工具都很优秀，可以并存。对比基于各项目公开资料，「—」表示未提供该能力，如有出入欢迎指正。</sub></p>

<p align="center"><img src="docs/media/divider.svg" width="820" alt="" /></p>

## 下载与安装

- **手动安装**：从[官网](https://gitxhui.github.io/iRing/?lang=zh)下载，或直接下载 [DMG](https://github.com/GitxHui/iRing/releases/download/v0.1.0-beta.13/iRing-v0.1.0-beta.13-macOS-arm64.dmg) / [ZIP](https://github.com/GitxHui/iRing/releases/download/v0.1.0-beta.13/iRing-v0.1.0-beta.13-macOS-arm64.zip)，将 **iRing.app** 拖入「应用程序」。
- **Homebrew**：从项目的 [Tap](https://github.com/GitxHui/homebrew-tap) 安装公测版。

```sh
brew install --cask gitxhui/tap/iring
```

打开 iRing 后，在「系统设置 → 隐私与安全性 → 辅助功能」中启用 iRing。

> [!NOTE]
> Beta 采用临时签名，暂未经过 Apple 公证。如果 macOS 阻止首次打开，先对照[发布页](https://github.com/GitxHui/iRing/releases/tag/v0.1.0-beta.13)的 SHA-256 校验值。确认下载无误后，在终端执行以下命令，再重新打开 iRing。
>
> ```bash
> xattr -cr /Applications/iRing.app
> ```

**权限与隐私**：切换、分屏和缩放只需要辅助功能权限，用来读取和调整你本机应用的窗口。

## 常见问题

<details>
<summary><b>Intel Mac 能用吗？</b></summary>
<br />

预编译包只支持 Apple 芯片（arm64）。Intel Mac 可以尝试[从源码构建](#从源码构建)。

</details>

<details>
<summary><b>光标 Dock 里的双行分层和单行 Dock 怎么切换？</b></summary>
<br />

打开「设置 → Dock」，将光标 Dock 设为「全部」，在「图标布局」中切换单行或双行。

</details>

<details>
<summary><b>为什么拖动窗口往上挪一点没有弹出顶部分屏栏？</b></summary>
<br />

为了防止微调窗口位置时误触，顶部分屏栏需要先将光标往上顶进菜单栏顶部居中区域（顶死屏幕最顶边立即呼出，菜单栏下沿需短暂悬停）。这样正常上移窗口不会打扰，想分屏或全屏时再往上多推一点即可触发。

</details>

<details>
<summary><b>更新后不生效怎么办？</b></summary>
<br />

打开「系统设置 → 隐私与安全性 → 辅助功能」，移除 iRing 后重新添加并勾选，然后重启 iRing。

</details>

<details>
<summary><b>怎么改触发键或开启数字直达？</b></summary>
<br />

在「设置 → 快捷键与鼠标」中，点按对应操作旁的按钮录入新快捷键或鼠标按键。已有绑定发生冲突时，iRing 会提示你。

</details>

<details>
<summary><b>怎么卸载？</b></summary>
<br />

退出 iRing，把它从「应用程序」拖入废纸篓，再到「系统设置 → 隐私与安全性 → 辅助功能」中移除对应条目。

</details>

## 免费使用与授权

iRing 个人使用和公司办公都免费。如果它帮到了你，欢迎给 [iRing](https://github.com/GitxHui/iRing) 点一颗 ⭐ Star。是否点 Star 不影响任何功能。

从 Beta 13 起，iRing 采用 [iRing Community License 1.0](LICENSE)。欢迎学习、Fork、修改和提交改进。非商业分享时，请保留版权声明、许可和 [NOTICE](NOTICE)，并标明所做的修改。

换皮销售、付费捆绑、集成到商业软件或对外提供收费服务，均须事先取得书面授权。可通过 [GitHub Issues](https://github.com/GitxHui/iRing/issues/new?title=Commercial%20license%20request) 联系作者。此前版本继续适用各自发布时的许可。

## 从源码构建

需要 macOS 15.0 或更新版本和 Swift 6.2 或更新版本。在仓库根目录运行以下命令。

```bash
swift run iRingSelfTest
./Scripts/build_app.sh
./Scripts/release.sh
```

如果只构建应用包，可以运行 `SKIP_INSTALL=1 ./Scripts/build_app.sh`。

<p align="center"><img src="docs/media/divider.svg" width="820" alt="" /></p>

<p align="center">
  <sub><a href="CHANGELOG.md">更新记录</a> | <a href="LICENSE">iRing Community License 1.0</a> | <a href="https://github.com/GitxHui/iRing/issues">反馈问题</a></sub>
</p>
