package main

import (
	"crypto/md5"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"math/rand"
	"net/http"
	"net/url"
	"os"
	"sort"
	"strconv"
	"strings"
	"time"
)

// smzdm App 端常量。
//
// 这些值来自 App 客户端本身（公开可查），不是密钥：
//   - 改 smzdmAppVersion 必须同步改 Cookie 里的 v / device_smzdm_version_code
//   - 改 signKey 会导致签名失败（服务端返回 "check Sign Fail"）
const (
	smzdmAppVersion = "11.1.98"
	smzdmVersionNum = "1198"
	smzdmEndpoint   = "https://user-api.smzdm.com/checkin"
	// signKey 是 smzdm App 端的签名常量，从参考实现取得。
	// 它出现在客户端二进制里，不具保密性；改动会导致签名失效。
	signKey = "apr1$AwP!wRRT$gJ/q.X24poeBInlUJC"
)

// smzdmAdapter 实现什么值得买 App 端签到。
type smzdmAdapter struct{}

func (smzdmAdapter) Name() string { return "smzdm_app" }

// Validate 只做静态检查：没有 Cookie 一定签不了。
func (smzdmAdapter) Validate(t Task) error {
	if strings.TrimSpace(t.Cookie) == "" {
		return fmt.Errorf("smzdm 任务 %s 需要 Cookie", t.ID)
	}
	return nil
}

// Prepare 构造签名后的签到请求。
//
// 顺序很重要：先取服务端时间，再签名，最后才构造请求。
// 容差仅约 2 分钟（实测 60s 过、180s 不过），所以时间必须来自服务端。
func (a smzdmAdapter) Prepare(t Task, vars map[string]string) (*http.Request, error) {
	// 用户从浏览器复制的 Cookie 常带换行，HTTP 头里含换行会直接构造失败。
	cookie := strings.NewReplacer("\r", "", "\n", "").Replace(Expand(t.Cookie, vars))
	if strings.TrimSpace(cookie) == "" {
		return nil, fmt.Errorf("Cookie 为空")
	}
	cookie = toAppCookie(cookie)

	serverTime := serverTimeOrLocal()

	params := map[string]string{
		"weixin":           "1",
		"basic_v":          "0",
		"f":                "android",
		"v":                smzdmAppVersion,
		"time":             strconv.FormatInt(serverTime.Unix()*1000, 10),
		"zhuanzai_ab":      "",
		"touchstone_event": "",
		"sk":               "1",
		"token":            cookieValue(cookie, "sess"),
		"captcha":          "",
	}
	// sign 绝不能进待签名 map：它会自指，导致签名永远不匹配。
	params["sign"] = SignParams(params)

	form := url.Values{}
	for k, v := range params {
		form.Set(k, v)
	}

	req, err := http.NewRequest(http.MethodPost, smzdmEndpoint, strings.NewReader(form.Encode()))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	// 不要手动设 Accept-Encoding: gzip！
	// Go 的 Transport 只在「自己加的」gzip 上做透明解压；一旦手动设置，
	// 它会认为调用方要自己处理，于是把 gzip 原始字节交给上层。
	// 实测后果：响应体变成二进制乱码，日志里是「响应解析失败：\x1f\x8b...」，
	// 完全看不出真实原因。交给 Transport 自动协商即可（它加的就是 gzip）。
	req.Header.Set("request_key", requestKey())
	req.Header.Set("Cookie", cookie)
	req.Header.Set("User-Agent", smzdmUA())
	return req, nil
}

