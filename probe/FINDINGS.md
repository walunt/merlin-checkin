# smzdm 签到接口技术验证结果

验证时间：2026-12-07
验证方式：真实 Cookie + 真实接口调用

> ## ✅ 原结论正确（2026-12-08 由 Chief 复核确认）
>
> 架构师曾在 2026-12-07 加过一个「网页端可用」的作废横幅，**该横幅已撤销**。复核结论：
>
> **网页端不可用。带 `Referer` 会让错误从 `error_code:1`（数据错误）变成 `error_code:110202`（验证码输入错误）——两者都是失败，不是成功。**
>
> 架构师当时看到的 `error_code:0`，是在**当天已经签到之后**测的（`checkin_num` 已是 3）。那个响应来自「查询状态」语义，不是「执行签到」语义。**状态变量污染了结论**——这也是他自己文档里 V11 待验证项预测到的情形。
>
> **正确判据**：HTTP 200 ≠ 成功。必须看响应体 `error_code`。`110202` = 失败。
>
> 完整对照实验见下方「网页端实测（Chief 复核）」章节。

## 核心结论

**App 端接口可用，网页端接口不可用。**

| 接口 | 地址 | 结果 |
|---|---|---|
| 网页端 | `zhiyou.smzdm.com/user/checkin/jsonp_checkin` | ❌ **不可用**。带 Referer → `110202` 验证码错误；不带 → `error_code:1` 数据错误 |
| **App 端** | `user-api.smzdm.com/checkin` | ✅ **可用（首选）**。需 MD5 签名 |

### 网页端实测（Chief 复核，2026-12-08 00:0x）

同一 Cookie、同一时刻的对照实验：

| 请求 | 响应体 |
|---|---|
| 只 Cookie | `{"error_code":1,"error_msg":{"public":"数据错误"}}` |
| Cookie + UA | `{"error_code":1,"error_msg":{"public":"数据错误"}}` |
| **Cookie + UA + Referer** | **`{"error_code":110202,"error_msg":"验证码输入错误，请重新输入","data":[]}`** |
| Cookie + UA + Referer + XHR | 同上 `110202` |
| 全套浏览器头（Origin/Accept-Language） | 同上 `110202` |

**真实浏览器验证（CDP，注入全部 14 个 Cookie）**：
- 打开 `https://zhiyou.smzdm.com/user/checkin/` → **页面 404**（截图确认，右上角显示已登录用户「核桃虫」）
- 在该页面上下文里 fetch `jsonp_checkin` → **`110202` 验证码错误**

**关键教训**：`HTTP 200` 但 `error_code: 110202`，等于失败。**判据必须是响应体的业务错误码。**

## App 端签到请求规格

```
POST https://user-api.smzdm.com/checkin
Content-Type: application/x-www-form-urlencoded
Accept-Encoding: gzip
request_key: <随机8位数 + 10位时间戳>
User-Agent: smzdm_android_V11.1.98 rv:1198 (Redmi Note 3;Android10.0;zh)smzdmapp
Cookie: <App 端 Cookie，见下>

body:
  touchstone_event=&sk=1&token=<sess>&captcha=
  weixin=1&basic_v=0&f=android&v=11.1.98&time=<毫秒时间戳>&zhuanzai_ab=
  sign=<MD5大写>
```

## 签名算法

```js
// 1. 组装参数（空值参数不参与签名）
const params = { weixin:1, basic_v:0, f:'android', v:'11.1.98',
                 time: String(serverTimeSec)+'000', zhuanzai_ab:'',
                 touchstone_event:'', sk:'1', token, captcha:'' };

// 2. 过滤空值，按 key 排序，拼成 k=v&k=v
const keys = Object.keys(params).filter(k => params[k] !== '').sort();
const signData = keys.map(k => `${k}=${params[k]}`).join('&');

// 3. MD5 大写
const sign = md5(signData.replace(/ /g,'') + '&key=' + SIGN_KEY).toUpperCase();
```

**SIGN_KEY**：`apr1$AwP!wRRT$gJ/q.X24poeBInlUJC`（公开常量，从参考实现取得）

## App 端 Cookie 构造

从网页 Cookie 转过来，需要改写这些字段：

```
v=11.1.98
device_smzdm_version_code=1198
device_system_version=10.0
apk_partner_name=smzdm_download
partner_name=smzdm_download
device_smzdm=android
f=android
basic_v=0
```
另外把 `iphone`/`iPhone` 替换成 `android`/`Android`。

