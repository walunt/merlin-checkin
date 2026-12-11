package main

import (
	"encoding/json"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// ---------- 签名 ----------

func TestSignParams_EmptyFiltered(t *testing.T) {
	params := map[string]string{
		"weixin": "1", "zhuanzai_ab": "", "touchstone_event": "", "captcha": "",
	}
	got := SignParams(params)
	// 空值被过滤后只剩 weixin=1，因此签名必须等于「只有 weixin」的签名
	want := SignParams(map[string]string{"weixin": "1"})
	if got != want {
		t.Errorf("空值未被过滤：%s != %s", got, want)
	}
}

func TestSignParams_Sorted(t *testing.T) {
	// 同一组参数，插入顺序不同，签名必须相同——只有排序稳定才能保证
	a := SignParams(map[string]string{"b": "2", "a": "1", "c": "3"})
	b := SignParams(map[string]string{"c": "3", "a": "1", "b": "2"})
	if a != b {
		t.Errorf("排序不稳定：%s != %s", a, b)
	}
}

func TestSignParams_SpacesRemoved(t *testing.T) {
	// 值里的空格在拼接后必须被去掉，否则签名与服务端不一致
	withSpace := SignParams(map[string]string{"a": "1 2", "b": "3"})
	noSpace := SignParams(map[string]string{"a": "12", "b": "3"})
	if withSpace != noSpace {
		t.Errorf("空格未被去除：%s != %s", withSpace, noSpace)
	}
}

func TestSignParams_KnownVector(t *testing.T) {
	// 固定输入 → 固定期望值。这个签名值已用真实 SIGN_KEY 算出并与文档核对。
	// 若签名逻辑改动导致此测试失败，说明改动破坏了线上可用性。
	params := map[string]string{
		"weixin": "1", "basic_v": "0", "f": "android",
		"v": "11.1.98", "time": "1796659833000",
		"zhuanzai_ab": "", "touchstone_event": "",
		"sk": "1", "token": "TEST_TOKEN", "captcha": "",
	}
	got := SignParams(params)
	want := "58878107806347F33765C463C1A3BE2C"
	if got != want {
		t.Fatalf("签名不匹配\n got=%s\nwant=%s", got, want)
	}
}

func TestSignParams_Stable(t *testing.T) {
	params := map[string]string{"weixin": "1", "sk": "1", "token": "T"}
	first := SignParams(params)
	for i := 0; i < 100; i++ {
		if got := SignParams(params); got != first {
			t.Fatalf("第 %d 次结果不一致：%s != %s", i, got, first)
		}
	}
}

func TestSignParams_UpperHex32(t *testing.T) {
	got := SignParams(map[string]string{"a": "1"})
	if len(got) != 32 {
		t.Fatalf("签名应为 32 位，得到 %d 位：%s", len(got), got)
	}
	if got != strings.ToUpper(got) {
		t.Errorf("签名应为大写十六进制：%s", got)
	}
}

// ---------- 判定 ----------

const smzdmBodySuccess = `{"error_code":"0","error_msg":"签到成功，+5积分","smzdm_id":"7013288486","data":{"daily_num":"3","cpoints":"1102","is_signed_today":"0","server_time":"1796659833"}}`
const smzdmBodyAlready = `{"error_code":"0","error_msg":"已签到","smzdm_id":"7013288486","data":{"daily_num":"3","cpoints":"1102","is_signed_today":"1","server_time":"1796659833"}}`
const smzdmBodyMissingField = `{"error_code":"0","error_msg":"ok","data":{"cpoints":"1102"}}`
const smzdmBodySignFail = `{"error_code": -1,"error_msg": "check Sign Fail"}`
const smzdmBodyNotLogin = `{"error_code":"11111","error_msg":"请先登录","data":"x"}`

func TestSmzdmJudge_Success(t *testing.T) {
	st, msg := smzdmAdapter{}.Judge(Task{}, smzdmBodySuccess, 200)
	if st != StatusOK {
		t.Errorf("is_signed_today=0 应判成功，得到 %v / %s", st, msg)
	}
}

func TestSmzdmJudge_Already(t *testing.T) {
	st, msg := smzdmAdapter{}.Judge(Task{}, smzdmBodyAlready, 200)
	if st != StatusAlready {
		t.Errorf("is_signed_today=1 应判已签到，得到 %v / %s", st, msg)
	}
}

func TestSmzdmJudge_SignFail(t *testing.T) {
	// error_code 是**数字** -1，且 data 缺失。用 string 字段解码会整体失败，
	// 这条用例守住「必须报签名失败，而不是报响应解析失败」。
	st, msg := smzdmAdapter{}.Judge(Task{}, smzdmBodySignFail, 200)
	if st != StatusFail {
		t.Errorf("签名失败应判 fail，得到 %v / %s", st, msg)
	}
	if !strings.Contains(msg, "check Sign Fail") {
		t.Errorf("应把服务端错误信息透出，得到 %q", msg)
	}
	if strings.Contains(msg, "响应解析失败") {
		t.Errorf("数字型 error_code 不应导致解析失败，得到 %q", msg)
	}
}

func TestSmzdmJudge_NotLoggedIn(t *testing.T) {
	st, msg := smzdmAdapter{}.Judge(Task{}, smzdmBodyNotLogin, 200)
	if st != StatusFail {
		t.Errorf("error_code=11111 应判 fail，得到 %v / %s", st, msg)
	}
	if !strings.Contains(msg, "11111") {
		t.Errorf("应透出 error_code，得到 %q", msg)
	}
}

func TestSmzdmJudge_MissingField(t *testing.T) {
	st, msg := smzdmAdapter{}.Judge(Task{}, smzdmBodyMissingField, 200)
	if st != StatusOK {
		t.Errorf("缺 is_signed_today 时保守判成功，得到 %v", st)
	}
	if !strings.Contains(msg, "is_signed_today") {
		t.Errorf("必须在文案里标注缺字段，得到 %q", msg)
	}
}

func TestSmzdmJudge_HTTPError(t *testing.T) {
	st, msg := smzdmAdapter{}.Judge(Task{}, "server error", 500)
	if st != StatusFail {
		t.Errorf("HTTP 500 应判 fail，得到 %v", st)
	}
	if !strings.Contains(msg, "500") {
		t.Errorf("应带状态码，得到 %q", msg)
	}
}

func TestSmzdmJudge_ArrayData(t *testing.T) {
	// 签名失败时 data 是 []（array）。不能因此 panic 或报解析错误。
	st, _ := smzdmAdapter{}.Judge(Task{}, `{"error_code":-1,"error_msg":"check Sign Fail","data":[]}`, 200)
	if st != StatusFail {
		t.Errorf("data 为数组时应判 fail，得到 %v", st)
	}
}

// ---------- flexString ----------

func TestFlexString_Both(t *testing.T) {
	cases := []struct {
		in   string
		want string
	}{
		{`"0"`, "0"},
		{`-1`, "-1"},
		{`11111`, "11111"},
		{`"11111"`, "11111"},
		{`null`, ""},
	}
	for _, c := range cases {
		var f flexString
		if err := json.Unmarshal([]byte(c.in), &f); err != nil {
			t.Errorf("解析 %s 失败：%v", c.in, err)
			continue
		}
		if string(f) != c.want {
			t.Errorf("%s 应解析为 %q，得到 %q", c.in, c.want, string(f))
		}
	}
}

// ---------- Cookie ----------

func TestCookieValue(t *testing.T) {
	c := "sess=ABC123; user=u1; _smid=x; device_id=d1"
	if got := cookieValue(c, "sess"); got != "ABC123" {
		t.Errorf("sess 取错：%q", got)
	}
	if got := cookieValue(c, "user"); got != "u1" {
		t.Errorf("user 取错：%q", got)
	}
	if got := cookieValue(c, "missing"); got != "" {
		t.Errorf("不存在的字段应返回空串，得到 %q", got)
	}
	// 带空格与等号的值
	if got := cookieValue("a=b=c; sess= S1 ", "sess"); got != "S1" {
		t.Errorf("应去掉前后空格：%q", got)
	}
}

func TestToAppCookie_Fields(t *testing.T) {
	got := toAppCookie("sess=S1; user=u1")
	for _, want := range [][2]string{
		{"v", smzdmAppVersion},
		{"device_smzdm_version_code", smzdmVersionNum},
		{"device_system_version", "10.0"},
		{"apk_partner_name", "smzdm_download"},
		{"partner_name", "smzdm_download"},
		{"device_smzdm", "android"},
		{"f", "android"},
		{"basic_v", "0"},
	} {
		if v := cookieValue(got, want[0]); v != want[1] {
			t.Errorf("字段 %s 应为 %q，得到 %q", want[0], want[1], v)
		}
	}
	// 原有字段不能丢
	if v := cookieValue(got, "sess"); v != "S1" {
		t.Errorf("原有 sess 丢失：%q", v)
	}
}

func TestToAppCookie_IphoneReplace(t *testing.T) {
	got := toAppCookie("device=iphone; note=iPhone12; sess=S1")
	if strings.Contains(got, "iphone") || strings.Contains(got, "iPhone") {
		t.Errorf("iphone/iPhone 应被替换，得到 %q", got)
	}
	if !strings.Contains(got, "android") || !strings.Contains(got, "Android") {
		t.Errorf("应替换成 android/Android，得到 %q", got)
	}
}

func TestSetCookieValue_NewField(t *testing.T) {
	got := setCookieValue("a=1", "b", "2")
	if !strings.Contains(got, "b=2") {
		t.Errorf("新字段应追加，得到 %q", got)
	}
	if !strings.Contains(got, "a=1") {
		t.Errorf("原有字段不能丢，得到 %q", got)
	}
}

func TestSetCookieValue_ExistField(t *testing.T) {
	got := setCookieValue("a=1; b=old; c=3", "b", "new")
	if strings.Count(got, "b=") != 1 {
		t.Errorf("已存在字段应替换而非重复，得到 %q", got)
	}
	if cookieValue(got, "b") != "new" {
		t.Errorf("替换值错误，得到 %q", got)
	}
}

func TestSetCookieValue_EmptyCookie(t *testing.T) {
	if got := setCookieValue("", "a", "1"); got != "a=1" {
		t.Errorf("空 Cookie 应直接得到 a=1，得到 %q", got)
	}
}

// ---------- 适配器注册 ----------

func TestAdapterRegistered(t *testing.T) {
	a, ok := lookupAdapter("smzdm_app")
	if !ok {
		t.Fatalf("smzdm_app 未注册，已注册：%v", AdapterNames())
	}
	if a.Name() != "smzdm_app" {
		t.Errorf("Name 不一致：%q", a.Name())
	}
}

func TestSmzdmValidate(t *testing.T) {
	if err := (smzdmAdapter{}).Validate(Task{ID: "a", Cookie: ""}); err == nil {
		t.Error("空 Cookie 应校验失败")
	}
	if err := (smzdmAdapter{}).Validate(Task{ID: "a", Cookie: "sess=x"}); err != nil {
		t.Errorf("有 Cookie 应通过：%v", err)
	}
}

// TestRunAdapter_Unknown 走引擎分支，验证未知适配器不会 panic。
func TestRunAdapter_Unknown(t *testing.T) {
	st, msg := runAdapter(Task{ID: "x", Adapter: "nope"}, 5, nil, noopLog)
	if st != StatusFail || !strings.Contains(msg, "未知适配器") {
		t.Errorf("未知适配器应报错，得到 %v / %s", st, msg)
	}
}

// ---------- 1.6 调度：scheduleOf / taskDue ----------
//
// 这批用例直接对应 docs/12-架构-签到增强.md §9 的 T1/T2/T4/T5 风险点：
//   T2 跨天、T4 interval 不死锁、T5 两个 done_day 日期陷阱。

// intPtr 取 int 指针，用于构造 *int 字段。
func intPtr(v int) *int { return &v }

// schedAt 构造一个固定时区的时刻，避免测试依赖运行机器时区。
func schedAt(y int, mo time.Month, d, h, mi int) time.Time {
	return time.Date(y, mo, d, h, mi, 0, 0, time.Local)
}

func TestScheduleOf_DailyBeforeTime(t *testing.T) {
	os.Setenv("CHECKIN_TIME", "08:00")
	defer os.Unsetenv("CHECKIN_TIME")
	task := Task{ID: "a", Enable: true, Type: "http"}
	now := schedAt(2026, 3, 1, 7, 59)
	if due, _ := taskDue(task, &TaskState{}, now); due {
		t.Error("未到点不应触发")
	}
}

func TestScheduleOf_DailyAtTimeIsNormal(t *testing.T) {
	os.Setenv("CHECKIN_TIME", "08:00")
	defer os.Unsetenv("CHECKIN_TIME")
	task := Task{ID: "a", Enable: true, Type: "http"}
	now := schedAt(2026, 3, 1, 8, 0)
	due, trigger := taskDue(task, &TaskState{}, now)
	if !due {
		t.Fatal("到点应触发")
	}
	if trigger != "正常" {
		t.Errorf("到点触发应标「正常」，得到 %q", trigger)
	}
}

func TestScheduleOf_DailyLateIsCatchup(t *testing.T) {
	os.Setenv("CHECKIN_TIME", "08:00")
	defer os.Unsetenv("CHECKIN_TIME")
	task := Task{ID: "a", Enable: true, Type: "http"}
	now := schedAt(2026, 3, 1, 15, 0)
	due, trigger := taskDue(task, &TaskState{}, now)
	if !due {
		t.Fatal("窗口内应补跑")
	}
	if trigger != "补跑" {
		t.Errorf("迟到应标「补跑」，得到 %q", trigger)
	}
}

// TestScheduleOf_TrapDoneTodayBeforeTime 对应 R11（T5 的第二个陷阱）：
// done_day=今天、现在是今天 07:00（未到 08:00），不能退回昨天补跑。
func TestScheduleOf_TrapDoneTodayBeforeTime(t *testing.T) {
	os.Setenv("CHECKIN_TIME", "08:00")
	defer os.Unsetenv("CHECKIN_TIME")
	task := Task{ID: "a", Enable: true, Type: "http"}
	ts := &TaskState{DoneDay: "2026-03-01"}
	now := schedAt(2026, 3, 1, 7, 0)
	if due, trig := taskDue(task, ts, now); due {
		t.Errorf("今天已收尾、未到今日时刻时不应补跑昨天（触因 %q）", trig)
	}
}

// TestScheduleOf_TrapAfterMidnight 是另一个陷阱：
// done_day=今天，现在次日 00:30 —— 昨天 08:00 距今 16.5h 在 24h 窗口内，
// 但补跑窗口截到当日 24:00，所以不该补。
func TestScheduleOf_TrapAfterMidnight(t *testing.T) {
	os.Setenv("CHECKIN_TIME", "08:00")
	defer os.Unsetenv("CHECKIN_TIME")
	task := Task{ID: "a", Enable: true, Type: "http"}
	ts := &TaskState{DoneDay: "2026-03-01"}
	now := schedAt(2026, 3, 2, 0, 30)
	if due, trig := taskDue(task, ts, now); due {
		t.Errorf("跨零点后不应补前一天（触因 %q）", trig)
	}
}

// TestScheduleOf_CatchupClampedToDayEnd 验证「窗口截到当日 24:00」这条拍板。
func TestScheduleOf_CatchupClampedToDayEnd(t *testing.T) {
	os.Setenv("CHECKIN_TIME", "08:00")
	defer os.Unsetenv("CHECKIN_TIME")
	big := 24
	task := Task{ID: "a", Enable: true, Type: "http", CatchupHours: &big}
	// 次日 00:30：距昨天 08:00 仅 16.5h（< 24h），但已跨零点 → 不补
	if due, _ := taskDue(task, &TaskState{}, schedAt(2026, 3, 2, 0, 30)); due {
		t.Error("补跑窗口应截到当日 24:00，跨零点不补前一天")
	}
	// 当天 23:30：距 08:00 为 15.5h，在窗口内 → 补
	if due, _ := taskDue(task, &TaskState{}, schedAt(2026, 3, 1, 23, 30)); !due {
		t.Error("当天 23:30 应在补跑窗口内")
	}
}

func TestScheduleOf_CatchupZeroNeverCatches(t *testing.T) {
	os.Setenv("CHECKIN_TIME", "08:00")
	defer os.Unsetenv("CHECKIN_TIME")
	zero := 0
	task := Task{ID: "a", Enable: true, Type: "http", CatchupHours: &zero}
	if due, _ := taskDue(task, &TaskState{}, schedAt(2026, 3, 1, 8, 5)); due {
		t.Error("catchup_hours=0 时错过即不补")
	}
}

// TestScheduleOf_WeeklySkipsNonSelectedDay 对应 F-02 验收：周二零请求。
func TestScheduleOf_WeeklySkipsNonSelectedDay(t *testing.T) {
	os.Setenv("CHECKIN_TIME", "08:00")
	defer os.Unsetenv("CHECKIN_TIME")
	// 2026-03-03 是周二；勾选周一、周四
	task := Task{ID: "a", Enable: true, Type: "http", Freq: "weekly", Weekdays: []int{1, 4}}
	if due, _ := taskDue(task, &TaskState{}, schedAt(2026, 3, 3, 9, 0)); due {
		t.Error("周二不是勾选日，不应触发")
	}
	// 2026-03-02 是周一
	if due, _ := taskDue(task, &TaskState{}, schedAt(2026, 3, 2, 9, 0)); !due {
		t.Error("周一是勾选日，9:00 在窗口内应补跑")
	}
}

// TestScheduleOf_IntervalRespectsBaseDay 对应 F-02：每 3 天。
func TestScheduleOf_IntervalRespectsBaseDay(t *testing.T) {
	os.Setenv("CHECKIN_TIME", "08:00")
	defer os.Unsetenv("CHECKIN_TIME")
	task := Task{ID: "a", Enable: true, Type: "http", Freq: "interval", IntervalDays: 3}
	ts := &TaskState{DoneDay: "2026-03-01"}
	// 03-02：不到期
	if due, _ := taskDue(task, ts, schedAt(2026, 3, 2, 9, 0)); due {
		t.Error("每 3 天：成功后次日不应执行")
	}
	// 03-04：到期（03-01 + 3 天）
	if due, _ := taskDue(task, ts, schedAt(2026, 3, 4, 8, 0)); !due {
		t.Error("每 3 天：第 3 天应执行")
	}
}

// TestScheduleOf_IntervalNoDeadlock 对应 R12（T4 的核心）：
// 错过补跑窗口后必须能继续执行，不能永久停在同一个 lastDue。
func TestScheduleOf_IntervalNoDeadlock(t *testing.T) {
	os.Setenv("CHECKIN_TIME", "08:00")
	defer os.Unsetenv("CHECKIN_TIME")
	task := Task{ID: "a", Enable: true, Type: "http", Freq: "interval", IntervalDays: 3}
	ts := &TaskState{DoneDay: "2026-03-01"}
	// 03-04 08:00 该跑，但路由器离线到 03-09 才开机：早已超窗
	now := schedAt(2026, 3, 9, 10, 0)
	sc := scheduleOf(task, ts, now)
	if sc.Due {
		t.Error("超窗不应补跑")
	}
	if !sc.ExpiredInterval {
		t.Error("interval 超窗必须返回 ExpiredInterval，否则调用方无法推进 done_day → 永久死锁")
	}
	// 按契约推进 done_day 到「作废当天」后，下一个周期应正常到期
	ts.DoneDay = "2026-03-09"
	if due, _ := taskDue(task, ts, schedAt(2026, 3, 12, 8, 0)); !due {
		t.Error("推进 done_day 后第 3 天应恢复执行（死锁未解除）")
	}
}

// TestScheduleOf_NextRunMatchesDue —— R3：两个用途必须同源。
func TestScheduleOf_NextRunMatchesDue(t *testing.T) {
	os.Setenv("CHECKIN_TIME", "08:00")
	defer os.Unsetenv("CHECKIN_TIME")
	task := Task{ID: "a", Enable: true, Type: "http"}
	ts := &TaskState{}
	now := schedAt(2026, 3, 1, 9, 0) // 今天已过点但没跑 → 补跑
	sc := scheduleOf(task, ts, now)
	if !sc.Due {
		t.Fatal("应到期")
	}
	// 跑完后 done_day=今天，下一次应是明天 08:00
	ts.DoneDay = "2026-03-01"
	sc2 := scheduleOf(task, ts, now)
	if sc2.Due {
		t.Error("已收尾后不应再到期")
	}
	if !sc2.HasNextRun || sc2.NextRun.Day() != 2 || sc2.NextRun.Hour() != 8 {
		t.Errorf("下次执行应为 03-02 08:00，得到 %v", sc2.NextRun)
	}
}

func TestScheduleOf_DisabledNeverDue(t *testing.T) {
	task := Task{ID: "a", Enable: false, Type: "http"}
	now := schedAt(2026, 3, 1, 9, 0)
	sc := scheduleOf(task, &TaskState{}, now)
	if sc.Due || sc.HasNextRun {
		t.Error("停用任务不应到期，也不应有下次执行")
	}
}

// ---------- 1.6 重试预算（§3.4） ----------

func newTestLogger(t *testing.T) *Logger {
	t.Helper()
	os.Setenv("CHECKIN_LOG_FILE", filepath.Join(t.TempDir(), "log.txt"))
	t.Cleanup(func() { os.Unsetenv("CHECKIN_LOG_FILE") })
	return NewLogger()
}

func TestRecordTaskOutcome_SuccessWritesDoneDay(t *testing.T) {
	l := newTestLogger(t)
	cfg := &Config{}
	state := &State{}
	now := schedAt(2026, 3, 1, 8, 0)
	res := Result{TaskID: "a", Status: StatusOK}
	recordTaskOutcome(cfg, state, Task{ID: "a"}, res, false, now, l)
	ts := state.Tasks["a"]
	if ts == nil || ts.DoneDay != "2026-03-01" {
		t.Fatalf("成功应写 done_day，得到 %+v", ts)
	}
	if ts.LastOK != "2026-03-01" {
		t.Errorf("成功应写 last_ok，得到 %q", ts.LastOK)
	}
	if ts.NextRetryAt != "" || ts.RetryCount != 0 {
		t.Errorf("成功应清空重试计划，得到 %+v", ts)
	}
}

func TestRecordTaskOutcome_FailSchedulesRetry(t *testing.T) {
	l := newTestLogger(t)
	state := &State{}
	now := schedAt(2026, 3, 1, 8, 0)
	res := Result{TaskID: "a", Status: StatusFail}
	recordTaskOutcome(&Config{}, state, Task{ID: "a"}, res, false, now, l)
	ts := state.Tasks["a"]
	if ts.RetryCount != 1 {
		t.Errorf("失败应消耗 1 次额度，得到 %d", ts.RetryCount)
	}
	if ts.DoneDay != "" {
		t.Error("未用尽时不应写 done_day，否则当天不再重试")
	}
	if ts.NextRetryAt != "2026-03-01 08:10:00" {
		t.Errorf("默认 10 分钟应排到 08:10:00，得到 %q", ts.NextRetryAt)
	}
}

func TestRecordTaskOutcome_RetryTimesZeroGivesUp(t *testing.T) {
	l := newTestLogger(t)
	zero := 0
	state := &State{}
	now := schedAt(2026, 3, 1, 8, 0)
	res := Result{TaskID: "a", Status: StatusFail}
	recordTaskOutcome(&Config{}, state, Task{ID: "a", RetryTimes: &zero}, res, false, now, l)
	ts := state.Tasks["a"]
	if ts.DoneDay != "2026-03-01" {
		t.Error("retry_times=0 应立即放弃当天（写 done_day）")
	}
	if ts.NextRetryAt != "" {
		t.Error("放弃时不应留重试计划")
	}
}

func TestRecordTaskOutcome_RetryCrossDayGivesUp(t *testing.T) {
	l := newTestLogger(t)
	state := &State{}
	// 23:55 + 10 分钟 = 次日 00:05 → 不排重试
	now := schedAt(2026, 3, 1, 23, 55)
	res := Result{TaskID: "a", Status: StatusFail}
	recordTaskOutcome(&Config{}, state, Task{ID: "a"}, res, false, now, l)
	ts := state.Tasks["a"]
	if ts.NextRetryAt != "" {
		t.Errorf("重试跨日时不应排定，得到 %q", ts.NextRetryAt)
	}
	if ts.DoneDay != "2026-03-01" {
		t.Error("跨日按用尽处理，应写 done_day")
	}
}

// TestRecordTaskOutcome_ManualFailKeepsBudget 守住 F-05 边界 2：
// 手动失败绝不能消耗自动重试预算。
func TestRecordTaskOutcome_ManualFailKeepsBudget(t *testing.T) {
	l := newTestLogger(t)
	state := &State{}
	now := schedAt(2026, 3, 1, 8, 0)
	res := Result{TaskID: "a", Status: StatusFail}
	for i := 0; i < 3; i++ {
		recordTaskOutcome(&Config{}, state, Task{ID: "a"}, res, true, now, l)
	}
	ts := state.Tasks["a"]
	if ts.RetryCount != 0 {
		t.Errorf("手动失败不应消耗额度，得到 %d", ts.RetryCount)
	}
	if ts.DoneDay != "" || ts.NextRetryAt != "" {
		t.Errorf("手动失败不应写 done_day 或排重试，得到 %+v", ts)
	}
}

// TestRecordTaskOutcome_Isolation 对应 F-04 验收：A 失败不影响 B。
func TestRecordTaskOutcome_Isolation(t *testing.T) {
	l := newTestLogger(t)
	zero := 0
	state := &State{}
	now := schedAt(2026, 3, 1, 8, 0)
	recordTaskOutcome(&Config{}, state, Task{ID: "a"}, Result{TaskID: "a", Status: StatusFail}, false, now, l)
	_ = zero
	recordTaskOutcome(&Config{}, state, Task{ID: "b"}, Result{TaskID: "b", Status: StatusOK}, false, now, l)
	if state.Tasks["a"].DoneDay != "" {
		t.Error("A 失败未用尽，不应写 done_day")
	}
	if state.Tasks["b"].DoneDay != "2026-03-01" {
		t.Error("B 成功应写自己的 done_day")
	}
	if state.Tasks["b"].RetryCount != 0 {
		t.Error("A 的失败不应影响 B 的重试次数")
	}
}

// ---------- 1.6 迁移（§3.6 三档规则） ----------

func TestMigrateState_EmptyStateGetsV2(t *testing.T) {
	cfg := &Config{Tasks: []Task{{ID: "a", Enable: true}}}
	state := &State{}
	now := schedAt(2026, 3, 1, 9, 0)
	if !MigrateState(cfg, state, now) {
		t.Fatal("v1 空状态应迁移")
	}
	if state.SchemaVersion != StateSchemaVersion {
		t.Errorf("迁移后应为 v2，得到 %d", state.SchemaVersion)
	}
	if ts := state.Tasks["a"]; ts == nil || ts.DoneDay != "" {
		t.Errorf("今天没跑过，done_day 应为空，得到 %+v", ts)
	}
}

// TestMigrateState_EmptyV2DoesNotRemigrate 守住一个噪音 bug：
// 用户没有任何任务时 tasks 为空，不能因此每 tick 都「迁移」一次并写盘。
func TestMigrateState_EmptyV2DoesNotRemigrate(t *testing.T) {
	cfg := &Config{}
	state := &State{SchemaVersion: 2}
	if MigrateState(cfg, state, schedAt(2026, 3, 1, 9, 0)) {
		t.Error("v2 空状态不应重复迁移（会每个 tick 写盘一次）")
	}
}

func TestMigrateState_Idempotent(t *testing.T) {
	cfg := &Config{Tasks: []Task{{ID: "a", Enable: true}}}
	state := &State{SchemaVersion: 2, Tasks: map[string]*TaskState{"a": {}}}
	if MigrateState(cfg, state, schedAt(2026, 3, 1, 9, 0)) {
		t.Error("已是 v2 且 tasks 非空，不应重复迁移")
	}
}

// TestMigrateState_ManualOnlyRunDoesNotPoisonOthers 是 R1 的核心用例（V2）：
// 1.5 手动只跑了一个任务，也写了全局 last_run_date=今天；
// 迁移不能因此把其余任务标成「今天已跑」。
func TestMigrateState_ManualOnlyRunDoesNotPoisonOthers(t *testing.T) {
	cfg := &Config{Tasks: []Task{{ID: "a", Enable: true}, {ID: "b", Enable: true}}}
	state := &State{
		LastRunDate: "2026-03-01",
		History: []Result{
			{TaskID: "a", Status: StatusOK, Time: "2026-03-01 08:00:00"},
		},
	}
	MigrateState(cfg, state, schedAt(2026, 3, 1, 9, 0))
	if state.Tasks["a"].DoneDay != "2026-03-01" {
		t.Error("a 今天跑过，done_day 应为今天")
	}
	if state.Tasks["b"].DoneDay != "" {
		t.Error("b 今天没跑，done_day 必须为空（否则当天漏签）")
	}
}

// TestMigrateState_FullRoundRunMarksAllDone 对应 V1：
// 今日条目数 >= 启用任务数时才相信全局日期。
func TestMigrateState_FullRoundRunMarksAllDone(t *testing.T) {
	cfg := &Config{Tasks: []Task{{ID: "a", Enable: true}, {ID: "b", Enable: true}}}
	state := &State{
		LastRunDate: "2026-03-01",
		History: []Result{
			{TaskID: "a", Status: StatusOK, Time: "2026-03-01 08:00:00"},
			{TaskID: "b", Status: StatusOK, Time: "2026-03-01 08:00:05"},
		},
	}
	MigrateState(cfg, state, schedAt(2026, 3, 1, 9, 0))
	if state.Tasks["a"].DoneDay != "2026-03-01" || state.Tasks["b"].DoneDay != "2026-03-01" {
		t.Error("完整巡跑后所有启用任务都应收尾")
	}
}

// TestMigrateState_TodayFailInheritsRetry 对应 V5：
// 旧 retry_count=1 且该任务今天失败过 → 继承预算。
func TestMigrateState_TodayFailInheritsRetry(t *testing.T) {
	cfg := &Config{Tasks: []Task{{ID: "a", Enable: true}}}
	state := &State{
		RetryCount: 1,
		History: []Result{
			{TaskID: "a", Status: StatusFail, Time: "2026-03-01 08:00:00"},
		},
	}
	MigrateState(cfg, state, schedAt(2026, 3, 1, 9, 0))
	ts := state.Tasks["a"]
	if ts.DoneDay != "2026-03-01" {
		t.Error("今天有记录（含 fail），done_day 应为今天")
	}
	if ts.RetryCount != 1 {
		t.Errorf("应继承 1 次已用额度，得到 %d", ts.RetryCount)
	}
}

// TestMigrateState_OldFieldsPreserved 对应 §3.6「迁移后的落盘」：
// 旧字段必须保留给 1.5 回滚读。
func TestMigrateState_OldFieldsPreserved(t *testing.T) {
	cfg := &Config{Tasks: []Task{{ID: "a", Enable: true}}}
	state := &State{LastRunDate: "2026-02-28", RetryCount: 2}
	MigrateState(cfg, state, schedAt(2026, 3, 1, 9, 0))
	if state.LastRunDate != "2026-02-28" {
		t.Errorf("迁移不应改动旧 last_run_date，得到 %q", state.LastRunDate)
	}
	if state.RetryCount != 2 {
		t.Errorf("迁移不应改动旧 retry_count，得到 %d", state.RetryCount)
	}
}

// TestAggregateLegacy 验证聚合规则：全部任务收尾才写今天。
func TestAggregateLegacy(t *testing.T) {
	cfg := &Config{Tasks: []Task{{ID: "a", Enable: true}, {ID: "b", Enable: true}}}
	state := &State{Tasks: map[string]*TaskState{
		"a": {DoneDay: "2026-03-01", RetryCount: 0},
		"b": {DoneDay: "2026-03-01", RetryCount: 2},
	}}
	aggregateLegacy(cfg, state, schedAt(2026, 3, 1, 9, 0))
	if state.LastRunDate != "2026-03-01" {
		t.Errorf("全部收尾应写今天，得到 %q", state.LastRunDate)
	}
	if state.RetryCount != 2 {
		t.Errorf("聚合 retry_count 应取最大值 2，得到 %d", state.RetryCount)
	}
	// 只收尾一个时不能写今天
	state.Tasks["b"].DoneDay = ""
	state.LastRunDate = ""
	aggregateLegacy(cfg, state, schedAt(2026, 3, 1, 9, 0))
	if state.LastRunDate != "" {
		t.Error("只有一个任务收尾时不应写今天日期")
	}
}

func TestPruneState(t *testing.T) {
	cfg := &Config{Tasks: []Task{{ID: "a", Enable: true}}}
	state := &State{
		Tasks: map[string]*TaskState{"a": {}, "gone": {}},
		History: []Result{{TaskID: "a"}, {TaskID: "gone"}},
	}
	pruneState(cfg, state)
	if _, ok := state.Tasks["gone"]; ok {
		t.Error("已删除任务的状态应被清理")
	}
	if len(state.History) != 1 || state.History[0].TaskID != "a" {
		t.Errorf("历史应只剩 a，得到 %+v", state.History)
	}
}

// ---------- 1.6 任务字段规范化与校验 ----------

func TestNormalizeFreqAndWeekdays(t *testing.T) {
	task := Task{Freq: " WEEKLY ", Weekdays: []int{4, 1, 1, 9}}
	task.Normalize()
	if task.Freq != "weekly" {
		t.Errorf("freq 应小写去空白，得到 %q", task.Freq)
	}
	if len(task.Weekdays) != 2 || task.Weekdays[0] != 1 || task.Weekdays[1] != 4 {
		t.Errorf("weekdays 应去重升序，得到 %v", task.Weekdays)
	}
}

func TestOptionalIntDefaults(t *testing.T) {
	base := Task{}
	if base.RetryTimesOrDefault() != 3 {
		t.Errorf("nil retry_times 默认应为 3，得到 %d", base.RetryTimesOrDefault())
	}
	if base.CatchupHoursOrDefault() != 24 {
		t.Errorf("nil catchup_hours 默认应为 24，得到 %d", base.CatchupHoursOrDefault())
	}
	zero := 0
	task := Task{RetryTimes: &zero, CatchupHours: &zero}
	if task.RetryTimesOrDefault() != 0 {
		t.Error("显式 0 必须保持 0（不重试），不能被当成未设置")
	}
	if task.CatchupHoursOrDefault() != 0 {
		t.Error("显式 0 必须保持 0（不补跑）")
	}
}

func TestValidateSchedule(t *testing.T) {
	zero, six := 0, 6
	cases := []struct {
		name string
		task Task
		ok   bool
	}{
		{"空字段全部合法", Task{ID: "a", Type: "http", URL: "https://x"}, true},
		{"时刻合法", Task{ID: "a", Type: "http", URL: "https://x", Time: "08:00"}, true},
		{"时刻非法 8:0", Task{ID: "a", Type: "http", URL: "https://x", Time: "8:0"}, false},
		{"时刻越界 25:00", Task{ID: "a", Type: "http", URL: "https://x", Time: "25:00"}, false},
		{"freq 非法", Task{ID: "a", Type: "http", URL: "https://x", Freq: "monthly"}, false},
		{"weekly 未选日", Task{ID: "a", Type: "http", URL: "https://x", Freq: "weekly"}, false},
		{"weekly 选日合法", Task{ID: "a", Type: "http", URL: "https://x", Freq: "weekly", Weekdays: []int{1, 4}}, true},
		{"weekly 越界", Task{ID: "a", Type: "http", URL: "https://x", Freq: "weekly", Weekdays: []int{8}}, false},
		{"interval 越界", Task{ID: "a", Type: "http", URL: "https://x", Freq: "interval", IntervalDays: 31}, false},
		{"retry_times=0 合法", Task{ID: "a", Type: "http", URL: "https://x", RetryTimes: &zero}, true},
		{"retry_times=6 非法", Task{ID: "a", Type: "http", URL: "https://x", RetryTimes: &six}, false},
		{"retry_interval=121 非法", Task{ID: "a", Type: "http", URL: "https://x", RetryInterval: 121}, false},
		{"catchup_hours=0 合法", Task{ID: "a", Type: "http", URL: "https://x", CatchupHours: &zero}, true},
		{"catchup_hours=25 非法", Task{ID: "a", Type: "http", URL: "https://x", CatchupHours: intPtr(25)}, false},
	}
	for _, c := range cases {
		err := c.task.Validate()
		if (err == nil) != c.ok {
			t.Errorf("%s：期望 ok=%v，得到 err=%v", c.name, c.ok, err)
		}
	}
}

// ---------- daemon 一轮：只跑到期的任务（F-01 核心） ----------

func TestRunDueTasks_OnlyDueTaskRuns(t *testing.T) {
	dir := t.TempDir()
	cfgPath := filepath.Join(dir, "tasks.json")
	statePath := filepath.Join(dir, "state.json")
	os.Setenv("CHECKIN_LOG_FILE", filepath.Join(dir, "log.txt"))
	os.Setenv("CHECKIN_TIME", "08:00")
	defer os.Unsetenv("CHECKIN_LOG_FILE")
	defer os.Unsetenv("CHECKIN_TIME")

	// A 08:00、B 20:30：现在 08:05 → 只有 A 到期
	cfg := &Config{SchemaVersion: SchemaVersion, Tasks: []Task{
		{ID: "a", Name: "任务A", Enable: true, Type: "http", URL: "http://127.0.0.1:1/x", Time: "08:00"},
		{ID: "b", Name: "任务B", Enable: true, Type: "http", URL: "http://127.0.0.1:1/x", Time: "20:30"},
	}}
	if err := cfg.Save(cfgPath); err != nil {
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

	if len(executed) != 1 || executed[0] != "a" {
		t.Errorf("只应执行 A，实际 %v", executed)
	}
	st := LoadState(statePath)
	if st.Tasks["a"] == nil || st.Tasks["a"].DoneDay != "2026-03-01" {
		t.Error("A 应写 done_day")
	}
	if st.Tasks["b"] != nil && st.Tasks["b"].DoneDay != "" {
		t.Error("B 未到点，不应写 done_day")
	}
}

func TestRunDueTasks_DisabledTaskSkipped(t *testing.T) {
	dir := t.TempDir()
	cfgPath := filepath.Join(dir, "tasks.json")
	statePath := filepath.Join(dir, "state.json")
	os.Setenv("CHECKIN_LOG_FILE", filepath.Join(dir, "log.txt"))
	defer os.Unsetenv("CHECKIN_LOG_FILE")

	cfg := &Config{SchemaVersion: SchemaVersion, Tasks: []Task{
		{ID: "a", Name: "停用任务", Enable: false, Type: "http", URL: "http://x/y"},
	}}
	if err := cfg.Save(cfgPath); err != nil {
		t.Fatal(err)
	}
	runDueTasks(cfgPath, statePath, NewLogger(), schedAt(2026, 3, 1, 9, 0))

	log, _ := os.ReadFile(filepath.Join(dir, "log.txt"))
	if !strings.Contains(string(log), "全部处于禁用状态") {
		t.Errorf("全停用应提示，实际日志：%q", string(log))
	}
}

func TestRunDueTasks_MigratesV1State(t *testing.T) {
	dir := t.TempDir()
	cfgPath := filepath.Join(dir, "tasks.json")
	statePath := filepath.Join(dir, "state.json")
	os.Setenv("CHECKIN_LOG_FILE", filepath.Join(dir, "log.txt"))
	os.Setenv("CHECKIN_TIME", "08:00")
	defer os.Unsetenv("CHECKIN_LOG_FILE")
	defer os.Unsetenv("CHECKIN_TIME")

	cfg := &Config{SchemaVersion: SchemaVersion, Tasks: []Task{
		{ID: "a", Name: "A", Enable: true, Type: "http", URL: "http://x/y"},
	}}
	if err := cfg.Save(cfgPath); err != nil {
		t.Fatal(err)
	}
	// v1 旧状态：今天已经跑过
	if err := (&State{LastRunDate: "2026-03-01", History: []Result{
		{TaskID: "a", Status: StatusOK, Time: "2026-03-01 08:00:00"},
	}}).Save(statePath); err != nil {
		t.Fatal(err)
	}

	runDueTasks(cfgPath, statePath, NewLogger(), schedAt(2026, 3, 1, 9, 0))

	st := LoadState(statePath)
	if st.SchemaVersion != StateSchemaVersion {
		t.Errorf("升级当天应落盘 v2，得到 %d", st.SchemaVersion)
	}
	if st.Tasks["a"] == nil || st.Tasks["a"].DoneDay != "2026-03-01" {
		t.Error("升级前已跑过，迁移后当天不应再跑")
	}
}

// ---------- Prepare：请求构造（离线，注入固定服务端时间） ----------

// withServerTime 固定服务端时间，让 Prepare 不依赖网络。
func withServerTime(t *testing.T, ts time.Time) {
	t.Helper()
	old := fetchServerTimeFn
	fetchServerTimeFn = func(*http.Client) (time.Time, error) { return ts, nil }
	t.Cleanup(func() { fetchServerTimeFn = old })
}

func TestPrepare_RequestShape(t *testing.T) {
	withServerTime(t, time.Unix(1796659833, 0))

	req, err := (smzdmAdapter{}).Prepare(Task{ID: "smzdm", Cookie: "sess=SESSVAL; user=u1"}, nil)
	if err != nil {
		t.Fatalf("Prepare 失败：%v", err)
	}
	if req.Method != http.MethodPost {
		t.Errorf("应为 POST，得到 %s", req.Method)
	}
	if req.URL.String() != smzdmEndpoint {
		t.Errorf("端点错误：%s", req.URL.String())
	}
	if ct := req.Header.Get("Content-Type"); ct != "application/x-www-form-urlencoded" {
		t.Errorf("Content-Type 错误：%q", ct)
	}
	if rk := req.Header.Get("request_key"); len(rk) < 18 {
		t.Errorf("request_key 应为 8 位随机 + 10 位时间戳，得到 %q", rk)
	}
	if ua := req.Header.Get("User-Agent"); !strings.Contains(ua, "smzdm_android_V"+smzdmAppVersion) {
		t.Errorf("UA 错误：%q", ua)
	}
	if ck := req.Header.Get("Cookie"); !strings.Contains(ck, "sess=SESSVAL") {
		t.Errorf("Cookie 应保留 sess：%q", ck)
	}
}

func TestPrepare_SignMatchesForm(t *testing.T) {
	withServerTime(t, time.Unix(1796659833, 0))

	req, err := (smzdmAdapter{}).Prepare(Task{ID: "smzdm", Cookie: "sess=SESSVAL"}, nil)
	if err != nil {
		t.Fatalf("Prepare 失败：%v", err)
	}
	raw, _ := io.ReadAll(req.Body)
	form, err := url.ParseQuery(string(raw))
	if err != nil {
		t.Fatalf("请求体不是合法表单：%v", err)
	}

	// 用请求体里的实际参数重算签名，必须与 sign 字段一致。
	// 这条断言的价值：它把「签名的输入」与「真正发出去的参数」绑定在一起，
	// 若有人改动参数表却忘了同步签名，这里立刻红。
	params := map[string]string{}
	for k := range form {
		params[k] = form.Get(k)
	}
	delete(params, "sign")
	if got, want := form.Get("sign"), SignParams(params); got != want {
		t.Errorf("sign 与参数不符\n form=%s\n calc=%s", got, want)
	}
	if got := form.Get("time"); got != "1796659833000" {
		t.Errorf("time 应为服务端秒*1000，得到 %q", got)
	}
	if got := form.Get("token"); got != "SESSVAL" {
		t.Errorf("token 应取 Cookie 的 sess，得到 %q", got)
	}
	if got := form.Get("v"); got != smzdmAppVersion {
		t.Errorf("v 参数错误：%q", got)
	}
}

func TestPrepare_EmptyCookie(t *testing.T) {
	withServerTime(t, time.Unix(1796659833, 0))
	if _, err := (smzdmAdapter{}).Prepare(Task{ID: "x", Cookie: "  \n "}, nil); err == nil {
		t.Error("空 Cookie 应报错")
	}
}

func TestPrepare_NewlineStripped(t *testing.T) {
	withServerTime(t, time.Unix(1796659833, 0))
	// 浏览器复制的 Cookie 常带换行，HTTP 头含换行会直接构造失败
	req, err := (smzdmAdapter{}).Prepare(Task{ID: "x", Cookie: "sess=A\r\nB; user=u"}, nil)
	if err != nil {
		t.Fatalf("含换行的 Cookie 应被清洗后成功：%v", err)
	}
	if ck := req.Header.Get("Cookie"); strings.ContainsAny(ck, "\r\n") {
		t.Errorf("Cookie 仍含换行：%q", ck)
	}
}

func TestPrepare_ServerTimeFallback(t *testing.T) {
	old := fetchServerTimeFn
	fetchServerTimeFn = func(*http.Client) (time.Time, error) { return time.Time{}, errTest }
	t.Cleanup(func() { fetchServerTimeFn = old })

	// 取不到服务端时间时不能失败，必须回落本机时间继续签（否则整点全挂）
	req, err := (smzdmAdapter{}).Prepare(Task{ID: "x", Cookie: "sess=A"}, nil)
	if err != nil {
		t.Fatalf("服务端时间失败不应中断：%v", err)
	}
	if req == nil {
		t.Fatal("应返回请求")
	}
}

var errTest = &testError{}

type testError struct{}

func (*testError) Error() string { return "模拟取时间失败" }

func TestPrepare_NoManualGzipHeader(t *testing.T) {
	withServerTime(t, time.Unix(1796659833, 0))
	req, err := (smzdmAdapter{}).Prepare(Task{ID: "x", Cookie: "sess=A"}, nil)
	if err != nil {
		t.Fatalf("Prepare 失败：%v", err)
	}
	// 手动设 Accept-Encoding 会让 Go 关闭透明解压，响应体变成 gzip 原始字节。
	// 这条用例守住「不要把 gzip 协商写死在请求头里」。
	if v := req.Header.Get("Accept-Encoding"); v != "" {
		t.Errorf("不应手动设置 Accept-Encoding，得到 %q（会导致响应体不解压）", v)
	}
}

// ---------- check-config 的判定内核（hasTasksArray / ValidateAll） ----------

func TestHasTasksArray(t *testing.T) {
	cases := []struct {
		in   string
		want bool
	}{
		{`{"schema_version":1,"tasks":[]}`, true},
		{`{"schema_version":1,"tasks":[{"id":"a"}]}`, true},
		{`{"tasks": null}`, false},
		{`{"schema_version":1}`, false},
		{`{"tasks":{}}`, false},
		{`{"tasks":"x"}`, false},
		{`not json`, false},
	}
	for _, c := range cases {
		if got := hasTasksArray([]byte(c.in)); got != c.want {
			t.Errorf("%s：期望 %v，得到 %v", c.in, c.want, got)
		}
	}
}

func TestValidateAll(t *testing.T) {
	// 合法配置
	ok := &Config{Tasks: []Task{{ID: "a", Enable: true, Type: "http", URL: "https://x"}}}
	if err := ok.ValidateAll(); err != nil {
		t.Errorf("合法配置不应报错：%v", err)
	}

	// 空配置合法（用户把任务全删了是正常操作）
	if err := (&Config{}).ValidateAll(); err != nil {
		t.Errorf("空配置应合法：%v", err)
	}

	// 未启用的任务不校验：允许存半成品
	disabled := &Config{Tasks: []Task{{ID: "a", Enable: false, Type: "bogus"}}}
	if err := disabled.ValidateAll(); err != nil {
		t.Errorf("未启用任务不应被校验：%v", err)
	}

	// 启用但不合法 → 报错
	bad := &Config{Tasks: []Task{{ID: "a", Enable: true, Type: "bogus"}}}
	if err := bad.ValidateAll(); err == nil {
		t.Error("启用且非法的任务应报错")
	}
}
// ---------- DEF-08：手动 run 与 daemon 的状态语义对齐 ----------

// readLog 读测试用日志文件内容。
func readLog(t *testing.T, dir string) string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(dir, "log.txt"))
	if err != nil {
		t.Fatalf("读日志失败：%v", err)
	}
	return string(data)
}

