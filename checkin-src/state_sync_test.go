package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// ---------- DEF-16 / DEF-17：state 落盘与 id 复用防线 ----------

// 复用 id 的新任务必须当天真的执行，不能继承被删任务的 done_day。
func TestRunDueTasks_ReusedIDRunsSameDay(t *testing.T) {
	dir := t.TempDir()
	cfgPath := filepath.Join(dir, "tasks.json")
	statePath := filepath.Join(dir, "state.json")
	os.Setenv("CHECKIN_LOG_FILE", filepath.Join(dir, "log.txt"))
	os.Setenv("CHECKIN_TIME", "08:00")
	defer os.Unsetenv("CHECKIN_LOG_FILE")
	defer os.Unsetenv("CHECKIN_TIME")

	// 被删掉的旧任务：id=task2，名字 W48X，URL 指向旧目标。
	oldTask := Task{ID: "task2", Name: "W48X", Enable: true, Type: "http",
		Method: "GET", URL: "http://old.example/w48x", Time: "08:00"}
	// 新建任务恰好拿到同一个 id：名字与 URL 都不同（真机复现里的实际情况）。
	newTask := Task{ID: "task2", Name: "W48Y", Enable: true, Type: "http",
		Method: "GET", URL: "http://new.example/w48y", Time: "08:00"}

	cfg := &Config{SchemaVersion: SchemaVersion, Tasks: []Task{newTask}}
	if err := cfg.Save(cfgPath); err != nil {
		t.Fatal(err)
	}
	// 磁盘上残留旧任务的执行记录（1.7 迁移前的 1.6 文件没有 sig 字段）。
	if err := (&State{SchemaVersion: StateSchemaVersion, Tasks: map[string]*TaskState{
		"task2": {DoneDay: "2026-03-01", LastOK: "2026-03-01", LastStatus: "ok",
			LastAttempt: "2026-03-01 08:00:03", Sig: taskSignature(oldTask)},
	}}).Save(statePath); err != nil {
		t.Fatal(err)
	}

	var executed []string
	oldRun := runTaskFn
	runTaskFn = func(task Task, vars map[string]string, logf func(string, ...interface{})) Result {
		executed = append(executed, task.ID)
		return Result{TaskID: task.ID, TaskName: task.Name, Status: StatusOK, Message: "ok"}
	}
	t.Cleanup(func() { runTaskFn = oldRun })

	runDueTasks(cfgPath, statePath, NewLogger(), schedAt(2026, 3, 1, 8, 5))

	if len(executed) != 1 || executed[0] != "task2" {
		t.Fatalf("复用 id 的新任务当天必须执行，实际执行：%v", executed)
	}
	st := LoadState(statePath)
	ts := st.Tasks["task2"]
	if ts == nil || ts.DoneDay != "2026-03-01" {
		t.Fatalf("新任务应写入自己的 done_day，实际：%+v", ts)
	}
	if ts.LastAttempt == "2026-03-01 08:00:03" {
		t.Error("last_attempt 仍是旧任务的时间戳，说明记录没有重置")
	}
	if log := readLog(t, dir); !strings.Contains(log, "已按新任务重新起算") {
		t.Errorf("重置必须留下日志（不能静默），实际日志：%q", log)
	}
}

