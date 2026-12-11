# 路由器插件自动部署验证工具

给团队所有 Bot 用，不要再各写一套。

## 环境准备

```sh
export ROUTER_IP='<路由器地址>'
export RUSER='<路由器登录名>'
export RPASS='<路由器密码>'
export CHROME_BIN="/tmp/pw-cache/chromium-1248/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing"
```

也可以在项目根建 `.secrets/router.env`（每行 `KEY=VALUE`，已被 `.gitignore` 排除），
`deploy.js` / `verify-only.js` / `checkin-probe.js` / `checkin-run.js` 会自动读取，不必每次 export。
仓库里不写任何内网信息，缺变量时脚本会直接报错退出，不会误连到别的设备。

Chromium 若不存在，从 `~/Library/Caches/ms-playwright/chromium-1243` 复制到 `/tmp/pw-cache/chromium-1248`。

## 部署 + 验证（最常用）

```sh
node deploy.js /path/to/checkin.tar.gz --verify
```

流程：登录 → 记录安装前版本 → POST /_upload 上传 → 调 ks_tar_install.sh → 轮询安装日志 → 对比版本 → 调所有网页接口 → 判定成败。

结果写入 `/tmp/deploy-result.json`，退出码 0 表示成功。

## 只验证（不重装）

```sh
node verify-only.js
```

对已安装插件调 presets / results / dump / status，检查是否有 `__TIMEOUT__`、`-8`、`-2`。

## 判定标准

| 返回值 | 含义 |
|---|---|
| 正常业务数据 | 通过 |
| `__TIMEOUT__` | 脚本执行后卡死 |
| `-8` | 脚本执行了但没有 http_response 回传 |
| `-2` | 脚本不存在 |

## 接口回包判定的共同入口

[`lib/api-judge.js`](lib/api-judge.js) 的 `judgeApiResult()` 由 [`verify-only.js`](verify-only.js)、[`checkin-run.js`](checkin-run.js)、[`deploy.js`](deploy.js) 共用。修改或删除它会同时影响三个工具的接口判定；改判据时应检查三处调用，并运行正常回包与错误码断言。

判定顺序：先识别工具自造的 `__TIMEOUT__` 标记和 `ERR:` 前缀；再解析 JSON，精确判断数字型 `result` 为 `-8`（无回传）、`-2`（脚本不存在）、`-403`（会话失效）；无法解析为 JSON 时，才用去除首尾空白后的**整串精确匹配**兜底。正常业务正文里的 `utf-8` 不应触发 `-8`。

必须共用这一入口：真机实测不存在的脚本返回 `{ "result": -2 }`，旧的 `/^-8\b/` 一类整串开头匹配对 JSON 外壳会漏判；对响应体用 `indexOf('-8')` 又会把 `charset=utf-8` 误判为无回传。分散实现容易让三个工具重新出现不同判据。`-8` 的 JSON 外壳形态目前按 `-2` 的实测形态兼容，尚未取得真机 `-8` 回包。

## 已知硬约束（踩过的坑）

1. **`command` 不是固件 shell 内置命令**（返回 127）。判断命令存在必须用 `type`，不要用 `command -v`。
2. **不要自己实现 http_response**。`if ! command -v http_response; then http_response(){...}; fi` 这种守卫在判断失效时会静默覆盖固件正确实现，脚本照常跑完但什么都不回传，前端永久等待且无报错。
3. **插件离线安装日志是 `/_temp/soft_log.txt`，不是 `soft_install_log.txt`。**
   后者是**软件中心自身**的安装日志，永远停在软件中心上次升级的时间，拿它判断插件安装必然误判。
4. **安装成功的判据：日志内容必须与安装前不同，不能只看有没有 `XU6J03M6`。**
   `soft_log.txt` 里本来就留着上一次的完整日志（含结束符），只查结束符会在第一轮轮询就命中旧内容，直接误判成功或失败。
   正确写法：
   ```js
   const before = await getText('/_temp/soft_log.txt');   // 安装前快照
   await install();
   let log = '';
   for (...) {
     log = await getText('/_temp/soft_log.txt?_=' + Date.now());
     if (log !== before && log.includes('XU6J03M6')) break;  // 变了 + 结束符
   }
   const ok = log.includes('离线安装插件成功');
   ```
5. **装临时插件必须带 `webs/Module_*.asp`**，否则安装器报「没有找到插件的 web 页面」直接退出。
6. **临时插件的 `install.sh` 里不能出现软件中心内部安装脚本的名字**（`checkin_config.sh` 顶部有完整说明）。命中即被判定为「会对软件中心文件进行修改操作」并拒绝安装。
   代价：诊断脚本不能写自清理逻辑，会作为临时插件留在软件中心列表里，需人工卸载。
7. 网页上的「上传并安装」是 DIV，`click()` 不生效，要用真实鼠标事件（本工具已用 `/_upload` 接口绕过）。
8. 登录失败两次触发验证码并累计计数，可能锁号。凭据不对立即停。
9. **`node` 子进程读不到 `DSH_SECRET_*` 变量**，必须显式传递：
   ```sh
   DSH_SECRET_ROUTER_RPASS="$DSH_SECRET_ROUTER_RPASS" node tools/checkin-run.js
   ```

## 真机信息

- RT-AX86U，`<ROUTER_IP>`，软件中心 v1.9.66
- 插件真实路径 `/jffs/.koolshare/`，`/koolshare` 是软链接
- 装完可在 `http://<ROUTER_IP>/Module_checkin.asp` 看页面

## 真机环境事实（2026-12-08 实测）

| 项 | 值 |
|---|---|
| 机型 / 架构 / 内核 | RT-AX86U / aarch64 / 4.1.52（平台 hnd） |
| 固件类型 | koolshare 梅林改版（code 4） |
| `/etc/ssl/certs/` | 存在，`ca-certificates.crt` 227KB |
| HTTPS `user-api.smzdm.com` | **200，rc=0，无证书错误** |
| 时区 | `+0800` |
| `flock` | `/usr/bin/flock`，**实测加锁成功** |
| `usleep` | `/bin/usleep` |
| `curl` | `/usr/sbin/curl` |
| `python3` | **不存在** |
| `sha256sum` | **不存在**（只能用 `md5sum`） |
| `/jffs` 空间 | 47M 用 35M，剩 12M（74%） |

**`python3` 不存在**这条很重要：`checkin_config.sh` 里的 `python3 -m json.tool` 校验分支在真机上永远进不去，配置格式错误不会被拦截。

