#!/bin/sh
# 探针：复刻 sync_tasks_json 的清理循环，验证前缀匹配是否误删索引键
DB=/tmp/archprobe/kv.db
rm -f "$DB"
printf '%s\n' 'checkin_task_ids=smzdm' 'checkin_task_smzdm={"id":"smzdm","name":"smzdm"}' > "$DB"

kv() {
	case "$1" in
	get) grep -m1 "^$2=" "$DB" 2>/dev/null | cut -d= -f2- ;;
	remove) grep -v "^$2=" "$DB" > "$DB.tmp" 2>/dev/null; mv "$DB.tmp" "$DB" 2>/dev/null ;;
	list)
		if [ -n "$2" ]; then grep "^$2" "$DB" 2>/dev/null; else cat "$DB"; fi
		;;
	esac
}

echo "=== 1. kv list checkin_task_ 返回 ==="
kv list checkin_task_
echo
echo "=== 2. do_dump 输出 ==="
names=""; n=0
for k in $(kv list checkin_task_ 2>/dev/null | cut -d "=" -f 1); do
	names="${names}${names:+,}\"${k}\""
	n=$((n + 1))
done
echo "{\"count\":${n},\"keys\":[${names}]}"
echo
echo "=== 3. 清理循环判定 ==="
ids=$(kv get checkin_task_ids)
echo "索引 ids = [${ids}]"
for _k in $(kv list checkin_task_ 2>/dev/null | cut -d "=" -f 1); do
	_sid=$(echo "${_k}" | sed 's/^checkin_task_//')
	case ",${ids}," in
	*",${_sid},"*) echo "  保留  ${_k}  (sid=${_sid})" ;;
	*) echo "  >>> 删除 ${_k}  (sid=${_sid} 不在索引)" ;;
	esac
done
echo
echo "=== 4. 清理后剩余 ==="
for _k in $(kv list checkin_task_ 2>/dev/null | cut -d "=" -f 1); do
	_sid=$(echo "${_k}" | sed 's/^checkin_task_//')
	case ",${ids}," in
	*",${_sid},"*) ;;
	*) kv remove "${_k}" >/dev/null 2>&1 ;;
	esac
done
kv list checkin_task_
echo "--- 索引键状态 ---"
if [ -n "$(kv get checkin_task_ids)" ]; then echo "还在: $(kv get checkin_task_ids)"; else echo "已被删除"; fi
