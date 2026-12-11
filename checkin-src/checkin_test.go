package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// ---------- 变量替换 ----------

func TestExpand(t *testing.T) {
	os.Setenv("CHECKIN_TOKEN", "tok123")
	os.Setenv("CHECKIN_VAR_USER", "alice")
	defer os.Unsetenv("CHECKIN_TOKEN")
	defer os.Unsetenv("CHECKIN_VAR_USER")

	vars := map[string]string{"tk": "extracted"}

	if got := Expand("Bearer ${token}", vars); got != "Bearer tok123" {
		t.Errorf("token 替换失败：%q", got)
	}
	if got := Expand("${tk}", vars); got != "extracted" {
		t.Errorf("vars 替换失败：%q", got)
	}
	if got := Expand("${var_user}", vars); got != "alice" {
		t.Errorf("var_ 替换失败：%q", got)
	}
	// 未知变量原样保留
	if got := Expand("${unknown}", vars); got != "${unknown}" {
		t.Errorf("未知变量应原样保留：%q", got)
	}
	// 空串直接返回
	if got := Expand("", vars); got != "" {
		t.Errorf("空串应返回空串：%q", got)
	}
	// 时间戳是 13 位毫秒
	ts := Expand("${ts}", vars)
	if len(ts) != 13 {
		t.Errorf("${ts} 应为 13 位毫秒时间戳，得到 %q", ts)
	}
	// 日期格式
	if d := Expand("${date}", vars); len(d) != 10 || d[4] != '-' {
		t.Errorf("${date} 格式错误：%q", d)
	}
}

// ---------- 判定规则 ----------

func TestEvalMatch(t *testing.T) {
	cases := []struct {
		name string
		rule *MatchRule
		body string
		want bool
	}{
		{"contains 命中", &MatchRule{Type: "contains", Value: "10001"}, `{"code":10001}`, true},
		{"contains 未命中", &MatchRule{Type: "contains", Value: "10001"}, `{"code":0}`, false},
		{"regex 命中", &MatchRule{Type: "regex", Value: `"error_code"\s*:\s*0`}, `{"error_code":0,"data":1}`, true},
		{"regex 未命中", &MatchRule{Type: "regex", Value: `"error_code"\s*:\s*0`}, `{"error_code":1}`, false},
		{"regex 非法", &MatchRule{Type: "regex", Value: `[`}, `anything`, false},
		{"nil 规则", nil, `anything`, false},
		{"空值", &MatchRule{Type: "contains", Value: ""}, `anything`, false},
	}
	for _, c := range cases {
		if got := EvalMatch(c.rule, c.body); got != c.want {
			t.Errorf("%s：期望 %v，得到 %v", c.name, c.want, got)
		}
	}
}

// ---------- 判定优先级 ----------

func TestJudgePriority(t *testing.T) {
	step := Step{
		SuccessMatch: &MatchRule{Type: "contains", Value: `"code":0`},
		AlreadyMatch: &MatchRule{Type: "contains", Value: "10001"},
	}

	// already 优先于 success
	if st, _ := judge(step, `{"code":10001}`, 200); st != StatusAlready {
		t.Errorf("已签到应优先判定，得到 %v", st)
	}
	// success
	if st, _ := judge(step, `{"code":0}`, 200); st != StatusOK {
		t.Errorf("应判定成功，得到 %v", st)
	}
	// 都不命中 → 失败
	if st, _ := judge(step, `{"code":500}`, 200); st != StatusFail {
		t.Errorf("应判定失败，得到 %v", st)
	}
	// 401 → 失败且提示凭据
	st, msg := judge(step, `{"uuid":"401-abc"}`, 401)
	if st != StatusFail || !strings.Contains(msg, "凭据") {
		t.Errorf("401 应提示凭据失效，得到 %v / %s", st, msg)
	}
	// 关键回归：响应体里含 "401" 但状态码 200，不能被误判为鉴权失败
	if st, _ := judge(step, `{"code":0,"uuid":"401-abc"}`, 200); st != StatusOK {
		t.Errorf("响应体含 401 子串但状态码 200 时应判成功，得到 %v", st)
	}
	// 未配置规则时 2xx 视为成功
	if st, _ := judge(Step{}, `whatever`, 200); st != StatusOK {
		t.Errorf("无规则 2xx 应判成功，得到 %v", st)
	}
}