// saveCfg 写一份 tasks.json，供 cmdRun 读。
func saveCfg(t *testing.T, dir string, tasks ...Task) string {
	t.Helper()
	p := filepath.Join(dir, "tasks.json")
	cfg := &Config{SchemaVersion: SchemaVersion, Tasks: tasks}
	if err := cfg.Save(p); err != nil {
		t.Fatalf("写配置失败：%v", err)
	}
	return p
}

// 注：1.5 的 recordOutcome（整轮语义）已删除，相关用例被以下新用例取代：
//   - DEF-08 手动成功写日期 → TestCmdRun_UsesManualSemantics
//   - 手动失败不耗预算     → TestRecordTaskOutcome_ManualFailKeepsBudget
//   - 零结果不写日期       → 1.6 按任务落盘，没有结果就不会调用 recordTaskOutcome
// ---------- DEF-02：零任务时要明确说出来 ----------

func TestCmdRun_NoTasksSaysSo(t *testing.T) {
	dir := t.TempDir()
	os.Setenv("CHECKIN_LOG_FILE", filepath.Join(dir, "log.txt"))
	os.Setenv("CHECKIN_CONF_DIR", dir)
	defer os.Unsetenv("CHECKIN_LOG_FILE")
	defer os.Unsetenv("CHECKIN_CONF_DIR")

	saveCfg(t, dir) // 空任务列表

	cmdRun("")

	log := readLog(t, dir)
	if !strings.Contains(log, "没有可执行的任务") {
		t.Errorf("零任务时必须明确提示，实际日志：%q", log)
	}
	if !strings.Contains(log, "任务列表为空") {
		t.Errorf("应说明是列表为空，实际日志：%q", log)
	}
	if !strings.HasSuffix(strings.TrimSpace(log), "XU6J03M6") {
		t.Error("提前返回也必须写结束符，否则前端一直轮询")
	}
}

