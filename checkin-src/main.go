package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/signal"
	"syscall"
	"time"
)

func main() {
	if len(os.Args) < 2 {
		usage()
		os.Exit(1)
	}
	switch os.Args[1] {
	case "daemon":
		cmdDaemon()
	case "run":
		id := ""
		if len(os.Args) > 2 {
			id = os.Args[2]
		}
		cmdRun(id)
	case "status":
		cmdStatus()
	case "presets":
		out, _ := json.MarshalIndent(Presets(), "", "  ")
		fmt.Println(string(out))
	case "version":
		fmt.Println(Version)
	case "plan":
		cmdPlan()
	case "check-config":
		cmdCheckConfig()
	default:
		usage()
		os.Exit(1)
	}
}

// Version 由构建脚本用 -X main.Version=... 注入（见 tools/build_bin.sh）。
// 必须是 var 而不是 const：-X 只能改 var，用 const 会让注入静默失效，
// 结果就是 A3 那个「版本号永远 0.1.1」的老问题。
// 这里的默认值只在 `go run` / `go test` 直接跑源码时可见。
var Version = "0.3.0-dev"

func usage() {
	fmt.Fprintln(os.Stderr, "用法: checkin {daemon|run [任务id]|status|plan|presets|version|check-config <文件>}")
}

// cmdDaemon 常驻进程：每 30 秒醒一次，到点且今天没跑过就执行。
func cmdDaemon() {
	if pid, ok := AlreadyRunning(); ok {
		fmt.Fprintf(os.Stderr, "已有实例在运行（pid %d）\n", pid)
		os.Exit(1)
	}
	if err := WritePid(); err != nil {
		fmt.Fprintf(os.Stderr, "写 pidfile 失败：%v\n", err)
		os.Exit(1)
	}
	defer RemovePid()

	logger := NewLogger()
	cfgPath := DefaultConfigPath()
	statePath := DefaultStatePath()

	logger.Write("checkin %s 启动，pid=%d", Version, os.Getpid())
	h, m := RunTime()
	logger.Write("默认执行时刻：%02d:%02d（未单独设置时刻的任务使用）", h, m)

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()

	ticker := time.NewTicker(30 * time.Second)
	defer ticker.Stop()

	// 1.6：开机即做一次巡检。补跑窗口由每个任务的 catchup_hours 决定，
	// 不再是 1.5 那种「run_on_boot=1 就不管几点直接跑」的粗放行为。
	// run_on_boot 仍然保留，语义变成「插件启动时是否立即巡检一次」：
	// 关闭时等到下一个 tick（最多 30 秒），行为差别很小但语义更清楚。
	if os.Getenv("CHECKIN_RUN_ON_BOOT") == "1" {
		logger.Write("启动巡检已开启，立即检查是否有任务需要补跑")
		runDueTasks(cfgPath, statePath, logger, time.Now())
	}

	for {
		select {
		case <-ctx.Done():
			logger.Write("checkin 收到退出信号，pid=%d", os.Getpid())
			// 退出日志写在上一轮结束符之后了；补一个标记，让前端按最后一个
			// 切分时也能看到这行（DEF-18 的同一条规则，不能只修一半）。
			logger.Finish()
			return
		case now := <-ticker.C:
			runDueTasks(cfgPath, statePath, logger, now)
		}
	}
}

// runAllFn 是 RunAll 的间接引用，供单测注入结果。
//
// 为什么需要它：手动路径的状态语义是必须测的核心逻辑，但它内部会真的
// 发网络请求。用一个可替换的间接引用，测试就能精确构造各种场景。
var runAllFn = RunAll

// runTaskFn 是 RunTask 的间接引用，供 daemon 路径的单测注入结果。
//
// 与 runAllFn 分开：daemon 是「逐任务判定再执行」，注入点必须能按任务
// 返回不同结果，而不是一整轮结果列表。
var runTaskFn = RunTask

