# 签到助手（checkin）使用与扩展说明

路由器插件：华硕 koolshare 梅林改版 / 官改（带软件中心），hnd 平台（RT-AX86U 已验证目标）。

当前版本 **1.16**（本系统由核桃制作）。

---

## 一、它做什么

按任务定时签到。每个任务在它自己的时刻执行一次，结果写进日志，网页上能看到每个任务的
「下次执行」与「上次结果」，也能展开看最近 10 条历史（`state.json` 保留 30 条）。

内置一个站点预设：

| 站点 | 类型 | 判定 |
| --- | --- | --- |
| 什么值得买 | `adapter`（插件内置适配器） | 服务端返回已签到/成功即通过；App 端签名、时间戳、Cookie 改写由插件完成 |

其余站点用通用类型自己配：`http`（单次请求）或 `chain`（多步请求）。

---

## 二、安装与上手

1. 软件中心 → 离线安装 → 选择 `checkin.tar.gz`
2. 装完在软件中心列表里出现「签到助手」，点进去
3. 打开「启用」开关 → 设定「默认执行时刻」→ 点「提交」
4. 任务列表是空的：点「从预设添加」选「什么值得买」，填 Cookie，点编辑器里的「确定」，
   再点页面下方的「提交」
5. 点「立即签到」验证一次，日志里能看到执行结果

> 「确定」只是把任务加进页面上的列表，**「提交」才是写进路由器**。两者都要点。

### 什么值得买的 Cookie 怎么拿

1. 电脑浏览器登录 smzdm.com
2. F12 → Network（网络）
3. 刷新页面，点任意一个 `smzdm.com` 的请求
4. 在 Request Headers 里找到 `Cookie:`，**整行复制**（很长，一千多字符，正常）
5. 粘到任务的「Cookie」框

Cookie 有效期通常几个月，过期后签到会失败，重新复制一次即可。Cookie 存在
`/koolshare/configs/checkin/tasks.json`（权限 600，只有 root 能读）。

---

## 三、任务怎么配

### 3.1 三种类型

| 类型 | 用途 | 必填 |
| --- | --- | --- |
| `adapter` | 内置站点适配器，签名/专用判定由插件代码完成 | Cookie |
| `http` | 单次 GET/POST 就能完成签到 | 地址、Cookie 或 Authorization、成功判定 |
| `chain` | 先登录拿 token 再签到，或先查状态再决定 | 步骤 JSON |

`script`（本地脚本）类型已删除：它以 root 身份执行用户填的任意路径，攻击面远超需求。

**加新站点不需要改 Go 代码。** 判断该用哪级：浏览器里手动点一次签到，F12 看那个请求——
能直接重放（Copy as cURL 粘到终端能成功）就是 `http`；需要先登录换 token 就是 `chain`。

### 3.2 `chain` 的步骤 JSON

```json
[
  {
    "name": "login",
    "method": "POST",
    "url": "https://example.com/api/login",
    "headers": {"Content-Type": "application/json"},
    "body": "{\"user\":\"${var_user}\",\"pass\":\"${var_pass}\"}",
    "extract": [{"var": "tk", "type": "json", "path": "data.token"}]
  },
  {
    "name": "checkin",
    "method": "POST",
    "url": "https://example.com/api/checkin",
    "auth": "Bearer ${tk}",
    "body": "{}",
    "success_match": {"type": "contains", "value": "\"ok\":true"}
  }
]
```

- `extract` 把上一步响应里的值存成变量，后续步骤用 `${变量名}` 引用
- `extract.type` 可选 `json`（`path` 写 `data.token` 或 `list.0.name`）、`regex`、`header`
- 任何一步 extract 失败，整个任务判失败（不会带着空 token 继续请求）
- `${var_xxx}` 取 dbus 里 `checkin_var_xxx` 的值，用于放账号密码这类不想写进任务的凭据

### 3.3 每任务的调度

每个任务可以独立设置，留空即沿用全局默认：

| 字段 | 含义 | 默认 |
| --- | --- | --- |
| 执行时刻 | `HH:MM`，例如 `08:00` | 继承全局「默认执行时刻」 |
| 周期 | 每天 / 每周几 / 每 N 天（1~30） | 每天 |
| 重试次数 | 当天失败后再试几次（0~5） | 3 |
| 重试间隔 | 两次重试之间隔几分钟（1~120） | 10 |
| 补跑窗口 | 错过了时刻，几小时内还能补（0~24） | 24 |

语义要点：

- **一个任务一天只跑一次**。跑过之后当天不再执行，第二天重新算。
- 补跑窗口截到**当日 24:00**。晚上 23:50 才开机的任务不会把昨天那次拖到今天。
- 「插件启动时立即巡检一次」只影响开机后什么时候算第一次，不参与补跑判定。
- 重试额度按任务隔离：一个任务的重试次数用完，不影响别的任务。

### 3.4 判定规则