// ---------- 变量提取 ----------

func TestExtractValue(t *testing.T) {
	body := `{"data":{"token":"abc","list":[{"name":"x"}]},"count":3}`
	h := http.Header{}
	h.Set("X-Token", "from-header")

	cases := []struct {
		rule ExtractRule
		want string
		ok   bool
	}{
		{ExtractRule{Type: "json", Path: "data.token"}, "abc", true},
		{ExtractRule{Type: "json", Path: "data.list.0.name"}, "x", true},
		{ExtractRule{Type: "json", Path: "count"}, "3", true},
		{ExtractRule{Type: "json", Path: "data.missing"}, "", false},
		{ExtractRule{Type: "regex", Path: `"token":"([^"]+)"`}, "abc", true},
		{ExtractRule{Type: "header", Path: "X-Token"}, "from-header", true},
		{ExtractRule{Type: "header", Path: "X-None"}, "", false},
	}
	for _, c := range cases {
		got, ok := ExtractValue(c.rule, body, h)
		if ok != c.ok || got != c.want {
			t.Errorf("提取 %v：期望 (%q,%v)，得到 (%q,%v)", c.rule, c.want, c.ok, got, ok)
		}
	}
}

// ---------- 调度 ----------

// TestDue 已随 1.6 改为按任务的 taskDue（全局 Due 删除）。
// 原 1.5 的全局语义用例由 TestScheduleOf_* 覆盖，这里只留最小冒烟。
func TestDue(t *testing.T) {
	os.Setenv("CHECKIN_TIME", "08:00")
	defer os.Unsetenv("CHECKIN_TIME")

	today := time.Date(2026, 3, 1, 0, 0, 0, 0, time.Local)
	task := Task{ID: "a", Enable: true, Type: "http"}

	if due, _ := taskDue(task, &TaskState{}, today.Add(7*time.Hour+59*time.Minute)); due {
		t.Error("07:59 不应触发")
	}
	if due, _ := taskDue(task, &TaskState{}, today.Add(8*time.Hour)); !due {
		t.Error("08:00 应触发")
	}
	if due, _ := taskDue(task, &TaskState{}, today.Add(9*time.Hour)); !due {
		t.Error("09:00 应触发")
	}
	// 今天已跑过 → 不再触发
	if due, _ := taskDue(task, &TaskState{DoneDay: "2026-03-01"}, today.Add(9*time.Hour)); due {
		t.Error("今天已跑过不应重复触发")
	}
	// 昨天跑过 → 今天要跑
	if due, _ := taskDue(task, &TaskState{DoneDay: "2026-02-28"}, today.Add(9*time.Hour)); !due {
		t.Error("昨天跑过今天应触发")
	}
}

func TestRunTimeFallback(t *testing.T) {
	os.Setenv("CHECKIN_TIME", "垃圾")
	defer os.Unsetenv("CHECKIN_TIME")
	h, m := RunTime()
	if h != 8 || m != 0 {
		t.Errorf("非法时间应回落到 08:00，得到 %02d:%02d", h, m)
	}

	os.Setenv("CHECKIN_TIME", "23:45")
	h, m = RunTime()
	if h != 23 || m != 45 {
		t.Errorf("期望 23:45，得到 %02d:%02d", h, m)
	}

	os.Setenv("CHECKIN_TIME", "99:99")
	h, m = RunTime()
	if h != 8 || m != 0 {
		t.Errorf("越界时间应回落到 08:00，得到 %02d:%02d", h, m)
	}
}

