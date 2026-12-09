#!/bin/bash
# 站点健康自愈一键安装（换机器/重装时跑这个）
#
# 作用：
#   1) 每 2 分钟自检一次 https://127.0.0.1/（带 Host 头），挂了自动重启 nginx
#   2) nginx 配置无效时不重启（避免死循环），改为推送手机告警
#   3) certbot 续期期间跳过，不抢它的活
#   4) 给 nginx 加 Restart=on-failure，进程崩了自动起
#
# 用法：
#   sudo bash install-site-health.sh                      # 自动生成 ntfy topic
#   sudo NTFY_TOPIC=my-topic bash install-site-health.sh  # 指定 topic
#   sudo ALERT_URL=https://sctapi.ftqq.com/xxx.send bash install-site-health.sh  # 换 Server酱/PushPlus/Bark
#
# 告警渠道（ALERT_URL）支持任何接受 POST 的服务：
#   - ntfy.sh/<topic>（零注册，装 App 订阅即可）
#   - Server酱 / PushPlus / Bark 的推送 URL
#   - 钉钉/飞书机器人的 webhook（注意它们的 JSON 格式不同，可能需要改 notify()）
set -e

HERE=$(cd "$(dirname "$0")" && pwd)
SITE_HOST=${SITE_HOST:-myqian-bao.top}
SITE_URL=${SITE_URL:-https://127.0.0.1/}

if [ "$(id -u)" != "0" ]; then
	echo "请用 root 运行：sudo bash $0" >&2
	exit 1
fi

echo "== 1/5 安装自检脚本"
install -o root -g root -m 755 "$HERE/site-health.sh" /usr/local/bin/site-health.sh

echo "== 2/5 写配置"
TOPIC=${NTFY_TOPIC:-}
if [ -z "$NTFY_TOPIC" ] && [ -f /etc/site-health.conf ]; then
	# shellcheck disable=SC1091
	. /etc/site-health.conf
	TOPIC=${NTFY_TOPIC:-}
fi
[ -z "$TOPIC" ] && TOPIC="myqianbao-site-$(openssl rand -hex 6)"
ALERT=${ALERT_URL:-https://ntfy.sh/$TOPIC}
cat >/etc/site-health.conf <<EOF
# 站点健康自愈配置（由 install-site-health.sh 生成）
SITE_URL=$SITE_URL
SITE_HOST=$SITE_HOST
NTFY_TOPIC=$TOPIC
ALERT_URL=$ALERT
EOF
chmod 600 /etc/site-health.conf
echo "   站点：$SITE_HOST   告警：$ALERT"

echo "== 3/5 安装 systemd 单元"
install -o root -g root -m 644 "$HERE/site-health.service" /etc/systemd/system/site-health.service
install -o root -g root -m 644 "$HERE/site-health.timer" /etc/systemd/system/site-health.timer

echo "== 4/5 nginx 失败自动重启"
mkdir -p /etc/systemd/system/nginx.service.d
cat >/etc/systemd/system/nginx.service.d/restart.conf <<'EOF'
[Service]
Restart=on-failure
RestartSec=5s
EOF

systemctl daemon-reload
systemctl enable --now site-health.timer >/dev/null 2>&1 || systemctl start site-health.timer

echo "== 5/5 立即自检一次"
/usr/local/bin/site-health.sh || true
echo
systemctl list-timers site-health.timer --no-pager | head -3
echo
echo "完成。验证自愈：sudo systemctl stop nginx && sleep 5 && sudo /usr/local/bin/site-health.sh"
