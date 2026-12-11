package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"time"
)

// onTimeTolerance 是「正常执行」与「补跑」的分界（§3.3 冻结）。
//
// tick 间隔 30 秒，正常到点执行最多晚 30 秒；留到 90 秒（3 个 tick）
// 是为了容忍一次调度抖动，避免把正常执行误标成「补跑」。
const onTimeTolerance = 90 * time.Second

// Schedule 是一个任务在某一时刻的调度判定结果。
//
// LastDue / NextRun 由同一个 scheduleOf 算出（§3.3 的核心约束）：
// 「该不该跑」与「下次什么时候跑」必须同源，否则会出现
// 「页面显示下周一、实际周三跑了」这类无法复现的不一致。
type Schedule struct {
	// HasLastDue 表示存在一个「未收尾的计划时刻」。
	HasLastDue bool
	// LastDue 是最近一个未收尾的计划时刻。
	LastDue time.Time
	// Due 表示此刻应当执行。
	Due bool
	// Expired 表示 lastDue 已超出补跑窗口（interval 需要据此推进 done_day）。
	Expired bool
	// ExpiredInterval 表示「超窗作废」需要把 done_day 推进到今天（仅 interval）。
	ExpiredInterval bool
	// Trigger 是触因文案：正常 / 补跑 / 重试 n/N。Due 为假时为空。
	Trigger string
	// NextRun 是下一次计划时刻；停用或无周期时为零值。
	NextRun time.Time
	// HasNextRun 表示 NextRun 有效。
	HasNextRun bool
}

// taskTime 解析任务生效时刻。返回 0,0 表示该时刻非法（调用方回落全局）。
func taskTime(t Task) (int, int) {
	if t.Time == "" {
		return -1, -1
	}
	if len(t.Time) != 5 || t.Time[2] != ':' || !allDigits(t.Time[:2]) || !allDigits(t.Time[3:]) {
		return -1, -1
	}
	h, _ := strconv.Atoi(t.Time[:2])
	m, _ := strconv.Atoi(t.Time[3:])
	if h > 23 || m > 59 {
		return -1, -1
	}
	return h, m
}

// effectiveTime 返回任务的生效时刻：任务自带优先，否则继承全局 CHECKIN_TIME。
func effectiveTime(t Task) (int, int) {
	h, m := taskTime(t)
	if h >= 0 {
		return h, m
	}
	return RunTime()
}

// atTime 把某天的 h:m 组合成时刻。
func atTime(day time.Time, h, m int) time.Time {
	return time.Date(day.Year(), day.Month(), day.Day(), h, m, 0, 0, day.Location())
}

// dayOf 把时刻归一到当天零点，便于做日期比较。
func dayOf(t time.Time) time.Time {
	return time.Date(t.Year(), t.Month(), t.Day(), 0, 0, 0, 0, t.Location())
}

// weekdayOf 把 Go 的 Weekday（周日=0）转成 1=周一 … 7=周日。
func weekdayOf(t time.Time) int {
	w := int(t.Weekday())
	if w == 0 {
		return 7
	}
	return w
}

// containsInt 判断切片里是否有某值。
func containsInt(list []int, v int) bool {
	for _, x := range list {
		if x == v {
			return true
		}
	}
	return false
}

