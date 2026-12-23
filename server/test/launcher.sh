#!/usr/bin/env bash
# Exercise the actual Linux launcher, activation, restart and rollback protocol.
set -euo pipefail
bin=$(realpath "$1")
version=$("$bin" version)
tmp=$(mktemp -d)
export WINGBELL_DB="$tmp/test.db" WINGBELL_UPDATE_DIR="$tmp/updates"
export WINGBELL_LISTEN=127.0.0.1:19787 WINGBELL_PUBLIC_URL=https://example.invalid:4443/wb/
WINGBELL_ADMIN_TOKEN=$(openssl rand -hex 32)
export WINGBELL_ADMIN_TOKEN
mkdir -m 700 "$WINGBELL_UPDATE_DIR"
go build -ldflags="-X github.com/sunflower2333/WingBell/server/internal/update.Version=v0.0.0" -o "$tmp/launcher" ./cmd/wingbell
start() {
  "$tmp/launcher" serve > "$tmp/log" 2>&1 &
  pid=$!
  for attempt in {1..100}; do
    if curl -fs "http://$WINGBELL_LISTEN/health" >/dev/null; then return; fi
    sleep .1
  done
  echo "Launcher failed to become ready"
  exit 1
}
stop() {
  kill "$pid"
  wait "$pid"
  unset pid
}
trap 'if [[ -n "${pid:-}" ]]; then kill "$pid" 2>/dev/null || true; fi; rm -rf -- "$tmp"' EXIT
# A stub old worker signals that the verified candidate is ready.
cat > "$WINGBELL_UPDATE_DIR/active" <<'EOF'
#!/bin/sh
if [ "$1" = version ]; then echo v0.0.1; exit 0; fi
printf '\001' >&3
exit 75
EOF
chmod 700 "$WINGBELL_UPDATE_DIR/active"
cp "$bin" "$WINGBELL_UPDATE_DIR/pending"
start
# The worker can answer /health before the supervisor has processed its
# readiness byte. Check the committed executable independently of HTTP.
for attempt in {1..50}; do
  if [[ ! -e "$WINGBELL_UPDATE_DIR/pending" ]]; then break; fi
  sleep .1
done
if [[ -e "$WINGBELL_UPDATE_DIR/pending" ]]; then
  echo "The supervisor did not activate the staged release"
  grep -E 'Updated worker failed|Update failed version check' "$tmp/log" || true
  exit 1
fi
cmp "$bin" "$WINGBELL_UPDATE_DIR/active"
grep -Fxq "Server: $WINGBELL_PUBLIC_URL" "$tmp/log"
code=$(sed -n 's/.*(10 minutes): //p' "$tmp/log")
token=$(curl -fs "http://$WINGBELL_LISTEN/v1/pair" -H 'Content-Type: application/json' \
  -d "{\"platform\":\"android\",\"name\":\"Test\",\"code\":\"$code\"}" | jq -er 'select(.admin).token')
status() {
  curl -fs "http://$WINGBELL_LISTEN/v1/admin/update" -H "Authorization: Bearer $token"
}
status | jq -e --arg v "$version" '.current==$v' >/dev/null
stop
start
status | jq -e --arg v "$version" '.current==$v' >/dev/null
stop
# Simulate an active worker that cannot start. Restore the bundled worker.
cat > "$tmp/broken" <<'EOF'
#!/bin/sh
if [ "$1" = version ]; then echo v9.0.0; exit 0; fi
exit 1
EOF
chmod 700 "$tmp/broken"
mv "$tmp/broken" "$WINGBELL_UPDATE_DIR/active"
start
status | jq -e '.state=="rolled_back" and .current=="v0.0.0"' >/dev/null
stop
