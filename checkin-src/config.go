package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

// SchemaVersion 是 tasks.json 的结构版本。
// 新增字段时只增不改，升级插件时按这个版本号做迁移，不要求用户重新配置。
const SchemaVersion = 1

// MatchRule 描述一条判定规则。
type MatchRule struct {
	Type  string `json:"type"` // contains | regex
	Value string `json:"value"`
}

// ExtractRule 描述从响应中提取变量的规则（chain 类型使用）。
type ExtractRule struct {
	Var  string `json:"var"`
	Type string `json:"type"` // json | regex | header
	Path string `json:"path"`
}

// Step 是一次 HTTP 请求。
type Step struct {
	Name         string            `json:"name,omitempty"`
	Method       string            `json:"method,omitempty"`
	URL          string            `json:"url,omitempty"`
	Headers      map[string]string `json:"headers,omitempty"`
	Cookie       string            `json:"cookie,omitempty"`
	Auth         string            `json:"auth,omitempty"`
	Body         string            `json:"body,omitempty"`
	SuccessMatch *MatchRule        `json:"success_match,omitempty"`
	AlreadyMatch *MatchRule        `json:"already_match,omitempty"`
	Extract      []ExtractRule     `json:"extract,omitempty"`
}

// Task 是一个签到任务。三种类型共用同一份结构，靠 Type 区分：
//
//	http    —— 单次请求，字段与 Step 相同
//	chain   —— 多步请求，用 Steps
//	adapter —— 内置站点适配器，用 Adapter 指定（签名/专用判定由代码完成）
//
// 历史上的 script 类型已删除（D1）：它以 root 身份执行用户填的任意路径，
// 攻击面远超需求，而 smzdm 用不到。
type Task struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Enable  bool   `json:"enable"`
	Type    string `json:"type"`
	Timeout int    `json:"timeout,omitempty"`

	// type=http
	Method       string            `json:"method,omitempty"`
	URL          string            `json:"url,omitempty"`
	Headers      map[string]string `json:"headers,omitempty"`
	Cookie       string            `json:"cookie,omitempty"`
	Auth         string            `json:"auth,omitempty"`
	Body         string            `json:"body,omitempty"`
	SuccessMatch *MatchRule        `json:"success_match,omitempty"`
	AlreadyMatch *MatchRule        `json:"already_match,omitempty"`

	// type=chain
	Steps []Step `json:"steps,omitempty"`

	// type=adapter
	Adapter string `json:"adapter,omitempty"`

	// ---- 1.6 新增：调度字段（全部可选，缺失即 1.5 行为）----
	//
	// 字段名取得短、扁平，是为了守住 dbus 单键约 4KB 的硬限制
	// （见 docs/12-架构-签到增强.md §2.1），不要改成嵌套对象。

	// Time 是任务独立执行时刻 HH:MM；空 = 继承全局 checkin_time。
	Time string `json:"time,omitempty"`
	// Freq 是周期：daily / weekly / interval；空 = daily。
	Freq string `json:"freq,omitempty"`
	// Weekdays 是每周执行日，1=周一 … 7=周日；空 = 每天。
	Weekdays []int `json:"weekdays,omitempty"`
	// IntervalDays 是「每 N 天」的 N，1~30；0 = 未设置（按 1 处理）。
	IntervalDays int `json:"interval_days,omitempty"`
	// RetryTimes 是当天额外重试次数 0~5；nil = 未设置（按 3 处理）。
	//
	// 必须用 *int：0 是有效值（不重试），与「用户没填」语义不同。
	// 用普通 int 会让两者都变成 0，永久丢失区别（§2.2）。
	RetryTimes *int `json:"retry_times,omitempty"`
	// RetryInterval 是重试间隔（分钟）1~120；0 = 未设置（按 10 处理）。
	RetryInterval int `json:"retry_interval,omitempty"`
	// CatchupHours 是补跑窗口（小时）0~24；nil = 未设置（按 24 处理）。
	// 同样必须用 *int：0 表示「不补跑」，是有意义的取值。
	CatchupHours *int `json:"catchup_hours,omitempty"`
}


// ---- 1.6 调度字段的默认值（冻结，见 docs/12-架构-签到增强.md §2.1）----

const (
	// DefaultRetryTimes 是未设置 retry_times 时的默认重试次数。
	// 注意 1.5 是「3 次 / 30 秒」，1.6 改成「3 次 / 10 分钟」，
	// 属有意的行为变化（30 秒重试几乎跨不过一次网络抖动），已写进发布说明。
	DefaultRetryTimes = 3
	// DefaultRetryInterval 是未设置 retry_interval 时的默认间隔（分钟）。
	DefaultRetryInterval = 10
	// DefaultCatchupHours 是未设置 catchup_hours 时的默认补跑窗口（小时）。
	// 24 小时 = 当天内都补，与 1.5 的「启动补跑」效果一致。
	DefaultCatchupHours = 24
	// DefaultIntervalDays 是未设置 interval_days 时的默认间隔天数。
	DefaultIntervalDays = 1
)