// Judge 按 §4.5 的判定表给出结论。
//
// 这是根除 A0 的关键：不再从 add_point 之类间接字段猜，
// 而是读服务端明确表态的 is_signed_today。
func (smzdmAdapter) Judge(t Task, body string, code int) (Status, string) {
	if code < 200 || code >= 300 {
		return StatusFail, fmt.Sprintf("HTTP %d：%s", code, snippet(body))
	}

	var resp struct {
		ErrorCode flexString      `json:"error_code"`
		ErrorMsg  string          `json:"error_msg"`
		Data      json.RawMessage `json:"data"`
	}
	if err := json.Unmarshal([]byte(body), &resp); err != nil {
		return StatusFail, "响应解析失败：" + snippet(body)
	}
	if string(resp.ErrorCode) != "0" {
		msg := strings.TrimSpace(resp.ErrorMsg)
		if msg == "" {
			msg = "(无 error_msg)"
		}
		return StatusFail, fmt.Sprintf("error_code=%s：%s", resp.ErrorCode, msg)
	}

	// data 在签名失败时是 []（array），这里忽略解析错误即可。
	var data struct {
		IsSignedToday flexString `json:"is_signed_today"`
	}
	_ = json.Unmarshal(resp.Data, &data)

	switch string(data.IsSignedToday) {
	case "0":
		return StatusOK, "签到成功"
	case "1":
		return StatusAlready, "今日已签到"
	default:
		// 保守：服务端没给 is_signed_today 时按成功算，但在文案里标注，
		// 避免下次排查时把「没有该字段」误读成「确认成功」。
		return StatusOK, "签到成功（响应无 is_signed_today 字段）"
	}
}

// flexString 接受 JSON 字符串或数字，统一成字符串。
//
// smzdm 的 error_code 在成功时是 "0"（字符串），签名失败时是 -1（数字）。
// 若用 string 字段解码，遇到数字会整个 Unmarshal 失败，
// 表现成「响应解析错误」而非「签名失败」——排查方向会完全跑偏。
type flexString string

func (f *flexString) UnmarshalJSON(b []byte) error {
	s := strings.TrimSpace(string(b))
	if s == "null" {
		*f = ""
		return nil
	}
	s = strings.Trim(s, `"`)
	*f = flexString(s)
	return nil
}

// SignParams 按 smzdm 规则对参数签名。
//
// 规则（顺序不可变）：
//  1. 丢弃 value 为空的项
//  2. key 升序排序
//  3. 拼 k=v&k=v
//  4. 去空格
//  5. 追加 &key=<signKey>
//  6. MD5 取大写 hex
//
// 纯函数，无网络依赖，可直接单测。
//
// 排序用 sort.Strings（字节序）。当前所有 key 都是 ASCII，
// 与 JS 的 UTF-16 码元序结果一致。若将来引入非 ASCII 参数名，必须重新验证。
func SignParams(params map[string]string) string {
	keys := make([]string, 0, len(params))
	for k, v := range params {
		if v != "" {
			keys = append(keys, k)
		}
	}
	sort.Strings(keys)

	var sb strings.Builder
	for i, k := range keys {
		if i > 0 {
			sb.WriteByte('&')
		}
		sb.WriteString(k)
		sb.WriteByte('=')
		sb.WriteString(params[k])
	}

	raw := strings.ReplaceAll(sb.String(), " ", "") + "&key=" + signKey
	sum := md5.Sum([]byte(raw))
	return strings.ToUpper(hex.EncodeToString(sum[:]))
}

// toAppCookie 把网页 Cookie 转成 App 端 Cookie。
//
// 这 8 个字段是 App 请求的特征值。实测在「已签到」状态下不改写也能成功，
// 但「未签到」状态未验证，故保守实现（见 docs/02-架构.md §4.1-B）。
func toAppCookie(cookie string) string {
	c := strings.NewReplacer("iphone", "android", "iPhone", "Android").Replace(cookie)
	fields := [][2]string{
		{"v", smzdmAppVersion},
		{"device_smzdm_version_code", smzdmVersionNum},
		{"device_system_version", "10.0"},
		{"apk_partner_name", "smzdm_download"},
		{"partner_name", "smzdm_download"},
		{"device_smzdm", "android"},
		{"f", "android"},
		{"basic_v", "0"},
	}
	for _, kv := range fields {
		c = setCookieValue(c, kv[0], kv[1])
	}
	return c
}