func TestNextRun(t *testing.T) {
	os.Setenv("CHECKIN_TIME", "08:00")
	defer os.Unsetenv("CHECKIN_TIME")

	day := time.Date(2026, 3, 1, 0, 0, 0, 0, time.Local)
	// 今天还没到点 → 今天 08:00
	if got := NextRun(day.Add(7 * time.Hour)); got.Hour() != 8 || got.Day() != 1 {
		t.Errorf("期望今天 08:00，得到 %v", got)
	}
	// 已过点 → 明天 08:00
	if got := NextRun(day.Add(9 * time.Hour)); got.Hour() != 8 || got.Day() != 2 {
		t.Errorf("期望明天 08:00，得到 %v", got)
	}
}

// ---------- 配置 ----------

func TestLoadConfigMissing(t *testing.T) {
	dir := t.TempDir()
	cfg, err := LoadConfig(filepath.Join(dir, "nope.json"))
	if err != nil {
		t.Fatalf("文件不存在不应报错：%v", err)
	}
	if cfg.SchemaVersion != SchemaVersion {
		t.Errorf("应带默认 schema_version，得到 %d", cfg.SchemaVersion)
	}
}

func TestLoadConfigCorrupt(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "tasks.json")
	os.WriteFile(p, []byte("{ 这不是合法 JSON"), 0o600)

	cfg, err := LoadConfig(p)
	if err == nil {
		t.Error("损坏的配置应返回错误")
	}
	if cfg == nil || len(cfg.Tasks) != 0 {
		t.Error("损坏时应返回空配置")
	}
	if _, statErr := os.Stat(p + ".bak"); statErr != nil {
		t.Error("应生成 .bak 备份")
	}
}

func TestConfigRoundTrip(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "tasks.json")

	cfg := &Config{SchemaVersion: SchemaVersion, Tasks: []Task{{
		ID: "a", Name: "测试", Enable: true, Type: "http",
		Method: "GET", URL: "https://example.com",
	}}}
	if err := cfg.Save(p); err != nil {
		t.Fatalf("保存失败：%v", err)
	}
	st, _ := os.Stat(p)
	if st.Mode().Perm() != 0o600 {
		t.Errorf("配置文件权限应为 600，得到 %o", st.Mode().Perm())
	}

	got, err := LoadConfig(p)
	if err != nil {
		t.Fatalf("读取失败：%v", err)
	}
	if len(got.Tasks) != 1 || got.Tasks[0].ID != "a" {
		t.Error("往返后内容不一致")
	}
}

func TestMigrateFillsType(t *testing.T) {
	cfg := &Config{SchemaVersion: 1, Tasks: []Task{{ID: "x"}}}
	cfg.Migrate()
	if cfg.Tasks[0].Type != "http" {
		t.Errorf("缺 type 应补成 http，得到 %q", cfg.Tasks[0].Type)
	}
}

func TestValidate(t *testing.T) {
	cases := []struct {
		task Task
		ok   bool
	}{
		{Task{ID: "a", Type: "http", URL: "https://x"}, true},
		{Task{ID: "a", Type: "http"}, false},
		{Task{ID: "", Type: "http", URL: "https://x"}, false},
		{Task{ID: "a", Type: "chain", Steps: []Step{{URL: "https://x"}}}, true},
		{Task{ID: "a", Type: "chain"}, false},
		{Task{ID: "a", Type: "chain", Steps: []Step{{}}}, false},
		{Task{ID: "a", Type: "adapter", Adapter: "smzdm_app", Cookie: "sess=x"}, true},
		{Task{ID: "a", Type: "adapter", Cookie: "sess=x"}, false},
		{Task{ID: "a", Type: "adapter", Adapter: "nope", Cookie: "sess=x"}, false},
		{Task{ID: "a", Type: "adapter", Adapter: "smzdm_app"}, false},
		{Task{ID: "a", Type: "bogus", URL: "https://x"}, false},
	}
	for _, c := range cases {
		err := c.task.Validate()
		if (err == nil) != c.ok {
			t.Errorf("任务 %+v 校验结果不符：err=%v", c.task, err)
		}
	}
}