// Normalize 把新增的调度字段规范化到可判定状态。
//
// 为什么**不**在这里把 *int 的 nil 填成默认值：
//   §2.2 要求「写配置时不把默认值回写」，让「用户没填」保持可追踪。
//   若 Normalize 把 nil 改成 &3，Save 就会把 3 写进用户的 tasks.json，
//   用户以后想改默认值规则时，历史任务不会跟随（它们已被固化）。
//   所以默认值统一由下面几个 XxxOrDefault() 访问器在**读取时**解析，
//   Normalize 只做字符串规范化（去空白、小写、去重排序）。
func (t *Task) Normalize() {
	t.Freq = strings.ToLower(strings.TrimSpace(t.Freq))
	t.Time = strings.TrimSpace(t.Time)
	if t.Freq == "" {
		t.Freq = "daily"
	}
	if len(t.Weekdays) > 0 {
		seen := make(map[int]bool, len(t.Weekdays))
		out := make([]int, 0, len(t.Weekdays))
		for _, d := range t.Weekdays {
			if d < 1 || d > 7 || seen[d] {
				continue
			}
			seen[d] = true
			out = append(out, d)
		}
		sort.Ints(out)
		t.Weekdays = out
	}
}

// FreqOrDefault 返回规范化后的周期类型。
func (t *Task) FreqOrDefault() string {
	if t.Freq == "" {
		return "daily"
	}
	return t.Freq
}

// RetryTimesOrDefault 返回当天额外重试次数。nil（用户没填）= 3；显式 0 = 不重试。
func (t *Task) RetryTimesOrDefault() int {
	if t.RetryTimes == nil {
		return DefaultRetryTimes
	}
	return *t.RetryTimes
}

// RetryIntervalOrDefault 返回重试间隔（分钟）。0 等同于未设置。
func (t *Task) RetryIntervalOrDefault() time.Duration {
	if t.RetryInterval <= 0 {
		return time.Duration(DefaultRetryInterval) * time.Minute
	}
	return time.Duration(t.RetryInterval) * time.Minute
}

// CatchupHoursOrDefault 返回补跑窗口（小时）。nil = 24；显式 0 = 不补跑。
func (t *Task) CatchupHoursOrDefault() int {
	if t.CatchupHours == nil {
		return DefaultCatchupHours
	}
	return *t.CatchupHours
}

// IntervalDaysOrDefault 返回「每 N 天」的 N。0 等同于未设置。
func (t *Task) IntervalDaysOrDefault() int {
	if t.IntervalDays <= 0 {
		return DefaultIntervalDays
	}
	return t.IntervalDays
}

// WeekdaysOrDefault 返回每周执行日（1=周一）。空 = 每天（等价 daily）。
func (t *Task) WeekdaysOrDefault() []int {
	if len(t.Weekdays) == 0 {
		return []int{1, 2, 3, 4, 5, 6, 7}
	}
	return t.Weekdays
}

// validateSchedule 校验 1.6 新增的 7 个字段（§2.4 冻结规则）。
//
// 这一层是**权威**：sync_tasks_json 会调 check-config，任一任务不合法就
// 保留原配置并拒绝整份，所以坏字段根本进不了 tasks.json。
func (t *Task) validateSchedule() error {
	if t.Time != "" {
		if len(t.Time) != 5 || t.Time[2] != ':' || !allDigits(t.Time[:2]) || !allDigits(t.Time[3:]) {
			return fmt.Errorf("任务 %s 的时刻格式应为 HH:MM，得到 %q", t.ID, t.Time)
		}
		h, _ := strconv.Atoi(t.Time[:2])
		m, _ := strconv.Atoi(t.Time[3:])
		if h > 23 || m > 59 {
			return fmt.Errorf("任务 %s 的时刻格式应为 HH:MM，得到 %q", t.ID, t.Time)
		}
	}
	switch t.FreqOrDefault() {
	case "daily", "weekly", "interval":
	default:
		return fmt.Errorf("任务 %s 的周期类型不合法：%q（可选 daily / weekly / interval）", t.ID, t.Freq)
	}
	if t.FreqOrDefault() == "weekly" {
		if len(t.Weekdays) == 0 {
			return fmt.Errorf("任务 %s 的每周周期至少要选一天", t.ID)
		}
		for _, d := range t.Weekdays {
			if d < 1 || d > 7 {
				return fmt.Errorf("任务 %s 的每周周期取值应在 1~7（1=周一），得到 %d", t.ID, d)
			}
		}
	}
	if t.FreqOrDefault() == "interval" && t.IntervalDays != 0 {
		if t.IntervalDays < 1 || t.IntervalDays > 30 {
			return fmt.Errorf("任务 %s 的间隔天数应在 1~30，得到 %d", t.ID, t.IntervalDays)
		}
	}
	if t.RetryTimes != nil && (*t.RetryTimes < 0 || *t.RetryTimes > 5) {
		return fmt.Errorf("任务 %s 的重试次数应在 0~5，得到 %d", t.ID, *t.RetryTimes)
	}
	if t.RetryInterval != 0 && (t.RetryInterval < 1 || t.RetryInterval > 120) {
		return fmt.Errorf("任务 %s 的重试间隔应在 1~120 分钟，得到 %d", t.ID, t.RetryInterval)
	}
	if t.CatchupHours != nil && (*t.CatchupHours < 0 || *t.CatchupHours > 24) {
		return fmt.Errorf("任务 %s 的补跑窗口应在 0~24 小时，得到 %d", t.ID, *t.CatchupHours)
	}
	return nil
}