// 删除任务后，prune 的结果必须落盘：state.json 里不能留孤儿键，
// 也不能留孤儿历史。DEF-16 的温床就是「prune 只在内存生效」。
func TestRunDueTasks_PrunePersistsToDisk(t *testing.T) {
	dir := t.TempDir()
	cfgPath := filepath.Join(dir, "tasks.json")
	statePath := filepath.Join(dir, "state.json")
	os.Setenv("CHECKIN_LOG_FILE", filepath.Join(dir, "log.txt"))
	os.Setenv("CHECKIN_TIME", "08:00")
	defer os.Unsetenv("CHECKIN_LOG_FILE")
	defer os.Unsetenv("CHECKIN_TIME")

	// 配置里只剩 A，A 的时刻在晚上（本轮不跑）。
	cfg := &Config{SchemaVersion: SchemaVersion, Tasks: []Task{
		{ID: "a", Name: "A", Enable: true, Type: "http", URL: "http://x/a", Time: "20:30"},
	}}
	if err := cfg.Save(cfgPath); err != nil {
		t.Fatal(err)
	}
	// 状态里还留着已删任务的条目与历史。
	if err := (&State{SchemaVersion: StateSchemaVersion,
		Tasks: map[string]*TaskState{
			"a":     {DoneDay: "2026-03-01", Sig: ""},
			"ghost": {DoneDay: "2026-03-01", LastStatus: "ok", LastAttempt: "2026-03-01 07:00:00"},
		},
		History: []Result{
			{TaskID: "ghost", Status: StatusOK, Time: "2026-03-01 07:00:00"},
		},
	}).Save(statePath); err != nil {
		t.Fatal(err)
	}

	runDueTasks(cfgPath, statePath, NewLogger(), schedAt(2026, 3, 1, 8, 5))

	// 关键：本轮没有任何任务执行，落盘不能被「有任务跑过」这个条件挡住。
	st := LoadState(statePath)
	if _, ok := st.Tasks["ghost"]; ok {
		t.Error("已删任务的孤儿键必须被清掉并落盘（DEF-17）")
	}
	for _, h := range st.History {
		if h.TaskID == "ghost" {
			t.Error("已删任务的历史也应一并清掉")
		}
	}
	if _, ok := st.Tasks["a"]; !ok {
		t.Error("存活任务的记录不能被误删")
	}
}

// 状态没有变化时不能写盘：一天 2880 个 tick，重复写文件在路由器上是纯噪音。
func TestRunDueTasks_NoWriteWhenStateUnchanged(t *testing.T) {
	dir := t.TempDir()
	cfgPath := filepath.Join(dir, "tasks.json")
	statePath := filepath.Join(dir, "state.json")
	os.Setenv("CHECKIN_LOG_FILE", filepath.Join(dir, "log.txt"))
	os.Setenv("CHECKIN_TIME", "08:00")
	defer os.Unsetenv("CHECKIN_LOG_FILE")
	defer os.Unsetenv("CHECKIN_TIME")

	cfg := &Config{SchemaVersion: SchemaVersion, Tasks: []Task{
		{ID: "a", Name: "A", Enable: true, Type: "http", URL: "http://x/a", Time: "20:30"},
	}}
	if err := cfg.Save(cfgPath); err != nil {
		t.Fatal(err)
	}

	// 第一次 tick 会补齐 v2 结构 / 签名，之后状态进入稳定期。
	runDueTasks(cfgPath, statePath, NewLogger(), schedAt(2026, 3, 1, 8, 0))

	before, err := os.Stat(statePath)
	if err != nil {
		t.Fatalf("首轮应落盘：%v", err)
	}
	beforeData, err := os.ReadFile(statePath)
	if err != nil {
		t.Fatal(err)
	}

	now := schedAt(2026, 3, 1, 8, 0)
	for i := 0; i < 100; i++ {
		now = now.Add(30 * time.Second) // 一直在 A 的执行时刻之前，不会有任务到期
		runDueTasks(cfgPath, statePath, NewLogger(), now)
	}

	after, err := os.Stat(statePath)
	if err != nil {
		t.Fatalf("state.json 不该消失：%v", err)
	}
	if !after.ModTime().Equal(before.ModTime()) {
		t.Errorf("状态没变却写盘了：mtime %v → %v", before.ModTime(), after.ModTime())
	}
	afterData, err := os.ReadFile(statePath)
	if err != nil {
		t.Fatal(err)
	}
	if string(afterData) != string(beforeData) {
		t.Error("state.json 内容发生了变化，但本轮不该有任何状态改变")
	}
}