// ---------- HTTP 引擎（mock server）----------

func mockServer(t *testing.T, handler http.HandlerFunc) *httptest.Server {
	t.Helper()
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)
	return srv
}

func noopLog(string, ...interface{}) {}

func TestRunHTTP_SmzdmSuccess(t *testing.T) {
	srv := mockServer(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Referer") != "https://www.smzdm.com/" {
			t.Errorf("应带 Referer，得到 %q", r.Header.Get("Referer"))
		}
		if !strings.Contains(r.URL.RawQuery, "_=") {
			t.Errorf("应带时间戳参数，得到 %q", r.URL.RawQuery)
		}
		w.Write([]byte(`{"error_code":0,"error_msg":"","data":{"chk":"ok"}}`))
	})

	task := Task{
		ID: "smzdm", Name: "什么值得买", Type: "http", Method: "GET",
		URL: srv.URL + "/checkin?_=${ts}",
		Headers:      map[string]string{"Referer": "https://www.smzdm.com/"},
		SuccessMatch: &MatchRule{Type: "regex", Value: `"error_code"\s*:\s*0`},
		Timeout:      5,
	}
	res := RunTask(task, nil, noopLog)
	if res.Status != StatusOK {
		t.Errorf("应成功，得到 %v / %s", res.Status, res.Message)
	}
}

func TestRunHTTP_Timeout(t *testing.T) {
	srv := mockServer(t, func(w http.ResponseWriter, r *http.Request) {
		time.Sleep(2 * time.Second)
		w.Write([]byte(`{"code":0}`))
	})
	task := Task{
		ID: "slow", Name: "慢接口", Type: "http", Method: "GET",
		URL: srv.URL, Timeout: 1,
	}
	start := time.Now()
	res := RunTask(task, nil, noopLog)
	if res.Status != StatusFail {
		t.Errorf("超时应失败，得到 %v", res.Status)
	}
	if time.Since(start) > 1900*time.Millisecond {
		t.Errorf("超时未生效，耗时 %v", time.Since(start))
	}
}

func TestRunHTTP_401(t *testing.T) {
	srv := mockServer(t, func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(401)
		w.Write([]byte(`{"msg":"unauthorized"}`))
	})
	task := Task{ID: "x", Type: "http", URL: srv.URL, Timeout: 5}
	res := RunTask(task, nil, noopLog)
	if res.Status != StatusFail || !strings.Contains(res.Message, "凭据") {
		t.Errorf("401 应提示凭据失效，得到 %v / %s", res.Status, res.Message)
	}
}

// ---------- 扩展性验证：不改引擎，新增 chain 任务 ----------

func TestRunChain_LoginThenCheckin(t *testing.T) {
	srv := mockServer(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/login":
			var req map[string]string
			json.NewDecoder(r.Body).Decode(&req)
			if req["user"] != "alice" {
				t.Errorf("应带上变量替换后的用户名，得到 %q", req["user"])
			}
			w.Write([]byte(`{"data":{"token":"secret-token"}}`))
		case "/checkin":
			if r.Header.Get("Authorization") != "Bearer secret-token" {
				t.Errorf("第二步应引用第一步提取的 token，得到 %q", r.Header.Get("Authorization"))
			}
			w.Write([]byte(`{"ok":true,"credit":100}`))
		default:
			w.WriteHeader(404)
		}
	})
	os.Setenv("CHECKIN_VAR_USER", "alice")
	defer os.Unsetenv("CHECKIN_VAR_USER")

	task := Task{
		ID: "chain1", Name: "先登录再签到", Type: "chain", Timeout: 5,
		Steps: []Step{
			{
				Name: "login", Method: "POST", URL: srv.URL + "/login",
				Headers: map[string]string{"Content-Type": "application/json"},
				Body:    `{"user":"${var_user}"}`,
				Extract: []ExtractRule{{Var: "tk", Type: "json", Path: "data.token"}},
			},
			{
				Name: "checkin", Method: "POST", URL: srv.URL + "/checkin",
				Auth:         "Bearer ${tk}",
				SuccessMatch: &MatchRule{Type: "contains", Value: `"ok":true`},
			},
		},
	}
	res := RunTask(task, nil, noopLog)
	if res.Status != StatusOK {
		t.Errorf("chain 任务应成功，得到 %v / %s", res.Status, res.Message)
	}
}

