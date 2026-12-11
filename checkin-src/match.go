package main

import (
	"encoding/json"
	"net/http"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"
)

var varPattern = regexp.MustCompile(`\$\{([A-Za-z0-9_]+)\}`)

// Expand 做变量替换。支持的变量：
//
//	${ts}       毫秒时间戳
//	${date}     YYYY-MM-DD
//	${token}    取自 dbus checkin_token（环境变量 CHECKIN_TOKEN）
//	${var_xxx}  取自 dbus checkin_var_xxx（环境变量 CHECKIN_VAR_XXX）
//	其余        取自 vars 参数（chain 类型的提取结果）
func Expand(s string, vars map[string]string) string {
	if s == "" {
		return s
	}
	now := time.Now()
	builtin := map[string]string{
		"ts":    strconv.FormatInt(now.UnixMilli(), 10),
		"date":  now.Format("2006-01-02"),
		"token": os.Getenv("CHECKIN_TOKEN"),
	}
	return varPattern.ReplaceAllStringFunc(s, func(m string) string {
		key := m[2 : len(m)-1]
		if v, ok := vars[key]; ok {
			return v
		}
		if v, ok := builtin[key]; ok {
			return v
		}
		if strings.HasPrefix(key, "var_") {
			name := strings.ToUpper(strings.TrimPrefix(key, "var_"))
			return os.Getenv("CHECKIN_VAR_" + name)
		}
		return m
	})
}

// EvalMatch 按规则判定响应体。规则为空时返回 false。
func EvalMatch(rule *MatchRule, body string) bool {
	if rule == nil || rule.Value == "" {
		return false
	}
	switch rule.Type {
	case "regex":
		re, err := regexp.Compile(rule.Value)
		if err != nil {
			return false
		}
		return re.MatchString(body)
	default: // contains
		return strings.Contains(body, rule.Value)
	}
}

// ExtractValue 按规则从响应中取出一个变量值。
func ExtractValue(rule ExtractRule, body string, header http.Header) (string, bool) {
	switch rule.Type {
	case "regex":
		re, err := regexp.Compile(rule.Path)
		if err != nil {
			return "", false
		}
		m := re.FindStringSubmatch(body)
		if len(m) == 0 {
			return "", false
		}
		if len(m) > 1 {
			return m[1], true
		}
		return m[0], true
	case "header":
		v := header.Get(rule.Path)
		return v, v != ""
	default: // json
		var v interface{}
		if err := json.Unmarshal([]byte(body), &v); err != nil {
			return "", false
		}
		return jsonPath(v, rule.Path)
	}
}

// jsonPath 走一条点分路径，如 data.token 或 list.0.name。
func jsonPath(v interface{}, path string) (string, bool) {
	cur := v
	for _, part := range strings.Split(path, ".") {
		if part == "" {
			continue
		}
		switch node := cur.(type) {
		case map[string]interface{}:
			next, ok := node[part]
			if !ok {
				return "", false
			}
			cur = next
		case []interface{}:
			idx, err := strconv.Atoi(part)
			if err != nil || idx < 0 || idx >= len(node) {
				return "", false
			}
			cur = node[idx]
		default:
			return "", false
		}
	}
	switch x := cur.(type) {
	case string:
		return x, true
	case float64:
		return strconv.FormatFloat(x, 'f', -1, 64), true
	case bool:
		return strconv.FormatBool(x), true
	case nil:
		return "", false
	default:
		b, err := json.Marshal(x)
		if err != nil {
			return "", false
		}
		return string(b), true
	}
}
