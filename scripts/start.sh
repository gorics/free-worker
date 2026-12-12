#!/usr/bin/env bash
# codespace 가 시작될 때마다 워커·SSH·VM 역터널을 띄운다.
#  - 워커:   127.0.0.1:8080 (uvicorn)
#  - 역터널: VM 127.0.0.1:18080 → 컨테이너 8080 (TTS·렌더), VM 127.0.0.1:12222 → 컨테이너 2222 (셸)
#  - REPO_PUSH=1 이고 CS_SSH_KEY_B64 가 없으면 Cloudflare 임시 터널로 공개 URL 을 만들고,
#    그 주소를 worker-state 브랜치에 남긴다(VM 은 토큰 없이 raw.githubusercontent 로 읽는다).
set -u
cd /workspaces/free-worker 2>/dev/null || cd "$(dirname "$0")/.."

if [ "${1:-}" != "--pulled" ]; then
  (git fetch origin main -q && git checkout -q FETCH_HEAD -- . ) >/dev/null 2>&1 || true
  exec bash scripts/start.sh --pulled
fi

LOG=/tmp/gorics-worker.log
REPORT=state.txt

push_report() {
  cp "$1" "$REPORT" 2>/dev/null || return 0
  git checkout -q -B worker-state 2>/dev/null || true
  git add "$REPORT" 2>/dev/null
  git -c user.email=worker@gorics.local -c user.name=gorics-worker \
      commit -q -m "worker state $(date -u +%FT%TZ)" 2>/dev/null || true
  git push -q -f origin worker-state 2>&1 | tail -2
}

{
  echo "date: $(date -u +%FT%TZ)"
  echo "cwd: $(pwd)"
  echo "--- env ---"
  env | grep -E '^(CS_|WORKER|GITHUB_|CODESPACE)' | sed 's/=.*/=<set>/' | sort
  echo "--- argv ---"
  echo "$0 $*"
} > /tmp/pre.txt 2>&1
push_report /tmp/pre.txt

pkill -f "uvicorn worker:app" >/dev/null 2>&1 || true
pkill -f "ssh -N -T" >/dev/null 2>&1 || true
sleep 1

setsid nohup python3 -m uvicorn worker:app --host 127.0.0.1 --port 8080 \
  --log-level warning > "$LOG" 2>&1 &

for i in $(seq 1 40); do
  curl -fsS -m 2 http://127.0.0.1:8080/health >/dev/null 2>&1 && break
  sleep 1
done

if [ -n "${CS_SSH_PUB:-}" ]; then
  mkdir -p ~/.ssh && chmod 700 ~/.ssh
  grep -qF "$CS_SSH_PUB" ~/.ssh/authorized_keys 2>/dev/null || echo "$CS_SSH_PUB" >> ~/.ssh/authorized_keys
  chmod 600 ~/.ssh/authorized_keys
  (sudo -n /usr/sbin/service ssh start >/dev/null 2>&1 || sudo -n /usr/sbin/sshd >/dev/null 2>&1 || true)
fi

if [ -n "${CS_SSH_KEY_B64:-}" ]; then
  mkdir -p /tmp/csw && chmod 700 /tmp/csw
  printf '%s' "$CS_SSH_KEY_B64" | base64 -d > /tmp/csw/id 2>/dev/null
  chmod 600 /tmp/csw/id
  VM_HOST="${CS_VM_HOST:-ubuntu@129.225.198.98}"
  setsid nohup bash -c '
    while true; do
      ssh -N -T -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 \
          -o ServerAliveCountMax=3 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
          -o BatchMode=yes -i /tmp/csw/id \
          -R 127.0.0.1:18080:127.0.0.1:8080 -R 127.0.0.1:12222:127.0.0.1:2222 "$0"
      echo "[start] reverse tunnel exited $? — retry in 10s"; sleep 10
    done' "$VM_HOST" > /tmp/cs-tunnel.log 2>&1 &
else
  # 키 시크릿이 없을 때의 대체 경로: 공개 URL(Cloudflare 임시 터널)을 만들어 브랜치에 남긴다.
  if [ ! -x /tmp/cloudflared ]; then
    curl -sL -o /tmp/cloudflared \
      https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64
    chmod +x /tmp/cloudflared
  fi
  setsid nohup /tmp/cloudflared tunnel --url http://127.0.0.1:8080 --no-autoupdate \
    > /tmp/cf.log 2>&1 &
  for i in $(seq 1 60); do
    URL=$(grep -o 'https://[a-z0-9-]*\.trycloudflare\.com' /tmp/cf.log 2>/dev/null | head -1)
    [ -n "$URL" ] && break
    sleep 1
  done
  echo "tunnel_url: ${URL:-none}" >> /tmp/pre.txt
fi

sleep 6
{
  cat /tmp/pre.txt
  echo "--- health ---"
  curl -s -m 5 http://127.0.0.1:8080/health || echo "health failed"
  echo
  echo "--- worker log ---"
  tail -20 "$LOG" 2>/dev/null
  echo "--- tunnel log ---"
  tail -12 /tmp/cs-tunnel.log 2>/dev/null
  tail -12 /tmp/cf.log 2>/dev/null
  echo "--- listen ---"
  ss -ltn 2>/dev/null | grep -E ':(8080|2222)' || echo none
} > /tmp/post.txt 2>&1
push_report /tmp/post.txt