// scheduleOf 计算任务在 now 时刻的调度状态。
//
// 这是「一个函数两个用途」的落地（§3.3）：
//   - taskDue() 只看 Due 字段；
//   - plan 子命令只看 NextRun 字段。
// 两者用的是同一套计算，只允许方向不同（往回 / 往前）。
//
// 纯函数：不修改 state，不读时钟以外的外部状态。超窗作废需要的 done_day
// 推进由调用方根据 ExpiredInterval 决定（写盘是调用方的事）。
func scheduleOf(t Task, ts *TaskState, now time.Time) Schedule {
	var s Schedule
	if !t.Enable {
		return s
	}
	if ts == nil {
		ts = &TaskState{}
	}

	today := dayOf(now)
	todayStr := today.Format("2006-01-02")
	h, m := effectiveTime(t)
	freq := t.FreqOrDefault()

	// ---- 步骤 0：前置短路（§3.3，必须写，见下方说明）----
	//
	// 「今天已收尾且无待重试」直接判不到期。
	// 不写这一条会漏掉一个真实错乱：done_day=今天、现在是今天 07:00（未到 T）时，
	// 步骤 2 的 daily 分支会退回「昨天 T」，距今 23 小时在 24h 窗口内 →
	// 又把昨天补签一遍。每天多签一次，且发生在凌晨，伪装成「补跑」。
	if ts.DoneDay == todayStr && ts.NextRetryAt == "" {
		// 仍然要算出 NextRun 供页面展示。
		s.NextRun, s.HasNextRun = nextRunOf(t, ts, now, freq, h, m)
		return s
	}

	// ---- 步骤 2：最近一个「未收尾的计划时刻」 ----
	lastDue, hasLastDue := lastDueOf(t, ts, now, freq, h, m, todayStr)
	s.LastDue = lastDue
	s.HasLastDue = hasLastDue

	// ---- 步骤 3：是否到期 ----
	if hasLastDue {
		window := time.Duration(t.CatchupHoursOrDefault()) * time.Hour
		// 补跑窗口截到当日 24:00（用户 2026-12-09 拍板）：
		// 窗口内但已跨零点，就不补前一天那次。
		// 效果是「当天的事当天了」，也避免 00:30 开机把昨天的签成今天。
		if endOfDay := dayOf(lastDue).AddDate(0, 0, 1); lastDue.Add(window).After(endOfDay) {
			window = endOfDay.Sub(lastDue)
		}
		diff := now.Sub(lastDue)
		switch {
		case diff < 0:
			// 还没到点
		case diff <= window:
			// 待重试未到点时不执行（除非已经到期且无待重试）
			if ts.NextRetryAt != "" {
				if rt, err := time.ParseInLocation("2006-01-02 15:04:05", ts.NextRetryAt, now.Location()); err == nil {
					if now.Before(rt) {
						// 有未到的重试计划，先不动
						s.Trigger = ""
						break
					}
					// 重试已到点
					s.Due = true
					s.Trigger = retryTrigger(t, ts)
					break
				}
			}
			s.Due = true
			if diff <= onTimeTolerance {
				s.Trigger = "正常"
			} else {
				s.Trigger = "补跑"
			}
		default:
			// ---- 步骤 3b：超窗作废 ----
			s.Expired = true
			// interval 的 lastDue 由 done_day+N 算出，done_day 不前进就永远
			// 停在同一天、永远超窗 → 该任务再也不会执行（R12 死锁）。
			// 所以超窗时要把 done_day 推进到今天，语义是「这次算错过，
			// 下一次从今天起算 N 天」。
			if freq == "interval" {
				s.ExpiredInterval = true
			}
		}
	}

	// ---- 步骤 5：NextRun ----
	s.NextRun, s.HasNextRun = nextRunOf(t, ts, now, freq, h, m)
	return s
}

// retryTrigger 生成「重试 n/N」文案。
func retryTrigger(t Task, ts *TaskState) string {
	total := t.RetryTimesOrDefault()
	// ts.RetryCount 在失败时就已 +1 并排定重试，所以它本身就是
	// 「这次要执行的是第几次重试」，不要再 +1（否则首次重试会打成 2/N）。
	n := ts.RetryCount
	if n < 1 {
		n = 1
	}
	if n > total {
		n = total
	}
	return "重试 " + strconv.Itoa(n) + "/" + strconv.Itoa(total)
}

