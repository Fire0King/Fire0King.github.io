#!/bin/bash
# 站点健康自愈：nginx 挂了就自动拉起；拉不起来就推手机告警
# 由 site-health.timer 每 2 分钟调用一次，也可以手动跑：site-health.sh
set -u

CONF=/etc/site-health.conf
# shellcheck disable=SC1091
[ -f "$CONF" ] && . "$CONF"

SITE_URL="${SITE_URL:-https://127.0.0.1/}"
SITE_HOST="${SITE_HOST:-myqian-bao.top}"
ALERT_URL="${ALERT_URL:-}"
STATE_FILE=/var/lib/site-health/last-status

mkdir -p /var/lib/site-health

log() { echo "[$(date '+%F %T')] $*"; }

notify() {
	local msg="$1"
	[ -z "$ALERT_URL" ] && return 0
	curl -s -m 10 -o /dev/null \
		-H "Title: 站点告警" \
		-H "Priority: high" \
		-H "Tags: rotating_light" \
		-d "$msg" "$ALERT_URL" || log "告警推送失败（$ALERT_URL）"
}

check() {
	curl -sk -o /dev/null -m 8 -w '%{http_code}' -H "Host: $SITE_HOST" "$SITE_URL" 2>/dev/null
}

# certbot 续期时会临时停 nginx，这时不要插手
if systemctl is-active --quiet certbot.service; then
	log "certbot 正在续期，跳过本次自检"
	exit 0
fi

code=$(check)
if [ "$code" = "200" ] || [ "$code" = "301" ] || [ "$code" = "302" ]; then
	echo "ok $code" >"$STATE_FILE"
	exit 0
fi

log "站点不可用（HTTP $code），开始自检修复"

if ! nginx -t >/tmp/site-health-nginx-test.log 2>&1; then
	reason=$(grep -m1 -E "emerg|error" /tmp/site-health-nginx-test.log || tail -1 /tmp/site-health-nginx-test.log)
	log "nginx 配置无效，不重启（避免死循环）：$reason"
	echo "config-invalid" >"$STATE_FILE"
	notify "【$SITE_HOST】站点挂了：nginx 配置无效，自动修复失败，需要人工处理。原因：$reason"
	exit 1
fi

systemctl restart nginx >/dev/null 2>&1
sleep 3
code2=$(check)
if [ "$code2" = "200" ] || [ "$code2" = "301" ] || [ "$code2" = "302" ]; then
	log "已自动恢复（HTTP $code2）"
	echo "recovered" >"$STATE_FILE"
	notify "【$SITE_HOST】站点刚才不可用（HTTP $code），已自动重启 nginx 恢复。"
	exit 0
fi

log "重启后仍不可用（HTTP $code2）"
echo "still-down" >"$STATE_FILE"
notify "【$SITE_HOST】站点不可用（HTTP $code2），nginx 已重启但仍失败，需要人工处理。"
exit 1