func allDigits(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}
// PrimaryStep 把 http 类型任务的字段整理成一个 Step。
func (t *Task) PrimaryStep() Step {
	return Step{
		Name:         t.Name,
		Method:       t.Method,
		URL:          t.URL,
		Headers:      t.Headers,
		Cookie:       t.Cookie,
		Auth:         t.Auth,
		Body:         t.Body,
		SuccessMatch: t.SuccessMatch,
		AlreadyMatch: t.AlreadyMatch,
	}
}

// Config 是 tasks.json 的根结构。
type Config struct {
	SchemaVersion int    `json:"schema_version"`
	Tasks         []Task `json:"tasks"`
}

// DefaultConfDir 返回配置目录。仿真时用 CHECKIN_CONF_DIR 覆盖。
func DefaultConfDir() string {
	if d := os.Getenv("CHECKIN_CONF_DIR"); d != "" {
		return d
	}
	root := os.Getenv("KSROOT")
	if root == "" {
		root = "/koolshare"
	}
	return filepath.Join(root, "configs", "checkin")
}

func DefaultConfigPath() string {
	return filepath.Join(DefaultConfDir(), "tasks.json")
}

// LoadConfig 读取配置。文件不存在返回空配置；解析失败时备份原文件并返回空配置。
func LoadConfig(path string) (*Config, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		if os.IsNotExist(err) {
			return &Config{SchemaVersion: SchemaVersion}, nil
		}
		return nil, err
	}
	var c Config
	if err := json.Unmarshal(data, &c); err != nil {
		_ = os.WriteFile(path+".bak", data, 0o600)
		return &Config{SchemaVersion: SchemaVersion}, fmt.Errorf("tasks.json 解析失败，已备份为 tasks.json.bak：%v", err)
	}
	c.Migrate()
	return &c, nil
}

// Migrate 按 schema_version 迁移旧配置。当前只有 v1，保留入口以便后续扩展。
func (c *Config) Migrate() {
	if c.SchemaVersion <= 0 {
		c.SchemaVersion = SchemaVersion
	}
	for i := range c.Tasks {
		if c.Tasks[i].Type == "" {
			c.Tasks[i].Type = "http"
		}
		// 1.6 调度字段规范化：只做字符串层面（去空白/小写/去重排序），
		// *int 的 nil 保持 nil，默认值读取时解析（见 Normalize 的注释）。
		c.Tasks[i].Normalize()
	}
}

func (c *Config) Save(path string) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	data, err := json.MarshalIndent(c, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(path, append(data, '\n'), 0o600)
}

// Validate 检查任务是否可执行。
func (t *Task) Validate() error {
	if strings.TrimSpace(t.ID) == "" {
		return fmt.Errorf("任务 id 不能为空")
	}
	switch t.Type {
	case "http":
		if strings.TrimSpace(t.URL) == "" {
			return fmt.Errorf("http 任务 %s 缺少 url", t.ID)
		}
	case "chain":
		if len(t.Steps) == 0 {
			return fmt.Errorf("chain 任务 %s 缺少 steps", t.ID)
		}
		for i, s := range t.Steps {
			if strings.TrimSpace(s.URL) == "" {
				return fmt.Errorf("chain 任务 %s 第 %d 步缺少 url", t.ID, i+1)
			}
		}
	case "adapter":
		name := strings.TrimSpace(t.Adapter)
		if name == "" {
			return fmt.Errorf("adapter 任务 %s 缺少 adapter 字段", t.ID)
		}
		a, ok := lookupAdapter(name)
		if !ok {
			return fmt.Errorf("adapter 任务 %s 指定了未知适配器 %q", t.ID, name)
		}
		if err := a.Validate(*t); err != nil {
			return err
		}
	default:
		return fmt.Errorf("任务 %s 的类型 %q 不支持（可选 http / chain / adapter）", t.ID, t.Type)
	}
	// 调度字段的校验对三种类型都适用，放在类型分支之后。
	if err := t.validateSchedule(); err != nil {
		return err
	}
	return nil
}