| 字段 | 命中后果 |
| --- | --- |
| 已签到判定 | 记为「今日已签到」，不算失败 |
| 成功判定 | 记为成功 |
| 都不中 | 失败，响应前 200 字符写进日志 |

优先级：**先看已签到，再看成功**。

**HTTP 状态码优先**：非 2xx 直接按状态码判失败，绝不扫响应体子串。有些站点在响应体里塞随机
UUID，若实现成「响应体含 401 就判令牌过期」，大约每 175 次会有 1 次误判。

`contains` 够用且不会写错；需要精确匹配数字边界时用 `regex`，例如 `"code"\s*:\s*0\b`
（`\b` 防止把 `10001` 误判成 `0`）。

---

## 四、变量替换

URL、请求头、请求体、Cookie、Authorization 都支持：

| 占位符 | 替换成 |
| --- | --- |
| `${ts}` | 当前毫秒时间戳（13 位） |
| `${date}` | 当前日期 `2006-01-02` |
| `${token}` | 页面顶部「访问令牌」的值 |
| `${var_xxx}` | dbus 里 `checkin_var_xxx` 的值 |
| `${任意 chain 变量}` | 同一次 chain 里前面步骤 extract 出来的值 |

访问令牌单独存 dbus、不进 `tasks.json`，这样导出任务配置分享给别人时不会泄露。

---

## 五、页面怎么用

| 区域 | 能做什么 |
| --- | --- |
| 基本设定 | 启用开关、立即签到、查看日志、默认执行时刻、开机巡检、访问令牌 |
| 状态行 | 进程状态与上次执行日期，每 5 秒自动刷新 |
| 任务列表 | 任务名/id/类型、地址、启用/停用（点一下即可切换）、下次执行、上次结果、操作 |
| 编辑器 | 名称、类型、超时、Cookie、请求地址/方法/请求头/Authorization/请求体、步骤 JSON、判定规则、三组调度字段 |
| 底部提交 | 把页面上的所有改动写进路由器并重启主程序 |

- 「编辑」「新增任务」「从预设添加」都只是**改页面上的草稿**，点「取消」即丢弃，点「确定」才进列表。
- 「查看日志」弹层自己倒计时 6 秒关闭；点一下弹层背景会取消自动关闭、改成手动关闭。
- 「立即签到」点一次会全屏显示执行日志，跑完自动刷新页面。

---

## 六、故障排查

### 看日志

网页上「查看日志」，或 SSH 进去 `cat /tmp/upload/checkin_log.txt`。

日志以 `XU6J03M6` 结尾，这是软件中心前端判断「输出结束」的约定标记。主程序每轮执行结束
会自己补一个，所以「查看日志」每次都能看到最新内容。

### 状态显示异常

先查进程：`ps | grep checkin`。

进程在跑但网页显示不出来，说明脚本没能把结果回传给软件中心。回传通道是：脚本调
`http_response`，后者 `curl -X POST` 正文到 `http://127.0.0.1:3030/_resp/<id>`，
其中 `<id>` 是前端那次 AJAX 的随机数字（固件 `base.sh` 里 `ID=$1`）。

**两个坑，缺一个网页就是白屏/空白下拉框：**

- **方向**：回传必须 `POST` 到 `/_resp/<id>`，不能打印到 stdout。httpdb 只认这条通道。
- **转义**：httpdb 下发结果用的模板是 `{"result": "%s"}`，脚本正文被原样塞进那对双引号
  中间。所以回传 JSON 时正文里的 `"` 和换行必须转成 `\"` 和 `\n`，否则前端解析失败、
  `success` 回调根本不进。纯文本反而不能转义，否则页面上会出现一堆 `\"` 字面量。
  脚本里因此分两个函数：`web_reply` 走纯文本，`web_reply_json` 先 `json_escape`。

排查顺序：`ls -l /koolshare/scripts/base.sh` → `curl -s -X POST -d test http://127.0.0.1:3030/_resp/123`
→ `sh -x /koolshare/scripts/checkin_status.sh 123` → 网页 F12 看 `/_api/` 的 `result` 是不是裸引号多行串。

### 签到失败

日志里会打印响应前 200 字符。按顺序查：Cookie/令牌过期 → 成功判定写错 → 站点改接口 →
超时（默认 20 秒，可调大）。

### 手动跑一次

```sh
sh /koolshare/scripts/checkin_config.sh run
# 或直接跑二进制看更详细的输出
CHECKIN_LOG_FILE=/tmp/t.txt /koolshare/bin/checkin run 任务id
cat /tmp/t.txt
```

### 查任务配置

```sh
cat /koolshare/configs/checkin/tasks.json
ls -l /koolshare/configs/checkin/state.json
```

---

## 七、已知限制

1. **只有一套配色**。页面不跟随固件的 ASUSWRT/ROG/TUF/TS 皮肤变化——早先写过四套皮肤
   适配，但页面上没有任何切换入口，已整段删除。
