#!/usr/bin/env bash
# Regression checks for the handling of remote data. They use local fixtures
# only: run with `bash tests/regression.sh` from anywhere.
set -uo pipefail

SCRIPT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/huahua-node.sh
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
export HOME=$WORK/home HUAHUA_NO_UPDATE=1 HUAHUA_CONF=$WORK/conf
mkdir -p "$HOME"
MARK=$WORK/marker
LIB=$WORK/lib.sh
sed '$d' "$SCRIPT" > "$LIB"
fails=0 passed=0

pass() { passed=$((passed + 1)); printf 'ok    %s\n' "$1"; }
fail() { fails=$((fails + 1)); printf 'FAIL  %s\n' "$1"; }
# check <name> <command...>: the command must succeed
check() { local n=$1; shift; if "$@"; then pass "$n"; else fail "$n"; fi; }
# subshell with the script's functions loaded
run() { ( source "$LIB"; "$@" ); }
no_marker() { [ ! -e "$MARK" ]; }
# a value that runs a command if the shell evaluates it as arithmetic
PAYLOAD="PATH[\$(echo ran > $MARK)]"

# ---------------------------------------------------------------- numeric values
t_is_uint() {
  local v
  for v in 0 7 1234567 999999999999999999; do is_uint "$v" || return 1; done
  for v in '' -1 1.5 08 null 1e3 "$PAYLOAD" 1234567890123456789 $'1\n2'; do ! is_uint "$v" || return 1; done
}
check "is_uint accepts integers only" run t_is_uint

check "pct1 keeps numeric output" test "$(run pct1 1 2)" = 50.0
check "pct1 ignores a non-numeric part" test "$(run pct1 "$PAYLOAD" 2 2>/dev/null)" = 0.0
check "pct1 ignores a non-numeric total" test "$(run pct1 1 "$PAYLOAD" 2>/dev/null)" = 0.0
check "pct1 evaluates nothing" no_marker

t_eta() { T_PLAN_HEIGHT=$1 T_H=100 T_BINT=''; upgrade_eta; }
check "upgrade_eta keeps numeric output" test "$(run t_eta 500)" = "in 400 blocks"
check "upgrade_eta ignores a non-numeric height" test -z "$(run t_eta "$PAYLOAD" 2>/dev/null)"
check "upgrade_eta evaluates nothing" no_marker

t_cons() {
  CONS_LINES=() VNAME=() D='' R='' B='' YEL='' GRN=''
  parse_consensus "$1"
  consensus_lines 80 40
  printf '%s\n' "${CONS_LINES[@]}"
}
out=$(run t_cons $'src\tx\nhrs\t5/0/3\nprevotes\t1\t2\nprecommits\t1\t2\nnopc\tAA\t1' 2>/dev/null)
check "consensus view keeps numeric output" grep -q '50.0%' <<< "$out"
run t_cons "$(printf 'src\tx\nhrs\t5/0/3\nprevotes\t1\t%s\nprecommits\t1\t%s\nnopc\tAA\t%s\n' "$PAYLOAD" "$PAYLOAD" "$PAYLOAD")" >/dev/null 2>&1
check "consensus view evaluates nothing" no_marker

mkdir -p "$WORK/rpc"
printf '{"result":{"block":{"header":{"height":"%s"}}}}' "$PAYLOAD" > "$WORK/rpc/block"
t_statesync() { STATESYNC_RPCS=file://$WORK/rpc SYNC=statesync NODE_HOME=$WORK/nohome; sync_state; }
if run t_statesync >/dev/null 2>&1; then fail "state sync refuses a non-numeric height"; else pass "state sync refuses a non-numeric height"; fi
check "state sync evaluates nothing" no_marker

# ---------------------------------------------------------------- summary
printf '\n%d passed, %d failed\n' "$passed" "$fails"
[ "$fails" = 0 ]
