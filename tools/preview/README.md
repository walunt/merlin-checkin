# 页面渲染预览（Before / After）

用于在没有真机的情况下，把 `webs/Module_*.asp` 渲染成截图，做页面改造前后的视觉对比。

> **重要声明**：这里的截图是**本地桩环境下渲染**的结果，**不是真机固件环境**。
> 见下方[「局限与偏差」](#局限与偏差必读)。

## 产物

| 文件 | 说明 |
| --- | --- |
| `before.png` | 模板 `demoapp` 页面（改造前基线），1280×900 |
| `after.png` | `checkin` 签到助手页面（改造后），1280×900 |
| `render.py` | 把 `.asp` 转成可渲染静态 HTML 的脚本 |
| `vendor/` | 从固件与 koolshare 仓库取得的**真实**资源（见下表） |
| `build/` | `render.py` 的中间产物，可直接用浏览器打开 |

两张截图的参数完全一致：**1280×900 视口、ASUSWRT 皮肤、同一套真实固件 CSS、
同一套桩后端、同一份示例数据**。唯一变量就是页面本身。

## 重新生成

```sh
cd ksplugin/tools/preview
python3 render.py                 # 生成 build/before.html、build/after.html

CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
mkdir -p .chrome-profile
"$CHROME" --headless --disable-gpu --no-sandbox --hide-scrollbars \
  --force-device-scale-factor=1 --user-data-dir="$PWD/.chrome-profile" \
  --screenshot="$PWD/before.png" --window-size=1280,900 --virtual-time-budget=5000 \
  "file://$PWD/build/before.html"

"$CHROME" --headless --disable-gpu --no-sandbox --hide-scrollbars \
  --force-device-scale-factor=1 --user-data-dir="$PWD/.chrome-profile" \
  --screenshot="$PWD/after.png" --window-size=1280,900 --virtual-time-budget=5000 \
  "file://$PWD/build/after.html"
```

两个易踩的坑：

- `--user-data-dir` 必须给。否则 headless Chrome 在 macOS 上会报
  `Failed to create a unique user data directory for headless`，然后**不产出文件**。
- `--force-device-scale-factor=1` 必须给。Retina 屏上默认按 2x 出图，
  截图会变成 2560×1800，和「同视口」的前提不符。

`--virtual-time-budget=5000` 是给页面 `init()` 里的异步请求留时间；
其中 `show_editor()` 由 harness 在 `load` 后 300ms 调用，需要覆盖到。

## 资源来源：能拿真文件就拿真文件

脚本的处理原则是 **能用真文件就用真文件，只有真文件确实拿不到时才桩**。
`vendor/` 下每个文件的来源：

| 本地路径 | 来源 | 性质 |
| --- | --- | --- |
| `index_style.css` | [asuswrt-merlin.ng](https://github.com/RMerl/asuswrt-merlin.ng) `release/src/router/www/index_style.css` | 真实固件文件 |
| `form_style.css` | 同上 `form_style.css` | 真实固件文件 |
| `state.js` | 同上 `state.js` | 真实固件文件 |
| `general.js` | 同上 `general.js` | 真实固件文件 |
| `client_function.js` | 同上 `client_function.js` | 真实固件文件 |
| `popup.js` | 同上 `popup.js` | 真实固件文件 |
| `js/jquery.js` | 同上 `js/jquery.js`（jQuery 3.x 压缩版） | 真实固件文件 |
| `images/backprev.png`、`backprevclick.png`、`favicon.png` | 同上 `images/` | 真实固件文件 |
| `res/softcenter.js` | [koolshare/rogsoft](https://github.com/koolshare/rogsoft) `softcenter/softcenter/res/softcenter.js` | 真实 koolshare 文件 |
| `res/softcenter.css` | 同上 `softcenter/legacy/basic_center/res/softcenter.css` | 真实 koolshare 文件 |

上述项目均为开源仓库，沿用其原始许可证。

### 桩掉的部分

| 项 | 为什么桩 | 影响 |
| --- | --- | --- |
| `res/Browser.js` | 未取得 | 浏览器特性探测，缺失不影响布局 |
| `css/element.css`、`res/layer/theme/default/layer.css` | 未取得 | element-ui / layer 的样式，只影响弹层与下拉面板外观 |
| `show_menu()` | 真实实现依赖固件 `Session` 与 `require(['/require/modules/menuTree.js'])`，本地无后端 | 侧边菜单留空；**不影响**主内容区对比 |
| `refreshpage()` | 依赖固件后端 | 桩环境无副作用 |
| `$.ajax` | 固件后端是 3030 端口上的 httpdb，本地没有 | 换成固定返回的假后端，数据见 `render.py: build_fixture()` |

`show_menu()` 必须桩，还有一层原因：两个页面的 `menu_hook()` 都会写
`tabtitle[tabtitle.length - 1] = ...`，而 `tabtitle` 是固件 `state.js` 里的全局量；
本地拿不到填充后的数组，直接跑会写坏。

## 局限与偏差（必读）

### 1. 截图不是真机固件环境

本地渲染用的是真实固件 CSS 文件，但**没有**固件的运行环境：没有 httpdb 后端、
没有 nvram、没有 `sc_skin` 的实际值（这里写死 `ASUSWRT`）、没有菜单树。
所有数据都是 `render.py` 里 `build_fixture()` 造的例子。

**真机上的间距、字体渲染、菜单栏、弹层，与这里的截图会有差异。**
这些截图用于对比「两个页面之间的相对差异」，不用于核对绝对像素。

### 2. 开关控件样式确实缺失，且未伪造

`switch_bar`、`switch_circle`、`switch_container`、`switch_field`、
`transition_style` 这组类，在下列**所有**已获取的样式文件里都是 **0 命中**
（连 `switch` 这个子串都搜不到）：

- merlin 的 `index_style.css`、`form_style.css`
- koolshare 的 `softcenter.css`（legacy）、`softcenter_asus.css`、
  `softcenter_rog.css`、`soft-v19/assets/style-f5GV-XhA.css`

也就是说这套开关样式由固件里一份未公开的样式表提供，公开仓库里拿不到。

**最可能的来源是 `css/element.css`。** 两个页面都引用了它：

```html
<link rel="stylesheet" type="text/css" href="css/element.css">
```

这份文件在上游 `koolshare/signdog_hnd`、`koolshare/rogsoft` 都取不到（404），
本地也没有副本。所以准确的说法是：**`element.css` 缺失，开关样式很可能在其中**，
而不是「固件根本没有这套样式」。`demoapp` 是官方模板，用的是一模一样的开关标记，
真机上开关显然能正常显示——缺失是我们本地拿不到文件，不是固件的问题。

**处理方式：不伪造。** 页面里开关的真实标记是
`<input class="switch" style="display:none">` + `.switch_container > .switch_bar + .switch_circle`，
缺样式后整块塌陷，所以截图里「开关」一行右侧是**空白**。

这不影响 Before/After 的公平性：两个页面用的是**完全相同**的开关标记，
缺失对两边的表现一致。如果补一份自造的开关样式，反而会让截图看起来比真机更"完整"，
是失真。**真机上开关应能正常显示**，这一点需要真机验收确认（README 第九节清单已含此项）。

### 3. 示例数据是构造的

`build_fixture()` 里的任务、签到结果、预设列表取自插件自带的
`checkin-src/presets.go` 与 `checkin-src/config.go` 的字段结构，形态真实但内容为示例：

- 什么值得买 → `ok`（成功）
- WorkBuddy → `already`（已签到）
- GitHub 每日签到 → 停用 + `fail`（失败）

三个徽章颜色同时出现，是为了在一张图里展示全部状态样式。

## 两张截图的关键差异

| 维度 | Before（demoapp） | After（checkin） |
| --- | --- | --- |
| 页面定位 | 骨架模板，只有开关/状态/间隔三个字段 | 完整插件，含配置区 + 任务列表 + 编辑面板 |
| 表格行数 | 3 行 | 配置区 5 行 + 任务表 3 行 + 编辑面板约 13 行 |
| 顶部操作 | 仅「查看日志」 | 「立即签到」+「查看日志」 |
| 任务列表 | 无 | 5 列表格：任务 / 地址 / 状态 / 上次结果 / 操作 |
| 状态徽章 | 无 | 三色徽章：成功(绿) / 已签到(蓝) / 失败(红) |
| 空态处理 | 无 | 有（无任务时显示引导文案） |
| 编辑面板 | 无 | 展开态，含 ID/名称/类型/超时/方法/URL/Cookie/鉴权/请求体/请求头/成功判定/已签到判定 |
| 版本号 | 标题旁 `0.1.0` | 标题旁 `0.1.0` |

## 文件布局

```
tools/preview/
├── README.md
├── render.py          # .asp -> build/*.html
├── before.png         # 1280x900
├── after.png          # 1280x900
├── vendor/            # 真实固件/koolshare 资源
└── build/             # 中间产物（可再生成，不必提交）
```
