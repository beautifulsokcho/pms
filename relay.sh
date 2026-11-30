#!/usr/bin/env bash
# 객실관리 문자 중계 서버 설치 — 우분투(22.04/24.04) 기준.
# AWS Lightsail 서울 / 오라클 클라우드 / 국내 VPS 어디서나 같은 방법으로 씁니다.
#
#   curl -fsSL https://beautifulsokcho.github.io/pms/relay.sh -o relay.sh
#   less relay.sh          # 내용을 한 번 보고
#   sudo bash relay.sh
#
# 하는 일: Node·Caddy 설치 → 중계 프로그램 설치 → 방화벽 80·443 열기 → HTTPS 인증서 자동 발급
#          → 끝에 「중계 서버 주소 · 중계 열쇠 · 솔라피에 등록할 IP」를 찍어 줍니다.

set -euo pipefail

say() { printf '\n\033[1;36m== %s\033[0m\n' "$*"; }
die() { printf '\n\033[1;31m!! %s\033[0m\n' "$*" >&2; exit 1; }

[ "$(id -u)" = "0" ] || die "sudo bash relay.sh 로 실행해 주세요."
command -v apt-get >/dev/null || die "우분투(Ubuntu) 서버에서 실행해 주세요. 오라클 리눅스가 아니라 Ubuntu 22.04 이미지로 서버를 만드세요."

DIR=/opt/smsrelay
ENVF=/etc/smsrelay.env
SRC=https://beautifulsokcho.github.io/pms/relay-server.js

say "1/7 · 이 서버의 공인 IP 확인"
IP=""
for u in https://checkip.amazonaws.com https://api.ipify.org https://ifconfig.me/ip; do
  IP=$(curl -fsS --max-time 10 "$u" 2>/dev/null | tr -d '[:space:]') && [ -n "$IP" ] && break
done
printf '%s' "$IP" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' || die "공인 IP를 알아내지 못했습니다. 인터넷 연결을 확인해 주세요."
HOST="${IP//./-}.sslip.io"
echo "  공인 IP : $IP"
echo "  주소    : $HOST  (이 IP를 가리키는 무료 도메인 — 인증서를 받기 위해 씁니다)"

say "2/7 · 필요한 프로그램 설치 (몇 분 걸립니다)"
export DEBIAN_FRONTEND=noninteractive
echo iptables-persistent iptables-persistent/autosave_v4 boolean false | debconf-set-selections
echo iptables-persistent iptables-persistent/autosave_v6 boolean false | debconf-set-selections
apt-get update -qq
apt-get install -y -qq curl ca-certificates nodejs debian-keyring debian-archive-keyring apt-transport-https iptables-persistent >/dev/null
NODEMAJ=$(node -v 2>/dev/null | sed 's/^v//' | cut -d. -f1)
if [ -z "${NODEMAJ:-}" ] || [ "$NODEMAJ" -lt 16 ] 2>/dev/null; then
  echo "  배포판 Node가 낡았습니다(${NODEMAJ:-없음}) → Node 20을 받습니다"   # 우분투 22.04는 Node 12를 줍니다
  curl -fsSL https://deb.nodesource.com/setup_20.x | bash - >/dev/null 2>&1
  apt-get install -y -qq nodejs >/dev/null
fi
node -v >/dev/null 2>&1 || die "Node 설치에 실패했습니다."
echo "  Node $(node -v)"

if ! command -v caddy >/dev/null; then
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' > /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -qq
  apt-get install -y -qq caddy >/dev/null
fi
echo "  Caddy $(caddy version | head -1)"

say "3/7 · 방화벽에서 80·443 열기"
for p in 80 443; do
  iptables -C INPUT -p tcp --dport $p -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -p tcp --dport $p -j ACCEPT
done
netfilter-persistent save >/dev/null 2>&1 || true
echo "  서버 안쪽은 열었습니다."
echo "  ※ 클라우드 콘솔에서도 열어야 합니다 (서버 안에서는 못 합니다)"
echo "     Lightsail : 인스턴스 → 네트워킹 → IPv4 방화벽 → 규칙 추가 → HTTP(80) · HTTPS(443)"
echo "     오라클    : 네트워킹 → 가상 클라우드 네트워크 → 서브넷 → 보안 목록 → 수신 규칙 0.0.0.0/0 TCP 80,443"