func TestCmdRun_AllDisabledSaysSo(t *testing.T) {
	dir := t.TempDir()
	os.Setenv("CHECKIN_LOG_FILE", filepath.Join(dir, "log.txt"))
	os.Setenv("CHECKIN_CONF_DIR", dir)
	defer os.Unsetenv("CHECKIN_LOG_FILE")
	defer os.Unsetenv("CHECKIN_CONF_DIR")

	saveCfg(t, dir, Task{
		ID: "a", Name: "禁用任务", Enable: false, Type: "http",
		Method: "GET", URL: "http://127.0.0.1:1/x",
	})

	cmdRun("")

	log := readLog(t, dir)
	if !strings.Contains(log, "全部处于禁用状态") {
		t.Errorf("全禁用时要与「列表为空」区分开，实际日志：%q", log)
	}
}

// TestCmdRun_NoTasksDoesNotWriteDate 确认 DEF-02 的提前返回不会顺手把日期写了。
func TestCmdRun_NoTasksDoesNotWriteDate(t *testing.T) {
	dir := t.TempDir()
	os.Setenv("CHECKIN_LOG_FILE", filepath.Join(dir, "log.txt"))
	os.Setenv("CHECKIN_CONF_DIR", dir)
	defer os.Unsetenv("CHECKIN_LOG_FILE")
	defer os.Unsetenv("CHECKIN_CONF_DIR")

	saveCfg(t, dir)
	cmdRun("")

	st := LoadState(filepath.Join(dir, "state.json"))
	if st.LastRunDate != "" {
		t.Errorf("零任务不应写 last_run_date，得到 %q", st.LastRunDate)
	}
}
// TestCmdRun_UsesManualSemantics 是端到端的那一层：不只测 recordOutcome，
// 而是真的走 cmdRun，确认它传的是 manual=true。
//
// 为什么要这一条：只测 recordOutcome 的话，把 cmdRun 里的 true 改成 false
// 测试照样全绿——那样 DEF-08 等于没测住。这条是靠注入 runAllFn 才做到的。
func TestCmdRun_UsesManualSemantics(t *testing.T) {
	dir := t.TempDir()
	os.Setenv("CHECKIN_LOG_FILE", filepath.Join(dir, "log.txt"))
	os.Setenv("CHECKIN_CONF_DIR", dir)
	defer os.Unsetenv("CHECKIN_LOG_FILE")
	defer os.Unsetenv("CHECKIN_CONF_DIR")

	saveCfg(t, dir, Task{
		ID: "a", Name: "任务", Enable: true, Type: "http",
		Method: "GET", URL: "http://127.0.0.1:1/x",
	})
	withRunAll(t, []Result{{TaskID: "a", Status: StatusOK}})

	cmdRun("")

	st := LoadState(filepath.Join(dir, "state.json"))
	if st.LastRunDate != time.Now().Format("2006-01-02") {
		t.Errorf("cmdRun 成功后必须写 last_run_date（DEF-08），得到 %q", st.LastRunDate)
	}
	if len(st.History) != 1 {
		t.Errorf("history 应记 1 条，得到 %d", len(st.History))
	}
	if log := readLog(t, dir); !strings.Contains(log, "本轮完成") {
		t.Errorf("手动 run 也要有汇总行（DEF-02 的另一半），实际日志：%q", log)
	}
}

