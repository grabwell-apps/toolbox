#!/bin/bash
# gated.sh <command...>: run a heavy command (swift build, tests, snapshots) without letting the Mac hang.
#  - one gated command at a time across all agents (lock folder), others queue
#  - waits to start until free memory >= START_FREE% and 1-minute load < MAX_LOAD
#  - runs at nice 15; while it runs, if free memory falls below PAUSE_FREE% the command is paused
#    (SIGSTOP on its whole process group) and resumed when free memory is back above START_FREE%
# Tunables via env: START_FREE (30), PAUSE_FREE (15), MAX_LOAD (22 = 2x cores).
set -u
START_FREE=${START_FREE:-30}
PAUSE_FREE=${PAUSE_FREE:-15}
MAX_LOAD=${MAX_LOAD:-22}
LOCK=/tmp/grabwell-toolbox-gate.lock

# Already under the gate (a gated script calling the gate again): run in place instead of waiting for our own lock.
[ "${TOOLBOX_GATED:-}" = 1 ] && exec nice -n 15 "$@"

free_pct() { memory_pressure 2>/dev/null | awk -F': ' '/free percentage/{gsub("%","",$2); print int($2)}'; }
load1() { sysctl -n vm.loadavg | awk '{print int($2)}'; }

# queue for the lock (stale lock = owner pid gone)
while ! mkdir "$LOCK" 2>/dev/null; do
  owner=$(cat "$LOCK/pid" 2>/dev/null || echo "")
  if [ -n "$owner" ] && ! kill -0 "$owner" 2>/dev/null; then rm -f "$LOCK/pid"; rmdir "$LOCK" 2>/dev/null; continue; fi
  sleep 10
done
echo $$ > "$LOCK/pid"
trap 'rm -f "$LOCK/pid"; rmdir "$LOCK" 2>/dev/null' EXIT

while :; do
  f=$(free_pct); l=$(load1)
  [ "${f:-0}" -ge "$START_FREE" ] && [ "${l:-99}" -lt "$MAX_LOAD" ] && break
  echo "gated: waiting (free ${f}% , load ${l})" >&2
  sleep 20
done

# Scripts run under the gate see TOOLBOX_GATED=1 and run their heavy steps directly (asking the gate again would wait
# for this lock forever).
export TOOLBOX_GATED=1
set -m   # own process group, so the whole build tree can be paused
nice -n 15 "$@" &
child=$!
paused=0
while kill -0 "$child" 2>/dev/null; do
  sleep 5
  f=$(free_pct)
  if [ "$paused" = 0 ] && [ "${f:-100}" -lt "$PAUSE_FREE" ]; then
    kill -STOP -"$child" 2>/dev/null; paused=1; echo "gated: paused, free memory ${f}%" >&2
  elif [ "$paused" = 1 ] && [ "${f:-0}" -ge "$START_FREE" ]; then
    kill -CONT -"$child" 2>/dev/null; paused=0; echo "gated: resumed, free memory ${f}%" >&2
  fi
done
wait "$child"