// recordTaskOutcome 把**单个任务**的执行结果落盘（v2 按任务语义）。
//
// 这是 1.6 的唯一落盘入口：daemon 自动执行与手动「立即签到」共用，
// 只是 manual 影响失败分支。1.5 的 recordOutcome 按「整轮」写一个全局
// last_run_date，一个任务失败会把所有任务拉回来重跑（C2 要修的根）。
//
// D3/§3.4 语义：
//   - 成功/已签到 → 写 done_day、last_ok；清空 retry_count 与 next_retry_at
//   - 自动失败且还有额度 → retry_count++、排 next_retry_at；**不写** done_day
//   - 自动失败且额度用尽（或重试会跨到次日）→ 写 done_day（放弃当天），清空 next_retry_at
//   - 手动失败 → 三者都不动（1.5 语义，F-05 边界 2 明确要求保留）
func recordTaskOutcome(cfg *Config, state *State, t Task, res Result, manual bool, now time.Time, logger *Logger) {
	// 手动路径也走同一道 id 复用防线：记录若属于别的任务，先重置再写本次结果。
	ts, _ := taskStateFor(state, t)
	today := now.Format("2006-01-02")
	stamp := now.Format("2006-01-02 15:04:05")

	ts.LastStatus = string(res.Status)
	ts.LastAttempt = stamp

	if res.Status == StatusOK || res.Status == StatusAlready {
		ts.DoneDay = today
		ts.LastOK = today
		ts.RetryCount = 0
		ts.RetryDay = today
		ts.NextRetryAt = ""
		return
	}

	// 失败分支
	if manual {
		// 手动失败不消耗自动重试额度、不写 done_day、不动 next_retry_at。
		// 理由见 §3.4：RetryCount 是 daemon 的预算，用户拿它试 Cookie
		// 不该把当天自动签到废掉。
		logger.Write("  手动执行失败，不计入自动重试次数")
		return
	}

	// 跨天保护：若 RetryDay 不是今天，预算重新开始。
	if ts.RetryDay != today {
		ts.RetryCount = 0
		ts.RetryDay = today
	}

	total := t.RetryTimesOrDefault()
	if ts.RetryCount >= total {
		ts.DoneDay = today
		ts.NextRetryAt = ""
		logger.Write("  已按配置放弃当天重试（已重试 %d/%d 次）", ts.RetryCount, total)
		return
	}

	next := now.Add(t.RetryIntervalOrDefault())
	// 重试跨到次日 → 不排，按用尽处理（F-05 边界 4：落到次日不再补出）。
	if next.Format("2006-01-02") != today {
		ts.DoneDay = today
		ts.NextRetryAt = ""
		logger.Write("  下次重试会跨到次日，按用尽处理，今日不再重试")
		return
	}

	ts.RetryCount++
	ts.RetryDay = today
	ts.NextRetryAt = next.Format("2006-01-02 15:04:05")
	logger.Write("  第 %d/%d 次失败，已排定 %s 重试", ts.RetryCount, total, next.Format("15:04"))
}

// appendHistory 把结果写进 history（两路径共用）。
func appendHistory(state *State, results []Result) {
	state.History = append(state.History, results...)
}

// saveStateWithLegacy 落盘前先按聚合规则维护 1.5 的旧字段，再保存。
func saveStateWithLegacy(cfg *Config, state *State, statePath string, now time.Time, logger *Logger) {
	aggregateLegacy(cfg, state, now)
	if err := state.Save(statePath); err != nil {
		logger.Write("状态保存失败：%v", err)
	}
}

