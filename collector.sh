#!/usr/bin/env bash
# collector.sh: sample CPU/RAM/disk/temp on this laptop ("main") and the worker every run,
# keep 24h of history locally, and every PUSH_EVERY minutes force-push metrics.json
# to the "data" branch of the GitHub repo (single commit, no history).
# Run from cron every minute, wrapped in flock (see README).
set -uo pipefail
REPO="$HOME/machine-dashboard"
STATE="$HOME/.local/state/machine-dashboard"
WORKER="${RHOST:-worker}"
PUSH_EVERY="${PUSH_EVERY:-2}"
mkdir -p "$STATE"

probe() {
  # prints key=value lines; no hostnames, IPs or usernames
  read -r _ a1 b1 c1 d1 e1 f1 g1 h1 _ < /proc/stat
  sleep 1
  read -r _ a2 b2 c2 d2 e2 f2 g2 h2 _ < /proc/stat
  local idle=$(( (d2+e2) - (d1+e1) )) total=$(( (a2+b2+c2+d2+e2+f2+g2+h2) - (a1+b1+c1+d1+e1+f1+g1+h1) ))
  echo "cpu=$(awk -v i=$idle -v t=$total 'BEGIN{ if (t>0) printf "%.1f", 100*(t-i)/t; else print 0 }')"
  awk '/^MemTotal/{t=$2} /^MemAvailable/{a=$2} /^SwapTotal/{st=$2} /^SwapFree/{sf=$2}
       END{printf "mem_total=%.2f\nmem_used=%.2f\nswap_total=%.2f\nswap_used=%.2f\n", t/1048576, (t-a)/1048576, st/1048576, (st-sf)/1048576}' /proc/meminfo
  echo "load=$(cut -d' ' -f1 /proc/loadavg)"
  df -B1 --output=size,avail / | tail -1 | awk '{printf "disk_total=%.1f\ndisk_free=%.1f\n", $1/1e9, $2/1e9}'
  local t="" z
  for z in /sys/class/thermal/thermal_zone*; do
    [ "$(cat "$z/type" 2>/dev/null)" = x86_pkg_temp ] && t=$(cat "$z/temp" 2>/dev/null) && break
  done
  [ -n "$t" ] || t=$(cat /sys/class/thermal/thermal_zone*/temp 2>/dev/null | sort -n | tail -1)
  [ -n "$t" ] && echo "temp=$(awk -v t="$t" 'BEGIN{printf "%.0f", t/1000}')"
  [ -r /proc/pressure/memory ] && echo "psi=$(sed -n 's/^some avg10=\([0-9.]*\).*/\1/p' /proc/pressure/memory)"
  echo "uptime=$(cut -d. -f1 /proc/uptime)"
  echo "cores=$(nproc)"
  echo "model=$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2 | sed 's/^ *//')"
  ( . /etc/os-release; echo "os=$PRETTY_NAME" )
}

probe > "$STATE/main.txt" 2>/dev/null &
ssh -o BatchMode=yes -o ConnectTimeout=5 "$WORKER" bash -s <<<"$(declare -f probe); probe" > "$STATE/worker.txt" 2>/dev/null || : > "$STATE/worker.txt"
wait

python3 - "$STATE" <<'PY'
import json, os, sys, time
state = sys.argv[1]
hist_path = os.path.join(state, "metrics.json")
NUM = ["cpu", "mem_used", "swap_used", "load", "temp", "psi"]
def parse(p):
    d = {}
    try:
        for line in open(p):
            if "=" in line:
                k, v = line.rstrip("\n").split("=", 1); d[k] = v
    except FileNotFoundError: pass
    return d
def num(v):
    try: return float(v)
    except (TypeError, ValueError): return None
try: h = json.load(open(hist_path))
except Exception: h = {}
h.setdefault("t", []); h.setdefault("hosts", {})
now = int(time.time())
h["t"].append(now)
for name in ("main", "worker"):
    d = parse(os.path.join(state, name + ".txt"))
    series = h["hosts"].setdefault(name, {"series": {}, "info": {}})
    s = series["series"]
    for k in NUM:
        s.setdefault(k, [None] * (len(h["t"]) - 1)).append(num(d.get(k)))
    if d.get("cpu") is not None:
        series["info"] = {k: d.get(k) for k in ("cores", "model", "os")}
        series["info"].update({k: num(d.get(k)) for k in ("mem_total", "swap_total", "disk_total", "disk_free", "uptime")})
        series["last_seen"] = now
# keep the last 24h
cut = next((i for i, t in enumerate(h["t"]) if t >= now - 86400), 0)
h["t"] = h["t"][cut:]
for host in h["hosts"].values():
    for k in host["series"]:
        host["series"][k] = host["series"][k][cut:]
h["updated"] = now
tmp = hist_path + ".tmp"
with open(tmp, "w") as f: json.dump(h, f, separators=(",", ":"))
os.replace(tmp, hist_path)
PY

# push every PUSH_EVERY minutes (or always when FORCE_PUSH=1)
[ "${NO_PUSH:-0}" = 1 ] && exit 0
if [ "${FORCE_PUSH:-0}" = 1 ] || [ $(( 10#$(date +%M) % PUSH_EVERY )) = 0 ]; then
  cd "$REPO" || exit 1
  blob=$(git hash-object -w "$STATE/metrics.json")
  tree=$(printf '100644 blob %s\tmetrics.json\n' "$blob" | git mktree)
  commit=$(git commit-tree "$tree" -m "metrics $(date -u +%FT%TZ)")
  git push -q --force origin "$commit:refs/heads/data" && echo "$(date +%FT%T) pushed" || echo "$(date +%FT%T) push FAILED"
  git gc --auto --quiet 2>/dev/null || true
fi