// 指纹只认「判别身份」的字段：换 Cookie / 改时刻 / 改周期仍是同一个任务。
func TestTaskSignature_IdentityOnly(t *testing.T) {
	base := Task{ID: "t1", Name: "京东", Enable: true, Type: "http",
		Method: "GET", URL: "http://x/y", Cookie: "a=1", Time: "08:00"}

	same := []Task{
		func() Task { v := base; v.Cookie = "b=2"; return v }(),
		func() Task { v := base; v.Time = "09:30"; return v }(),
		func() Task { v := base; v.Freq = "weekly"; v.Weekdays = []int{1, 3}; return v }(),
		func() Task { v := base; v.Enable = false; return v }(),
		func() Task { v := base; v.RetryTimes = intPtr(5); return v }(),
	}
	for i, v := range same {
		if taskSignature(v) != taskSignature(base) {
			t.Errorf("同一切身任务（改动 %d）应得到同一签名", i)
		}
	}

	diff := []Task{
		func() Task { v := base; v.URL = "http://x/z"; return v }(),
		func() Task { v := base; v.Name = "京东2"; return v }(),
		func() Task { v := base; v.Adapter = "smzdm_app"; return v }(),
		func() Task { v := base; v.Type = "chain"; return v }(),
	}
	for i, v := range diff {
		if taskSignature(v) == taskSignature(base) {
			t.Errorf("换了签到目标的改动 %d 应得到不同签名", i)
		}
	}
}

// 同一个 id 上挂的是别的任务的记录时，必须重置而不是沿用。
func TestTaskStateFor_ResetsForeignRecord(t *testing.T) {
	owner := Task{ID: "task2", Name: "旧任务", Type: "http", Method: "GET", URL: "http://old"}
	stranger := Task{ID: "task2", Name: "新任务", Type: "http", Method: "GET", URL: "http://new"}

	state := &State{Tasks: map[string]*TaskState{
		"task2": {DoneDay: "2026-03-01", LastStatus: "ok", Sig: taskSignature(owner)},
	}}
	ts, reset := taskStateFor(state, stranger)
	if !reset {
		t.Fatal("记录属于别的任务，应判定为重置")
	}
	if ts.DoneDay != "" || ts.LastStatus != "" {
		t.Errorf("重置后应为空记录，得到 %+v", ts)
	}
	if ts.Sig != taskSignature(stranger) {
		t.Error("重置后应写入新任务的签名")
	}

	// 同一任务再来一次：不再重置，已有记录原样保留。
	ts.DoneDay = "2026-03-02"
	ts2, reset2 := taskStateFor(state, stranger)
	if reset2 {
		t.Error("签名一致时不该重置")
	}
	if ts2.DoneDay != "2026-03-02" {
		t.Error("签名一致时应保留原记录")
	}

	// 1.6 写的老记录没有签名：只补签名，不动执行记录（不能把「今天已跑」清掉）。
	legacy := &State{Tasks: map[string]*TaskState{"task2": {DoneDay: "2026-03-01"}}}
	ts3, reset3 := taskStateFor(legacy, stranger)
	if reset3 {
		t.Error("无签名的老记录不该被当成别的任务")
	}
	if ts3.DoneDay != "2026-03-01" {
		t.Error("无签名的老记录应原样保留执行记录")
	}
	if ts3.Sig != taskSignature(stranger) {
		t.Error("无签名的老记录应补上签名")
	}
}

// 指纹对 map 顺序不敏感，但能感知任何真实改动。
func TestStateFingerprint(t *testing.T) {
	a := &State{SchemaVersion: 2, Tasks: map[string]*TaskState{"a": {DoneDay: "2026-03-01"}, "b": {LastStatus: "ok"}}}
	b := &State{SchemaVersion: 2, Tasks: map[string]*TaskState{"b": {LastStatus: "ok"}, "a": {DoneDay: "2026-03-01"}}}
	if stateFingerprint(a) != stateFingerprint(b) {
		t.Error("内容相同（键顺序不同）应得到同一指纹")
	}
	c := &State{SchemaVersion: 2, Tasks: map[string]*TaskState{"a": {DoneDay: "2026-03-02"}, "b": {LastStatus: "ok"}}}
	if stateFingerprint(a) == stateFingerprint(c) {
		t.Error("done_day 不同应得到不同指纹")
	}
	if stateFingerprint(a) == stateFingerprint(nil) {
		t.Error("nil state 不应与真实 state 同指纹")
	}
}