// runDueTasks 是 daemon 的一轮：只跑到期的任务（1.6 核心）。
//
// 与 1.5 的 runAndRecord 的区别：不再「一个到点全跑」，而是逐任务判定。
// 串行且按列表顺序——路由器内存有限，并发会互相拖死（F-01 边界 2）。
func runDueTasks(cfgPath, statePath string, logger *Logger, now time.Time) {
	cfg, err := LoadConfig(cfgPath)
	if err != nil {
		logger.Write("配置读取告警：%v", err)
	}
	// 本轮从这里开始计：此前写入的内容（daemon 启动日志等）不算本轮，
	// 否则「本轮没跑任何任务」也会补一个结束符（DEF-18）。
	logger.MarkRoundStart()

	state := LoadState(statePath)
	// 载入后立刻取指纹：本轮的任何改动（迁移 / prune / 跨天归零 / 超窗作废 /
	// 执行结果 / 签名补水）只要让内存与磁盘不再一致，就落盘。
	//
	// 为什么不再用「本轮有任务跑过」当落盘条件：删掉任务后 prune 只在内存生效，
	// 磁盘上的旧记录会一直被读回来，同 id 的新任务继承别人的 done_day 而被
	// 静默跳过（DEF-16），state.json 里也长期堆着已删任务的键（DEF-17）。
	before := stateFingerprint(state)

	// 迁移必须在任何调度之前（迁移需要任务列表，LoadState 拿不到）。
	if MigrateState(cfg, state, now) {
		logger.Write("state.json 已从 1.5 结构迁移到 v2（按任务隔离）")
	}
	pruneState(cfg, state)
	normalizeAll(cfg, state, now)

	if countEnabled(cfg) == 0 {
		logNoTasks(cfg, logger)
		// 零任务时不再无条件写盘：没有内容变化就不写（否则每 30 秒刷一次文件）。
		if stateFingerprint(state) != before {
			saveStateWithLegacy(cfg, state, statePath, now, logger)
		}
		logger.FinishRound()
		return
	}

	var ran []Result
	notDue := 0
	for _, t := range cfg.Tasks {
		if !t.Enable {
			continue
		}
		// id 可能被新任务复用（页面按 tasks.length 取号），记录若不属于
		// 当前任务就重置，避免沿用别人的 done_day 静默跳过（DEF-16）。
		ts, reset := taskStateFor(state, t)
		if reset {
			logger.Write("任务 %s 的执行记录与当前配置不一致（任务 id 被新任务复用），已按新任务重新起算", t.Name)
		}
		sc := scheduleOf(t, ts, now)

		// 超窗作废：interval 必须把 done_day 推进到今天，否则永久死锁（R12）。
		if sc.ExpiredInterval {
			ts.DoneDay = now.Format("2006-01-02")
			state.Tasks[t.ID] = ts
			logger.Write("任务 %s 的上次计划已超出补跑窗口，本次作废，按今天重新起算", t.Name)
		}

		if !sc.Due {
			notDue++
			continue
		}

		// 日志格式冻结（§4.5）：前缀与符号不能改，tools/checkin-run.js 依赖。
		logger.Write("开始执行任务：%s（%s）［%s］", t.Name, t.Type, sc.Trigger)
		res := runTaskFn(t, map[string]string{}, func(format string, args ...interface{}) {
			logger.Write(format, args...)
		})
		logResult(res, logger)
		// 用本轮 tick 的时刻而不是 time.Now()：重试排期以 tick 为基准，
		// 与到期判定同一时间源。差最多 30 秒，但可测且不会出现
		// 「判定用 A 时刻、排期用 B 时刻」的错位。
		recordTaskOutcome(cfg, state, t, res, false, now, logger)
		ran = append(ran, res)
	}

	if len(ran) > 0 {
		// 「未到期」只打一行汇总，不逐任务打（§4.5）：否则一天 2880 个 tick
		// 会把真正的失败挤出 64KB 截断窗口。
		if notDue > 0 {
			logger.Write("未到期的任务：%d 个", notDue)
		}
		appendHistory(state, ran)
		logSummary(ran, logger)
	}
	// 没有任何任务到期时不写日志（避免每 30 秒刷一行挤掉真正的失败），
	// 但只要 state 变了就写盘——prune、迁移、跨天归零、超窗作废都会改 state，
	// 漏写的代价是旧记录被反复读回（DEF-16/DEF-17）。内容没变则不写，
	// 保证「一天 2880 个 tick 不产生写盘噪音」。
	if stateFingerprint(state) != before {
		saveStateWithLegacy(cfg, state, statePath, now, logger)
	}
	// 无论有没有任务跑、也无论有没有落盘，只要本轮往日志写过内容就补结束符：
	// 前端按最后一个结束符切分，才能看到 tick 里自动执行的记录（DEF-18）。
	// 没写内容则什么都不做，避免每 30 秒多一行标记。
	logger.FinishRound()
}

// logSummary 打一行结果汇总。
func logSummary(results []Result, logger *Logger) {
	ok, already, fail := 0, 0, 0
	for _, r := range results {
		switch r.Status {
		case StatusOK:
			ok++
		case StatusAlready:
			already++
		default:
			fail++
		}
	}
	logger.Write("本轮完成：成功 %d，已签到 %d，失败 %d", ok, already, fail)
}

// hasTasksArray 判断 JSON 里 tasks 字段是不是数组。
//
// 为什么不直接看 cfg.Tasks == nil：null 与 [] 解出来都是 nil，
// 但前者是坏配置（会把用户任务清空），后者是合法的空配置。
func hasTasksArray(data []byte) bool {
	var probe struct {
		Tasks json.RawMessage `json:"tasks"`
	}
	if err := json.Unmarshal(data, &probe); err != nil {
		return false
	}
	trimmed := bytes.TrimSpace(probe.Tasks)
	return len(trimmed) > 0 && trimmed[0] == '['
}

