package main

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"
)

// Status 是一次任务执行的结果分类。
type Status string

const (
	StatusOK      Status = "ok"      // 签到成功
	StatusAlready Status = "already" // 今日已签到
	StatusFail    Status = "fail"    // 失败
)

// Result 是一次任务执行结果。
type Result struct {
	TaskID   string `json:"task_id"`
	TaskName string `json:"task_name"`
	Status   Status `json:"status"`
	Message  string `json:"message"`
	Time     string `json:"time"`
}

var httpClient = &http.Client{
	Timeout: 30 * time.Second,
	// 不跟随重定向到其他域名时保留方法语义；这里简单跟随即可
	CheckRedirect: func(req *http.Request, via []*http.Request) error {
		if len(via) >= 5 {
			return fmt.Errorf("重定向次数过多")
		}
		return nil
	},
}

// RunTask 按类型分发执行。
func RunTask(t Task, vars map[string]string, logf func(string, ...interface{})) Result {
	res := Result{
		TaskID:   t.ID,
		TaskName: t.Name,
		Time:     time.Now().Format("2006-01-02 15:04:05"),
	}
	if err := t.Validate(); err != nil {
		res.Status, res.Message = StatusFail, err.Error()
		return res
	}
	timeout := t.Timeout
	if timeout <= 0 {
		timeout = 20
	}

	switch t.Type {
	case "http":
		res.Status, res.Message = runHTTP(t.PrimaryStep(), timeout, vars, logf)
	case "chain":
		res.Status, res.Message = runChain(t, timeout, vars, logf)
	case "adapter":
		res.Status, res.Message = runAdapter(t, timeout, vars, logf)
	default:
		res.Status, res.Message = StatusFail, "不支持的任务类型："+t.Type
	}
	return res
}

// doRequest 发一次请求，返回响应体与响应头。
func doRequest(s Step, timeout int, vars map[string]string) (string, http.Header, int, error) {
	method := strings.ToUpper(strings.TrimSpace(s.Method))
	if method == "" {
		method = "GET"
	}
	url := Expand(s.URL, vars)
	body := Expand(s.Body, vars)

	var reader io.Reader
	if body != "" {
		reader = strings.NewReader(body)
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(timeout)*time.Second)
	defer cancel()

	req, err := http.NewRequestWithContext(ctx, method, url, reader)
	if err != nil {
		return "", nil, 0, err
	}
	for k, v := range s.Headers {
		req.Header.Set(k, Expand(v, vars))
	}
	if c := Expand(s.Cookie, vars); c != "" {
		req.Header.Set("Cookie", c)
	}
	if a := Expand(s.Auth, vars); a != "" {
		req.Header.Set("Authorization", a)
	}
	if req.Header.Get("User-Agent") == "" {
		req.Header.Set("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36")
	}

	resp, err := httpClient.Do(req)
	if err != nil {
		return "", nil, 0, err
	}
	defer resp.Body.Close()

	// 限制读取 1MB，防止异常响应吃满内存
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return "", nil, resp.StatusCode, err
	}
	return string(raw), resp.Header, resp.StatusCode, nil
}

// runHTTP 执行单次请求任务。
func runHTTP(s Step, timeout int, vars map[string]string, logf func(string, ...interface{})) (Status, string) {
	body, _, code, err := doRequest(s, timeout, vars)
	if err != nil {
		return StatusFail, "请求失败：" + err.Error()
	}
	return judge(s, body, code)
}