say "4/7 · 중계 프로그램 설치"
mkdir -p "$DIR"
curl -fsSL "$SRC" -o "$DIR/server.js" || die "중계 프로그램을 내려받지 못했습니다: $SRC"
node --check "$DIR/server.js" || die "내려받은 중계 프로그램이 온전하지 않습니다."

if [ -f "$ENVF" ] && grep -q '^RELAY_TOKEN=' "$ENVF"; then
  TOKEN=$(grep '^RELAY_TOKEN=' "$ENVF" | cut -d= -f2-)
  echo "  이미 있던 중계 열쇠를 그대로 씁니다."
else
  TOKEN=$(head -c 48 /dev/urandom | base64 | tr -dc 'a-zA-Z0-9' | head -c 32)
  printf 'RELAY_TOKEN=%s\nPORT=8080\n' "$TOKEN" > "$ENVF"
  chmod 600 "$ENVF"
  echo "  새 중계 열쇠를 만들었습니다."
fi

id smsrelay >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin smsrelay
chown -R root:root "$DIR"; chmod 755 "$DIR"; chmod 644 "$DIR/server.js"
chown root:smsrelay "$ENVF"; chmod 640 "$ENVF"

cat > /etc/systemd/system/smsrelay.service <<'UNIT'
[Unit]
Description=객실관리 문자 중계 서버 (Apps Script -> Solapi)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=smsrelay
EnvironmentFile=/etc/smsrelay.env
ExecStart=/usr/bin/node /opt/smsrelay/server.js
Restart=always
RestartSec=3
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable --now smsrelay >/dev/null 2>&1
systemctl restart smsrelay
sleep 2
systemctl is-active --quiet smsrelay || { journalctl -u smsrelay -n 20 --no-pager; die "중계 프로그램이 시작되지 않았습니다."; }
curl -fsS --max-time 5 http://127.0.0.1:8080/healthz >/dev/null || die "중계 프로그램이 응답하지 않습니다."
echo "  중계 프로그램 작동 중 (127.0.0.1:8080)"

say "5/7 · HTTPS 설정 (인증서 자동 발급)"
cat > /etc/caddy/Caddyfile <<CADDY
$HOST {
	encode zstd gzip
	reverse_proxy 127.0.0.1:8080
}
CADDY
systemctl restart caddy
echo "  인증서를 받는 중입니다 (최대 60초)…"

say "6/7 · 바깥에서 닿는지 확인"
OKEXT=0
for i in $(seq 1 20); do
  if curl -fsS --max-time 5 "https://$HOST/healthz" 2>/dev/null | grep -q ok; then OKEXT=1; break; fi
  sleep 3
done

say "7/7 · 결과"
if [ "$OKEXT" = "1" ]; then
  printf '\033[1;32m  중계 서버가 섰습니다.\033[0m\n'
else
  printf '\033[1;31m  아직 바깥에서 닿지 않습니다.\033[0m 거의 대부분 클라우드 콘솔의 방화벽에서 80·443을 안 열어서입니다 (3/7 단계 참고).\n'
  printf '  열고 나서 이 줄로 다시 확인하세요:  curl https://%s/healthz\n' "$HOST"
  printf '  인증서 상태 보기:  sudo journalctl -u caddy -n 30 --no-pager\n'
fi

cat <<INFO

────────────────────────────────────────────────────────────
 앱의 「문자 설정」에 넣을 값

   중계 서버 주소 : https://$HOST
   중계 열쇠      : $TOKEN

 솔라피 API Key 「허용 대상 → IP 직접 입력」에 넣을 값

   $IP

────────────────────────────────────────────────────────────
 나중에 쓸 명령
   상태 보기   : sudo systemctl status smsrelay
   기록 보기   : sudo journalctl -u smsrelay -f
   열쇠 다시 보기: sudo cat /etc/smsrelay.env
INFO