// cmdRun 立即执行一次（供网页「立即签到」按钮调用）。
//
// 状态语义与 daemon 对齐（DEF-08）：成功后写 last_run_date，daemon 到点
// 不会再跑一遍。失败**不消耗**自动重试额度（理由见 recordOutcome）。
func cmdRun(id string) {
	logger := NewLogger()
	logger.Reset()
	cfgPath := DefaultConfigPath()
	statePath := DefaultStatePath()

	cfg, err := LoadConfig(cfgPath)
	if err != nil {
		logger.Write("配置读取告警：%v", err)
	}

	logger.Write("手动执行签到（%s）", time.Now().Format("2006-01-02 15:04:05"))

	// DEF-02：零任务时明确说出来，别让用户以为「签到了但没结果显示」。
	// 判据用「启用任务数」而不是 len(cfg.Tasks)：任务全被禁用时，
	// RunAll 同样什么都不做，静默退出一样会让人误解。
	if id == "" && countEnabled(cfg) == 0 {
		logNoTasks(cfg, logger)
		logger.Finish()
		return
	}

	state := LoadState(statePath)
	now := time.Now()
	// 手动路径也要迁移：用户升级后第一次可能是先点「立即签到」而不是等 daemon。
	if MigrateState(cfg, state, now) {
		logger.Write("state.json 已从 1.5 结构迁移到 v2（按任务隔离）")
	}

	var results []Result
	if id != "" {
		results = RunOne(cfg, id, logger)
	} else {
		// 走 runAllFn 而不是直接 RunAll：让单测能注入结果，
		// 从而验证「cmdRun 确实用了 manual 语义」。
		results = runAllFn(cfg, logger)
	}

	// 按任务落盘：每个结果写自己的 TaskState。
	// 手动成功也写 done_day —— 这正是 DEF-08 的修法：手动签过，daemon 就不该再签一次。
	for _, res := range results {
		var task Task
		found := false
		for _, t := range cfg.Tasks {
			if t.ID == res.TaskID {
				task = t
				found = true
				break
			}
		}
		if !found {
			// 找不到任务定义（配置刚被改过）：只记历史，不动状态。
			continue
		}
		recordTaskOutcome(cfg, state, task, res, true, now, logger)
	}
	appendHistory(state, results)
	if len(results) > 0 {
		logSummary(results, logger)
	}
	saveStateWithLegacy(cfg, state, statePath, now, logger)
	logger.Finish()
}

// logNoTasks 在「没有任何可执行任务」时说明原因。
//
// 抽成函数而不是两处各写一遍：daemon（runAndRecord）与手动（cmdRun）
// 必须给出**完全一样**的文案，否则用户按日志搜关键字时会漏掉一半场景。
// 判据统一用 countEnabled：RunAll 只跑启用任务，任务全被禁用时它同样
// 什么都不做，静默退出一样会让人误以为「跑了但没结果」。
func logNoTasks(cfg *Config, logger *Logger) {
	if len(cfg.Tasks) == 0 {
		logger.Write("没有可执行的任务：任务列表为空。请在网页「从预设添加」里建一个任务。")
		return
	}
	logger.Write("没有可执行的任务：%d 个任务全部处于禁用状态，请先勾选启用。", len(cfg.Tasks))
}

// countEnabled 数启用的任务。RunAll 只跑这些，所以「有没有活干」看它。
func countEnabled(cfg *Config) int {
	n := 0
	for _, t := range cfg.Tasks {
		if t.Enable {
			n++
		}
	}
	return n
}