## token 来源

Cookie 里的 `sess` 字段值。

## 返回值

**成功**：
```json
{"error_code":"0","error_msg":"签到成功，+0积分",
 "data":{"daily_num":"2","cpoints":"1102","cexperience":"4608",
         "cgold":"1292","rank":"13","cards":"52","is_signed_today":"0"}}
```

**已签到**：
```json
{"error_code":"0","error_msg":"已签到",
 "data":{...,"is_signed_today":"1"}}
```

## App 端补充实测（2026-12-08，架构师）

> ⚠️ **证据强度声明**：以下对照实验**全部在「当天已签到」状态下做的**（`is_signed_today:"1"`）。这与架构师在网页端犯的错是同一类风险。**凡涉及「未签到状态」的结论，必须次日签到前复验。**
>
> 但其中**签名相关**的结论是可靠的：即使已签到，签名仍会被校验（错误 `SIGN_KEY` → `check Sign Fail`），所以签名类实验不受状态影响。

### 可靠的结论（签名/协议层，不受签到状态影响）

| 项 | 实测结论 | 证据 |
|---|---|---|
| 签名 | **必需**。`SIGN_KEY` 错 → `check Sign Fail` | 错误 key 对照 |
| `request_key` 头 | **必需**。缺失 → `error_code:-1`「主页君较忙」（误导性文案） | 去掉该头对照 |
| 时间偏差容差 | **约 2 分钟**（60s 过、180s 不过、1800s 报 `Sign time out of data`） | 时间偏移对照 |
| `error_code` 类型 | **不稳定**：成功时字符串 `"0"`，签名失败时数字 `-1` | 两种响应对比 |
| `data` 类型 | **不稳定**：正常 object，签名失败 array `[]` | 同上 |

**本文原说「偏差超 5 分钟失效」→ 实测约 2 分钟。** 路由器无 RTC，这个容差更紧，风险更高。

### 需要复验的结论（鉴权层，可能受签到状态影响）

| 本文原说法 | 我的初步实测 | 状态 |
|---|---|---|
| 必须改写 9 个 Cookie 字段 | 原始 Cookie 也成功 | ⚠️ **仅在已签到状态验证过，待复验** |
| 必须用 App 专用 UA | 桌面 UA 也成功 | ⚠️ **仅在已签到状态验证过，待复验** |
| `token` 取自 `sess` 且参与鉴权 | 空 token 也成功 | ⚠️ **仅在已签到状态验证过，待复验** |

**这三条不能直接采信**。可能的原因是：已签到状态下服务端走「查询」分支，鉴权要求宽松；未签到状态走「签到」分支，可能严格校验 UA/Cookie。

**保守实现建议**：**按本文原规格完整实现**（改写 Cookie、用 App UA、传 token）。多写约 40 行，但不会因为「省了不该省的」而在真实签到日失败。

**证据（2026-12-08 对照实验，均为已签到状态）**：

```
基准            HTTP 200 {"error_code":"0","error_msg":"已签到","data":{"is_signed_today":"1",...}}
桌面 UA         HTTP 200 {"error_code":"0","error_msg":"已签到",...}
原始 Cookie     HTTP 200 {"error_code":"0","error_msg":"已签到",...}
空 token        HTTP 200 {"error_code":"0","error_msg":"已签到",...}
错误 SIGN_KEY   HTTP 200 {"error_code": -1,"error_msg": "check Sign Fail"}   ← 签名必需
无 request_key  HTTP 200 {"error_code":"-1","error_msg":"主页君较忙..."}     ← 必需
时间偏差 60s    code=0   已签到
时间偏差 180s   code=-1  主页君较忙
时间偏差 1800s  code=-1  Sign time out of data
```

**完整设计见 `docs/02-架构.md` §4。**

## 待确认项

- `sk` 参数：实测传 `'1'` 可成功。若要更稳，可用 `DES(userId + deviceId)` 生成。
  - 算法：`DES-ECB-PKCS7(userId + deviceId)` 的 Base64
  - 密钥：`1e8c8b1b0e4a4d1e`（待从源码确认）
  - userId = Cookie 里的 `smzdm_id`
  - deviceId = Cookie 里的 `device_id`
- 服务端时间：建议从响应头 `Date` 取，偏差超 5 分钟会导致签名失效