// ---------- DEF-02（daemon 侧）：到点跑空也要说明原因 ----------
//
// 1.6 起 daemon 路径是 runDueTasks（逐任务判定）。零任务/全禁用的提示保留，
// 用例见 TestRunDueTasks_DisabledTaskSkipped。此处只留「零任务时仍会落盘」的守卫。

func TestRunDueTasks_NoTasksStillSaves(t *testing.T) {
	dir := t.TempDir()
	cfgPath := filepath.Join(dir, "tasks.json")
	statePath := filepath.Join(dir, "state.json")
	os.Setenv("CHECKIN_LOG_FILE", filepath.Join(dir, "log.txt"))
	defer os.Unsetenv("CHECKIN_LOG_FILE")

	saveCfg(t, dir)
	runDueTasks(cfgPath, statePath, NewLogger(), time.Now())

	log := readLog(t, dir)
	if !strings.Contains(log, "没有可执行的任务") {
		t.Errorf("daemon 零任务时必须明确提示，实际日志：%q", log)
	}
	if _, err := os.Stat(statePath); err != nil {
		t.Errorf("零任务也要落盘（迁移/聚合需要）：%v", err)
	}
}

// withRunAll 替换 RunAll 的间接引用，构造确定的任务结果（手动路径用）。
func withRunAll(t *testing.T, results []Result) {
	t.Helper()
	old := runAllFn
	runAllFn = func(*Config, *Logger) []Result { return results }
	t.Cleanup(func() { runAllFn = old })
}