// cmdCheckConfig 校验一份 tasks.json 是否可被本程序解析。
//
// 存在的理由：脚本层在写配置前必须能拦住坏 JSON，否则一次错误提交
// 会把好的配置覆盖掉，用户看到「已同步 N 个任务」却什么都没跑。
// 而真机没有 python3（原实现依赖它，等于从不校验），
// 所以校验必须用**目标机器上本来就有、且与真正读配置是同一份代码**的程序——就是自己。
//
// 退出码：0 = 可解析；1 = 解析失败或结构不合法。
// 只校验不修改，可以安全地对着即将覆盖的文件跑。
func cmdCheckConfig() {
	if len(os.Args) < 3 {
		fmt.Fprintln(os.Stderr, "用法: checkin check-config <tasks.json>")
		os.Exit(1)
	}
	path := os.Args[2]

	data, err := os.ReadFile(path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "读取失败：%v\n", err)
		os.Exit(1)
	}

	var cfg Config
	if err := json.Unmarshal(data, &cfg); err != nil {
		fmt.Fprintf(os.Stderr, "JSON 解析失败：%v\n", err)
		os.Exit(1)
	}

	// 能解析还不够：tasks 必须是**数组**。
	// json.Unmarshal 对 {"tasks":null} 也返回成功，cfg.Tasks 是 nil，
	// LoadConfig 会当成「合法的空配置」，用户的任务被静默清空。
	// 所以这里显式检查原始字节里 tasks 后面跟的是 [，而不是只看能否解析。
	if !hasTasksArray(data) {
		fmt.Fprintln(os.Stderr, `tasks 字段缺失或不是数组（形如 "tasks": []）`)
		os.Exit(1)
	}
	if err := cfg.ValidateAll(); err != nil {
		fmt.Fprintf(os.Stderr, "任务校验失败：%v\n", err)
		os.Exit(1)
	}
}
func cmdStatus() {
	cfg, err := LoadConfig(DefaultConfigPath())
	if err != nil {
		fmt.Fprintf(os.Stderr, "配置读取告警：%v\n", err)
	}
	state := LoadState(DefaultStatePath())
	now := time.Now()

	pid, running := AlreadyRunning()
	out := map[string]interface{}{
		"version":       Version,
		"running":       running,
		"pid":           pid,
		"last_run_date": state.LastRunDate,
		"retry_count":   state.RetryCount,
		"next_run":      NextRun(now).Format("2006-01-02 15:04:05"),
		"task_count":    len(cfg.Tasks),
		"history":       state.History,
	}
	b, _ := json.MarshalIndent(out, "", "  ")
	fmt.Println(string(b))
}
// PlanTask 是 plan 子命令里单个任务的一行（§4.4 冻结契约）。
type PlanTask struct {
	ID           string `json:"id"`
	Enabled      bool   `json:"enabled"`
	NextRun      string `json:"next_run"`
	DoneToday    bool   `json:"done_today"`
	LastStatus   string `json:"last_status"`
	PendingRetry string `json:"pending_retry"`
}

// PlanOutput 是 plan 子命令的完整返回。
type PlanOutput struct {
	Now   string     `json:"now"`
	Tasks []PlanTask `json:"tasks"`
}

// cmdPlan 输出「各任务下次执行 + 路由器当前时间」（F-08）。
//
// 为什么不复用 status：status 带 history（最近 30 条，3~6KB），而 plan 是
// 页面轮询接口。每 30 秒回传几 KB 历史在路由器上是纯浪费。status 保持不动。
//
// next_run 必须由 Go 算：与到期判定共用 scheduleOf，避免「页面显示下周一、
// 实际周三跑了」这类分叉（§3.3 的核心约束）。
func cmdPlan() {
	cfg, err := LoadConfig(DefaultConfigPath())
	if err != nil {
		fmt.Fprintf(os.Stderr, "配置读取告警：%v\n", err)
	}
	state := LoadState(DefaultStatePath())
	now := time.Now()
	if MigrateState(cfg, state, now) {
		_ = state.Save(DefaultStatePath())
	}

	out := PlanOutput{
		Now:   now.Format("2006-01-02 15:04:05"),
		Tasks: make([]PlanTask, 0, len(cfg.Tasks)),
	}
	today := now.Format("2006-01-02")
	for _, t := range cfg.Tasks {
		// 与 daemon 共用同一道 id 复用防线：否则页面会把别人的 done_day
		// 当成这个新任务的「今日已完成」（DEF-16 的现象就长这样）。
		// 这里只在内存里重置、不落盘 —— plan 是页面轮询接口，不该产生写盘。
		ts, _ := taskStateFor(state, t)
		p := PlanTask{
			ID:           t.ID,
			Enabled:      t.Enable,
			DoneToday:    ts.DoneDay == today,
			LastStatus:   ts.LastStatus,
			PendingRetry: ts.NextRetryAt,
		}
		if t.Enable {
			sc := scheduleOf(t, ts, now)
			if sc.HasNextRun {
				p.NextRun = sc.NextRun.Format("2006-01-02 15:04:05")
			}
		}
		out.Tasks = append(out.Tasks, p)
	}
	b, _ := json.MarshalIndent(out, "", "  ")
	fmt.Println(string(b))
}