// ---------- DEF-18：每轮写入后补结束符，网页才看得到自动执行日志 ----------

// countMarkers 数日志里结束符出现的次数。
func countMarkers(t *testing.T, dir string) int {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(dir, "log.txt"))
	if err != nil {
		t.Fatalf("读日志失败：%v", err)
	}
	return strings.Count(string(data), logEndMarker)
}

// setupDef18 造一个「提交时刻已写过结束符」的日志现场。
func setupDef18(t *testing.T) (dir, cfgPath, statePath string) {
	t.Helper()
	dir = t.TempDir()
	cfgPath = filepath.Join(dir, "tasks.json")
	statePath = filepath.Join(dir, "state.json")
	os.Setenv("CHECKIN_LOG_FILE", filepath.Join(dir, "log.txt"))
	os.Setenv("CHECKIN_TIME", "08:00")
	t.Cleanup(func() {
		os.Unsetenv("CHECKIN_LOG_FILE")
		os.Unsetenv("CHECKIN_TIME")
	})
	// 模拟 checkin_config.sh 提交完的现场：内容 + 一个结束符。
	if err := os.WriteFile(filepath.Join(dir, "log.txt"),
		[]byte("【2026-03-01 07:59:00】提交完成\n"+logEndMarker+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	// 先放一份已是 v2 的 state：否则首轮会「迁移」并写日志，
	// 干扰「本轮到底写没写内容」的断言（迁移那次本来就算有内容）。
	if err := (&State{SchemaVersion: StateSchemaVersion}).Save(statePath); err != nil {
		t.Fatal(err)
	}
	return dir, cfgPath, statePath
}

// ① 一轮有任务执行 → 文件末尾是结束符，且执行日志在它之前。
func TestRunDueTasks_MarksRoundWithContent(t *testing.T) {
	dir, cfgPath, statePath := setupDef18(t)

	cfg := &Config{SchemaVersion: SchemaVersion, Tasks: []Task{
		{ID: "a", Name: "任务A", Enable: true, Type: "http", URL: "http://x/a", Time: "08:00"},
	}}
	if err := cfg.Save(cfgPath); err != nil {
		t.Fatal(err)
	}
	oldRun := runTaskFn
	runTaskFn = func(task Task, vars map[string]string, logf func(string, ...interface{})) Result {
		return Result{TaskID: task.ID, TaskName: task.Name, Status: StatusOK, Message: "ok"}
	}
	t.Cleanup(func() { runTaskFn = oldRun })

	runDueTasks(cfgPath, statePath, NewLogger(), schedAt(2026, 3, 1, 8, 5))

	data, err := os.ReadFile(filepath.Join(dir, "log.txt"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	if !strings.HasSuffix(strings.TrimRight(text, "\n"), logEndMarker) {
		t.Errorf("本轮有内容，文件末尾必须是结束符。实际末尾：%q", tailStr(text, 80))
	}
	// 结束符必须在本轮日志之后，否则前端切出来还是看不到执行记录。
	if strings.Index(text, "开始执行任务") > strings.LastIndex(text, logEndMarker) {
		t.Error("结束符必须写在本轮日志之后")
	}
	if n := strings.Count(text, logEndMarker); n != 2 {
		t.Errorf("提交那一个 + 本轮一个 = 2 个结束符，实际 %d", n)
	}
}

// ② 一轮无任务到期 → 不追加结束符，文件字节不变。
func TestRunDueTasks_NoMarkerWhenNothingWritten(t *testing.T) {
	dir, cfgPath, statePath := setupDef18(t)

	// 时刻在晚上，本轮不会到期。
	cfg := &Config{SchemaVersion: SchemaVersion, Tasks: []Task{
		{ID: "a", Name: "任务A", Enable: true, Type: "http", URL: "http://x/a", Time: "20:30"},
	}}
	if err := cfg.Save(cfgPath); err != nil {
		t.Fatal(err)
	}
	logPath := filepath.Join(dir, "log.txt")
	before, err := os.ReadFile(logPath)
	if err != nil {
		t.Fatal(err)
	}

	runDueTasks(cfgPath, statePath, NewLogger(), schedAt(2026, 3, 1, 8, 5))

	after, err := os.ReadFile(logPath)
	if err != nil {
		t.Fatal(err)
	}
	if string(after) != string(before) {
		t.Errorf("本轮没写任何内容，日志不该被改动。前：%q 后：%q", string(before), string(after))
	}
	if n := strings.Count(string(after), logEndMarker); n != 1 {
		t.Errorf("结束符应仍是提交那一个，实际 %d", n)
	}
}

// ③ 连续多轮各写一次 → 结束符数量 = 有内容轮数 + 首次提交那一个。
func TestRunDueTasks_MarkerPerRoundWithContent(t *testing.T) {
	dir, cfgPath, statePath := setupDef18(t)

	// 三个任务，时刻依次 08:00 / 09:00 / 10:00，各在对应轮次到期。
	cfg := &Config{SchemaVersion: SchemaVersion, Tasks: []Task{
		{ID: "a", Name: "任务A", Enable: true, Type: "http", URL: "http://x/a", Time: "08:00"},
		{ID: "b", Name: "任务B", Enable: true, Type: "http", URL: "http://x/b", Time: "09:00"},
		{ID: "c", Name: "任务C", Enable: true, Type: "http", URL: "http://x/c", Time: "10:00"},
	}}
	if err := cfg.Save(cfgPath); err != nil {
		t.Fatal(err)
	}
	oldRun := runTaskFn
	runTaskFn = func(task Task, vars map[string]string, logf func(string, ...interface{})) Result {
		return Result{TaskID: task.ID, TaskName: task.Name, Status: StatusOK, Message: "ok"}
	}
	t.Cleanup(func() { runTaskFn = oldRun })

	// 5 轮：08:05 跑 A、08:35 无内容、09:05 跑 B、09:35 无内容、10:05 跑 C。
	rounds := []time.Time{
		schedAt(2026, 3, 1, 8, 5),
		schedAt(2026, 3, 1, 8, 35),
		schedAt(2026, 3, 1, 9, 5),
		schedAt(2026, 3, 1, 9, 35),
		schedAt(2026, 3, 1, 10, 5),
	}
	for _, now := range rounds {
		runDueTasks(cfgPath, statePath, NewLogger(), now)
	}

	// 有内容的轮 3 个 + 提交 1 个 = 4。
	if n := countMarkers(t, dir); n != 4 {
		t.Errorf("结束符应为 4（3 轮有内容 + 提交 1），实际 %d", n)
	}
	// 最后一个结束符之后不能有内容（前端按最后一个切分）。
	data, err := os.ReadFile(filepath.Join(dir, "log.txt"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	last := strings.LastIndex(text, logEndMarker)
	if rest := strings.TrimSpace(text[last+len(logEndMarker):]); rest != "" {
		t.Errorf("最后一个结束符之后不该再有内容，实际：%q", rest)
	}
}

// 本轮之外的写入（daemon 启动日志）不该触发结束符：
// 否则「什么都没跑」的 tick 也会每轮多一行标记。
func TestLogger_MarkRoundStartIgnoresEarlierWrites(t *testing.T) {
	dir, _, _ := setupDef18(t)
	l := NewLogger()
	l.Write("启动日志") // 模拟 cmdDaemon 启动时写的那几行
	l.MarkRoundStart()
	if l.FinishRound() {
		t.Error("本轮没写过内容，不该补结束符")
	}
	l.Write("本轮内容")
	if !l.FinishRound() {
		t.Error("本轮写过内容，应补结束符")
	}
	if l.FinishRound() {
		t.Error("同一轮不该补第二个结束符")
	}
	if n := countMarkers(t, dir); n != 2 {
		t.Errorf("提交 1 + 本轮 1 = 2 个结束符，实际 %d", n)
	}
}

// tailStr 取尾部若干字符，便于断言失败时看清现场。
func tailStr(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[len(s)-n:]
}