func TestRunChain_ExtractFails(t *testing.T) {
	srv := mockServer(t, func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte(`{"data":{}}`))
	})
	task := Task{
		ID: "chain2", Type: "chain", Timeout: 5,
		Steps: []Step{{
			URL:     srv.URL,
			Extract: []ExtractRule{{Var: "tk", Type: "json", Path: "data.token"}},
		}},
	}
	res := RunTask(task, nil, noopLog)
	if res.Status != StatusFail || !strings.Contains(res.Message, "提取变量") {
		t.Errorf("提取失败应报错，得到 %v / %s", res.Status, res.Message)
	}
}

// ---------- 预设 ----------

func TestPresetsValid(t *testing.T) {
	ps := Presets()
	if len(ps) != 2 {
		t.Fatalf("预设应为 smzdm + generic 共 2 条，得到 %d", len(ps))
	}
	seen := map[string]bool{}
	for _, p := range ps {
		if seen[p.Key] {
			t.Errorf("预设 key 重复：%s", p.Key)
		}
		seen[p.Key] = true
		if p.Title == "" || p.Hint == "" {
			t.Errorf("预设 %s 缺标题或说明", p.Key)
		}
		if err := p.Task.Validate(); err != nil {
			t.Errorf("预设 %s 的任务不合法：%v", p.Key, err)
		}
	}
	for _, want := range []string{"smzdm", "generic"} {
		if !seen[want] {
			t.Errorf("缺少预设：%s", want)
		}
	}
	if seen["workbuddy"] {
		t.Error("workbuddy 预设应已删除")
	}
}

// ---------- 状态 ----------

func TestStateHistoryTrim(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "state.json")
	s := &State{LastRunDate: "2026-03-01"}
	for i := 0; i < 50; i++ {
		s.History = append(s.History, Result{TaskID: "t"})
	}
	if err := s.Save(p); err != nil {
		t.Fatalf("保存失败：%v", err)
	}
	got := LoadState(p)
	if len(got.History) != 30 {
		t.Errorf("历史应截断到 30 条，得到 %d", len(got.History))
	}
}

// ---------- 日志 ----------

func TestLoggerEndMarker(t *testing.T) {
	dir := t.TempDir()
	os.Setenv("CHECKIN_LOG_FILE", filepath.Join(dir, "log.txt"))
	defer os.Unsetenv("CHECKIN_LOG_FILE")

	l := NewLogger()
	l.Reset()
	l.Write("第一行")
	l.Write("第二行")
	l.Finish()

	data, err := os.ReadFile(filepath.Join(dir, "log.txt"))
	if err != nil {
		t.Fatalf("读日志失败：%v", err)
	}
	text := string(data)
	if !strings.Contains(text, "第一行") || !strings.Contains(text, "第二行") {
		t.Error("日志内容缺失")
	}
	if !strings.HasSuffix(strings.TrimSpace(text), "XU6J03M6") {
		t.Errorf("日志必须以 XU6J03M6 结尾，实际：%q", text)
	}
}

func TestLoggerTruncate(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "log.txt")
	os.Setenv("CHECKIN_LOG_FILE", p)
	defer os.Unsetenv("CHECKIN_LOG_FILE")

	// 先塞一个超大文件
	big := strings.Repeat("填充行填充行填充行填充行填充行\n", 5000)
	os.WriteFile(p, []byte(big), 0o644)

	l := NewLogger()
	l.Write("触发截断")

	st, _ := os.Stat(p)
	if st.Size() > logMaxBytes {
		t.Errorf("应截断到 %d 字节以下，实际 %d", logMaxBytes, st.Size())
	}
}