// setCookieValue 设置/替换单个 Cookie 值。字段不存在时追加，存在时原地替换。
func setCookieValue(cookie, name, value string) string {
	parts := strings.Split(cookie, ";")
	for i, p := range parts {
		kv := strings.SplitN(strings.TrimSpace(p), "=", 2)
		if len(kv) == 2 && kv[0] == name {
			parts[i] = " " + name + "=" + value
			return strings.Join(parts, ";")
		}
	}
	if strings.TrimSpace(cookie) == "" {
		return name + "=" + value
	}
	return cookie + "; " + name + "=" + value
}

// cookieValue 取 Cookie 里的某个字段值，不存在返回空串。
//
// 值要 TrimSpace：用户从浏览器复制时常出现 "sess= ABC " 这种带空格的形态，
// 而 token 会直接进签名串，多一个空格签名就错。
func cookieValue(cookie, name string) string {
	for _, part := range strings.Split(cookie, ";") {
		kv := strings.SplitN(strings.TrimSpace(part), "=", 2)
		if len(kv) == 2 && kv[0] == name {
			return strings.TrimSpace(kv[1])
		}
	}
	return ""
}

// requestKey 生成 8 位随机数 + 10 位秒级时间戳。
// 实测缺失此头会返回「主页君较忙」，是必需项。
func requestKey() string {
	return strconv.FormatInt(rand.Int63n(90000000)+10000000, 10) +
		strconv.FormatInt(time.Now().Unix(), 10)
}

func smzdmUA() string {
	return "smzdm_android_V" + smzdmAppVersion +
		" rv:" + smzdmVersionNum + " (Redmi Note 3;Android10.0;zh)smzdmapp"
}

// serverTimeOrLocal 取服务端时间，失败时回落本机时间。
//
// 容差仅约 2 分钟，所以失败回落必须写进日志——否则签名会以
// 「主页君较忙」这种完全误导的文案失败，排查会走错方向。
func serverTimeOrLocal() time.Time {
	t, err := fetchServerTimeFn(httpClient)
	if err == nil {
		return t
	}
	logOnce("WARN 取服务端时间失败（%v），回落本机时间 %s；路由器无 RTC 时签名可能因时间偏差失败",
		err, time.Now().Format("2006-01-02 15:04:05"))
	return time.Now()
}

// logOnce 把适配器内部告警写到标准错误。
// 适配器契约里没有 logf，用 stderr 保证信息不丢（daemon 会把 stderr 重定向到日志）。
func logOnce(format string, args ...interface{}) {
	fmt.Fprintf(os.Stderr, "[smzdm] "+format+"\n", args...)
}

// fetchServerTimeFn 是 fetchServerTime 的间接引用，供单测注入固定时间。
// Prepare 的真实行为依赖网络，若不注入，Prepare 就没法在离线单测里验证，
// 而「签名 + 参数 + 头」恰好是最该被断言的部分。
var fetchServerTimeFn = fetchServerTime

// fetchServerTime 从响应头 Date 取服务端时间。
//
// 不用 /get_server_time 接口：实测该接口 404，先试它只会多一次无效请求。
func fetchServerTime(client *http.Client) (time.Time, error) {
	var lastErr error
	for _, u := range []string{smzdmEndpoint, "https://www.smzdm.com/"} {
		req, err := http.NewRequest(http.MethodHead, u, nil)
		if err != nil {
			lastErr = err
			continue
		}
		resp, err := client.Do(req)
		if err != nil {
			lastErr = err
			continue
		}
		resp.Body.Close()
		if d := resp.Header.Get("Date"); d != "" {
			if t, err := http.ParseTime(d); err == nil {
				return t, nil
			}
			lastErr = fmt.Errorf("Date 头无法解析：%q", d)
			continue
		}
		lastErr = fmt.Errorf("%s 无 Date 头", u)
	}
	if lastErr == nil {
		lastErr = fmt.Errorf("没有可用的时间来源")
	}
	return time.Time{}, lastErr
}

func init() {
	adapters[smzdmAdapter{}.Name()] = smzdmAdapter{}
}
