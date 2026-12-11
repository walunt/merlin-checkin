package main

// Presets 是内置的任务模板。加预设只改这里的数据，不用动引擎。
type Preset struct {
	Key   string `json:"key"`
	Title string `json:"title"`
	Hint  string `json:"hint"`
	Task  Task   `json:"task"`
}

func Presets() []Preset {
	return []Preset{
		{
			Key:   "smzdm",
			Title: "什么值得买",
			Hint:  "把浏览器里 smzdm.com 的完整 Cookie 粘到「Cookie」一栏即可。App 端签名、服务端时间、Cookie 改写都由插件自动完成，无需填其他字段。",
			Task: Task{
				ID:      "smzdm",
				Name:    "什么值得买",
				Enable:  true,
				Type:    "adapter",
				Adapter: "smzdm_app",
				Cookie:  "在此粘贴 Cookie",
				Timeout: 20,
			},
		},
		{
			Key:   "generic",
			Title: "通用（空白模板）",
			Hint:  "把签到接口的 URL 和 Cookie 填进去，成功关键字填响应里代表成功的那段文字。",
			Task: Task{
				ID:      "newsite",
				Name:    "新站点",
				Enable:  true,
				Type:    "http",
				Method:  "GET",
				URL:     "https://example.com/api/checkin",
				Headers: map[string]string{"Referer": "https://example.com/"},
				Cookie:  "在此粘贴 Cookie",
				SuccessMatch: &MatchRule{
					Type:  "contains",
					Value: "\"success\":true",
				},
				Timeout: 20,
			},
		},
	}
}
