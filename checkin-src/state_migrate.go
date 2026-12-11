package main

import "time"

// MigrateState 把 v1 的全局状态迁移成 v2 的按任务状态（§3.6 三档规则）。
//
// 为什么不在 LoadState 里做：迁移需要任务列表（要知道哪些任务存在、有多少
// 启用的），而 LoadState 只有状态文件。所以调用方必须在拿到 cfg 之后显式调一次。
//
// 返回值 migrated 表示是否真的做了迁移（调用方据此决定是否落盘）。
// 幂等：已经 v2 直接返回 false，不会重复迁移。
func MigrateState(cfg *Config, state *State, now time.Time) bool {
	if state == nil {
		return false
	}
	// 判定条件就是版本号：< 2（含旧文件没有该字段时解出的 0）才迁。
	//
	// 为什么不额外判「tasks 为空」：v2 文件在用户没有任何任务时 tasks 也是空，
	// 若把它也算作「需要迁移」，daemon 每个 tick 都会重新迁移并写盘一次，
	// 日志里反复出现「已迁移」——这是个纯噪音 bug，靠版本号判定即可避免。
	if state.SchemaVersion >= StateSchemaVersion {
		return false
	}

	today := now.Format("2006-01-02")
	enabled := 0
	if cfg != nil {
		for _, t := range cfg.Tasks {
			if t.Enable {
				enabled++
			}
		}
	}

	// 今日 history 条目数，用于第②档的门槛判断。
	todayEntries := 0
	for _, h := range state.History {
		if len(h.Time) >= 10 && h.Time[:10] == today {
			todayEntries++
		}
	}

	// 旧全局日期是否为今天（第②档要用）。
	globalToday := state.LastRunDate == today

	state.Tasks = make(map[string]*TaskState)
	if cfg == nil {
		state.SchemaVersion = StateSchemaVersion
		return true
	}

	for _, t := range cfg.Tasks {
		ts := &TaskState{
			RetryDay: today,
		}

		// 逐任务扫 history，取最近一条（history 按时间正序追加）。
		var last *Result
		var lastOKDate string
		var todayFail bool
		var todayAny bool
		for i := range state.History {
			h := &state.History[i]
			if h.TaskID != t.ID {
				continue
			}
			last = h
			if h.Status == StatusOK || h.Status == StatusAlready {
				if len(h.Time) >= 10 {
					lastOKDate = h.Time[:10]
				}
			}
			if len(h.Time) >= 10 && h.Time[:10] == today {
				todayAny = true
				if h.Status == StatusFail {
					todayFail = true
				}
			}
		}

		if last != nil {
			ts.LastStatus = string(last.Status)
			ts.LastAttempt = last.Time
		}
		ts.LastOK = lastOKDate

		// done_day 三档（§3.6）：
		//   ① history 有该任务今天的任意记录（含 fail）→ 今天
		//   ② 否则「旧 last_run_date == 今天」且「今日条目数 >= 启用任务数」→ 今天
		//   ③ 否则为空
		//
		// 第②档必须带「条目数 >= 启用任务数」的门槛：1.5 的手动 run 只跑一个
		// 任务也会写 last_run_date=今天，若只看那个日期，会把当天还没跑的任务
		// 全标成已执行 → 当天漏签。
		switch {
		case todayAny:
			ts.DoneDay = today
		case globalToday && enabled > 0 && todayEntries >= enabled:
			ts.DoneDay = today
		default:
			ts.DoneDay = ""
		}

		// retry_count 继承：只有该任务今天确实失败过才继承旧的全局预算，
		// 否则归零（否则一个任务失败会把别的任务的预算也吃掉）。
		//
		// 数量上取 min(旧全局, 该任务今天失败次数)——旧全局值是「整轮」的，
		// 不能直接套到每个任务上；取失败次数更贴近真实，且不会超出预算。
		if todayFail {
			n := 0
			for i := range state.History {
				h := &state.History[i]
				if h.TaskID == t.ID && h.Status == StatusFail && len(h.Time) >= 10 && h.Time[:10] == today {
					n++
				}
			}
			ts.RetryCount = n
			if state.RetryCount < ts.RetryCount {
				ts.RetryCount = state.RetryCount
			}
		}

		// next_retry_at 故意留空：迁移不重建重试计划。
		// 最坏情况是当天少重试一次，比「迁移后立刻打一轮接口」安全。
		state.Tasks[t.ID] = ts
	}

	state.SchemaVersion = StateSchemaVersion
	return true
}

// aggregateLegacy 按聚合规则维护 1.5 回滚要读的两个旧字段（§3.6）。
//
// 规则：所有启用任务 DoneDay 都是今天 → last_run_date 写今天；否则保持原值不动
// （不要写空，否则 1.5 回滚后会以为今天没跑过而全量重跑）。
// retry_count 取各任务最大值。
func aggregateLegacy(cfg *Config, state *State, now time.Time) {
	if cfg == nil || state == nil {
		return
	}
	today := now.Format("2006-01-02")
	enabled, done := 0, 0
	maxRetry := 0
	for _, t := range cfg.Tasks {
		if !t.Enable {
			continue
		}
		enabled++
		ts := state.Tasks[t.ID]
		if ts == nil {
			continue
		}
		if ts.DoneDay == today {
			done++
		}
		if ts.RetryCount > maxRetry {
			maxRetry = ts.RetryCount
		}
	}
	if enabled > 0 && done == enabled {
		state.LastRunDate = today
	}
	state.RetryCount = maxRetry
}

// pruneState 清掉已删除任务的状态与历史记录（F-04 边界 1：不留垃圾）。
func pruneState(cfg *Config, state *State) {
	if cfg == nil || state == nil {
		return
	}
	known := make(map[string]bool, len(cfg.Tasks))
	for _, t := range cfg.Tasks {
		known[t.ID] = true
	}
	for id := range state.Tasks {
		if !known[id] {
			delete(state.Tasks, id)
		}
	}
	if len(state.History) > 0 {
		kept := state.History[:0]
		for _, h := range state.History {
			if known[h.TaskID] {
				kept = append(kept, h)
			}
		}
		state.History = kept
	}
}