// lastDueOf 计算最近一个未收尾的计划时刻（§3.3 步骤 2）。
func lastDueOf(t Task, ts *TaskState, now time.Time, freq string, h, m int, todayStr string) (time.Time, bool) {
	today := dayOf(now)

	switch freq {
	case "weekly":
		days := t.WeekdaysOrDefault()
		// 从今天往回最多 7 天，找「勾选日 且 该日 T <= now」的最近一天。
		for i := 0; i <= 7; i++ {
			d := today.AddDate(0, 0, -i)
			if !containsInt(days, weekdayOf(d)) {
				continue
			}
			cand := atTime(d, h, m)
			if cand.After(now) {
				continue
			}
			// 已收尾的日期跳过，继续往前（§3.3 步骤 2 的「跳过 done_day」）。
			// 这一条防的是「done_day=今天、现在次日 00:30」——此时退回的
			// 昨天正好等于 done_day，靠日期比对拦下。
			if ts.DoneDay == cand.Format("2006-01-02") {
				continue
			}
			return cand, true
		}
		return time.Time{}, false

	case "interval":
		// done_day 为空 → 今天 T；否则 done_day + N 天的 T。
		if ts.DoneDay == "" {
			return atTime(today, h, m), true
		}
		base, err := time.ParseInLocation("2006-01-02", ts.DoneDay, now.Location())
		if err != nil {
			return atTime(today, h, m), true
		}
		cand := atTime(base.AddDate(0, 0, t.IntervalDaysOrDefault()), h, m)
		if cand.Format("2006-01-02") == ts.DoneDay {
			// 理论上不会发生（N>=1），保险起见跳过
			return time.Time{}, false
		}
		return cand, true

	default: // daily
		cand := atTime(today, h, m)
		if now.Before(cand) {
			cand = atTime(today.AddDate(0, 0, -1), h, m)
		}
		if ts.DoneDay == cand.Format("2006-01-02") {
			return time.Time{}, false
		}
		return cand, true
	}
}

// nextRunOf 计算下一次计划时刻（§3.3 步骤 5）。
func nextRunOf(t Task, ts *TaskState, now time.Time, freq string, h, m int) (time.Time, bool) {
	today := dayOf(now)

	switch freq {
	case "weekly":
		days := t.WeekdaysOrDefault()
		for i := 0; i <= 8; i++ {
			d := today.AddDate(0, 0, i)
			if !containsInt(days, weekdayOf(d)) {
				continue
			}
			cand := atTime(d, h, m)
			if cand.After(now) {
				return cand, true
			}
		}
		return time.Time{}, false

	case "interval":
		n := t.IntervalDaysOrDefault()
		if ts.DoneDay == "" {
			cand := atTime(today, h, m)
			if cand.After(now) {
				return cand, true
			}
			return atTime(today.AddDate(0, 0, n), h, m), true
		}
		base, err := time.ParseInLocation("2006-01-02", ts.DoneDay, now.Location())
		if err != nil {
			return atTime(today.AddDate(0, 0, n), h, m), true
		}
		cand := atTime(base.AddDate(0, 0, n), h, m)
		// 若算出的时刻还在过去（长期离线），按 N 天步进到未来。
		for !cand.After(now) {
			cand = atTime(cand.AddDate(0, 0, n), h, m)
		}
		return cand, true

	default: // daily
		cand := atTime(today, h, m)
		if cand.After(now) {
			return cand, true
		}
		return atTime(today.AddDate(0, 0, 1), h, m), true
	}
}

// taskDue 判断任务此刻是否该执行。是 scheduleOf 的薄封装。
func taskDue(t Task, ts *TaskState, now time.Time) (bool, string) {
	s := scheduleOf(t, ts, now)
	return s.Due, s.Trigger
}

// normalizeAll 按任务做跨天归零（§3.1 第 3 点、B5）。
//
// 为什么必须显式：1.5 的 Due() 就地改 state.RetryCount 是有副作用的判定函数，
// 单任务时还能忍；多任务时对 N 个任务调 N 次判定，归零逻辑会执行 N 遍。
// 把它移出判定、单独跑一遍，判定才真正无副作用。
func normalizeAll(cfg *Config, state *State, now time.Time) {
	if cfg == nil || state == nil {
		return
	}
	today := now.Format("2006-01-02")
	for _, t := range cfg.Tasks {
		ts := state.Tasks[t.ID]
		if ts == nil {
			continue
		}
		if ts.RetryDay != today {
			// 跨天：昨天的重试次数对新的一天无效。
			ts.RetryCount = 0
			ts.RetryDay = today
			ts.NextRetryAt = ""
		}
	}
}

// RunTime 读取 CHECKIN_TIME（形如 08:00），解析失败回落到 08:00。
func RunTime() (hour, minute int) {
	v := os.Getenv("CHECKIN_TIME")
	parts := splitTime(v)
	if parts == nil {
		return 8, 0
	}
	return parts[0], parts[1]
}