// ValidateAll 校验配置里每个任务的合法性，返回第一条错误。
//
// 与 Task.Validate 的区别：这个是整体校验，用于「写配置前先确认这份配置能跑」。
// 跳过未启用的任务：用户可能存了一份暂时禁用的半成品，不该因此拒绝保存。
func (c *Config) ValidateAll() error {
	for i := range c.Tasks {
		if !c.Tasks[i].Enable {
			continue
		}
		if err := c.Tasks[i].Validate(); err != nil {
			return err
		}
	}
	return nil
}

// StateSchemaVersion 是 state.json 的结构版本。
//
// 1.5 是 v1（全局一条 last_run_date + retry_count）；1.6 升到 v2，
// 新增按任务的 tasks 映射。tasks.json 的 SchemaVersion 保持 1 不动——
// 那是「配置结构」，本次只增可选字段，不构成版本升级。
const StateSchemaVersion = 2

// TaskState 是单个任务的执行状态（v2 新增，见 §3.2 冻结字段表）。
//
// 核心字段是 DoneDay：它同时承担「今天这次是否已收尾」与
// 「interval 类的基准日」两个职责，所以不能与 LastOK 合并——
// 失败放弃当天时 DoneDay 也要前进，LastOK 不动。
type TaskState struct {
	// DoneDay 是当前周期已收尾的日期（成功、或重试用尽放弃）。空 = 本周期未收尾。
	DoneDay string `json:"done_day"`
	// LastOK 是最近一次 ok/already 的日期，仅用于展示。
	LastOK string `json:"last_ok"`
	// LastStatus 是最近一次执行结果：ok / already / fail / 空。
	LastStatus string `json:"last_status"`
	// LastAttempt 是最近一次尝试时刻（含手动、含失败）。
	LastAttempt string `json:"last_attempt"`
	// RetryCount 是**当天**已用掉的自动重试次数。
	RetryCount int `json:"retry_count"`
	// RetryDay 是 RetryCount 的归属日，跨天判据。
	RetryDay string `json:"retry_day"`
	// NextRetryAt 是下次自动重试的最早时刻。空 = 无待重试。
	NextRetryAt string `json:"next_retry_at"`
	// Sig 是这条记录所属任务的「身份指纹」（见 state_sync.go taskSignature）。
	// 任务 id 被新任务复用时，签名对不上就说明记录是别人的，判定层据此重置，
	// 不再误判「今天已执行」（DEF-16）。空 = 1.6 及更早写的记录，下次判定时补。
	Sig string `json:"sig,omitempty"`
}

// State 记录运行状态，落盘为 state.json。
//
// v2 起执行状态按任务隔离；last_run_date / retry_count 两个旧字段**保留**，
// 供 1.5 回滚时读到它熟悉的语义（§3.6「迁移后的落盘」）。它们此后按聚合维护：
// 所有启用任务 DoneDay 都是今天时写今天，RetryCount 写各任务最大值。
type State struct {
	// SchemaVersion 是 state.json 的结构版本。0（旧文件无此字段）= v1。
	SchemaVersion int `json:"schema_version"`
	// Tasks 是 task_id → 执行状态。v1 文件里没有，迁移时补。
	Tasks map[string]*TaskState `json:"tasks,omitempty"`
	// LastRunDate 是**聚合**的「最近一次全部任务收尾的日期」，供 1.5 回滚读。
	LastRunDate string `json:"last_run_date"`
	// RetryCount 是**聚合**的重试次数（各任务最大值），供 1.5 回滚读。
	RetryCount int      `json:"retry_count"`
	History    []Result `json:"history"`
}

// TaskStateOf 取某任务的执行状态，不存在时创建。
func (s *State) TaskStateOf(id string) *TaskState {
	if s.Tasks == nil {
		s.Tasks = make(map[string]*TaskState)
	}
	if ts, ok := s.Tasks[id]; ok && ts != nil {
		return ts
	}
	ts := &TaskState{}
	s.Tasks[id] = ts
	return ts
}

func DefaultStatePath() string {
	return filepath.Join(DefaultConfDir(), "state.json")
}

func LoadState(path string) *State {
	s := &State{}
	data, err := os.ReadFile(path)
	if err != nil {
		return s
	}
	if err := json.Unmarshal(data, s); err != nil {
		return &State{}
	}
	return s
}

func (s *State) Save(path string) error {
	// 历史只留最近 30 条，避免路由器上无限增长
	if len(s.History) > 30 {
		s.History = s.History[len(s.History)-30:]
	}
	data, err := json.MarshalIndent(s, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	return os.WriteFile(path, append(data, '\n'), 0o600)
}