2. **二进制经过 UPX 压缩**（约 1.9MB，原始约 6.8MB）。启动时在内存中解压，峰值内存约等于
   原始大小；RT-AX86U 有 1GB 内存，正常使用无压力。个别固件的安全策略会拦截「无 section
   header 的 ELF」，若启动失败且日志无输出，先怀疑这里，换成未压缩版即可。
3. **jffs 空间**。解压后占约 2MB，软件中心另留 2MB 安全余量，安装前 `df -h /jffs` 建议大于 5MB。
4. **dbus 单键长度上限未查到权威数字**。这是把任务拆成「每任务一个 dbus 键」而不是整份 JSON
   塞一个键的原因；顶部的访问令牌仍走 dbus，令牌超长可能被截断。
5. **`GOARM=7`**。真机执行报 `not found` 说明 CPU 需要 armv5，改 `GOARM=5` 重编。
6. **一任务一账号**。同一站点多个账号就建多个任务，各自填不同 Cookie。
7. **1.6 升级残留**。1.6 写下的 `state.json` 没有任务签名字段，若升级前已经踩过「删任务后
   新建复用旧 id、继承旧任务当天已跑记录」这个坑，升级后该任务可能当天不执行——对它点一次
   「立即签到」即可覆盖。
8. **签到属账号自动化**。接口信息来自第三方公开实现而非官方文档，站点随时可能改规则；
   执行频率已设为保守的每天一次，风险自行承担。
9. **配置校验失败时日志不指明是哪个任务/字段**（DEF-12，未修）。

---

## 八、路由器上的目录

```
/koolshare/
├── bin/checkin                     Go 静态二进制（ARM 32 位）
├── scripts/
│   ├── checkin_config.sh           启停 / 网页提交 / 手动执行
│   ├── checkin_status.sh           状态查询
│   ├── checkin_tasks.sh            预设 / 结果 / 计划 / dump
│   ├── checkin_platform.sh         平台检测
│   ├── checkin_lib.sh              兼容层（base.sh 缺失时兜底）
│   └── uninstall_checkin.sh        卸载
├── webs/Module_checkin.asp         网页
├── res/icon-checkin.png            图标
├── init.d/M72checkin.sh            开机启动软链
└── configs/checkin/                配置目录（700）
    ├── tasks.json                  任务定义（600，含 Cookie）
    └── state.json                  执行状态与历史（600，升 v2 后按任务存）
```

### 为什么任务存文件而不是只存 dbus

软件中心 httpdb 只给 `POST /_api/` 一个通道，它把请求里的 `fields` 逐项 `dbus set`
再调脚本，**脚本拿不到原始 POST 体**。所以网页提交的任务先落在 dbus 键上
（`checkin_task_ids` 索引 + 每任务一个 `checkin_task_<id>`），再由 `checkin_config.sh`
的 `sync_tasks_json` 汇总成 `tasks.json` 给 Go 程序读。

按索引取任务是为了能删除：httpdb 只能 `dbus set` 不能 `dbus remove`，不在索引里的残留键
会被自动清理。

`state.json` 是 v2 结构：每个任务一条状态（当天是否已跑、重试额度、最近结果、历史、签名），
1.6 从 1.5 的全局单条结构自动迁移。

---

## 九、源码与构建

Go 源码在 `checkin-src/`，零第三方依赖，100 个单元测试。

```sh
cd checkin-src
GOOS=linux GOARCH=arm GOARM=7 CGO_ENABLED=0 go build -trimpath -ldflags "-s -w" -o ../checkin/bin/checkin .
file ../checkin/bin/checkin
# ELF 32-bit LSB executable, ARM, EABI5 ... statically linked
cd .. && python3 build.py        # 打包含自检
```

---

## 十、真机验收清单

- [ ] 软件中心能看到「签到助手」条目，图标正常
- [ ] 点进去页面能打开，版本标签显示 `1.16 · 本系统由核桃制作`
- [ ] 状态行不再是「正在获取状态...」，显示 PID 与上次执行日期
- [ ] 「启用」开关能切换，提交后状态变成「运行正常（PID：xxx）」
- [ ] `ps | grep checkin` 能看到守护进程
- [ ] 「从预设添加」下拉里有「什么值得买」和「通用（空白模板）」
- [ ] 新增任务后点「取消」，列表不多一条；点「确定」才多一条
- [ ] 任务行「启用/停用」能点，点完提示「记得点提交」
- [ ] 「提交」后 `cat /koolshare/configs/checkin/tasks.json` 能看到任务，权限 `-rw-------`
- [ ] 「立即签到」有执行日志，且日志里能看到签到结果（成功 / 已签到 / 失败 + 原因）
- [ ] 日志滚到底能看到最新一轮（不是停在提交那一刻）
- [ ] 任务表「下次执行」有值，改周期后跟着变
- [ ] 把某任务的时刻改成近几分钟，等它自动跑一次，结果进历史
- [ ] 重启路由器，`ps | grep checkin` 进程自动起来
- [ ] 软件中心点卸载，进程消失、`/koolshare/configs/checkin` 被删、dbus 键清空
</content>
