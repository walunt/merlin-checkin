# 团队共享测试工具

三个 Bot（测试工程师、美术总监、前端开发、运维发布）统一用这一份，**不要各自再写一套**。

自检：`node shared/selftest.js` → 应输出 11/11 passed。

---

## shared/cdp.js · 浏览器自动化

零依赖，用 Node 自带 WebSocket，**不需要 npm install**。

```js
const { launch, openPage, waitFor, sleep } = require('../shared/cdp');

const ctx = await launch(9300);                    // 端口自己挑，别撞车
const page = await openPage(ctx.browser, 'file:///绝对路径/index.html', {
  width: 1280, height: 900,
  inject: fastClock(1000),                         // 可选：页面脚本前注入
  waitFor: '!!window.Pomodoro',                    // 可选：就绪条件，默认 readyState
});

await page.eval('document.querySelector(".time").textContent');
await page.shot('/tmp/shot.png');
await page.click(640, 500);                        // 真实鼠标事件
await page.key('Tab', 'Tab', 9);                   // 真实键盘事件
console.log(page.errors);                          // 控制台报错 / 异常
console.log(page.requests);                        // 所有网络请求

await page.close();
await ctx.close();                                 // 一定要关，否则 Chrome 残留
```

---

## shared/contrast.js · WCAG 对比度

**教训**：测试首轮漏了对比度维度，美术和测试各自实现了一遍公式。统一用这个。

```js
const { contrast, passes, audit } = require('../shared/contrast');

contrast('#1F2421', '#F7F6F3');   // 14.58
contrast('rgb(255,255,255)', '#F7F6F3');  // 1.08

passes(14.58, 'text');     // true   正文阈值 4.5
passes(1.08, 'nontext');   // false  非文本阈值 3.0

audit([
  { label: '轮次文字', fg: '#5F645F', bg: '#FBEAE6', kind: 'text' },
  { label: '焦点环', fg: '#1F2421', bg: '#F7F6F3', kind: 'nontext' },
]);
```

**判定方向陷阱**：`outline-offset` 让焦点环画在元素外侧，相邻背景是**页面底色**而不是元素底色。
本项目就踩过：白环贴按钮侧是 5.90:1 看着没问题，实际对外侧纸底只有 1.08:1。
**算焦点环必须取外侧底色。**

---

## shared/budget.js · 时间预算守卫

**教训**：测试工程师为验证「25 分钟误差 ≤2 秒」，真的写了脚本等满 25 分钟。用户视角与卡死无异。

规则：
- 单条验证 > 60 秒 → 必须先换方法
- 累计 > 3 分钟 → 停

```js
const { budget, fastClock, BudgetExceeded } = require('../shared/budget');

// 错误做法：真的等
await budget('25分钟归零', 25 * 60 * 1000, fn);   // 抛 BudgetExceeded

// 正确做法：虚拟时间加速 1000 倍 → 1.5 秒真实时间
const page = await openPage(ctx.browser, url, { inject: fastClock(1000) });
```

`fastClock` 只放大 `performance.now()`，**不改项目代码、不伪造状态**，
走的仍是真实状态机的 COMPLETE 路径，证据有效。

---

## 文档编号约定

```
01-需求.md          产品经理
02-架构.md          架构师
02-前端实现清单.md   架构师
03-视觉方案.md       美术总监
03-视觉验收.md       美术总监
04-测试用例.md       测试工程师
05-缺陷.md          测试工程师
06-测试结论.md       测试工程师
07-前端交付说明.md   前端开发
08-部署.md          运维发布
```

**前缀数字固定，不得占用别人的号。** 新文档接在 09 之后。
踩过的坑：`05-前端交付说明.md` 和 `05-缺陷.md` 撞号，导致交叉引用混乱。

---

## 验证证据的可信度分级

提交结论时必须说明证据来源：

1. **实测**（自己跑出来的）— 可信，必须给出命令和输出
2. **复核**（重跑别人的验证）— 可信，要说明与对方数值是否一致
3. **引用**（采信别人的结论）— **不可单独作为通过依据**，除非注明为什么无需复核

踩过的坑：Chief 曾直接采信首轮测试结果，没注意到测试工程师已经复测过，结论过期。

---

## router-tools/ · 路由器插件自动部署验证

真机：华硕 RT-AX86U（<ROUTER_IP>），koolshare 软件中心 v1.9.66。

工具在 `<团队工作区>/router-tools/`，先读那里的 README。

```sh
export CHROME_BIN="/tmp/pw-cache/chromium-1248/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing"
export RUSER='<路由器登录名>'
export RPASS='<密码>'

node deploy.js /path/to/plugin.tar.gz --verify   # 部署并验证
node verify-only.js                               # 只验证已装版本
```

**三条硬约束（都是踩过的坑）**：

1. `command` 不是固件 shell 内置命令（返回 127）。判断命令存在用 `type`，不用 `command -v`。
2. 不要自己实现 `http_response`。`if ! command -v http_response; then http_response(){...}; fi` 这种守卫会在判断失效时静默覆盖固件正确实现，脚本跑完但零回传，前端永久等待且无任何报错。
3. 安装日志可能是历史残留，必须用**版本号变化**确认安装生效。

**错误码含义**：`-2` 脚本不存在；`-8` 脚本执行了但没回传；`__TIMEOUT__` 脚本卡死。