func splitTime(v string) []int {
	if len(v) < 4 {
		return nil
	}
	var h, m int
	if _, err := fmt.Sscanf(v, "%d:%d", &h, &m); err != nil {
		return nil
	}
	if h < 0 || h > 23 || m < 0 || m > 59 {
		return nil
	}
	return []int{h, m}
}


// ---------------------------------------------------------------------
// 执行入口（手动路径；daemon 路径在 main.go 里按任务判定后调用 RunTask）
// ---------------------------------------------------------------------

// RunAll 依次执行所有启用的任务（手动「立即签到」用）。
//
// 注意：这里**不看周期与到期**。手动就是「现在就跑」，用户点了按钮还去
// 判断「今天是否该跑」是反直觉的；到期判定只属于 daemon。
func RunAll(cfg *Config, logger *Logger) []Result {
	var results []Result
	for _, t := range cfg.Tasks {
		if !t.Enable {
			logger.Write("跳过未启用的任务：%s", t.Name)
			continue
		}
		logger.Write("开始执行任务：%s（%s）", t.Name, t.Type)
		res := RunTask(t, map[string]string{}, func(format string, args ...interface{}) {
			logger.Write(format, args...)
		})
		logResult(res, logger)
		results = append(results, res)
	}
	return results
}

// RunOne 只执行指定 id 的任务（手动单任务）。
func RunOne(cfg *Config, id string, logger *Logger) []Result {
	for _, t := range cfg.Tasks {
		if t.ID != id {
			continue
		}
		logger.Write("开始执行任务：%s（%s）", t.Name, t.Type)
		res := RunTask(t, map[string]string{}, func(format string, args ...interface{}) {
			logger.Write(format, args...)
		})
		logResult(res, logger)
		return []Result{res}
	}
	logger.Write("找不到任务：%s", id)
	return nil
}

// logResult 打一行执行结果。三个符号是 tools/checkin-run.js 的断言依据，不能改。
func logResult(res Result, logger *Logger) {
	switch res.Status {
	case StatusOK:
		logger.Write("  ✅ %s", res.Message)
	case StatusAlready:
		logger.Write("  ☑️ %s", res.Message)
	default:
		logger.Write("  ❌ %s", res.Message)
	}
}

// NextRun 计算全局默认时刻的下一次执行，仅供 status 展示（1.5 兼容）。
func NextRun(now time.Time) time.Time {
	h, m := RunTime()
	target := atTime(dayOf(now), h, m)
	if !now.Before(target) {
		target = target.AddDate(0, 0, 1)
	}
	return target
}
// PidFilePath 返回 pidfile 路径。
func PidFilePath() string {
	return filepath.Join(DefaultConfDir(), "checkin.pid")
}

// WritePid 写 pidfile。
func WritePid() error {
	p := PidFilePath()
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		return err
	}
	return os.WriteFile(p, []byte(strconv.Itoa(os.Getpid())), 0o644)
}

// RemovePid 删 pidfile。
func RemovePid() {
	_ = os.Remove(PidFilePath())
}

// AlreadyRunning 检查是否已有实例在跑。
func AlreadyRunning() (int, bool) {
	data, err := os.ReadFile(PidFilePath())
	if err != nil {
		return 0, false
	}
	pid, err := strconv.Atoi(trimSpace(string(data)))
	if err != nil || pid <= 0 {
		return 0, false
	}
	if proc, err := os.FindProcess(pid); err == nil {
		if err := proc.Signal(syscallSignalZero); err == nil {
			return pid, true
		}
	}
	return 0, false
}

func trimSpace(s string) string {
	for len(s) > 0 {
		c := s[0]
		if c == ' ' || c == '\n' || c == '\r' || c == '\t' {
			s = s[1:]
			continue
		}
		break
	}
	for len(s) > 0 {
		c := s[len(s)-1]
		if c == ' ' || c == '\n' || c == '\r' || c == '\t' {
			s = s[:len(s)-1]
			continue
		}
		break
	}
	return s
}