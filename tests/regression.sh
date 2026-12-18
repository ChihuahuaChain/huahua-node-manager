#!/usr/bin/env bash
# Regression checks for the handling of remote data. They use local fixtures
# only: run with `bash tests/regression.sh` from anywhere.
set -uo pipefail
set -a  # the fixtures below run in a new shell, with the script's own options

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
# a new shell with the script's functions and options, so that a failing
# command stops it as it does in a real run
run() { bash -c 'source "$0"; "$@"' "$LIB" "$@"; }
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

# ---------------------------------------------------------------- snapshot archive
# lz4 from the system when it is there, else a pass-through with the same usage
if ! command -v lz4 >/dev/null; then
  mkdir -p "$WORK/shim"
  printf '#!/bin/sh\nexec cat\n' > "$WORK/shim/lz4"; chmod +x "$WORK/shim/lz4"
  export PATH=$WORK/shim:$PATH
fi

# make_snapshot <dir with the tree> <tar arguments...>: publishes the tree in $WORK/srv
make_snapshot() {
  local tree=$1 sha size; shift
  rm -rf "$WORK/srv"; mkdir -p "$WORK/srv"
  tar -cf - -C "$tree" "$@" | lz4 -c > "$WORK/srv/s.tar.lz4"
  sha=$(sha256sum "$WORK/srv/s.tar.lz4" | cut -d' ' -f1)
  size=${SNAP_SIZE:-$(stat -c %s "$WORK/srv/s.tar.lz4")}
  jq -n --arg sha "$sha" --arg size "$size" --arg file "${SNAP_FILE:-s.tar.lz4}" \
    '{file: $file, sha256: $sha, size: $size, height: 1, date: "d", version: "v1.2.3"}' > "$WORK/srv/latest.json"
}
# new_home: a node directory with a key and a signing state at height 999
new_home() {
  NH=$WORK/node
  rm -rf "$NH"; mkdir -p "$NH/config" "$NH/data" "$NH/bin"
  echo original > "$NH/config/priv_validator_key.json"
  echo original > "$NH/bin/cosmovisor"
  echo '{"height":"999","round":0,"step":0}' > "$NH/data/priv_validator_state.json"
}
t_restore() { SNAPSHOT_URL=file://$WORK/srv NODE_HOME=$NH; restore_snapshot; }
# restored: restore_snapshot succeeds, and the key and the binary are untouched
restored() {
  run t_restore >/dev/null 2>&1 && [ "$(cat "$NH/config/priv_validator_key.json")" = original ] &&
    [ "$(cat "$NH/bin/cosmovisor")" = original ]
}
# refused: restore_snapshot stops, and nothing outside data/ changed
refused() {
  ! run t_restore >/dev/null 2>&1 && [ "$(cat "$NH/config/priv_validator_key.json")" = original ] &&
    [ "$(cat "$NH/bin/cosmovisor")" = original ]
}

T=$WORK/tree; mkdir -p "$T/data/application.db" "$T/data/wasm/wasm/state/wasm" "$T/data/wasm/wasm/cache/modules" "$T/config" "$T/bin"
echo db > "$T/data/application.db/000001.log"
echo code > "$T/data/wasm/wasm/state/wasm/abc"
echo native > "$T/data/wasm/wasm/cache/modules/abc.module"
echo '{"name":"x","height":1}' > "$T/data/upgrade-info.json"
echo replaced > "$T/config/priv_validator_key.json"
echo replaced > "$T/bin/cosmovisor"

new_home; make_snapshot "$T" data
check "a data/ archive restores" restored
check "chain data is extracted" test -f "$NH/data/application.db/000001.log"
check "contract code is extracted" test -f "$NH/data/wasm/wasm/state/wasm/abc"
check "the wasm module cache is not extracted" test ! -e "$NH/data/wasm/wasm/cache"
check "a pending upgrade is not extracted" test ! -e "$NH/data/upgrade-info.json"

new_home; ( cd "$T" && tar -cf - ./data ) | lz4 -c > "$WORK/x"; make_snapshot "$T" data
cp "$WORK/x" "$WORK/srv/s.tar.lz4"; jq --arg s "$(sha256sum "$WORK/x" | cut -d' ' -f1)" '.sha256 = $s' "$WORK/srv/latest.json" > "$WORK/j"; cp "$WORK/j" "$WORK/srv/latest.json"
check "a ./data/ archive restores" restored
check "a ./data/ archive extracts" test -f "$NH/data/application.db/000001.log"

new_home; make_snapshot "$T" data config
check "a member in config/ is refused" refused
new_home; make_snapshot "$T" data bin
check "a member in bin/ is refused" refused

# members that tar cannot be asked to create from a plain tree
make_special() {
  python3 -I - "$WORK/special.tar" "$1" <<'PY' || return 1
import io, sys, tarfile
kind = sys.argv[2]
t = tarfile.open(sys.argv[1], "w", format=tarfile.GNU_FORMAT)
def link(name, target, typ):
    i = tarfile.TarInfo(name); i.type = typ; i.linkname = target; t.addfile(i)
def reg(name):
    i = tarfile.TarInfo(name); i.size = 1; t.addfile(i, io.BytesIO(b"x"))
if kind == "symlink": link("data/s", "/etc", tarfile.SYMTYPE)
if kind == "hardlink": link("data/h", "config/priv_validator_key.json", tarfile.LNKTYPE)
if kind == "data-symlink": link("data", "/tmp", tarfile.SYMTYPE)
if kind == "data-file": reg("data")
if kind == "dotdot": reg("data/../bin/cosmovisor")
if kind == "absolute": reg("/data/x")
if kind == "fifo": link("data/f", "", tarfile.FIFOTYPE)
t.close()
PY
  lz4 -c < "$WORK/special.tar" > "$WORK/srv/s.tar.lz4"
  jq --arg s "$(sha256sum "$WORK/srv/s.tar.lz4" | cut -d' ' -f1)" '.sha256 = $s' "$WORK/srv/latest.json" > "$WORK/j"
  cp "$WORK/j" "$WORK/srv/latest.json"
}
for kind in symlink hardlink data-symlink data-file dotdot absolute fifo; do
  new_home; make_snapshot "$T" data; make_special "$kind"
  check "a $kind member is refused" refused
  check "a $kind member leaves the archive removed" test ! -e "$NH/snapshot.tar.lz4"
done

new_home; SNAP_FILE=../s.tar.lz4 make_snapshot "$T" data
check "a file name with a path is refused" refused
new_home; make_snapshot "$T" data
jq '.sha256 = "zz"' "$WORK/srv/latest.json" > "$WORK/j"; cp "$WORK/j" "$WORK/srv/latest.json"
check "a malformed sha256 is refused" refused
new_home; make_snapshot "$T" data
echo tampered >> "$WORK/srv/s.tar.lz4"
check "an archive that does not match its index is refused" refused
new_home; make_snapshot "$T" data
head -c "$(( $(stat -c %s "$WORK/srv/s.tar.lz4") / 2 ))" "$WORK/srv/s.tar.lz4" > "$WORK/x"; cp "$WORK/x" "$WORK/srv/s.tar.lz4"
jq --arg s "$(sha256sum "$WORK/x" | cut -d' ' -f1)" '.sha256 = $s' "$WORK/srv/latest.json" > "$WORK/j"; cp "$WORK/j" "$WORK/srv/latest.json"
check "an unreadable archive is refused" refused
new_home; SNAP_SIZE=$PAYLOAD make_snapshot "$T" data
check "a non-numeric size restores" restored
check "a non-numeric size evaluates nothing" no_marker

# ---------------------------------------------------------------- release tag
t_version() { SNAPSHOT_URL=file://$WORK/idx; chain_version; }
mkdir -p "$WORK/idx"
echo '{"version":"v10.0.1"}' > "$WORK/idx/latest.json"
check "a release tag is accepted" test "$(run t_version 2>/dev/null)" = v10.0.1
for v in ../../../../other/repo/releases/download/v1 v1.2 'v1.2.3/../../x' 'v1.2.3?x' $'v1.2.3\nx'; do
  jq -n --arg v "$v" '{version: $v}' > "$WORK/idx/latest.json"
  if run t_version >/dev/null 2>&1; then fail "version refused: $v"; else pass "version refused: $v"; fi
done

# ---------------------------------------------------------------- signing state
height() { jq -r .height "$NH/data/priv_validator_state.json"; }
ST=$WORK/stree; mkdir -p "$ST/data"; echo db > "$ST/data/db"

for h in 0 123 5000; do
  echo "{\"height\":\"$h\",\"round\":0,\"step\":0}" > "$ST/data/priv_validator_state.json"
  new_home; make_snapshot "$ST" data
  check "archive state at height $h restores" restored
  check "archive state at height $h leaves 999" test "$(height)" = 999
done

new_home; ( cd "$ST" && tar -cf - ./data ) | lz4 -c > "$WORK/x"; make_snapshot "$ST" data
cp "$WORK/x" "$WORK/srv/s.tar.lz4"; jq --arg s "$(sha256sum "$WORK/x" | cut -d' ' -f1)" '.sha256 = $s' "$WORK/srv/latest.json" > "$WORK/j"; cp "$WORK/j" "$WORK/srv/latest.json"
check "./data/ archive state restores" restored
check "./data/ archive state leaves 999" test "$(height)" = 999

rm -f "$ST/data/priv_validator_state.json"; mkdir -p "$ST/data/priv_validator_state.json"; echo x > "$ST/data/priv_validator_state.json/x"
new_home; make_snapshot "$ST" data
check "a directory in place of the state restores" restored
check "a directory in place of the state leaves 999" test "$(height)" = 999
rm -rf "$ST/data/priv_validator_state.json"

new_home; make_snapshot "$ST" data
check "an archive without the state restores" restored
check "an archive without the state leaves 999" test "$(height)" = 999

new_home; rm -f "$NH/data/priv_validator_state.json"; make_snapshot "$ST" data
check "without a kept state the archive still restores" restored
check "without a kept state the height is 0" test "$(height)" = 0

t_wipe() { NODE_HOME=$NH; wipe_chain_data; }
t_wipe_restore() { SNAPSHOT_URL=file://$WORK/srv NODE_HOME=$NH; wipe_chain_data; restore_snapshot; }
new_home; mkdir -p "$NH/wasm" "$NH/data/application.db"; echo old > "$NH/data/application.db/old"
inode=$(stat -c %i "$NH/data/priv_validator_state.json")
run t_wipe >/dev/null 2>&1
check "the wipe keeps the height" test "$(height)" = 999
check "the wipe does not recreate the state file" test "$(stat -c %i "$NH/data/priv_validator_state.json")" = "$inode"
check "the wipe removes the chain data" test ! -e "$NH/data/application.db"
check "the wipe removes the wasm directory" test ! -e "$NH/wasm"
new_home; rm -f "$NH/data/priv_validator_state.json"; run t_wipe >/dev/null 2>&1
check "the wipe writes a state when there is none" test "$(height)" = 0

# a linked data directory: replaced by a plain one, with the height kept
echo '{"height":"0","round":0,"step":0}' > "$ST/data/priv_validator_state.json"
new_home; rm -rf "$WORK/disk"; mkdir -p "$WORK/disk"
mv "$NH/data/priv_validator_state.json" "$WORK/disk/"; rmdir "$NH/data"; ln -s "$WORK/disk" "$NH/data"
make_snapshot "$ST" data
check "a linked data directory restores" run t_wipe_restore
check "a linked data directory keeps the height" test "$(height)" = 999
check "a linked data directory gets the new data" test -f "$NH/data/db"

# ---------------------------------------------------------------- in-place releases
t_patch() { patch_of "$1" "$2"; }
check "a later release of the same line replaces in place" test "$(run t_patch v10.1.1 v10.1.2)" = v10.1.2
check "the running version may lack the v" test "$(run t_patch 10.1.1 v10.1.2)" = v10.1.2
for pair in "v10.1.2 v10.1.2" "v10.1.2 v10.1.1" "v10.1.2 v10.2.0" "v10.1.2 v11.0.0" "v10.1.2 v10.1.3-rc1" "v10.1.2 $PAYLOAD" "junk v10.1.2"; do
  # shellcheck disable=SC2086
  if run t_patch $pair >/dev/null 2>&1; then fail "not an in-place release: $pair"; else pass "not an in-place release: $pair"; fi
done
check "patch_of evaluates nothing" no_marker

printf '\177ELF\2\1\1\0\0\0\0\0\0\0\0\0\3\0' > "$WORK/pie"; printf '\177ELF\2\1\1\0\0\0\0\0\0\0\0\0\2\0' > "$WORK/exe"
check "a position independent binary is recognised" run is_pie "$WORK/pie"
if run is_pie "$WORK/exe" 2>/dev/null; then fail "a fixed-address binary is not PIE"; else pass "a fixed-address binary is not PIE"; fi

quiet() { "$@" >/dev/null 2>&1; }
# a node whose "binary" is a script printing its version; the service and the
# download are replaced by local stand-ins
NU=$WORK/nu; mkdir -p "$NU/bin"
fake_bin() { printf '#!/bin/sh\necho %s\n' "$2" > "$1"; chmod 755 "$1"; }
t_node_update() {
  INSTALL_TYPE=docker NODE_ROLE=full MONIKER=t NODE_HOME=$NU COSMOVISOR=no CONF_LOADED=1 HUAHUA_YES=1
  SNAPSHOT_URL=file://$WORK/idx
  service_ctl() { echo "$1" >> "$NU/service.log"; }
  rpc_status() { echo '{}'; }
  upgrade_plan() { :; }
  fetch_release() { fake_bin "$2" "$1"; }
  confirm() { return 0; }
  cmd_node_update "$@"
}
echo '{"version":"v10.1.2"}' > "$WORK/idx/latest.json"
fake_bin "$NU/bin/chihuahuad" v10.1.1
check "node-update installs the later release" quiet run t_node_update
check "the new binary is in place" test "$("$NU/bin/chihuahuad")" = v10.1.2
check "the previous binary is kept" test "$("$NU/bin/chihuahuad.previous")" = v10.1.1
check "the node is stopped before the swap and started after" test "$(tr '\n' ' ' < "$NU/service.log")" = "stop start "
check "nothing left to install" quiet run t_node_update
check "an up to date node is not restarted" test "$(tr '\n' ' ' < "$NU/service.log")" = "stop start "
if run t_node_update v11.0.0 >/dev/null 2>&1; then fail "another line is refused"; else pass "another line is refused"; fi
if run t_node_update v10.1.1 >/dev/null 2>&1; then fail "an older release is refused"; else pass "an older release is refused"; fi
check "a refused release changes nothing" test "$("$NU/bin/chihuahuad")" = v10.1.2
check "node-update --rollback goes back" quiet run t_node_update --rollback
check "the previous binary runs again" test "$("$NU/bin/chihuahuad")" = v10.1.1
t_node_update_bad() {
  INSTALL_TYPE=docker NODE_ROLE=full MONIKER=t NODE_HOME=$NU COSMOVISOR=no CONF_LOADED=1 HUAHUA_YES=1
  service_ctl() { echo "$1" >> "$NU/service.log"; }; rpc_status() { echo '{}'; }; upgrade_plan() { :; }; confirm() { return 0; }
  fetch_release() { fake_bin "$2" v9.9.9; }
  cmd_node_update v10.1.2
}
: > "$NU/service.log"
if run t_node_update_bad >/dev/null 2>&1; then fail "a binary of another version is refused"; else pass "a binary of another version is refused"; fi
check "a refused binary leaves the node alone" test ! -s "$NU/service.log" -a ! -e "$NU/bin/chihuahuad.new"
t_node_update_plan() {
  INSTALL_TYPE=docker NODE_ROLE=full MONIKER=t NODE_HOME=$NU COSMOVISOR=no CONF_LOADED=1 HUAHUA_YES=1
  service_ctl() { echo "$1" >> "$NU/service.log"; }; rpc_status() { echo '{}'; }; confirm() { return 0; }
  upgrade_plan() { printf 'v10.1.2\t123\n'; }; fetch_release() { fake_bin "$2" "$1"; }
  cmd_node_update v10.1.2
}
if run t_node_update_plan >/dev/null 2>&1; then fail "a scheduled chain upgrade is not installed in place"; else pass "a scheduled chain upgrade is not installed in place"; fi

# ---------------------------------------------------------------- summary
printf '\n%d passed, %d failed\n' "$passed" "$fails"
[ "$fails" = 0 ]
