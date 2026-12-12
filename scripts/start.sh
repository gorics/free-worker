#!/usr/bin/env bash
# codespace 가 시작될 때마다 워커를 띄운다(재시작·재개 모두 커버).
set -u
cd "$(dirname "$0")/.."
pkill -f "uvicorn worker:app" >/dev/null 2>&1 || true
sleep 1
setsid nohup python3 -m uvicorn worker:app --host 0.0.0.0 --port 8080 \
  --log-level warning > /tmp/gorics-worker.log 2>&1 &
for i in $(seq 1 30); do
  if curl -fsS -m 2 http://127.0.0.1:8080/health >/dev/null 2>&1; then
    echo "[start] worker up after ${i}s"
    exit 0
  fi
  sleep 1
done
echo "[start] worker not responding; see /tmp/gorics-worker.log"
tail -20 /tmp/gorics-worker.log 2>/dev/null || true