// judge 按 already → success → 失败 的优先级判定。
//
// 注意：鉴权失败一律看 HTTP 状态码，不扫响应体子串。
// 参考实现曾用 grep "401" 扫响应体，而响应体里带随机 UUID，
// 约 0.57%/次 会因 UUID 恰好含 "401" 被误判为令牌过期。
func judge(s Step, body string, code int) (Status, string) {
	if code < 200 || code >= 300 {
		if code == 401 || code == 403 {
			return StatusFail, fmt.Sprintf("HTTP %d：凭据可能已失效，请重新获取 Cookie/token", code)
		}
		return StatusFail, fmt.Sprintf("HTTP %d：%s", code, snippet(body))
	}
	if EvalMatch(s.AlreadyMatch, body) {
		return StatusAlready, "今日已签到"
	}
	if EvalMatch(s.SuccessMatch, body) {
		return StatusOK, "签到成功"
	}
	// 没配判定规则时，2xx 即视为成功
	if s.SuccessMatch == nil && s.AlreadyMatch == nil {
		return StatusOK, "HTTP " + fmt.Sprint(code) + "（未配置判定规则，按状态码判定）"
	}
	return StatusFail, "响应未命中成功关键字：" + snippet(body)
}

// runAdapter 执行内置适配器任务。
//
// 引擎与适配器的分工：适配器负责「怎么构造、怎么判定」，
// 引擎负责「怎么发、超时多久、错误怎么归类」。这样新增站点只加一个文件。
func runAdapter(t Task, timeout int, vars map[string]string, logf func(string, ...interface{})) (Status, string) {
	a, ok := lookupAdapter(t.Adapter)
	if !ok {
		return StatusFail, "未知适配器：" + t.Adapter
	}
	req, err := a.Prepare(t, vars)
	if err != nil {
		return StatusFail, "构造请求失败：" + err.Error()
	}

	body, code, err := doPreparedRequest(req, timeout)
	if err != nil {
		return StatusFail, "请求失败：" + err.Error()
	}
	return a.Judge(t, body, code)
}

// doPreparedRequest 发送一个已构造好的请求，返回响应体与状态码。
//
// 与 doRequest 的区别：不负责构造，只负责发送与读体。
// 复用同一个 httpClient（含 30s 总超时与重定向上限）与 1MB 读取上限。
func doPreparedRequest(req *http.Request, timeout int) (string, int, error) {
	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(timeout)*time.Second)
	defer cancel()
	req = req.WithContext(ctx)

	resp, err := httpClient.Do(req)
	if err != nil {
		return "", 0, err
	}
	defer resp.Body.Close()

	raw, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return "", resp.StatusCode, err
	}
	return string(raw), resp.StatusCode, nil
}

// runChain 按顺序执行多步请求，前一步的 extract 结果供后续步骤引用。
func runChain(t Task, timeout int, vars map[string]string, logf func(string, ...interface{})) (Status, string) {
	local := map[string]string{}
	for k, v := range vars {
		local[k] = v
	}
	var lastBody string
	var lastCode int
	var lastStep Step

	for i, s := range t.Steps {
		name := s.Name
		if name == "" {
			name = fmt.Sprintf("第 %d 步", i+1)
		}
		body, header, code, err := doRequest(s, timeout, local)
		if err != nil {
			return StatusFail, fmt.Sprintf("%s 请求失败：%v", name, err)
		}
		if code < 200 || code >= 300 {
			if code == 401 || code == 403 {
				return StatusFail, fmt.Sprintf("%s 返回 HTTP %d：凭据可能已失效", name, code)
			}
			return StatusFail, fmt.Sprintf("%s 返回 HTTP %d：%s", name, code, snippet(body))
		}
		for _, r := range s.Extract {
			if v, ok := ExtractValue(r, body, header); ok {
				local[r.Var] = v
				logf("  提取变量 %s 成功", r.Var)
			} else {
				return StatusFail, fmt.Sprintf("%s 提取变量 %s 失败", name, r.Var)
			}
		}
		lastBody, lastCode, lastStep = body, code, s
	}

	if lastStep.SuccessMatch == nil && lastStep.AlreadyMatch == nil {
		return StatusOK, "全部步骤完成（未配置判定规则）"
	}
	return judge(lastStep, lastBody, lastCode)
}

// snippet 截取响应前 200 字符，避免日志被大响应撑爆。
func snippet(s string) string {
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.TrimSpace(s)
	r := []rune(s)
	if len(r) > 200 {
		return string(r[:200]) + "..."
	}
	return s
}
