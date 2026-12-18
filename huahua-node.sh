#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_VERSION=0.3.8
CHAIN_ID=chihuahua-1
DENOM=uhuahua
DAEMON=chihuahuad
GITHUB_REPO=ChihuahuaChain/chihuahua
SNAPSHOT_URL=${HUAHUA_SNAPSHOT_URL:-https://snapshots.chihuahua.wtf}
GENESIS_URL=https://raw.githubusercontent.com/ChihuahuaChain/chihuahua/main/mainnet/genesis.json
GENESIS_SHA256=200a64f201c6b5799d81bcf52a25ce4eb1c0eac3f7c8c5eaa8335e75c5763f91
REGISTRY_URL=https://raw.githubusercontent.com/cosmos/chain-registry/master/chihuahua/chain.json
PEER_RPCS=${HUAHUA_PEER_RPCS:-https://rpc.chihuahua.wtf https://chihuahua-rpc.kleomedes.network https://rpc.chihuahua.validatus.com}
STATESYNC_RPCS=${HUAHUA_STATESYNC_RPCS:-https://rpc.chihuahua.wtf:443,https://chihuahua-rpc.kleomedes.network:443}
# public REST APIs: used for the chain queries when the node binary cannot be run
# by this user (a node of another user, a Docker image) and the node's own API is off
REST_APIS=${HUAHUA_REST_APIS:-https://api.chihuahua.wtf https://chihuahua-api.polkachu.com https://chihuahua-api.kleomedes.network}
COSMOVISOR_VERSION=v1.7.1
SELF_REPO=ChihuahuaChain/huahua-node-manager
# where the releases of this script are checked and downloaded (overridable for tests)
SELF_RELEASES_API=${HUAHUA_RELEASES_API:-https://api.github.com/repos/$SELF_REPO/releases/latest}
SELF_RELEASES_URL=${HUAHUA_RELEASES_URL:-https://github.com/$SELF_REPO/releases/download}
SELF_URL=${HUAHUA_SELF_URL:-https://raw.githubusercontent.com/$SELF_REPO/main/huahua-node.sh}
CONF_FILE=${HUAHUA_CONF:-$HOME/.huahua-node.env}
SERVICE=chihuahuad
DEFAULT_GAS_PRICE=500$DENOM
TX_GAS_PRICE=1250$DENOM

PRESET_VARS="SETUP_MODE NODE_ROLE INSTALL_TYPE MONIKER NODE_HOME SYNC PRUNING KEEP_RECENT PRUNE_INTERVAL
  MIN_RETAIN_BLOCKS INDEXER LISTEN_IP PORT_OFFSET EXTERNAL_IP RPC_PUBLIC API MIN_GAS_PRICE COSMOVISOR
  AUTO_DOWNLOAD COMPOSE_DIR SERVICE CONTAINER NODE_BINARY KEYRING KEY_NAME P2P_PORT RPC_PORT API_PORT
  GRPC_PORT NODE_USER NODE_PID PUBLIC_IP AUTO_UPGRADE"
for __v in $PRESET_VARS; do [ -n "${!__v+x}" ] && printf -v "PRESET_$__v" '%s' "${!__v}"; done
restore_presets() {
  local v p
  for v in $PRESET_VARS; do
    p=PRESET_$v
    if [ -n "${!p+x}" ]; then printf -v "$v" '%s' "${!p}"; else unset "$v"; fi
  done
  CONF_LOADED='' MANAGED=''
}

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  B=$'\e[1m' D=$'\e[2m' R=$'\e[0m' RED=$'\e[31m' GRN=$'\e[32m' YEL=$'\e[33m' CYN=$'\e[36m'
else
  B='' D='' R='' RED='' GRN='' YEL='' CYN=''
fi

say()  { printf '%s\n' "$*"; }
info() { printf '%s\n' "${CYN}::${R} $*"; }
ok()   { printf '%s\n' "${GRN}✔${R} $*"; }
warn() { printf '%s\n' "${YEL}!${R} $*" >&2; }
die()  { printf '%s\n' "${RED}✘ $*${R}" >&2; exit 1; }
step() { STEP=$((STEP + 1)); printf '\n%s\n' "${B}${YEL}[$STEP/$STEPS]${R} ${B}$*${R}"; }
STEP=0 STEPS=0

trap 'die "failed at line $LINENO: $BASH_COMMAND"' ERR


logo_color() {
  local rgb c256 base=38
  [ "$2" = bg ] && base=48
  case $1 in
    Y) rgb=254\;212\;48 c256=220 ;;
    O) rgb=240\;168\;64 c256=214 ;;
    K) rgb=55\;55\;55 c256=237 ;;
    W) rgb=255\;255\;255 c256=231 ;;
    P) rgb=255\;128\;96 c256=209 ;;
    C) rgb=255\;250\;220 c256=230 ;;
  esac
  case ${COLORTERM:-} in
    truecolor|24bit) printf '\e[%s;2;%sm' "$base" "$rgb" ;;
    *) printf '\e[%s;5;%sm' "$base" "$c256" ;;
  esac
}

show_logo() {
  local rows=() line top bot out x t b
  while IFS= read -r line; do [ -n "$line" ] && rows+=("$line"); done <<< "$LOGO_GRID"
  if [ -n "$R" ]; then
    for ((y = 0; y < ${#rows[@]}; y += 2)); do
      top=${rows[y]} bot=${rows[y + 1]:-}
      out='  '
      for ((x = 0; x < ${#top}; x++)); do
        t=${top:x:1} b=${bot:x:1}
        b=${b:-.}
        if [ "$t" = . ] && [ "$b" = . ]; then out+=' '
        elif [ "$t" = . ]; then out+="$(logo_color "$b" fg)▄${R}"
        elif [ "$b" = . ]; then out+="$(logo_color "$t" fg)▀${R}"
        else out+="$(logo_color "$t" fg)$(logo_color "$b" bg)▀${R}"
        fi
      done
      printf '%s\n' "$out"
    done
  fi
  printf '\n  %s\n' "${B}${YEL}C H I H U A H U A${R}  ${B}node manager${R} ${D}v$SCRIPT_VERSION${R}"
  printf '  %s\n\n' "${D}woof woof${R}"
}

has_tty() { ( : < /dev/tty ) 2>/dev/null; }

get_sudo() {
  [ "$(id -u)" = 0 ] && return 0
  sudo -n true 2>/dev/null && return 0
  has_tty || die "sudo asks for a password: run on a terminal, or allow $(id -un) to use sudo without a password"
  sudo -v < /dev/tty
}

native_sudo() {
  local action
  while [ "$(id -u)" != 0 ]; do
    sudo -n true 2>/dev/null && return 0
    say
    info "The systemd service is written to /etc/systemd/system/${SERVICE:-chihuahuad}.service and enabled:"
    info "this needs administrator rights (sudo) once, for $(id -un)."
    if have sudo && has_tty && sudo -v -p "  [sudo] password for %u: " < /dev/tty; then
      ok "sudo granted"
      return 0
    fi
    has_tty || die "sudo asks for a password: run on a terminal, allow $(id -un) to use sudo without a password, or use INSTALL_TYPE=docker"
    have sudo || warn "sudo is not installed on this system"
    action=''
    choose action "sudo did not succeed. How to continue?" retry \
      "retry:try again" \
      "docker:run the node with Docker instead (no sudo needed)" \
      "exit:exit"
    case $action in
      retry) ;;
      docker) INSTALL_TYPE=docker; return 0 ;;
      exit) exit 0 ;;
    esac
  done
}

tty_read() {
  local __v
  if [ -n "${HUAHUA_YES:-}" ]; then return 1; fi
  has_tty || die "no terminal to ask \"$2\": set the answer with an environment variable or HUAHUA_YES=1"
  IFS= read -r -p "$2" __v < /dev/tty || __v=
  printf -v "$1" '%s' "$__v"
}

ask() {
  local __var=$1 __q=$2 __def=${3:-} __ans
  if [ -n "${!__var:-}" ]; then say "  $__q ${D}${!__var}${R}"; return; fi
  if tty_read __ans "  $__q ${D}[$__def]${R} "; then :; else __ans=; say "  $__q ${D}$__def${R}"; fi
  printf -v "$__var" '%s' "${__ans:-$__def}"
}

choose() {
  local __var=$1 __q=$2 __def=$3; shift 3
  local __opts=("$@") __i __ans __defn=1
  local __n=${#__opts[@]}
  for __i in "${!__opts[@]}"; do [ "${__opts[__i]%%:*}" = "$__def" ] && __defn=$((__i + 1)); done
  if [ -n "${!__var:-}" ]; then
    for __i in "${__opts[@]}"; do [ "${__i%%:*}" = "${!__var}" ] && { say "  $__q ${D}${__i#*:}${R}"; return; }; done
    die "invalid $__var=${!__var} (valid: $(printf '%s ' "${__opts[@]%%:*}"))"
  fi
  say "  ${B}$__q${R}"
  for __i in "${!__opts[@]}"; do
    say "    $((__i + 1))) ${__opts[__i]#*:}$([ $((__i + 1)) = "$__defn" ] && printf ' %s' "${D}(default)${R}")"
  done
  while :; do
    if tty_read __ans "  choice ${D}[$__defn]${R} "; then :; else __ans=$__defn; fi
    __ans=${__ans:-$__defn}
    if [[ $__ans =~ ^[0-9]+$ ]] && [ "$__ans" -ge 1 ] && [ "$__ans" -le "$__n" ]; then
      printf -v "$__var" '%s' "${__opts[__ans - 1]%%:*}"
      return
    fi
    warn "choose a number between 1 and $__n"
  done
}

confirm() {
  local __ans __def=${2:-y}
  if tty_read __ans "  $1 ${D}[$([ "$__def" = y ] && echo Y/n || echo y/N)]${R} "; then :; else __ans=$__def; fi
  case ${__ans:-$__def} in [yY]*) return 0 ;; *) return 1 ;; esac
}

as_root() { if [ "$(id -u)" = 0 ]; then "$@"; else sudo "$@"; fi; }
try_root() {
  if [ "$(id -u)" = 0 ]; then "$@"
  elif sudo -n true 2>/dev/null; then sudo "$@"
  else return 1
  fi
}
have() { command -v "$1" >/dev/null 2>&1; }

toml_set() {
  local f=$1
  S=$2 K=$3 V=$4 awk '
    /^[[:space:]]*\[/ { s = $0; gsub(/^[[:space:]]*\[+|\]+[[:space:]]*$/, "", s); sec = s }
    sec == ENVIRON["S"] && !done && index($0, ENVIRON["K"] " = ") == 1 { print ENVIRON["K"] " = " ENVIRON["V"]; done = 1; next }
    { print }
    END { if (!done) exit 3 }' "$f" > "$f.tmp" || { rm -f "$f.tmp"; die "$f: no key \"$3\" in [${2:-top level}]"; }
  mv "$f.tmp" "$f"
}
q() { local s=${1//\\/\\\\}; printf '"%s"' "${s//\"/\\\"}"; }

# is_uint <value>: a plain decimal integer, small enough for shell arithmetic.
# Values read from RPC or REST responses go through it before any arithmetic.
is_uint() { [[ ${1:-} =~ ^(0|[1-9][0-9]{0,17})$ ]]; }

port_busy() { ss -Hltn "sport = :$1" 2>/dev/null | grep -q . ; }

arch() {
  case $(uname -m) in
    x86_64|amd64) echo amd64 ;;
    aarch64|arm64) echo arm64 ;;
    *) die "unsupported CPU architecture $(uname -m) (amd64 and arm64 only)" ;;
  esac
}

download() {
  local progress=-sS
  [ -t 2 ] && progress=-#
  curl -fL --retry 3 --retry-delay 2 $progress -o "$2" "$1" || die "download failed: $1"
  if [ -n "${3:-}" ]; then
    echo "$3  $2" | sha256sum -c --status - || { rm -f "$2"; die "checksum mismatch for $1"; }
  fi
}

node_bin() {
  if [ -n "${NODE_BINARY:-}" ] && [ -x "$NODE_BINARY" ]; then echo "$NODE_BINARY"; return; fi
  if [ "${COSMOVISOR:-yes}" = yes ] && [ -x "$NODE_HOME/cosmovisor/current/bin/$DAEMON" ]; then
    echo "$NODE_HOME/cosmovisor/current/bin/$DAEMON"
  elif [ -x "$NODE_HOME/cosmovisor/genesis/bin/$DAEMON" ]; then
    echo "$NODE_HOME/cosmovisor/genesis/bin/$DAEMON"
  else
    echo "$NODE_HOME/bin/$DAEMON"
  fi
}
nd() { "$(node_bin)" "$@"; }
# bin_version <binary>: the version a chihuahuad binary reports (first line,
# whichever stream it is printed on); fails when the binary does not run
bin_version() {
  local v rc=0
  [ -x "$1" ] || return 1
  v=$("$1" version 2>&1) || rc=$?
  printf '%s\n' "${v%%$'\n'*}"; return $rc
}
# bin_ok: this user can run the node binary (not the case for a node of
# another user, or of a Docker image)
bin_ok() { [ -x "$(node_bin)" ]; }
# node_version: from the binary, or from the running node (/abci_info)
node_version() {
  local v
  if bin_ok && v=$(bin_version "$(node_bin)" 2>/dev/null); then echo "$v"; return; fi
  v=$(curl -fs --max-time 3 "$(local_rpc)/abci_info" 2>/dev/null | jq -r '.result.response.version // empty' 2>/dev/null || true)
  echo "${v#v}"
}
local_rpc() { echo "http://127.0.0.1:${RPC_PORT:-26657}"; }
node_flag() { echo "--node=tcp://127.0.0.1:${RPC_PORT:-26657}"; }
rpc_status() { curl -fs --max-time 5 "$(local_rpc)/status"; }
# local_rest: the node's own REST API, when app.toml has it on
local_rest() {
  local app=$NODE_HOME/config/app.toml addr
  awk '/^\[api\]/ { s = 1; next } /^\[/ { s = 0 } s && /^enable = true/ { found = 1 } END { exit !found }' "$app" 2>/dev/null || return 1
  addr=$(awk '/^\[api\]/ { s = 1; next } /^\[/ { s = 0 } s && /^address = / { gsub(/.*:\/\/|"/, ""); print; exit }' "$app" 2>/dev/null)
  [ -n "$addr" ] || return 1
  echo "http://${addr/0.0.0.0/127.0.0.1}"
}
# chain_get <path>: a REST query, from the node's API when it is on, else
# from the first public REST API that answers
chain_get() {
  local api out
  for api in $(local_rest 2>/dev/null || true) $REST_APIS; do
    if out=$(curl -fs --max-time 6 -H 'Accept: application/json' "$api$1" 2>/dev/null) && [ -n "$out" ]; then printf '%s' "$out"; return 0; fi
  done
  return 1
}
# nd_q <query...>: a chain query through the node binary, as JSON. The node
# directory is given explicitly so the CLI never creates a stray ~/.chihuahuad.
nd_q() { nd q "$@" -o json --home "$NODE_HOME" "$(node_flag)" 2>/dev/null; }
# chain_q <REST path> <CLI query...>: the same query through the binary when
# this user can run it, through REST when it cannot or when the binary
# query fails (a flag that changed between SDK versions, for instance). The
# two give the same JSON for the queries used here.
chain_q() {
  local path=$1 out; shift
  if bin_ok && out=$(nd_q "$@") && [ -n "$out" ] && jq -e . >/dev/null 2>&1 <<< "$out"; then printf '%s' "$out"
  else chain_get "$path"; fi
}
# bonded_validators: the bonded validator set as JSON ({"validators": [...]}).
# The pagination flags differ between SDK versions (--page-limit from 0.50,
# --limit before), so both are tried before REST.
bonded_validators() {
  local out
  if bin_ok; then
    for out in "$(nd_q staking validators --status BOND_STATUS_BONDED --page-limit 1000 || true)" \
               "$(nd_q staking validators --limit 1000 || true)"; do
      [ -n "$out" ] && jq -e '.validators' >/dev/null 2>&1 <<< "$out" && { printf '%s' "$out"; return 0; }
    done
  fi
  chain_get '/cosmos/staking/v1beta1/validators?status=BOND_STATUS_BONDED&pagination.limit=1000'
}
# the consensus key of a validator entry: {"@type", key} in proto JSON,
# {type, value} in the CLI output of SDK 0.50
JQ_CONS_KEY='(.consensus_pubkey.key // .consensus_pubkey.value)'
# upgrade_plan: "<name>\t<height>" of the upgrade scheduled on chain, or nothing
upgrade_plan() {
  chain_q /cosmos/upgrade/v1beta1/current_plan upgrade plan |
    jq -r '(.plan // .) | select(.name) | "\(.name)\t\(.height)"' 2>/dev/null || true
}
# voting_upgrades: one "<proposal id>\t<name>\t<height>\t<end of vote>" per
# software upgrade proposal still in voting (MsgSoftwareUpgrade, or a legacy
# SoftwareUpgradeProposal wrapped in MsgExecLegacyContent)
voting_upgrades() {
  chain_q '/cosmos/gov/v1/proposals?proposal_status=2&pagination.limit=100' gov proposals --proposal-status voting-period | jq -r '
    .proposals[]? | .id as $id | (.voting_end_time // "") as $end | .messages[]?
    | [., .value?, .content?, .value?.content?] | map(select(type == "object")) | .[]
    | select(((.type // .["@type"]) // "") | test("(MsgSoftwareUpgrade|SoftwareUpgradeProposal)$"))
    | (.plan // .value.plan) | select(.name)
    | "\($id)\t\(.name)\t\(.height)\t\($end[:16] | sub("T"; " "))"' 2>/dev/null || true
}
# upgrade_prepared <name>: the binary of that upgrade is in place for cosmovisor
upgrade_prepared() { [ -e "$NODE_HOME/cosmovisor/upgrades/$1/bin/$DAEMON" ]; }
# validator_pubkey: the consensus public key of this node, as the JSON the
# CLI takes; from the running node, or from the binary and the key file
validator_pubkey() {
  local k
  k=$(rpc_status 2>/dev/null | jq -c 'select(.result.validator_info.pub_key.value) |
    {"@type": "/cosmos.crypto.ed25519.PubKey", key: .result.validator_info.pub_key.value}' 2>/dev/null || true)
  [ -n "$k" ] && { echo "$k"; return 0; }
  bin_ok || return 1
  nd comet show-validator --home "$NODE_HOME" 2>/dev/null || nd tendermint show-validator --home "$NODE_HOME" 2>/dev/null
}
# cons_address_of <base64 ed25519 key>: the hex consensus address, the first
# 20 bytes of the sha256 of the key
cons_address_of() { printf '%s' "$1" | base64 -d 2>/dev/null | sha256sum | cut -c1-40 | tr a-f A-F; }

# bech32_encode <hrp> <hex>: the bech32 form of a hex address (BIP 173),
# e.g. the chihuahuavalcons1... address of a consensus key
bech32_encode() {
  local hrp=$1 hex=$2 charset=qpzry9x8gf2tvdw0s3jn54khce6mua7l
  local -a data=() values=() gen=(0x3b6a57b2 0x26508e6d 0x1ea119fa 0x3d4233dd 0x2a1462b3)
  local i acc=0 bits=0 chk=1 top v out
  for ((i = 0; i < ${#hex}; i += 2)); do
    acc=$(( ((acc << 8) | 16#${hex:i:2}) & 0xffff )); bits=$((bits + 8))
    while [ "$bits" -ge 5 ]; do bits=$((bits - 5)); data+=( $(( (acc >> bits) & 31 )) ); done
  done
  [ "$bits" -gt 0 ] && data+=( $(( (acc << (5 - bits)) & 31 )) )
  for ((i = 0; i < ${#hrp}; i++)); do values+=( $(( $(printf '%d' "'${hrp:i:1}") >> 5 )) ); done
  values+=(0)
  for ((i = 0; i < ${#hrp}; i++)); do values+=( $(( $(printf '%d' "'${hrp:i:1}") & 31 )) ); done
  values+=("${data[@]}" 0 0 0 0 0 0)
  for v in "${values[@]}"; do
    top=$((chk >> 25)); chk=$(( ((chk & 0x1ffffff) << 5) ^ v ))
    for i in 0 1 2 3 4; do [ $(( (top >> i) & 1 )) = 1 ] && chk=$((chk ^ gen[i])); done
  done
  chk=$((chk ^ 1))
  out="${hrp}1"
  for v in "${data[@]}"; do out+=${charset:v:1}; done
  for ((i = 0; i < 6; i++)); do out+=${charset:$(( (chk >> (5 * (5 - i))) & 31 )):1}; done
  echo "$out"
}

# validator_info: "<missed blocks>\t<tombstoned>\t<jailed>\t<status>\t<operator>"
# for the validator signing with this node's consensus key; empty when the
# key belongs to no validator
validator_info() {
  local pk key sign val
  pk=$(validator_pubkey) || return 0
  key=$(jq -r '.key // empty' <<< "$pk" 2>/dev/null); [ -n "$key" ] || return 0
  val=$(bonded_validators | jq -r --arg k "$key" "
    .validators[]? | select($JQ_CONS_KEY == \$k) | \"\\(.jailed // false)\\t\\(.status)\\t\\(.operator_address)\"" 2>/dev/null || true)
  # not bonded (jailed, or out of the active set): look through the whole set
  [ -n "$val" ] || val=$(chain_get '/cosmos/staking/v1beta1/validators?pagination.limit=1000' | jq -r --arg k "$key" "
    .validators[]? | select($JQ_CONS_KEY == \$k) | \"\\(.jailed // false)\\t\\(.status)\\t\\(.operator_address)\"" 2>/dev/null || true)
  [ -n "$val" ] || return 0
  sign=$(chain_q "/cosmos/slashing/v1beta1/signing_infos/$(bech32_encode chihuahuavalcons "$(cons_address_of "$key" | tr A-F a-f)")" \
      slashing signing-info "$pk" | jq -r '(.val_signing_info // .) |
    "\(.missed_blocks_counter // 0)\t\(.tombstoned // false)"' 2>/dev/null || true)
  printf '%s\t%s\n' "${sign:-$'0\tfalse'}" "$val"
}

# --- consensus: who has voted on the current block, and how much voting
# power is still missing for the 2/3 that commit it. The data comes from
# /consensus_state (CometBFT RPC): the "bit arrays" of the prevotes and the
# precommits of the current round, one bit per validator of the set, in the
# order /validators lists them. Useful at a chain upgrade, when the chain
# waits for enough validators to come back on the new binary.

# the consensus addresses and monikers of the bonded validators, cached on
# disk while the node is up so that they are there when it is halted
VALIDATORS_FILE=${CONF_FILE%.env}.validators
refresh_validator_names() {
  local tmp key moniker addr
  tmp=$(mktemp)
  while IFS=$'\t' read -r key moniker; do
    [ -n "$key" ] || continue
    addr=$(cons_address_of "$key")
    # printable ASCII only: emoji and wide characters would break the layout
    moniker=$(printf '%s' "$moniker" | tr -cd '\40-\176' | tr -s ' ' | sed 's/^ *//; s/ *$//')
    printf '%s\t%s\n' "$addr" "${moniker:-?}" >> "$tmp"
  done < <(bonded_validators |
    jq -r ".validators[]? | select(.status == \"BOND_STATUS_BONDED\") | \"\\($JQ_CONS_KEY)\\t\\(.description.moniker)\"" 2>/dev/null || true)
  if [ -s "$tmp" ]; then mv -f "$tmp" "$VALIDATORS_FILE"; else rm -f "$tmp"; fi
}
declare -A VNAME
load_validator_names() {
  local a m
  VNAME=()
  [ -f "$VALIDATORS_FILE" ] || return 0
  while IFS=$'\t' read -r a m; do [ -n "$a" ] && VNAME[$a]=$m; done < "$VALIDATORS_FILE" || true
}

# bits_fraction "<bit array>": "<voted VP>\t<total VP>" from a string like
# "BA{22:xx__x} 123/456 = 0.27"
bits_fraction() {
  local f; f=$(sed -nE 's/.*\} ([0-9]+)\/([0-9]+) = .*/\1\t\2/p' <<< "$1")
  printf '%s\n' "${f:-$'0\t0'}"
}

# consensus_info: one "<key>\t<value>" per line: src, hrs (height/round/step),
# start (of the round), prevotes and precommits ("<voted>\t<total>"), and one
# nopv / nopc line ("<address>\t<voting power>") per validator that has not
# voted yet. From this node when it answers, else from a public RPC.
consensus_info() {
  local rpc cs hrs h r pv pc vs page total bits i addrs=() vps=()
  for rpc in "$(local_rpc)" ${STATESYNC_RPCS//,/ } $PEER_RPCS; do
    rpc=${rpc%:443}
    if cs=$(curl -fs --max-time 4 "$rpc/consensus_state" 2>/dev/null) && [ -n "$cs" ]; then break; fi
    cs=''
  done
  [ -n "$cs" ] || return 1
  hrs=$(jq -r '.result.round_state."height/round/step" // empty' <<< "$cs" 2>/dev/null)
  [ -n "$hrs" ] || return 1
  h=${hrs%%/*}; r=${hrs#*/}; r=${r%%/*}
  printf 'src\t%s\n' "$([ "$rpc" = "$(local_rpc)" ] && echo "this node" || echo "${rpc#*://}")"
  printf 'hrs\t%s\n' "$hrs"
  printf 'start\t%s\n' "$(jq -r '.result.round_state.start_time // empty' <<< "$cs")"
  pv=$(jq -r --argjson r "$r" '[.result.round_state.height_vote_set[]? | select(.round == $r)] | last | .prevotes_bit_array // empty' <<< "$cs")
  pc=$(jq -r --argjson r "$r" '[.result.round_state.height_vote_set[]? | select(.round == $r)] | last | .precommits_bit_array // empty' <<< "$cs")
  printf 'prevotes\t%s\n' "$(bits_fraction "$pv")"
  printf 'precommits\t%s\n' "$(bits_fraction "$pc")"
  page=1
  while vs=$(curl -fs --max-time 4 "$rpc/validators?height=$h&page=$page&per_page=100" 2>/dev/null); do
    while IFS=$'\t' read -r i total; do [ -n "$i" ] && { addrs+=("$i"); vps+=("$total"); }; done < <(
      jq -r '.result.validators[]? | "\(.address)\t\(.voting_power)"' <<< "$vs" 2>/dev/null)
    total=$(jq -r '.result.total // 0 | tonumber' <<< "$vs" 2>/dev/null || echo 0)
    [ "${#addrs[@]}" -lt "$total" ] && [ "$page" -lt 20 ] || break
    page=$((page + 1))
  done
  bits=${pv#*\{}; bits=${bits#*:}; bits=${bits%%\}*}
  for ((i = 0; i < ${#bits}; i++)); do [ "${bits:i:1}" = _ ] && printf 'nopv\t%s\t%s\n' "${addrs[i]:-?}" "${vps[i]:-0}"; done
  bits=${pc#*\{}; bits=${bits#*:}; bits=${bits%%\}*}
  for ((i = 0; i < ${#bits}; i++)); do [ "${bits:i:1}" = _ ] && printf 'nopc\t%s\t%s\n' "${addrs[i]:-?}" "${vps[i]:-0}"; done
  return 0
}

# parse_consensus "<consensus_info output>": into the CONS_* variables
parse_consensus() {
  local k v
  CONS_SRC='' CONS_HRS='' CONS_START='' CONS_PV=$'0\t0' CONS_PC=$'0\t0' CONS_NOPV=() CONS_NOPC=()
  while IFS=$'\t' read -r k v; do
    case $k in
      src) CONS_SRC=$v ;; hrs) CONS_HRS=$v ;; start) CONS_START=$v ;;
      prevotes) CONS_PV=$v ;; precommits) CONS_PC=$v ;;
      nopv) CONS_NOPV+=("$v") ;; nopc) CONS_NOPC+=("$v") ;;
    esac
  done <<< "$1"
}

# pct1 <part> <total>: percentage with one decimal
pct1() { is_uint "${1:-}" && is_uint "${2:-}" && [ "$2" -gt 0 ] || { echo "0.0"; return; }; local p=$(( $1 * 1000 / $2 )); echo "$((p / 10)).$((p % 10))"; }

# vote_bar <width> <voted> <total>: a bar of the voting power that has
# voted, with the 2/3 mark
vote_bar() {
  local w=$1 f=0 mark out='' i c
  [ "${3:-0}" -gt 0 ] && f=$(( w * $2 / $3 ))
  mark=$(( (w * 2 + 2) / 3 ))
  for ((i = 0; i < w; i++)); do
    if [ "$i" = "$mark" ]; then c="${YEL}┃${R}"
    elif [ "$i" -lt "$f" ]; then c="${GRN}█${R}"
    else c="${D}░${R}"; fi
    out+=$c
  done
  printf '%s' "$out"
}

# consensus_lines <width> <max lines>: the consensus view, into the array
# CONS_LINES, from the CONS_* variables (see parse_consensus)
consensus_lines() {
  local w=$1 max=$2 pv_v pv_t pc_v pc_t need missing age h r s bw n i a vp label
  CONS_LINES=()
  if [ -z "$CONS_HRS" ]; then
    CONS_LINES+=("" "  ${YEL}no consensus data: neither this node nor the public RPCs answer${R}")
    return
  fi
  h=${CONS_HRS%%/*}; r=${CONS_HRS#*/}; s=${r#*/}; r=${r%%/*}
  IFS=$'\t' read -r pv_v pv_t <<< "$CONS_PV"
  IFS=$'\t' read -r pc_v pc_t <<< "$CONS_PC"
  is_uint "$pv_v" && is_uint "$pv_t" || pv_v=0 pv_t=0
  is_uint "$pc_v" && is_uint "$pc_t" || pc_v=0 pc_t=0
  age=''
  if [ -n "$CONS_START" ]; then
    age=$(( $(date +%s) - $(date -d "$CONS_START" +%s 2>/dev/null || date +%s) ))
    [ "$age" -ge 0 ] || age=0
  fi
  case $s in
    1) label="new height" ;; 2) label=propose ;; 3) label=prevote ;; 4) label="prevote wait" ;;
    5) label=precommit ;; 6) label="precommit wait" ;; 7) label=commit ;; *) label="step $s" ;;
  esac
  CONS_LINES+=("" "  ${D}block${R}       ${B}$h${R}   ${D}round${R} $r   ${D}step${R} $label${age:+   ${D}for $(fmt_duration "$age")${R}}")
  if [ -n "${T_PLAN_HEIGHT:-}" ] && [ "$h" = "$T_PLAN_HEIGHT" ]; then
    CONS_LINES+=("  ${YEL}upgrade height: the chain resumes when more than 2/3 of the voting power runs the new binary${R}")
  fi
  bw=$((w - 40)); [ "$bw" -gt 40 ] && bw=40; [ "$bw" -lt 10 ] && bw=10
  CONS_LINES+=("" "  ${D}prevotes${R}    $(vote_bar "$bw" "$pv_v" "$pv_t") $(printf '%5s' "$(pct1 "$pv_v" "$pv_t")")%"
    "  ${D}precommits${R}  $(vote_bar "$bw" "$pc_v" "$pc_t") $(printf '%5s' "$(pct1 "$pc_v" "$pc_t")")%  ${D}needed > 66.7%${R} ${YEL}┃${R}")
  need=$(( pc_t * 2 / 3 + 1 ))
  if [ "$pc_t" -gt 0 ] && [ "$pc_v" -lt "$need" ]; then
    missing=$((need - pc_v))
    CONS_LINES+=("  ${D}missing${R}     $(pct1 "$missing" "$pc_t")% of the voting power still has to precommit  ${D}(${#CONS_NOPC[@]} validators have not)${R}")
  elif [ "$pc_t" -gt 0 ]; then
    CONS_LINES+=("  ${GRN}enough voting power: the block is being committed${R}")
  fi
  CONS_LINES+=("  ${D}source      $CONS_SRC${R}")
  if [ ${#CONS_NOPC[@]} -gt 0 ]; then
    CONS_LINES+=("" "  ${D}not voted yet, by voting power:${R}")
    n=$((max - ${#CONS_LINES[@]} - 1)); [ "$n" -lt 1 ] && n=1
    for ((i = 0; i < ${#CONS_NOPC[@]} && i < n; i++)); do
      a=${CONS_NOPC[i]}; vp=${a#*$'\t'}; a=${a%%$'\t'*}
      CONS_LINES+=("  $(printf '%5s' "$(pct1 "$vp" "$pc_t")")%  ${VNAME[$a]:-${D}${a:0:12}…${R}}")
    done
    if [ "$i" -lt ${#CONS_NOPC[@]} ]; then CONS_LINES+=("  ${D}and $(( ${#CONS_NOPC[@]} - i )) more${R}"); fi
  fi
}

# cmd_consensus: the consensus view on the terminal, refreshed every 2
# seconds (once when there is no terminal)
cmd_consensus() {
  load_conf
  local out stop='' name height
  IFS=$'\t' read -r name height <<< "$(upgrade_plan)"
  [ -n "${height:-}" ] && T_PLAN_HEIGHT=$height
  load_validator_names
  [ ${#VNAME[@]} -gt 0 ] || refresh_validator_names 2>/dev/null; load_validator_names
  trap 'stop=1' INT
  while :; do
    out=$(consensus_info 2>/dev/null || true)
    parse_consensus "$out"
    consensus_lines "$(tput cols 2>/dev/null || echo 80)" 40
    if [ -t 1 ]; then
      printf '\e[H\e[2J%s\n' "${B}${YEL}huahua-node${R} ${D}·${R} consensus${name:+  ${D}· upgrade $name at height $height${R}}"
      printf '%s\n' "${CONS_LINES[@]}"
      printf '\n  %s\n' "${D}refreshed every 2s · Ctrl-C to quit${R}"
    else
      printf '%s\n' "${CONS_LINES[@]}"; break
    fi
    sleep 2 || true
    [ -n "$stop" ] && break
  done
  trap - INT
  return 0
}

live_peers() {
  local rpc
  for rpc in $PEER_RPCS; do
    curl -fs --max-time 10 "$rpc/net_info" 2>/dev/null |
      jq -r '.result.peers[]? | "\(.node_info.id)@\(.remote_ip):\(.node_info.listen_addr | split(":") | last)"' 2>/dev/null || true
  done | grep -vE '@(10\.|127\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)' | sort -u | head -20 | paste -sd, - || true
}

save_conf() {
  local v
  {
    for v in INSTALL_TYPE NODE_ROLE MONIKER NODE_HOME SYNC COSMOVISOR AUTO_DOWNLOAD AUTO_UPGRADE P2P_PORT RPC_PORT API_PORT GRPC_PORT \
             KEYRING KEY_NAME COMPOSE_DIR SERVICE CONTAINER NODE_BINARY; do
      printf '%s=%q\n' "$v" "${!v:-}"
    done
  } > "$CONF_FILE"
}
load_conf() {
  [ -n "${CONF_LOADED:-}" ] && return
  if [ -f "$CONF_FILE" ]; then
    . "$CONF_FILE"
    MANAGED=1 CONF_LOADED=1
    : "${SERVICE:=chihuahuad}" "${CONTAINER:=chihuahuad}" "${AUTO_DOWNLOAD:=no}"
    return
  fi
  detect_running_node || detect_stopped_node || die "no Chihuahua node found: run huahua-node without arguments to set one up"
}

service_ctl() {
  case $INSTALL_TYPE in
    docker)
      case $1 in
        status) docker inspect -f '{{.State.Status}}' "$CONTAINER" 2>/dev/null | grep . || echo "not found" ;;
        start|restart)
          if [ -n "${COMPOSE_DIR:-}" ] && [ -f "$COMPOSE_DIR/docker-compose.yml" ]; then
            (cd "$COMPOSE_DIR" && if [ "$1" = restart ]; then docker compose restart; else docker compose up -d; fi)
          else docker "$1" "$CONTAINER" >/dev/null; fi ;;
        stop) docker stop -t 60 "$CONTAINER" >/dev/null ;;
      esac ;;
    manual)
      case $1 in
        status) if [ -n "${NODE_PID:-}" ] && kill -0 "$NODE_PID" 2>/dev/null; then echo running; else echo stopped; fi ;;
        stop) kill -TERM "$NODE_PID"; while kill -0 "$NODE_PID" 2>/dev/null; do sleep 1; done ;;
        *) warn "this node was started by hand: start it the same way, or add cosmovisor to turn it into a service"; return 1 ;;
      esac ;;
    *)
      case $1 in
        status) systemctl is-active "$SERVICE" 2>/dev/null || true ;;
        *) as_root systemctl "$1" "$SERVICE" ;;
      esac ;;
  esac
}

# detect_running_node: a chihuahua-1 node running as this user (other users'
# nodes are theirs to manage: run huahua-node as that user)
detect_running_node() {
  local pid args home user cg cid comm ppid st cfg p
  for pid in $({ pgrep -x -u "$(id -u)" cosmovisor; pgrep -x -u "$(id -u)" "$DAEMON"; } 2>/dev/null || true); do
    args=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null) || continue
    [[ " $args " == *" start "* ]] || continue
    comm=$(ps -o comm= -p "$pid" 2>/dev/null)
    ppid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
    [ "$comm" = "$DAEMON" ] && [ "$(ps -o comm= -p "$ppid" 2>/dev/null)" = cosmovisor ] && continue
    user=$(ps -o user= -p "$pid" 2>/dev/null)
    home=$(sed -nE 's/.*--home[= ]([^ ]+).*/\1/p' <<< "$args")
    [ -n "$home" ] || home=$(tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null | sed -n 's/^DAEMON_HOME=//p')
    [ -n "$home" ] || home=$(getent passwd "$user" | cut -d: -f6)/.chihuahuad
    cg=$(cat "/proc/$pid/cgroup" 2>/dev/null)
    cid=$(grep -oE '[0-9a-f]{64}' <<< "$cg" | head -1 || true)
    INSTALL_TYPE=manual SERVICE='' CONTAINER='' COMPOSE_DIR='' NODE_PID=$pid
    if [ -n "$cid" ] && have docker; then
      INSTALL_TYPE=docker
      CONTAINER=$(docker inspect -f '{{.Name}}' "$cid" 2>/dev/null | tr -d /)
      COMPOSE_DIR=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' "$cid" 2>/dev/null || true)
      home=$(docker inspect -f '{{json .Mounts}}' "$cid" 2>/dev/null | jq -r --arg h "$home" '
        [.[] | select(($h + "/") | startswith(.Destination + "/"))] | max_by(.Destination | length) |
        if . then .Source + ($h | ltrimstr(.Destination)) else $h end' 2>/dev/null || echo "$home")
    elif p=$(grep -oE 'system\.slice/[^/]+\.service' <<< "$cg" | head -1); then
      INSTALL_TYPE=native SERVICE=${p#system.slice/}; SERVICE=${SERVICE%.service}
    fi
    NODE_HOME=$home
    COSMOVISOR=no; [ "$comm" = cosmovisor ] && COSMOVISOR=yes
    NODE_BINARY=''
    if [ "$COSMOVISOR" = no ] && [ "$INSTALL_TYPE" != docker ]; then NODE_BINARY=$(readlink "/proc/$pid/exe" 2>/dev/null || true); fi
    cfg=$NODE_HOME/config/config.toml
    RPC_PORT=$(awk '/^\[rpc\]/ { s = 1 } s && /^laddr = / { gsub(/.*:|"/, ""); print; exit }' "$cfg" 2>/dev/null || true)
    P2P_PORT=$(awk '/^\[p2p\]/ { s = 1 } s && /^laddr = / { gsub(/.*:|"/, ""); print; exit }' "$cfg" 2>/dev/null || true)
    : "${RPC_PORT:=26657}" "${P2P_PORT:=26656}"
    st=$(rpc_status 2>/dev/null) || continue
    [ "$(jq -r .result.node_info.network <<< "$st")" = "$CHAIN_ID" ] || continue
    MONIKER=$(jq -r .result.node_info.moniker <<< "$st")
    NODE_ROLE=full; [ "$(jq -r .result.validator_info.voting_power <<< "$st")" != 0 ] && NODE_ROLE=validator
    NODE_USER=$user AUTO_DOWNLOAD=no KEYRING=file KEY_NAME=wallet MANAGED='' CONF_LOADED=1
    return 0
  done
  return 1
}

# detect_stopped_node: a node of this user in ~/.chihuahuad that is not
# running: its name, ports and service from the files
detect_stopped_node() {
  local home=$HOME/.chihuahuad cfg unit
  cfg=$home/config/config.toml
  [ -r "$cfg" ] || return 1
  # a node of another network is not ours; the chain id is at the top of the genesis
  if [ -f "$home/config/genesis.json" ] && head -c 65536 "$home/config/genesis.json" | grep -q '"chain_id"' &&
     ! head -c 65536 "$home/config/genesis.json" | grep -q "\"chain_id\": *\"$CHAIN_ID\""; then return 1; fi
  NODE_HOME=$home
  MONIKER=$(awk '/^moniker = / { gsub(/^moniker = "|"$/, ""); print; exit }' "$cfg")
  RPC_PORT=$(awk '/^\[rpc\]/ { s = 1 } s && /^laddr = / { gsub(/.*:|"/, ""); print; exit }' "$cfg" 2>/dev/null || true)
  P2P_PORT=$(awk '/^\[p2p\]/ { s = 1 } s && /^laddr = / { gsub(/.*:|"/, ""); print; exit }' "$cfg" 2>/dev/null || true)
  : "${RPC_PORT:=26657}" "${P2P_PORT:=26656}" "${MONIKER:=?}"
  COSMOVISOR=no; [ -d "$home/cosmovisor" ] && COSMOVISOR=yes
  INSTALL_TYPE=manual SERVICE='' CONTAINER='' COMPOSE_DIR='' NODE_PID='' NODE_BINARY=''
  unit=$(grep -lE -- "(--home[= ]|DAEMON_HOME=)$home( |$)" /etc/systemd/system/*.service 2>/dev/null | head -1 || true)
  if [ -n "$unit" ]; then INSTALL_TYPE=native SERVICE=${unit##*/}; SERVICE=${SERVICE%.service}; fi
  NODE_ROLE=full; [ -f "$home/config/priv_validator_key.json" ] && [ -s "$home/data/priv_validator_state.json" ] &&
    [ "$(jq -r '.height // "0"' "$home/data/priv_validator_state.json" 2>/dev/null)" != 0 ] && NODE_ROLE=validator
  NODE_USER=$(id -un) AUTO_DOWNLOAD=no KEYRING=file KEY_NAME=wallet MANAGED='' CONF_LOADED=1
  return 0
}

find_node() {
  if [ -f "$CONF_FILE" ]; then
    load_conf
    [ -d "$NODE_HOME" ] && return 0
    warn "the node recorded in $CONF_FILE is gone ($NODE_HOME)"
    CONF_LOADED='' MANAGED=''
  fi
  detect_running_node || detect_stopped_node
}

node_panel() {
  local state st how
  state=$(service_ctl status 2>/dev/null || true)
  case $INSTALL_TYPE in
    docker) how="Docker container $CONTAINER" ;;
    manual) how="process $NODE_PID, started by hand"; [ -n "${NODE_PID:-}" ] || how="no service found (start it by hand, or add cosmovisor)" ;;
    *) how="systemd service $SERVICE" ;;
  esac
  say
  say "  ${B}${YEL}Chihuahua node found${R}${D}$([ -z "${MANAGED:-}" ] && echo " (not installed by huahua-node)")${R}"
  say "  name        $MONIKER ($NODE_ROLE)"
  say "  runs as     $how"
  say "  directory   $NODE_HOME"
  say "  cosmovisor  $([ "$COSMOVISOR" = yes ] && echo yes || echo "${YEL}no${R}")"
  if st=$(rpc_status 2>/dev/null); then
    say "  state       ${GRN}${state:-running}${R}, block $(jq -r .result.sync_info.latest_block_height <<< "$st"), $(
      [ "$(jq -r .result.sync_info.catching_up <<< "$st")" = false ] && echo "in sync" || echo "catching up")," \
      "$(curl -fs --max-time 3 "$(local_rpc)/net_info" | jq -r .result.n_peers 2>/dev/null) peers"
  else
    say "  state       ${YEL}${state:-stopped}${R}"
  fi
  say
}

manage_menu() {
  local running opts def st vp
  while :; do
    node_panel
    running='' vp=0
    if st=$(rpc_status 2>/dev/null); then running=1; vp=$(jq -r '.result.validator_info.voting_power // 0' <<< "$st"); fi
    opts=("status:Status" "watch:Sync progress" "logs:Logs (Ctrl-C to come back)")
    if [ -n "$running" ]; then opts+=("restart:Restart" "stop:Stop"); else opts+=("start:Start"); fi
    [ "$COSMOVISOR" = yes ] || opts+=("cosmovisor:Add cosmovisor (automatic binary switch at upgrades)")
    opts+=("upgrade:Prepare the next chain upgrade")
    if [ "$COSMOVISOR" = yes ]; then
      case $(auto_upgrade_state) in
        on) opts+=("auto-off:Turn automatic upgrades off") ;;
        off) opts+=("auto-on:Turn automatic upgrades on (hourly check)") ;;
      esac
    fi
    [ "$vp" != 0 ] || opts+=("validator:$([ "$NODE_ROLE" = validator ] && echo "Create the validator" || echo "Turn this node into a validator")")
    [ -n "${MANAGED:-}" ] && opts+=("uninstall:Uninstall")
    opts+=("setup:Set up another node" "exit:Exit")
    MENU_ACTION=${HUAHUA_ACTION:-}; HUAHUA_ACTION=''
    def='status'; [ -n "${HUAHUA_YES:-}" ] && def='exit'
    choose MENU_ACTION "What do you want to do?" "$def" "${opts[@]}"
    say
    case $MENU_ACTION in
      status) (cmd_status) || true ;;
      watch) watch_sync 86400 || true ;;
      logs) trap 'true' INT; show_logs || true; trap - INT; say ;;
      start|stop|restart) service_ctl "$MENU_ACTION" && ok "$MENU_ACTION: done" || warn "$MENU_ACTION failed" ;;
      cosmovisor) add_cosmovisor || true ;;
      upgrade) (cmd_upgrade) || true ;;
      auto-on) (auto_upgrade_on) || true ;;
      auto-off) (auto_upgrade_off) || true ;;
      validator) (cmd_validator) || true ;;
      uninstall) cmd_uninstall; exit 0 ;;
      setup) restore_presets; return 0 ;;
      exit) exit 0 ;;
    esac
    [ -n "${HUAHUA_YES:-}" ] && exit 0
    say; confirm "Back to the menu?" y || exit 0
  done
}

# journal <journalctl args>: read the system journal. Without the rights to
# read it (root, or the systemd-journal/adm groups) journalctl shows nothing
# and no error, so sudo is used in that case: without a password when it can
# (try_root), asking for it only when the terminal is there.
journal() {
  local ask=''; [ "${1:-}" = --ask ] && { ask=1; shift; }
  if [ "$(id -u)" = 0 ] || id -nG 2>/dev/null | tr ' ' '\n' | grep -qxE 'systemd-journal|adm'; then journalctl "$@"
  elif [ -n "$ask" ]; then as_root journalctl "$@"
  else try_root journalctl "$@"
  fi
}

show_logs() {
  case $INSTALL_TYPE in
    docker) docker logs -f --tail 100 "$CONTAINER" ;;
    manual) warn "a node started by hand logs where it was started" ; return 1 ;;
    *) journal --ask -fu "$SERVICE" -o cat -n 100 ;;
  esac
}

install_cosmovisor() {
  local tmp cv sha
  tmp=$(mktemp -d)
  cv="cosmovisor-$COSMOVISOR_VERSION-linux-$ARCH.tar.gz"
  download "https://github.com/cosmos/cosmos-sdk/releases/download/cosmovisor/$COSMOVISOR_VERSION/SHA256SUMS-cosmovisor-$COSMOVISOR_VERSION.txt" "$tmp/sums" >/dev/null
  sha=$(awk -v f="$cv" '$2 == f { print $1 }' "$tmp/sums")
  download "https://github.com/cosmos/cosmos-sdk/releases/download/cosmovisor/$COSMOVISOR_VERSION/$cv" "$tmp/$cv" "$sha"
  tar -xzf "$tmp/$cv" -C "$tmp" cosmovisor
  mkdir -p "$NODE_HOME/bin"
  install -m 0755 "$tmp/cosmovisor" "$NODE_HOME/bin/cosmovisor"
  rm -rf "$tmp"
}

cosmovisor_init() {
  local bin=$1 name
  rm -rf "${NODE_HOME:?}/cosmovisor"
  DAEMON_HOME=$NODE_HOME DAEMON_NAME=$DAEMON "$NODE_HOME/bin/cosmovisor" init "$bin" >/dev/null 2>&1 ||
    die "cosmovisor init failed"
  name=$(jq -r '.name // empty' "$NODE_HOME/data/upgrade-info.json" 2>/dev/null || true)
  if [ -n "$name" ]; then
    mkdir -p "$NODE_HOME/cosmovisor/upgrades/$name/bin"
    cp -p "$bin" "$NODE_HOME/cosmovisor/upgrades/$name/bin/$DAEMON"
    ln -sfn "upgrades/$name" "$NODE_HOME/cosmovisor/current"
  fi
}

write_unit() {
  local exec unit
  if [ "$COSMOVISOR" = yes ]; then exec="$NODE_HOME/bin/cosmovisor run start --home $NODE_HOME${1:+ $1}"
  else exec="${NODE_BINARY:-$NODE_HOME/bin/$DAEMON} start --home $NODE_HOME${1:+ $1}"; fi
  unit="[Unit]
Description=Chihuahua node ($MONIKER)
After=network-online.target
Wants=network-online.target

[Service]
User=${NODE_USER:-$(id -un)}
ExecStart=$exec
Restart=always
RestartSec=5
LimitNOFILE=65535
Environment=DAEMON_NAME=$DAEMON
Environment=DAEMON_HOME=$NODE_HOME
Environment=DAEMON_RESTART_AFTER_UPGRADE=true
Environment=DAEMON_SHUTDOWN_GRACE=30s
Environment=DAEMON_ALLOW_DOWNLOAD_BINARIES=$([ "${AUTO_DOWNLOAD:-no}" = yes ] && echo true || echo false)
Environment=UNSAFE_SKIP_BACKUP=true

[Install]
WantedBy=multi-user.target"
  printf '%s\n' "$unit" | as_root tee "/etc/systemd/system/$SERVICE.service" >/dev/null
  as_root systemctl daemon-reload
}

add_cosmovisor() {
  ARCH=$(arch)
  if [ "$INSTALL_TYPE" = docker ] && [ -z "${MANAGED:-}" ]; then
    warn "this container was not created by huahua-node: add cosmovisor to its image, or set up a new node"; return 1
  fi
  if [ "${NODE_USER:-$(id -un)}" != "$(id -un)" ]; then
    warn "the node runs as ${NODE_USER}: run huahua-node as that user"; return 1
  fi
  local bin extra='' args
  bin=$(node_bin)
  [ -x "$bin" ] || { warn "node binary not found ($bin)"; return 1; }
  if [ "$INSTALL_TYPE" = native ]; then
    args=$(systemctl show -p ExecStart --value "$SERVICE" 2>/dev/null | sed -nE 's/.*argv\[\]=([^;]*);.*/\1/p')
  elif [ "$INSTALL_TYPE" = manual ]; then
    args=$(tr '\0' ' ' < "/proc/$NODE_PID/cmdline" 2>/dev/null)
  fi
  if [ "$INSTALL_TYPE" = manual ]; then
    SERVICE=chihuahuad
    systemctl cat "$SERVICE" >/dev/null 2>&1 && SERVICE=chihuahuad-node
  fi
  extra=$(sed -E 's/.* start ?//; s/--home[= ][^ ]+//; s/  +/ /g; s/^ +| +$//g' <<< "${args:-} ")
  say "  cosmovisor $COSMOVISOR_VERSION will run chihuahuad $(bin_version "$bin" || true) from $NODE_HOME/cosmovisor"
  case $INSTALL_TYPE in
    native) say "  the service $SERVICE is rewritten (the current one is backed up) and restarted" ;;
    manual) say "  the node (process $NODE_PID) is stopped and started again as the systemd service $SERVICE" ;;
    docker) say "  the container is recreated" ;;
  esac
  [ "$NODE_ROLE" = validator ] && warn "the validator misses a few blocks during the restart"
  confirm "Proceed?" y || return 1
  if [ "$INSTALL_TYPE" != docker ]; then get_sudo || return 1; fi

  install_cosmovisor
  cosmovisor_init "$bin"
  COSMOVISOR=yes NODE_BINARY=''
  case $INSTALL_TYPE in
    native)
      as_root cp -p "/etc/systemd/system/$SERVICE.service" "/etc/systemd/system/$SERVICE.service.bak-$(date +%Y%m%d%H%M%S)" 2>/dev/null || true
      write_unit "$extra"
      as_root systemctl restart "$SERVICE" ;;
    manual)
      service_ctl stop
      INSTALL_TYPE=native
      write_unit "$extra"
      as_root systemctl enable -q --now "$SERVICE" ;;
    docker)
      write_compose
      (cd "$COMPOSE_DIR" && docker compose up -d --force-recreate >/dev/null 2>&1) ;;
  esac
  local i
  for i in $(seq 1 30); do rpc_status >/dev/null 2>&1 && break; sleep 2; done
  rpc_status >/dev/null 2>&1 || { warn "the node does not answer yet: look at the logs"; }
  [ -n "${MANAGED:-}" ] || { MANAGED=1; : "${COMPOSE_DIR:=}"; }
  save_conf
  ok "cosmovisor added: the node runs under cosmovisor $([ "$INSTALL_TYPE" = native ] && echo "as the service $SERVICE")"
  info "prepare each chain upgrade with \"huahua-node upgrade\""
}

install_deps() {
  local missing=() c pkgs
  for c in curl jq lz4 tar sha256sum awk sed ss ip pgrep; do have "$c" || missing+=("$c"); done
  [ ${#missing[@]} = 0 ] && { [ "${1:-}" = quiet ] || ok "tools: all present"; return; }
  pkgs=$(printf '%s\n' "${missing[@]}" | sed 's/^sha256sum$/coreutils/; s/^ss$/iproute2/; s/^ip$/iproute2/; s/^pgrep$/procps/; s/^awk$/gawk/' | sort -u | tr '\n' ' ')
  warn "missing tools: ${missing[*]}"
  confirm "Install them now ($pkgs)?" y || die "install $pkgs and run again"
  if have apt-get; then
    as_root apt-get update -qq >/dev/null && as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $pkgs >/dev/null
  elif have dnf; then as_root dnf install -y -q ${pkgs//iproute2/iproute}
  elif have yum; then as_root yum install -y -q ${pkgs//iproute2/iproute}
  elif have pacman; then as_root pacman -Sy --noconfirm ${pkgs//iproute2/iproute2}
  elif have apk; then as_root apk add --no-cache $pkgs
  elif have zypper; then as_root zypper -n install $pkgs
  else die "no known package manager: install $pkgs and run again"
  fi
  ok "tools installed"
}

preflight() {
  [ "$(uname -s)" = Linux ] || die "Linux only"
  ARCH=$(arch)
  if [ "$(id -u)" != 0 ] && ! have sudo; then
    warn "sudo is not installed: only the Docker mode is available"
  fi
  [ "$(id -u)" = 0 ] && warn "running as root: a dedicated user is safer for a node"
  install_deps

  local cpus ram_gb disk_gb
  cpus=$(nproc)
  ram_gb=$(awk '/MemTotal/ { printf "%d", $2 / 1024 / 1024 + 0.5 }' /proc/meminfo)
  disk_gb=$(df -Pk "$(dirname "${NODE_HOME:-$HOME/.chihuahuad}")" 2>/dev/null | awk 'NR == 2 { printf "%d", $4 / 1024 / 1024 }')
  say "  system: $(. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-Linux}"), $ARCH, $cpus CPU, ${ram_gb} GB RAM, ${disk_gb} GB free"
  [ "$cpus" -ge 4 ] || warn "4 CPU cores or more are recommended"
  [ "$ram_gb" -ge 8 ] || warn "8 GB of RAM or more is recommended"
  [ "$disk_gb" -ge 50 ] || warn "50 GB of free disk or more is recommended (much more for an archive node)"
}

detect_public_ip() {
  curl -fs --max-time 5 https://api.ipify.org 2>/dev/null || curl -fs --max-time 5 https://ifconfig.co 2>/dev/null || true
}

set_ports() {
  P2P_PORT=$((26656 + $1)) RPC_PORT=$((26657 + $1)) ABCI_PORT=$((26658 + $1))
  PROM_PORT=$((26660 + $1)) PPROF_PORT=$((6060 + $1)) API_PORT=$((1317 + $1)) GRPC_PORT=$((9090 + $1))
}
ports_free() {
  local p
  for p in $P2P_PORT $RPC_PORT $ABCI_PORT $PPROF_PORT $API_PORT $GRPC_PORT; do
    [[ " ${OWN_PORTS:-} " == *" $p "* ]] && continue
    port_busy "$p" && return 1
  done
  return 0
}

own_ports() {
  cat "$NODE_HOME/config/config.toml" "$NODE_HOME/config/app.toml" 2>/dev/null |
    grep -E '^(laddr|proxy_app|pprof_laddr|address) = ' | grep -oE ':[0-9]+"' | tr -d ':"' | sort -u | tr '\n' ' ' || true
}

settings() {
  step "Settings"
  choose SETUP_MODE "Setup mode" easy \
    "easy:Easy     - a few questions, recommended defaults" \
    "advanced:Advanced - choose every option" \
    "exit:Exit"
  [ "$SETUP_MODE" = exit ] && exit 0
  say
  choose NODE_ROLE "Node type" full \
    "full:Full node  - follows the chain, serves RPC/queries" \
    "validator:Validator  - signs blocks (needs HUAHUA to stake)"
  choose INSTALL_TYPE "Run the node with" native \
    "native:systemd service (native binary)" \
    "docker:Docker (docker compose)"
  if [ "$INSTALL_TYPE" = native ]; then
    have systemctl || { warn "systemd not found: using Docker"; INSTALL_TYPE=docker; }
  fi
  [ "$INSTALL_TYPE" = native ] && native_sudo
  if [ "$INSTALL_TYPE" = docker ]; then
    have docker && docker compose version >/dev/null 2>&1 ||
      die "Docker with the compose plugin is required: https://docs.docker.com/engine/install/"
    docker info >/dev/null 2>&1 ||
      die "$(id -un) cannot use Docker: add it to the docker group (sudo usermod -aG docker $(id -un)) and log in again"
  fi
  ask MONIKER "Node name (moniker):" "$(hostname -s)-huahua"

  local adv=; [ "$SETUP_MODE" = advanced ] && adv=1

  : "${NODE_HOME:=$HOME/.chihuahuad}" "${SYNC:=snapshot}" "${COSMOVISOR:=yes}" "${MIN_GAS_PRICE:=$DEFAULT_GAS_PRICE}"
  : "${PRUNING:=pruned}" "${MIN_RETAIN_BLOCKS:=0}" "${LISTEN_IP:=0.0.0.0}" "${RPC_PUBLIC:=no}" "${API:=no}" "${AUTO_DOWNLOAD:=no}"
  [ "$NODE_ROLE" = validator ] && : "${INDEXER:=null}"
  : "${INDEXER:=kv}"
  COMPOSE_DIR=${COMPOSE_DIR:-$HOME/chihuahua-node}
  SERVICE=${SERVICE:-chihuahuad} CONTAINER=${CONTAINER:-chihuahuad} NODE_BINARY='' 

  if [ -n "$adv" ]; then
    say; say "  ${B}Storage${R}"
    ask NODE_HOME_IN "Node directory:" "$NODE_HOME"; NODE_HOME=$NODE_HOME_IN
    choose PRUNING_IN "State pruning" "$PRUNING" \
      "pruned:Pruned     - keep the last 100 states (smallest disk, recommended)" \
      "default:Default    - SDK default, keep the last 362880 states" \
      "everything:Everything - keep only the last 2 states" \
      "nothing:Nothing    - keep every state from the sync point on (disk grows fastest)" \
      "custom:Custom"
    PRUNING=$PRUNING_IN
    if [ "$PRUNING" = custom ]; then
      ask KEEP_RECENT "pruning-keep-recent:" 100
      ask PRUNE_INTERVAL "pruning-interval:" 10
    fi
    ask MIN_RETAIN_BLOCKS_IN "Blocks to keep (min-retain-blocks, 0 = all):" "$MIN_RETAIN_BLOCKS"
    MIN_RETAIN_BLOCKS=$MIN_RETAIN_BLOCKS_IN
    choose INDEXER_IN "Transaction indexing" "$INDEXER" \
      "null:Off  - lighter, recommended for validators" \
      "kv:On   - needed to search transactions through this node's RPC"
    INDEXER=$INDEXER_IN

    say; say "  ${B}Sync${R}"
    choose SYNC_IN "How to get the chain state" "$SYNC" \
      "snapshot:Snapshot   - download from $SNAPSHOT_URL (fastest)" \
      "statesync:State sync - fetch the state from the network peers"
    SYNC=$SYNC_IN
    [ "$PRUNING" = nothing ] &&
      warn "with pruning \"nothing\" the node keeps every state from the sync point on, not the full history"

    say; say "  ${B}Network${R}"
    local ifs=("0.0.0.0:all interfaces") line
    while read -r line; do ifs+=("${line#* }:${line%% *} (${line#* })"); done < <(
      ip -o -4 addr show scope global 2>/dev/null | awk '{ split($4, a, "/"); print $2, a[1] }')
    choose LISTEN_IP_IN "P2P listen interface" "$LISTEN_IP" "${ifs[@]}"
    LISTEN_IP=$LISTEN_IP_IN
    ask PORT_OFFSET "Port offset (0 = standard ports 26656/26657, 1000 = 27656/27657, ...):" "${PORT_OFFSET:-auto}"
    choose RPC_PUBLIC_IN "RPC (port 26657 + offset) reachable from" "$RPC_PUBLIC" \
      "no:this machine only (recommended)" \
      "yes:the network ($LISTEN_IP)"
    RPC_PUBLIC=$RPC_PUBLIC_IN
    choose API_IN "REST API and gRPC (local only)" "$API" "no:Off" "yes:On"
    API=$API_IN
    ask MIN_GAS_PRICE_IN "Minimum gas price:" "$MIN_GAS_PRICE"; MIN_GAS_PRICE=$MIN_GAS_PRICE_IN

    say; say "  ${B}Upgrades${R}"
    choose COSMOVISOR_IN "Cosmovisor (switches binary automatically at chain upgrades)" "$COSMOVISOR" \
      "yes:Yes (recommended)" "no:No"
    COSMOVISOR=$COSMOVISOR_IN
    if [ "$COSMOVISOR" = yes ]; then
      choose AUTO_DOWNLOAD_IN "Let cosmovisor download upgrade binaries by itself" "$AUTO_DOWNLOAD" \
        "no:No - you prepare them with \"huahua-node upgrade\" (recommended)" \
        "yes:Yes - when the upgrade proposal lists them"
      AUTO_DOWNLOAD=$AUTO_DOWNLOAD_IN
    fi
  fi
  if [ "$COSMOVISOR" = yes ] && have systemctl; then
    : "${AUTO_UPGRADE:=yes}"
    if [ -n "$adv" ]; then
      choose AUTO_UPGRADE_IN "Automatic upgrades (an hourly check prepares the upgrade scheduled by governance)" "$AUTO_UPGRADE" \
        "yes:On  - the binary is downloaded, verified and placed in cosmovisor before the upgrade height (recommended)" \
        "no:Off - you prepare each upgrade with \"huahua-node upgrade\""
      AUTO_UPGRADE=$AUTO_UPGRADE_IN
    fi
  else
    AUTO_UPGRADE=no
  fi

  case $SYNC in snapshot|statesync) ;; *) die "invalid SYNC=$SYNC (valid: snapshot statesync)" ;; esac
  pick_free_names

  OWN_PORTS=$(own_ports)
  if [ "${PORT_OFFSET:-auto}" = auto ]; then
    local off
    for off in 0 1000 2000 3000 4000 5000 6000 7000 8000 9000; do
      set_ports "$off"
      ports_free && break
    done
    ports_free || die "no free ports found: set PORT_OFFSET"
    [ "$off" = 0 ] || warn "standard ports in use: using offset $off (P2P $P2P_PORT, RPC $RPC_PORT)"
  else
    [[ $PORT_OFFSET =~ ^[0-9]+$ ]] || die "invalid port offset: $PORT_OFFSET"
    set_ports "$PORT_OFFSET"
    ports_free || warn "some of the ports are already in use"
  fi

  PUBLIC_IP=${PUBLIC_IP:-$(detect_public_ip)}
  if [ -n "$PUBLIC_IP" ]; then
    if [ -n "$adv" ]; then ask EXTERNAL_IP "Public address announced to peers:" "$PUBLIC_IP"
    else EXTERNAL_IP=${EXTERNAL_IP:-$PUBLIC_IP}; say "  Public address announced to peers: ${D}$EXTERNAL_IP${R}"; fi
  else
    warn "public IP not detected: other nodes will not dial this node (outbound peers still work)"
  fi

  if [ "$INSTALL_TYPE" = docker ]; then COSMOVISOR=${COSMOVISOR:-yes}; fi
  [ "$NODE_ROLE" = validator ] && { KEYRING=${KEYRING:-file}; KEY_NAME=${KEY_NAME:-validator}; }
  : "${KEYRING:=file}" "${KEY_NAME:=wallet}"
}

# unit_home <service>: the --home of the node a systemd unit runs, if any
unit_home() {
  systemctl show -p ExecStart --value "$1" 2>/dev/null | sed -nE 's/.*--home[= ]([^ ;]+).*/\1/p' | head -1
}
# container_home <container>: the node directory a container mounts, if any
container_home() {
  docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$1" 2>/dev/null | sed -n 's/^DAEMON_HOME=//p' | head -1
}

# pick_free_names: when the service or container name is already taken by a
# node in another directory, number this one (chihuahuad-2, ...) so that the
# other node is left alone
pick_free_names() {
  local base n=2 h
  if [ "$INSTALL_TYPE" = native ] && have systemctl; then
    base=$SERVICE
    while h=$(unit_home "$SERVICE"); [ -n "$h" ] && [ "$h" != "$NODE_HOME" ]; do SERVICE=$base-$n; n=$((n + 1)); done
    [ "$SERVICE" = "$base" ] || warn "the service $base runs another node ($h): this one is the service $SERVICE"
  elif [ "$INSTALL_TYPE" = docker ]; then
    base=$CONTAINER
    while h=$(container_home "$CONTAINER"); [ -n "$h" ] && [ "$h" != "$NODE_HOME" ]; do CONTAINER=$base-$n; n=$((n + 1)); done
    if [ "$CONTAINER" != "$base" ]; then
      [ "$COMPOSE_DIR" = "$HOME/chihuahua-node" ] && COMPOSE_DIR=$HOME/chihuahua-node-$((n - 1))
      warn "the container $base runs another node ($h): this one is the container $CONTAINER ($COMPOSE_DIR)"
    fi
  fi
}

summary() {
  step "Summary"
  local pr=$PRUNING
  [ "$PRUNING" = pruned ] && pr="pruned (keep 100 states)"
  [ "$PRUNING" = custom ] && pr="custom (keep $KEEP_RECENT, interval $PRUNE_INTERVAL)"
  cat <<EOF
  node        $MONIKER, ${NODE_ROLE} on $CHAIN_ID
  runs with   $([ "$INSTALL_TYPE" = docker ] && echo "Docker ($COMPOSE_DIR)" || echo "systemd service $SERVICE")$([ "$COSMOVISOR" = yes ] && echo ", cosmovisor")
  directory   $NODE_HOME
  sync        $SYNC
  pruning     $pr, min-retain-blocks $MIN_RETAIN_BLOCKS
  indexing    $([ "$INDEXER" = kv ] && echo on || echo off)
  network     P2P $LISTEN_IP:$P2P_PORT$([ -n "${EXTERNAL_IP:-}" ] && echo " (announced as $EXTERNAL_IP:$P2P_PORT)"), RPC $([ "$RPC_PUBLIC" = yes ] && echo "$LISTEN_IP" || echo 127.0.0.1):$RPC_PORT$([ "$API" = yes ] && echo ", API :$API_PORT, gRPC :$GRPC_PORT")
  gas price   $MIN_GAS_PRICE
  upgrades    $([ "$AUTO_UPGRADE" = yes ] && echo "automatic (hourly check, turn off with: huahua-node auto-upgrade off)" || echo "prepared by hand (huahua-node upgrade)")
EOF
  say
  confirm "Proceed?" y || die "cancelled"
}

check_existing() {
  NEW_HOME=''
  [ -e "$NODE_HOME" ] || NEW_HOME=1
  if [ -f "$NODE_HOME/config/config.toml" ] || [ -d "$NODE_HOME/data/application.db" ]; then
    warn "$NODE_HOME already contains a node"
    [ -n "${HUAHUA_REPLACE:-}" ] || confirm "Replace it? Keys and node identity are kept, the chain data is deleted" n ||
      die "cancelled"
    # stop whatever runs this directory now, whichever way the new node will
    # run; a service or container that runs another directory is left alone
    local h
    if have systemctl && systemctl is-active -q "$SERVICE" 2>/dev/null; then
      h=$(unit_home "$SERVICE")
      if [ -z "$h" ] || [ "$h" = "$NODE_HOME" ]; then
        info "stopping the service $SERVICE"
        get_sudo && as_root systemctl stop "$SERVICE"
      fi
    fi
    if [ -f "$COMPOSE_DIR/docker-compose.yml" ]; then (cd "$COMPOSE_DIR" && docker compose down >/dev/null 2>&1) || true; fi
    if have docker && [ "$(container_home "$CONTAINER")" = "$NODE_HOME" ]; then docker rm -f "$CONTAINER" >/dev/null 2>&1 || true; fi
    backup_keys
    wipe_chain_data
    rm -f "$NODE_HOME/config/genesis.json" "$NODE_HOME/config/config.toml" \
      "$NODE_HOME/config/app.toml" "$NODE_HOME/config/addrbook.json"
  fi
}

backup_keys() {
  local dir f
  dir=$HOME/chihuahua-backup-$(date +%Y%m%d-%H%M%S)
  mkdir -p "$dir"; chmod 700 "$dir"
  for f in config/priv_validator_key.json config/node_key.json data/priv_validator_state.json; do
    [ -f "$NODE_HOME/$f" ] && cp -p "$NODE_HOME/$f" "$dir/"
  done
  for f in "$NODE_HOME"/keyring-*; do [ -d "$f" ] && cp -rp "$f" "$dir/"; done
  ok "keys backed up to $dir"
}

# latest_tag <owner/repo>: the tag of the latest release. The API first, then
# the redirect of the releases page: the API has a low rate limit for
# addresses shared by many users, the page does not.
latest_tag() {
  local v
  v=$(curl -fs --max-time 10 "https://api.github.com/repos/$1/releases/latest" 2>/dev/null | jq -r '.tag_name // empty' 2>/dev/null || true)
  [ -n "$v" ] || v=$(curl -fsI --max-time 10 "https://github.com/$1/releases/latest" 2>/dev/null |
    tr -d '\r' | sed -nE 's#^[Ll]ocation: .*/releases/tag/([^/?]+)$#\1#p' | tail -1 || true)
  echo "$v"
}

chain_version() {
  local v
  v=$(curl -fs --max-time 10 "$SNAPSHOT_URL/latest.json" | jq -r '.version // empty' 2>/dev/null || true)
  [ -n "$v" ] || v=$(latest_tag "$GITHUB_REPO")
  [ -n "$v" ] && [ "$v" != null ] || die "cannot determine the chihuahuad version to install"
  [[ $v =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "invalid chihuahuad version: $v"
  echo "$v"
}

fetch_release() {
  local tag=$1 dest=$2 tmp sha
  tmp=$(mktemp -d)
  download "https://github.com/$GITHUB_REPO/releases/download/$tag/chihuahuad_sha256.txt" "$tmp/sha" >/dev/null
  sha=$(awk -v f="chihuahuad_linux_$ARCH" '$2 == f { print $1 }' "$tmp/sha")
  [ -n "$sha" ] || die "no checksum for chihuahuad_linux_$ARCH in release $tag"
  download "https://github.com/$GITHUB_REPO/releases/download/$tag/chihuahuad_linux_$ARCH" "$tmp/bin" "$sha"
  install -m 0755 "$tmp/bin" "$dest"
  rm -rf "$tmp"
}

install_binaries() {
  step "Binaries"
  VERSION=$(chain_version)
  info "chihuahuad $VERSION ($ARCH)"
  mkdir -p "$NODE_HOME/bin"
  fetch_release "$VERSION" "$NODE_HOME/bin/$DAEMON.download"
  local v
  v=$(bin_version "$NODE_HOME/bin/$DAEMON.download") ||
    { rm -f "$NODE_HOME/bin/$DAEMON.download"; die "chihuahuad $VERSION does not run on this system: $v"; }
  mv "$NODE_HOME/bin/$DAEMON.download" "$NODE_HOME/bin/$DAEMON"
  ok "chihuahuad $v verified"

  if [ "$COSMOVISOR" = yes ]; then
    install_cosmovisor
    cosmovisor_init "$NODE_HOME/bin/$DAEMON"
    rm -f "$NODE_HOME/bin/$DAEMON"
    ok "cosmovisor $COSMOVISOR_VERSION"
  fi

  local target
  target=$([ "$COSMOVISOR" = yes ] && echo "$NODE_HOME/cosmovisor/current/bin/$DAEMON" || echo "$NODE_HOME/bin/$DAEMON")
  if try_root ln -sfn "$target" /usr/local/bin/$DAEMON 2>/dev/null; then
    ok "chihuahuad available in the PATH"
  else
    mkdir -p "$HOME/.local/bin" && ln -sfn "$target" "$HOME/.local/bin/$DAEMON"
    ok "chihuahuad linked in ~/.local/bin"
  fi
}

configure_node() {
  step "Node configuration"
  local cfg=$NODE_HOME/config/config.toml app=$NODE_HOME/config/app.toml client=$NODE_HOME/config/client.toml
  nd init "$MONIKER" --chain-id "$CHAIN_ID" --home "$NODE_HOME" >/dev/null 2>&1 || die "chihuahuad init failed"
  toml_set "$cfg" "" moniker "$(q "$MONIKER")"

  info "genesis"
  download "$GENESIS_URL" "$NODE_HOME/config/genesis.json" "$GENESIS_SHA256"
  ok "genesis verified"

  info "peers"
  local seeds peers
  seeds=$(curl -fs --max-time 10 "$REGISTRY_URL" | jq -r '[.peers.seeds[] | "\(.id)@\(.address)"] | join(",")' 2>/dev/null || true)
  peers=$(live_peers)
  [ -n "$peers$seeds" ] || warn "no peers found: the node will rely on the address book"
  ok "$(echo "$peers" | tr ',' '\n' | grep -c @ || true) live peers, $(echo "$seeds" | tr ',' '\n' | grep -c @ || true) seeds"
  toml_set "$cfg" p2p seeds "$(q "$seeds")"
  toml_set "$cfg" p2p persistent_peers "$(q "$peers")"

  local rpc_ip=127.0.0.1
  [ "$RPC_PUBLIC" = yes ] && rpc_ip=$LISTEN_IP
  toml_set "$cfg" "" proxy_app "$(q "tcp://127.0.0.1:$ABCI_PORT")"
  toml_set "$cfg" rpc laddr "$(q "tcp://$rpc_ip:$RPC_PORT")"
  toml_set "$cfg" rpc pprof_laddr "$(q "localhost:$PPROF_PORT")"
  toml_set "$cfg" p2p laddr "$(q "tcp://$LISTEN_IP:$P2P_PORT")"
  [ -n "${EXTERNAL_IP:-}" ] && toml_set "$cfg" p2p external_address "$(q "$EXTERNAL_IP:$P2P_PORT")"
  toml_set "$cfg" instrumentation prometheus_listen_addr "$(q ":$PROM_PORT")"
  toml_set "$cfg" tx_index indexer "$(q "$INDEXER")"

  toml_set "$app" api enable "$([ "$API" = yes ] && echo true || echo false)"
  toml_set "$app" api address "$(q "tcp://localhost:$API_PORT")"
  toml_set "$app" grpc enable "$([ "$API" = yes ] && echo true || echo false)"
  toml_set "$app" grpc address "$(q "localhost:$GRPC_PORT")"
  toml_set "$app" grpc-web enable false

  toml_set "$app" "" minimum-gas-prices "$(q "$MIN_GAS_PRICE")"
  case $PRUNING in
    pruned) toml_set "$app" "" pruning '"custom"'; toml_set "$app" "" pruning-keep-recent '"100"'; toml_set "$app" "" pruning-interval '"10"' ;;
    custom) toml_set "$app" "" pruning '"custom"'; toml_set "$app" "" pruning-keep-recent "$(q "$KEEP_RECENT")"; toml_set "$app" "" pruning-interval "$(q "$PRUNE_INTERVAL")" ;;
    *) toml_set "$app" "" pruning "$(q "$PRUNING")" ;;
  esac
  toml_set "$app" "" min-retain-blocks "$MIN_RETAIN_BLOCKS"

  toml_set "$client" "" chain-id "$(q "$CHAIN_ID")"
  toml_set "$client" "" keyring-backend "$(q "$KEYRING")"
  toml_set "$client" "" node "$(q "tcp://127.0.0.1:$RPC_PORT")"
  ok "config.toml, app.toml and client.toml written"
}

wipe_chain_data() {
  local state=$NODE_HOME/data/priv_validator_state.json keep=''
  # a linked data directory becomes a plain one, as tar does not extract through it
  if [ -L "$NODE_HOME/data" ]; then
    [ -f "$state" ] && keep=$(cat "$state")
    rm -f "$NODE_HOME/data"
    mkdir -p "$NODE_HOME/data"
    [ -z "$keep" ] || printf '%s\n' "$keep" > "$state"
  fi
  mkdir -p "$NODE_HOME/data"
  # the signing state stays in place, so an interrupted wipe cannot lose it
  find "${NODE_HOME:?}/data" -mindepth 1 -maxdepth 1 ! -name priv_validator_state.json -exec rm -rf {} +
  rm -rf "${NODE_HOME:?}/wasm"
  [ -s "$state" ] || echo '{"height":"0","round":0,"step":0}' > "$state"
}

# snapshot_foreign_member <archive>: the first member that is not a regular
# file or a directory under data/; nothing when the archive holds chain data only
snapshot_foreign_member() {
  lz4 -dc < "$1" | LC_ALL=C tar -tvf - --numeric-owner 2>/dev/null | LC_ALL=C awk '
    {
      t = substr($0, 1, 1); n = $0
      sub(/^[^ ]+ +[^ ]+ +[0-9,]+ +[^ ]+ +[^ ]+ /, "", n)
      good = (t == "-" || t == "d") && index("/" n "/", "/../") == 0 &&
        (n ~ /^(\.\/)?data\/./ || (t == "d" && n ~ /^(\.\/)?(data\/)?$/))
      if (!good && !found) { found = 1; bad = n }
    }
    END { if (found) print bad }'
}

restore_snapshot() {
  local meta file size sha tmp bad
  meta=$(curl -fs --max-time 15 "$SNAPSHOT_URL/latest.json") || die "snapshot index not reachable: $SNAPSHOT_URL/latest.json"
  file=$(jq -r .file <<< "$meta") sha=$(jq -r .sha256 <<< "$meta") size=$(jq -r '.size // 0' <<< "$meta")
  [[ $file =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "invalid file name in the snapshot index"
  [[ $sha =~ ^[0-9a-f]{64}$ ]] || die "invalid sha256 in the snapshot index"
  is_uint "$size" || size=0
  info "snapshot at height $(jq -r .height <<< "$meta") from $(jq -r .date <<< "$meta"), $((size / 1024 / 1024)) MiB"
  # the archive and its extracted data live side by side for a while: the
  # extracted state takes about twice the compressed size
  local free_mib need_mib
  free_mib=$(df -Pk "$NODE_HOME" 2>/dev/null | awk 'NR == 2 { printf "%d", $4 / 1024 }')
  need_mib=$((size * 3 / 1024 / 1024))
  if [ -n "$free_mib" ] && [ "$size" -gt 0 ] && [ "$free_mib" -lt "$need_mib" ]; then
    warn "only $((free_mib / 1024)) GB free on $NODE_HOME: the snapshot needs about $((need_mib / 1024)) GB to download and extract"
    confirm "Try anyway?" n || die "free some disk space and run again"
  fi
  tmp=$NODE_HOME/snapshot.tar.lz4
  download "$SNAPSHOT_URL/$file" "$tmp" "$sha"
  ok "snapshot matches its index"
  info "extracting"
  bad=$(snapshot_foreign_member "$tmp") || { rm -f "$tmp"; die "the snapshot archive cannot be read"; }
  [ -z "$bad" ] || { rm -f "$tmp"; die "unexpected member in the snapshot: $bad"; }
  # chain data only: no owners or modes from the archive, and neither the wasm
  # module cache (the node rebuilds it) nor a pending upgrade from the archive.
  # The validator signing state on this node is never replaced by the archive's.
  lz4 -dc < "$tmp" | tar -xf - -C "$NODE_HOME" --no-same-owner --no-same-permissions --no-overwrite-dir \
    --exclude=data/priv_validator_state.json --exclude=wasm/cache --exclude=data/upgrade-info.json
  rm -f "$tmp"
  [ -f "$NODE_HOME/data/priv_validator_state.json" ] ||
    echo '{"height":"0","round":0,"step":0}' > "$NODE_HOME/data/priv_validator_state.json"
  ok "chain state ready ($(du -sh "$NODE_HOME/data" | cut -f1))"
}

sync_state() {
  step "Chain state"
  case $SYNC in
    snapshot)
      restore_snapshot
      ;;
    statesync)
      local rpc latest trust_height trust_hash
      rpc=${STATESYNC_RPCS%%,*}; rpc=${rpc%:443}
      latest=$(curl -fs --max-time 10 "$rpc/block" | jq -r .result.block.header.height) || die "RPC not reachable: $rpc"
      is_uint "$latest" || die "invalid block height from $rpc"
      trust_height=$((latest - 2000))
      trust_hash=$(curl -fs --max-time 10 "$rpc/block?height=$trust_height" | jq -r .result.block_id.hash)
      local cfg=$NODE_HOME/config/config.toml
      toml_set "$cfg" statesync enable true
      toml_set "$cfg" statesync rpc_servers "$(q "$STATESYNC_RPCS")"
      toml_set "$cfg" statesync trust_height "$trust_height"
      toml_set "$cfg" statesync trust_hash "$(q "$trust_hash")"
      ok "state sync from height $trust_height: it runs at the first start (a few minutes)"
      ;;
  esac
}

write_compose() {
  local exec
  if [ "$COSMOVISOR" = yes ]; then exec="$NODE_HOME/bin/cosmovisor run start --home $NODE_HOME"
  else exec="$NODE_HOME/bin/$DAEMON start --home $NODE_HOME"; fi
  mkdir -p "$COMPOSE_DIR"
  cat > "$COMPOSE_DIR/docker-compose.yml" <<EOF
name: chihuahua-node${CONTAINER#chihuahuad}

services:
  chihuahuad:
    image: alpine:3.20
    container_name: $CONTAINER
    user: "$(id -u):$(id -g)"
    network_mode: host
    restart: unless-stopped
    stop_grace_period: 1m
    entrypoint: [$(printf '"%s", ' $exec | sed 's/, $//')]
    environment:
      - DAEMON_NAME=$DAEMON
      - DAEMON_HOME=$NODE_HOME
      - DAEMON_RESTART_AFTER_UPGRADE=true
      - DAEMON_SHUTDOWN_GRACE=30s
      - DAEMON_ALLOW_DOWNLOAD_BINARIES=$([ "${AUTO_DOWNLOAD:-no}" = yes ] && echo true || echo false)
      - UNSAFE_SKIP_BACKUP=true
      - HOME=/tmp
    volumes:
      - $NODE_HOME:$NODE_HOME
    ulimits:
      nofile: 65535
    logging:
      driver: json-file
      options:
        max-size: 50m
        max-file: "3"
EOF
}

install_service() {
  step "Service"
  save_conf
  if [ "$INSTALL_TYPE" = native ]; then
    write_unit
    as_root systemctl enable -q "$SERVICE"
    as_root systemctl restart "$SERVICE"
    ok "systemd service $SERVICE enabled and started"
  else
    write_compose
    (cd "$COMPOSE_DIR" && docker compose up -d --quiet-pull 2>&1 | grep -v -e '^ *$' | tail -2)
    ok "container $CONTAINER started ($COMPOSE_DIR/docker-compose.yml)"
  fi
}

firewall() {
  local ports=("$P2P_PORT") p
  [ "$RPC_PUBLIC" = yes ] && ports+=("$RPC_PORT")
  if have ufw && try_root ufw status 2>/dev/null | grep -q "Status: active"; then
    if confirm "ufw is active: open port(s) ${ports[*]}/tcp?" y; then
      for p in "${ports[@]}"; do as_root ufw allow "$p/tcp" comment "chihuahua" >/dev/null; done
      ok "ufw: ${ports[*]}/tcp open"
    fi
  elif have firewall-cmd && try_root firewall-cmd --state >/dev/null 2>&1; then
    if confirm "firewalld is active: open port(s) ${ports[*]}/tcp?" y; then
      for p in "${ports[@]}"; do as_root firewall-cmd -q --permanent --add-port="$p/tcp"; done
      as_root firewall-cmd -q --reload
      ok "firewalld: ${ports[*]}/tcp open"
    fi
  fi
}

check_node() {
  step "Checks"
  local i st
  info "waiting for the node to start"
  for i in $(seq 1 60); do st=$(rpc_status 2>/dev/null) && break; sleep 2; done
  [ -n "${st:-}" ] || { warn "the RPC does not answer yet: look at the logs with \"huahua-node logs\""; return; }
  ok "RPC answering on $(local_rpc)"

  if port_busy "$P2P_PORT"; then ok "P2P listening on port $P2P_PORT"; else warn "nothing listening on P2P port $P2P_PORT"; fi

  if [ -n "${EXTERNAL_IP:-}" ] && confirm "Check from the internet that port $P2P_PORT is open (asks ifconfig.co)?" y; then
    local r
    r=$(curl -fs --max-time 15 -H 'Accept: application/json' "https://ifconfig.co/port/$P2P_PORT" | jq -r .reachable 2>/dev/null || true)
    case $r in
      true) ok "port $P2P_PORT is reachable from the internet" ;;
      false) warn "port $P2P_PORT is NOT reachable from the internet: forward it on the router/firewall to get inbound peers (not required to sync)" ;;
      *) warn "port check not available right now" ;;
    esac
  fi

  local rc action why
  while :; do
    rc=0; watch_sync || rc=$?
    [ "$rc" = 0 ] && break
    case $rc in
      2) why="you stopped watching" ;;
      3) why="no progress for $(fmt_duration "${STALL_SECS:-300}")" ;;
      *) why="still syncing after $(fmt_duration 1800)" ;;
    esac
    warn "not in sync yet ($why): ${WATCH_PHASE:-}"
    action=''
    [ "$rc" = 3 ] && [ "$SYNC" = statesync ] && action=snapshot
    SYNC_ACTION=${HUAHUA_SYNC_ACTION:-}
    choose SYNC_ACTION "What now?" "${action:-wait}" \
      "wait:keep watching" \
      "background:finish the setup: the node keeps syncing in the background" \
      "snapshot:switch to the snapshot: restart from $SNAPSHOT_URL" \
      "abort:abort: remove the node and everything downloaded"
    case $SYNC_ACTION in
      wait) ;;
      background) info "the node keeps syncing: \"huahua-node watch\" follows the progress"; break ;;
      snapshot) switch_to_snapshot ;;
      abort) abort_install ;;
    esac
  done
  if [ "${WATCH_PEERS:-0}" = 0 ]; then
    warn "no peers yet. Common causes: outbound TCP blocked by a firewall, or another node already"
    warn "running behind the same public IP (peers refuse a second connection from the same address)"
  fi
}

switch_to_snapshot() {
  info "stopping the node"
  service_ctl stop >/dev/null 2>&1 || true
  wipe_chain_data
  toml_set "$NODE_HOME/config/config.toml" statesync enable false
  SYNC=snapshot
  restore_snapshot
  service_ctl start >/dev/null 2>&1 || die "the node did not restart"
  ok "node restarted from the snapshot"
  local i
  for i in $(seq 1 30); do rpc_status >/dev/null 2>&1 && break; sleep 2; done
}

abort_install() {
  info "removing the node"
  if [ "$INSTALL_TYPE" = docker ]; then
    (cd "$COMPOSE_DIR" && docker compose down >/dev/null 2>&1) || true
    rm -f "$COMPOSE_DIR/docker-compose.yml"; rmdir "$COMPOSE_DIR" 2>/dev/null || true
  else
    as_root systemctl disable --now "$SERVICE" >/dev/null 2>&1 || true
    as_root rm -f "/etc/systemd/system/$SERVICE.service"
    as_root systemctl daemon-reload
  fi
  if [ -L /usr/local/bin/$DAEMON ]; then try_root rm -f /usr/local/bin/$DAEMON || true; fi
  rm -f "$HOME/.local/bin/$DAEMON"
  if [ -n "${NEW_HOME:-}" ]; then
    rm -rf "${NODE_HOME:?}"
    ok "removed $NODE_HOME"
  else
    wipe_chain_data
    rm -rf "${NODE_HOME:?}/cosmovisor" "${NODE_HOME:?}/bin"
    ok "removed the chain data and binaries, kept the keys in $NODE_HOME/config"
  fi
  die "setup aborted"
}

node_log_tail() {
  case $INSTALL_TYPE in
    docker) docker logs --tail 300 "$CONTAINER" 2>&1 ;;
    manual) return 0 ;;
    *) journal -u "$SERVICE" -n 300 -o cat --no-pager 2>/dev/null ;;
  esac | sed 's/\x1b\[[0-9;]*m//g' || true
}

statesync_phase() {
  local log line
  log=$(node_log_tail | grep -E 'module=statesync|Snapshot restored|Verified ABCI app' | tail -1 || true)
  case $log in
    *"Snapshot restored"*|*"Verified ABCI app"*) echo "state restored, starting to sync blocks" ;;
    *"Applied snapshot chunk"*)
      line=$(sed -nE 's/.*chunk=([0-9]+).* total=([0-9]+).*/\1 \2/p' <<< "$log")
      echo "restoring the state: chunk $(( ${line% *} + 1 ))/${line#* }" ;;
    *"Fetching snapshot chunk"*) echo "downloading the state from the peers" ;;
    *"Discovering snapshots"*|*"Offering snapshot"*|*"Discovered new snapshot"*) echo "looking for a state snapshot among the peers" ;;
    *) echo "starting" ;;
  esac
}

network_height() {
  local rpc
  for rpc in ${STATESYNC_RPCS//,/ } $PEER_RPCS; do
    rpc=${rpc%:443}
    curl -fs --max-time 5 "$rpc/status" 2>/dev/null | jq -er '.result.sync_info.latest_block_height | tonumber' 2>/dev/null && return
  done
  echo 0
}

fmt_duration() {
  local s=$1
  if [ "$s" -ge 3600 ]; then printf '%dh%02dm' $((s / 3600)) $((s % 3600 / 60))
  else printf '%dm%02ds' $((s / 60)) $((s % 60)); fi
}

watch_sync() {
  local timeout=${1:-1800} start now el i=0 stop='' st
  local h=0 h_first=0 catching=true peers=0 net=0 net_at=0 line='starting' rate=0 h_prev=0 t_prev=0 eta
  local progress='' key progress_at stalled='' text cols
  local frames=('|' '/' '-' '\')
  if [ -t 1 ] && [[ $(locale charmap 2>/dev/null) == UTF-8 ]]; then frames=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏); fi
  start=$(date +%s) progress_at=$start
  info "syncing (Ctrl-C stops watching, the node keeps running)"
  trap 'stop=1' INT
  while [ -z "$stop" ]; do
    now=$(date +%s); el=$((now - start))
    if [ $((i % 4)) = 0 ]; then
      if st=$(rpc_status 2>/dev/null); then
        h=$(jq -r .result.sync_info.latest_block_height <<< "$st")
        is_uint "$h" || h=0
        catching=$(jq -r .result.sync_info.catching_up <<< "$st")
        peers=$(curl -fs --max-time 3 "$(local_rpc)/net_info" 2>/dev/null | jq -r .result.n_peers 2>/dev/null || echo "$peers")
      fi
      if [ $((now - net_at)) -ge 20 ]; then net=$(network_height || echo "$net"); net_at=$now; fi
      if [ "$h" = 0 ]; then
        line=$(statesync_phase)
      else
        if [ "$t_prev" = 0 ]; then h_prev=$h t_prev=$now
        elif [ $((now - t_prev)) -ge 10 ]; then
          rate=$(( (h - h_prev) * 10 / (now - t_prev) ))
          h_prev=$h t_prev=$now
        fi
        [ "$h_first" = 0 ] && h_first=$h
        line="block $h"
        if [ "$net" -gt 0 ] && [ "$net" -gt "$h" ]; then
          line+="/$net"
          [ "$net" -gt "$h_first" ] && line+=" $(( (h - h_first) * 100 / (net - h_first) ))%"
          line+=" · $((net - h)) behind"
          if [ "$rate" -gt 0 ]; then
            eta=$(( (net - h) * 10 / rate ))
            line+=" · $((rate / 10)).$((rate % 10)) blk/s · ~$(fmt_duration "$eta")"
          fi
        fi
      fi
    fi
    key=$h; [ "$h" = 0 ] && key="0|$line"
    if [ "$key" != "$progress" ]; then progress=$key progress_at=$now
    elif [ $((now - progress_at)) -ge "${STALL_SECS:-300}" ]; then stalled=1; break
    fi
    text="$(fmt_duration "$el")  $line  · peers $peers"
    cols=$(tput cols 2>/dev/null || echo 80)
    printf '\r\033[K  %s %s' "${YEL}${frames[i % ${#frames[@]}]}${R}" "${text:0:cols-5}"
    if [ "$catching" = false ] && [ "$h" != 0 ] && { [ "$net" = 0 ] || [ $((net - h)) -le 5 ]; }; then break; fi
    [ "$el" -ge "$timeout" ] && break
    sleep 0.5 || true
    i=$((i + 1))
  done
  trap - INT
  printf '\r\033[K'
  WATCH_PEERS=$peers WATCH_PHASE=$line
  if [ "$catching" = false ] && [ "$h" != 0 ]; then ok "in sync at block $h ($(fmt_duration "$el")), $peers peers"; return 0; fi
  [ -n "$stop" ] && return 2
  [ -n "$stalled" ] && return 3
  return 1
}

# install_script <file>: put a copy of this script in place as the huahua-node
# command, in /usr/local/bin or, without sudo, in ~/.local/bin
install_script() {
  try_root install -m 0755 "$1" /usr/local/bin/huahua-node 2>/dev/null ||
    { mkdir -p "$HOME/.local/bin" && install -m 0755 "$1" "$HOME/.local/bin/huahua-node"; }
}

# self_cmd: the path of the installed huahua-node command, wherever it was
# installed (it may be outside the PATH, in ~/.local/bin); empty if none
self_cmd() {
  local c
  for c in "$(command -v huahua-node 2>/dev/null || true)" /usr/local/bin/huahua-node "$HOME/.local/bin/huahua-node"; do
    [ -n "$c" ] && [ -x "$c" ] && { echo "$c"; return; }
  done
  return 1
}

self_install() {
  local src=$0 tmp=
  if [ ! -f "$src" ] && [ -n "$SELF_URL" ]; then
    tmp=$(mktemp); curl -fsSL "$SELF_URL" -o "$tmp" && src=$tmp
  fi
  [ -f "$src" ] && install_script "$src"
  [ -z "$tmp" ] || rm -f "$tmp"
}

script_version_of() { sed -n 's/^SCRIPT_VERSION=//p' "$1" 2>/dev/null | head -1; }
version_gt() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" = "$1" ]; }

# First launch (or an older copy installed): install the huahua-node command.
ensure_installed() {
  local cur ver
  cur=$(command -v huahua-node 2>/dev/null || true)
  ver=$([ -n "$cur" ] && script_version_of "$cur" || true)
  if [ -z "$cur" ] || { [ -n "$ver" ] && version_gt "$SCRIPT_VERSION" "$ver"; }; then
    if self_install 2>/dev/null && have huahua-node; then
      ok "installed as $(command -v huahua-node): run ${B}huahua-node${R} from now on"
    fi
  fi
}

# latest_release: the version of the latest Huahua Node Manager release, empty
# when GitHub can't be reached
latest_release() {
  local v
  v=$(curl -fsS --max-time 5 "$SELF_RELEASES_API" 2>/dev/null |
    grep -o '"tag_name": *"[^"]*"' | head -1 | sed 's/.*"v\{0,1\}\([^"]*\)"$/\1/' || true)
  # the API did not answer (rate limit): the redirect of the releases page
  if [ -z "$v" ] && [ -z "${HUAHUA_RELEASES_API:-}" ]; then
    v=$(curl -fsI --max-time 5 "https://github.com/$SELF_REPO/releases/latest" 2>/dev/null |
      tr -d '\r' | sed -nE 's#^[Ll]ocation: .*/releases/tag/v?([0-9][0-9.]*)$#\1#p' | tail -1 || true)
  fi
  echo "$v"
}

# self_update <version> [args]: download that release, check its sha256 and
# the version inside, install it and restart on it with the same arguments
self_update() {
  local v=$1 tmp base new
  shift
  tmp=$(mktemp -d)
  base=$SELF_RELEASES_URL/v$v
  if ! curl -fsSL --max-time 60 "$base/huahua-node.sh" -o "$tmp/huahua-node.sh" ||
    ! curl -fsSL --max-time 30 "$base/huahua-node.sh.sha256" -o "$tmp/huahua-node.sh.sha256"; then
    warn "could not download v$v, going on with v$SCRIPT_VERSION"; rm -rf "$tmp"; return 0
  fi
  if ! (cd "$tmp" && sha256sum -c --status huahua-node.sh.sha256) ||
    [ "$(script_version_of "$tmp/huahua-node.sh")" != "$v" ] || ! bash -n "$tmp/huahua-node.sh"; then
    warn "v$v failed the checksum or version check, going on with v$SCRIPT_VERSION"; rm -rf "$tmp"; return 0
  fi
  install_script "$tmp/huahua-node.sh"
  rm -rf "$tmp"
  new=$(command -v huahua-node 2>/dev/null || true)
  [ -n "$new" ] && [ "$(script_version_of "$new")" = "$v" ] || { warn "v$v downloaded but not installed"; return 0; }
  ok "updated to v$v"
  HUAHUA_NO_UPDATE=1 exec bash "$new" "$@"
}

# update_check [args]: at every start, offer the latest release when it is newer
update_check() {
  [ -z "${HUAHUA_NO_UPDATE:-}" ] || return 0
  local latest
  latest=$(latest_release)
  [ -n "$latest" ] && version_gt "$latest" "$SCRIPT_VERSION" || return 0
  info "Huahua Node Manager v$latest is available (this is v$SCRIPT_VERSION)"
  if [ -n "${HUAHUA_AUTO_UPDATE:-}" ] || { [ -t 1 ] && [ -z "${HUAHUA_YES:-}" ] && has_tty && confirm "Update now?" y; }; then
    self_update "$latest" "$@"
  else
    say "  update later with ${B}huahua-node update${R}"
  fi
}

cmd_update() {
  local latest
  latest=$(latest_release)
  [ -n "$latest" ] || die "could not reach GitHub to check the latest release"
  if version_gt "$latest" "$SCRIPT_VERSION"; then
    self_update "$latest" update
    die "the update to v$latest did not complete"
  fi
  ok "Huahua Node Manager v$SCRIPT_VERSION is the latest release"
  ensure_installed
}

finish() {
  save_conf
  self_install || true
  local cmd
  if have huahua-node; then cmd=huahua-node
  elif cmd=$(self_cmd); then :
  elif [ -f "$0" ]; then cmd="bash $0"
  else cmd="huahua-node"; fi
  say
  say "${B}${GRN}Your Chihuahua node is up. Woof woof!${R}"
  say
  say "  status          ${B}$cmd status${R}  (live progress: ${B}$cmd watch${R})"
  say "  logs            ${B}$cmd logs${R}"
  if [ "${AUTO_UPGRADE:-no}" = yes ]; then
    (auto_upgrade_on) || warn "automatic upgrades could not be turned on: try again with \"$cmd auto-upgrade on\""
    say "  upgrades        ${B}automatic${R}  (turn off: ${B}$cmd auto-upgrade off${R})"
  else
    say "  prepare upgrade ${B}$cmd upgrade${R}  (or automatically: ${B}$cmd auto-upgrade on${R})"
  fi
  [ "$NODE_ROLE" = validator ] && say "  create validator ${B}$cmd validator${R}"
  if [ "$NODE_HOME" = "$HOME/.chihuahuad" ]; then say "  CLI             ${B}chihuahuad status${R}  (already pointing to this node)"
  else say "  CLI             ${B}chihuahuad status --home $NODE_HOME${R}"; fi
  case $cmd in
    "$HOME"/.local/bin/*) info "add ~/.local/bin to the PATH to run it as \"huahua-node\": export PATH=\"\$HOME/.local/bin:\$PATH\"" ;;
  esac
  say
  if [ "$NODE_ROLE" = validator ]; then
    warn "back up $NODE_HOME/config/priv_validator_key.json somewhere safe and offline"
    if confirm "Run the validator setup now?" y; then cmd_validator; fi
  fi
}

cmd_install() {
  show_logo
  if find_node; then manage_menu; fi
  run_setup
}

run_setup() {
  STEP=0 STEPS=8
  step "System check"
  preflight
  settings
  summary
  check_existing
  install_binaries
  configure_node
  sync_state
  install_service
  firewall
  check_node
  finish
}

LOGO_GRID='
..........YYYYYY..........
.......YYYYYYYYYYYY.......
KKKK..YYYYYYYYYYYYYY..KKKK
KYYKKKYYYYYYYYYYYYYYKKKYYK
KYWYYKKYYOOOOOOOOYYKKYYWYK
KYWWWWKKKKKKKKKKKKKKWWWWYK
KYWWWWKKKKKKKKKKKKKKWWWWYK
KYWWWKKKKKKKKKKKKKKKKWWWYK
.KYWWKKKKKKKKKKKKKKKKWWYK.
.KKYWKKKKKKKKKKKKKKKKWYKK.
YYKKKKKKKKKKWWKKKKKKKKKKYY
YYKKKKKKKKKKWWKKKKKKKKKKYY
YYYKKKKYYYKKWWKKYYYKKKKYYY
YYYYKKYKKCYKWWKYKKCYKKYYYY
YYYYKKYKKKYKWWKYKKKYKKYYYY
OYYYKKYKKKYKWWKYKKKYKKYYYY
.OYYKKKYYYKWWWWKYYYKKKYYY.
.OYYYKKKKKWWWWWWKKKKKYYYY.
.OYYYYKKWWWKKKKWWWKKYYYYY.
..OYYYYKKWWWKKWWWKKYYYYY..
...OYYYKWWWWWWWWWWKYYYY...
...OYYYYYWWWWWWWWYYYYYY...
....OYYYYYYYPPYYYYYYYY....
......OYYYYYYYYYYYYY......
.......OOOOOOOOOOOO.......
..........OOOOOO..........
'

TUI_TABS=("Node" "Sync" "Logs" "Upgrade" "Validator" "Setup")

tui_init() {
  if [[ $(locale charmap 2>/dev/null) != UTF-8 ]]; then
    local l; l=$(locale -a 2>/dev/null | grep -iE '^(C|en_US)\.utf-?8$' | head -1)
    [ -n "$l" ] && export LC_ALL=$l
  fi
  shopt -s extglob
  local rows=() line top bot out x t b
  while IFS= read -r line; do [ -n "$line" ] && rows+=("$line"); done <<< "$LOGO_GRID"
  TUI_LOGO=()
  for ((y = 0; y < ${#rows[@]}; y += 2)); do
    top=${rows[y]} bot=${rows[y + 1]:-}
    out=''
    for ((x = 0; x < ${#top}; x++)); do
      t=${top:x:1} b=${bot:x:1}; b=${b:-.}
      if [ "$t" = . ] && [ "$b" = . ]; then out+=' '
      elif [ "$t" = . ]; then out+="$(logo_color "$b" fg)▄${R}"
      elif [ "$b" = . ]; then out+="$(logo_color "$t" fg)▀${R}"
      else out+="$(logo_color "$t" fg)$(logo_color "$b" bg)▀${R}"
      fi
    done
    TUI_LOGO+=("$out")
  done
  REV=$'\e[7m'
}

tui_enter() { printf '\e[?1049h\e[?25l\e[H\e[2J'; }
tui_leave() { printf '\e[?25h\e[?1049l'; }

fit() {
  local w=$1 s=$2 plain
  plain=${s//$'\e'\[*([0-9;])m/}
  if [ "${#plain}" -le "$w" ]; then
    printf '%s%*s' "$s" $((w - ${#plain})) ''
  else
    printf '%s…' "${plain:0:w-1}"
  fi
}

read_key() {
  local k rest
  IFS= read -rsn1 -t "${1:-1}" k || { KEY=''; return; }
  case $k in
    $'\e')
      # the rest of an escape sequence may lag behind over a slow link
      IFS= read -rsn2 -t 0.1 rest || true
      case $rest in
        '[A'|'OA') KEY=up ;; '[B'|'OB') KEY=down ;; '[C'|'OC') KEY=right ;; '[D'|'OD') KEY=left ;; '[Z') KEY=btab ;;
        '') KEY=esc ;;
        *) IFS= read -rsn5 -t 0.01 rest || true; KEY='' ;;
      esac ;;
    $'\t') KEY=tab ;;
    '') KEY=enter ;;
    *) KEY=$k ;;
  esac
}

# Slow lookups (the network height, the size of the data, chain queries) run
# in the background and leave their output in $T_TMP/<key>, picked up at the
# next frame: the interface never waits for a slow network or a cold disk.
declare -A T_BG T_BG_PID
tui_bg() {
  local key=$1; shift
  kill -0 "${T_BG_PID[$key]:-}" 2>/dev/null && return 0
  ( "$@" > "$T_TMP/$key.tmp" 2>/dev/null; mv -f "$T_TMP/$key.tmp" "$T_TMP/$key" ) &
  T_BG_PID[$key]=$!
}
tui_bg_collect() {
  local k
  for k in "${!T_BG_PID[@]}"; do
    [ -f "$T_TMP/$k" ] && { T_BG[$k]=$(<"$T_TMP/$k"); rm -f "$T_TMP/$k"; }
  done
}
tui_disk() { du -sh "$NODE_HOME/data" 2>/dev/null | cut -f1; }

tui_refresh() {
  local now; now=$(date +%s)
  if [ -z "${T_NODE:-}" ]; then return; fi
  tui_bg_collect
  if [ $((now - ${T_ST_AT:-0})) -ge 2 ]; then
    T_ST_AT=$now
    T_SVC=$(service_ctl status 2>/dev/null || true)
    if T_ST=$(rpc_status 2>/dev/null); then
      T_H=$(jq -r .result.sync_info.latest_block_height <<< "$T_ST")
      is_uint "$T_H" || T_H=0
      T_CATCH=$(jq -r .result.sync_info.catching_up <<< "$T_ST")
      if [ "$T_CATCH" != "${T_CATCH_PREV:-}" ]; then T_RATE='' T_RATE_AT='' T_BINT='' T_CATCH_PREV=$T_CATCH; fi
      T_BTIME=$(jq -r .result.sync_info.latest_block_time <<< "$T_ST")
      T_VP=$(jq -r .result.validator_info.voting_power <<< "$T_ST")
      T_PEERS=$(curl -fs --max-time 2 "$(local_rpc)/net_info" 2>/dev/null | jq -r .result.n_peers 2>/dev/null || echo "?")
      T_UP=1
      if [ "${T_H:-0}" != 0 ]; then
        [ "${T_HFIRST:-0}" = 0 ] && T_HFIRST=$T_H
        if [ -z "${T_RATE_AT:-}" ]; then T_RATE_AT=$now T_RATE_H=$T_H
        elif [ $((now - T_RATE_AT)) -ge 20 ]; then
          T_RATE=$(( (T_H - T_RATE_H) * 10 / (now - T_RATE_AT) ))
          T_BINT=''; [ "$T_H" -gt "$T_RATE_H" ] && T_BINT=$(( (now - T_RATE_AT) * 10 / (T_H - T_RATE_H) ))
          T_RATE_AT=$now T_RATE_H=$T_H
        fi
      fi
    else
      T_UP='' T_ST='' T_PEERS=0
    fi
  fi
  if [ $((now - ${T_NET_AT:-0})) -ge 20 ]; then T_NET_AT=$now; tui_bg net network_height; fi
  T_NET=${T_BG[net]:-0}; [[ $T_NET =~ ^[0-9]+$ ]] || T_NET=0
  if [ $((now - ${T_SLOW_AT:-0})) -ge 30 ]; then
    T_SLOW_AT=$now
    tui_bg disk tui_disk
    T_VER=$(node_version)
    if [ -n "$T_UP" ]; then
      tui_bg plan upgrade_plan
      tui_bg voting voting_upgrades
      if [ "${T_VP:-0}" != 0 ] || [ "$NODE_ROLE" = validator ]; then tui_bg val validator_info; else T_BG[val]=''; fi
    else
      # halted at an upgrade height, cosmovisor leaves the plan in upgrade-info.json
      T_BG[plan]=$(jq -r 'select(.name and .height) | "\(.name)\t\(.height)"' "$NODE_HOME/data/upgrade-info.json" 2>/dev/null || true)
      [ "${T_BG[plan]#*$'\t'}" -ge "${T_H:-0}" ] 2>/dev/null || T_BG[plan]=''
      T_BG[voting]='' T_BG[val]=''
    fi
    # the validator names for the consensus view, refreshed twice an hour
    if [ -n "$T_UP" ] && [ $((now - ${T_NAMES_AT:-0})) -ge 1800 ]; then T_NAMES_AT=$now; tui_bg names refresh_validator_names; fi
    T_AUTO=$(auto_upgrade_state)
    T_AUTO_TIMES=''
    [ "$T_AUTO" = on ] && T_AUTO_TIMES=$(auto_upgrade_times)
  fi
  T_DISK=${T_BG[disk]:-}
  T_PLAN_NAME=${T_BG[plan]%%$'\t'*} T_PLAN_HEIGHT=${T_BG[plan]#*$'\t'}
  T_PLAN=''; [ -n "${T_BG[plan]:-}" ] && T_PLAN="$T_PLAN_NAME at height $T_PLAN_HEIGHT"
  T_VOTING=${T_BG[voting]:-}
  IFS=$'\t' read -r T_V_MISSED T_V_TOMB T_V_JAILED T_V_STATUS T_V_OPER <<< "${T_BG[val]:-}"
  if [ "$T_TAB" = 3 ] && [ -n "${T_CONS:-}" ]; then
    if [ $((now - ${T_CONS_AT:-0})) -ge 2 ]; then T_CONS_AT=$now; tui_bg cons consensus_info; fi
    if [ "$(stat -c %Y "$VALIDATORS_FILE" 2>/dev/null || echo 0)" != "${T_NAMES_MTIME:-}" ]; then
      T_NAMES_MTIME=$(stat -c %Y "$VALIDATORS_FILE" 2>/dev/null || echo 0); load_validator_names
    fi
  fi
  if [ "$T_TAB" = 2 ] && [ $((now - ${T_LOG_AT:-0})) -ge 2 ]; then T_LOG_AT=$now; T_LOG=$(node_log_tail | tail -n 200); fi
  if [ "$T_TAB" = 1 ] && [ "${T_H:-0}" = 0 ] && [ -n "$T_UP" ] && [ $((now - ${T_PHASE_AT:-0})) -ge 2 ]; then
    T_PHASE_AT=$now; T_PHASE=$(statesync_phase)
  fi
}

# upgrade_eta: "in N blocks (~time)" for the scheduled upgrade, from the
# measured block interval when there is one
upgrade_eta() {
  local left
  [ -n "${T_PLAN_HEIGHT:-}" ] && [ "${T_H:-0}" -gt 0 ] || return 0
  is_uint "$T_PLAN_HEIGHT" || return 0
  left=$((T_PLAN_HEIGHT - T_H))
  [ "$left" -gt 0 ] || { echo "height reached"; return; }
  if [ "${T_BINT:-0}" -gt 0 ]; then echo "in $left blocks (~$(fmt_duration $((left * T_BINT / 10))))"
  else echo "in $left blocks"; fi
}

tui_header() {
  local how state sync
  H_LINES=("${B}${YEL}C H I H U A H U A${R}  ${B}node manager${R} ${D}v$SCRIPT_VERSION${R}" "")
  if [ -z "${T_NODE:-}" ]; then
    H_LINES+=("${D}no node on this machine yet${R}" "" "Open ${B}Setup${R} to create one: a synced node in a few minutes.")
    return
  fi
  case $INSTALL_TYPE in
    docker) how="Docker container $CONTAINER" ;;
    manual) how="process $NODE_PID, started by hand"; [ -n "${NODE_PID:-}" ] || how="no service found" ;;
    *) how="systemd service $SERVICE" ;;
  esac
  H_LINES+=("${B}$MONIKER${R}  ${D}·${R}  $([ "$NODE_ROLE" = validator ] && echo validator || echo "full node")  ${D}·${R}  $how")
  if [ -n "${T_UP:-}" ]; then
    sync="${GRN}in sync${R}"
    if [ "$T_CATCH" != false ]; then
      sync="${YEL}catching up${R}"
      [ "${T_NET:-0}" -gt "$T_H" ] && sync+=" ${D}($((T_NET - T_H)) behind)${R}"
    fi
    [ "$T_H" = 0 ] && sync="${YEL}state sync${R}"
    H_LINES+=("${GRN}●${R} running   block ${B}$T_H${R}   $sync   ${T_PEERS} peers")
  else
    H_LINES+=("${RED}●${R} ${T_SVC:-stopped}")
  fi
  H_LINES+=("${D}${T_VER:-} · cosmovisor $([ "$COSMOVISOR" = yes ] && echo on || echo off) · ${T_DISK:-?} · $NODE_HOME${R}")
  if [ -n "${T_PLAN:-}" ]; then
    if [ "$COSMOVISOR" != yes ]; then H_LINES+=("${YEL}upgrade ${T_PLAN}: switch the binary by hand at that height${R}")
    elif upgrade_prepared "$T_PLAN_NAME"; then H_LINES+=("${YEL}upgrade ${T_PLAN}${R} ${GRN}prepared${R} ${D}$(upgrade_eta)${R}")
    else H_LINES+=("${YEL}upgrade ${T_PLAN}${R} ${RED}not prepared${R}: open ${B}Upgrade${R} ${D}$(upgrade_eta)${R}"); fi
  fi
  if [ "${T_V_JAILED:-false}" = true ]; then H_LINES+=("${RED}validator jailed${R}: open ${B}Validator${R}"); fi
}

tui_actions() {
  ACTS=()
  if [ -z "${T_NODE:-}" ]; then
    [ "$T_TAB" = 5 ] && ACTS=("setup:Set up a new node" "quit:Exit")
    return
  fi
  case $T_TAB in
    0)
      if [ -n "${T_UP:-}" ]; then ACTS+=("restart:Restart the node" "stop:Stop the node")
      else ACTS+=("start:Start the node"); fi
      [ "$COSMOVISOR" = yes ] || ACTS+=("cosmovisor:Add cosmovisor (automatic binary switch at upgrades)")
      ACTS+=("status:Full status") ;;
    1) if [ "$SYNC" = statesync ] || [ -z "${T_UP:-}" ] || [ "${T_CATCH:-}" != false ]; then
         ACTS+=("snapshot:Restart from the latest snapshot (deletes the chain data)")
       fi ;;
    3) if [ -n "${T_CONS:-}" ]; then ACTS=("consback:Back to the upgrade view")
       else
         ACTS+=("consensus:Consensus: votes and voting power on the current block (live)")
         if [ -z "${T_PLAN:-}" ] && [ -n "${T_VOTING:-}" ]; then
           ACTS+=("upgrade:Prepare $(head -1 <<< "$T_VOTING" | cut -f2) in advance (proposal #$(head -1 <<< "$T_VOTING" | cut -f1) in voting)")
         else
           ACTS+=("upgrade:Prepare the scheduled upgrade")
         fi
         if [ "$COSMOVISOR" = yes ]; then
           case ${T_AUTO:-off} in
             on) ACTS+=("autooff:Turn automatic upgrades off") ;;
             off) ACTS+=("autoon:Turn automatic upgrades on (hourly check)") ;;
           esac
         fi
         [ "$COSMOVISOR" = yes ] || ACTS+=("cosmovisor:Add cosmovisor")
       fi ;;
    4) if [ -n "${T_V_OPER:-}" ]; then [ "${T_V_JAILED:-}" = true ] && ACTS+=("unjail:Unjail the validator")
       elif [ -n "${T_UP:-}" ] && [ "${T_VP:-0}" = 0 ]; then ACTS+=("validator:Create the validator (guided)"); fi ;;
    5) ACTS+=("setup:Set up another node")
       [ -n "${MANAGED:-}" ] && ACTS+=("uninstall:Uninstall this node")
       ACTS+=("quit:Exit") ;;
  esac
  [ "${T_SEL:-0}" -lt "${#ACTS[@]}" ] || T_SEL=0
}

progress_bar() {
  local w=$1 p=$2 f filled empty
  f=$((w * p / 100))
  printf -v filled '%*s' "$f" ''
  printf -v empty '%*s' $((w - f)) ''
  printf '%s%s%s%s%s' "$GRN" "${filled// /█}" "$D" "${empty// /░}" "$R"
}

tui_body() {
  local h=$1 w=$2 l i age
  BODY=()
  if [ -z "${T_NODE:-}" ]; then
    BODY+=("" "  No Chihuahua node was found on this machine." ""
      "  The setup downloads the official binary, starts from a recent snapshot"
      "  and runs the node as a systemd service or a Docker container, with cosmovisor.")
    return
  fi
  case $T_TAB in
    0)
      BODY+=("" "  ${D}name${R}        $MONIKER" "  ${D}type${R}        $([ "$NODE_ROLE" = validator ] && echo validator || echo "full node")"
        "  ${D}directory${R}   $NODE_HOME" "  ${D}version${R}     ${T_VER:-?}"
        "  ${D}cosmovisor${R}  $([ "$COSMOVISOR" = yes ] && echo "on ($(readlink "$NODE_HOME/cosmovisor/current" 2>/dev/null))" || echo off)"
        "  ${D}ports${R}       P2P ${P2P_PORT:-?} · RPC ${RPC_PORT:-?}" "  ${D}disk${R}        ${T_DISK:-?}") ;;
    1)
      BODY+=("")
      if [ -z "${T_UP:-}" ]; then BODY+=("  ${YEL}the node is not running${R}")
      elif [ "$T_H" = 0 ]; then
        BODY+=("  ${YEL}${SPIN}${R} state sync: ${T_PHASE:-starting}" "" "  ${D}the height stays at 0 until the state is restored (a few minutes)${R}")
      else
        local net=${T_NET:-0} pct=100 behind=0
        [ "$net" -gt "$T_H" ] && behind=$((net - T_H))
        [ "$net" -gt "${T_HFIRST:-0}" ] && [ "$behind" -gt 0 ] && pct=$(( (T_H - T_HFIRST) * 100 / (net - T_HFIRST) ))
        age=$(( $(date +%s) - $(date -d "$T_BTIME" +%s 2>/dev/null || date +%s) ))
        BODY+=("  $([ "$T_CATCH" = false ] && echo "${GRN}● in sync${R}" || echo "${YEL}${SPIN} catching up${R}")" ""
          "  ${D}block${R}        $T_H" "  ${D}network${R}      $([ "$net" -gt 0 ] && echo "$net  ($behind behind)" || echo "?  ${D}(no public RPC reachable)${R}")"
          "  $([ "$T_CATCH" = false ] && echo "${D}last block${R}   ${age}s ago" || echo "${D}processing${R}   blocks from $(fmt_duration "$age") ago")"
          "  ${D}speed${R}        $(if [ -z "${T_RATE:-}" ]; then echo "–  (measuring)"; elif [ "$T_CATCH" = false ] && [ "${T_BINT:-0}" -ge 10 ]; then echo "a block every $((T_BINT / 10)).$((T_BINT % 10))s"; else echo "$((T_RATE / 10)).$((T_RATE % 10)) blocks/s"; fi)"
          "  ${D}peers${R}        ${T_PEERS}")
        if [ "$behind" -gt 5 ]; then
          BODY+=("" "  $(progress_bar $((w - 12)) "$pct") $pct%")
          [ "${T_RATE:-0}" -gt 0 ] && BODY+=("  ${D}about $(fmt_duration $((behind * 10 / T_RATE))) left${R}")
        fi
      fi ;;
    2)
      if [ -z "${T_LOG:-}" ]; then
        case $INSTALL_TYPE in
          manual) BODY+=("" "  ${D}a node started by hand logs where it was started${R}") ;;
          docker) BODY+=("" "  ${D}no log lines yet (docker logs $CONTAINER)${R}") ;;
          *) BODY+=("" "  ${D}no log lines: reading the journal may need the systemd-journal group${R}"
               "  ${D}sudo usermod -aG systemd-journal $(id -un), then log in again${R}") ;;
        esac
      else
        while IFS= read -r l; do
          case $l in
            *ERR*|*error*|*panic*) BODY+=(" ${RED}${l}${R}") ;;
            *WRN*) BODY+=(" ${YEL}${l}${R}") ;;
            *) BODY+=(" ${D}${l%% *}${R} ${l#* }") ;;
          esac
        done < <(tail -n "$h" <<< "$T_LOG")
      fi ;;
    3)
      if [ -n "${T_CONS:-}" ]; then
        parse_consensus "${T_BG[cons]:-}"
        consensus_lines "$w" "$h"
        BODY+=("${CONS_LINES[@]}")
        return
      fi
      local prepared sched
      prepared=$(ls -1 "$NODE_HOME/cosmovisor/upgrades" 2>/dev/null | paste -sd' ' - || true)
      if [ -z "${T_PLAN:-}" ]; then sched=none
      elif [ "$COSMOVISOR" != yes ]; then sched="${YEL}$T_PLAN${R}  ${D}$(upgrade_eta)${R}"
      elif upgrade_prepared "$T_PLAN_NAME"; then sched="${YEL}$T_PLAN${R}  ${GRN}prepared${R}  ${D}$(upgrade_eta)${R}"
      else sched="${YEL}$T_PLAN${R}  ${RED}not prepared${R}  ${D}$(upgrade_eta)${R}"; fi
      BODY+=("" "  ${D}running${R}     ${T_VER:-?}" "  ${D}scheduled${R}   $sched")
      local id name height end
      while IFS=$'\t' read -r id name height end; do
        [ -n "$id" ] && BODY+=("  ${D}in voting${R}   ${YEL}$name at height $height${R}  ${D}(proposal #$id, voting ends $end UTC)${R}")
      done <<< "${T_VOTING:-}"
      [ "$COSMOVISOR" = yes ] && BODY+=("  ${D}prepared${R}    ${prepared:-none}  ${D}(cosmovisor/upgrades)${R}")
      if [ "$COSMOVISOR" = yes ]; then
        case ${T_AUTO:-off} in
          on) BODY+=("  ${D}automatic${R}   ${GRN}on${R}  ${D}${T_AUTO_TIMES:-}${R}") ;;
          off) BODY+=("  ${D}automatic${R}   off  ${D}(each upgrade is prepared by hand)${R}") ;;
          *) BODY+=("  ${D}automatic${R}   unavailable  ${D}(no systemd)${R}") ;;
        esac
      fi
      [ "$COSMOVISOR" = yes ] || BODY+=("" "  ${YEL}without cosmovisor the binary has to be switched by hand at the upgrade height${R}") ;;
    4)
      if [ -n "${T_V_OPER:-}" ]; then
        local vstate
        if [ "${T_V_JAILED:-}" = true ]; then vstate="${RED}jailed${R}  ${D}(unjail it once the cause is fixed)${R}"
        elif [ "${T_VP:-0}" != 0 ]; then vstate="${GRN}active, signing blocks${R}"
        else case ${T_V_STATUS:-} in
            *BONDED) vstate="${YEL}bonded, but this node has no voting power${R}  ${D}(is another node signing with this key?)${R}" ;;
            *) vstate="${YEL}not in the active set${R}  ${D}(not enough stake)${R}" ;;
          esac
        fi
        BODY+=("" "  ${D}validator${R}      $T_V_OPER" "  ${D}state${R}          $vstate"
          "  ${D}voting power${R}   ${T_VP:-0}"
          "  ${D}missed blocks${R}  ${T_V_MISSED:-0}  ${D}(in the current signing window)${R}")
        [ "${T_V_TOMB:-false}" = true ] && BODY+=("  ${RED}tombstoned: this consensus key can never validate again${R}")
      elif [ "${T_VP:-0}" != 0 ]; then
        BODY+=("" "  ${D}voting power${R}  $T_VP" "  ${D}status${R}        ${GRN}active validator${R}  ${D}(details not available: the staking query did not answer)${R}")
      else
        BODY+=("" "  ${D}voting power${R}  ${T_VP:-0}" "  ${D}status${R}        not a validator")
        [ -n "${T_UP:-}" ] || BODY+=("" "  ${YEL}the node is not running${R}")
        BODY+=("" "  ${D}the node must be in sync; the account needs HUAHUA for the self-delegation and fees${R}")
      fi ;;
    5)
      BODY+=("" "  ${D}commands without this interface:${R}"
        "  huahua-node status | watch | logs | upgrade | auto-upgrade | validator | uninstall | update") ;;
  esac
}

tui_draw() {
  local W H i line out='' logo_w=26 inner body_h head_h top
  W=$(tput cols 2>/dev/null || echo 80) H=$(tput lines 2>/dev/null || echo 24)
  if [ "$W" -lt 72 ] || [ "$H" -lt 22 ]; then
    printf '\e[H\e[2J  make the terminal at least 72x22 (now %sx%s) · q to quit' "$W" "$H"; return
  fi
  inner=$((W - 4))
  tui_header
  out+="${D}╭$(printf '%*s' $((W - 2)) '' | sed 's/ /─/g')╮${R}\e[K\n"
  if [ "$H" -ge 34 ] && [ "$W" -ge 90 ]; then
    head_h=${#TUI_LOGO[@]}
    top=$(( (head_h - ${#H_LINES[@]}) / 2 ))
    for ((i = 0; i < head_h; i++)); do
      line=''; [ "$i" -ge "$top" ] && line=${H_LINES[i - top]:-}
      out+="${D}│${R} ${TUI_LOGO[i]}   $(fit $((inner - logo_w - 3)) "$line") ${D}│${R}\e[K\n"
    done
  else
    head_h=${#H_LINES[@]}
    for ((i = 0; i < head_h; i++)); do out+="${D}│${R} $(fit "$inner" "${H_LINES[i]}") ${D}│${R}\e[K\n"; done
  fi
  out+="${D}╰$(printf '%*s' $((W - 2)) '' | sed 's/ /─/g')╯${R}\e[K\n"
  line=' '
  for i in "${!TUI_TABS[@]}"; do
    if [ "$i" = "$T_TAB" ]; then line+=" ${REV}${B}${YEL} $((i + 1)) ${TUI_TABS[i]} ${R} "
    else line+=" ${D}$((i + 1))${R} ${TUI_TABS[i]}  "; fi
  done
  out+="$(fit "$W" "$line")\e[K\n"
  out+="${D} $(printf '%*s' $((W - 2)) '' | sed 's/ /─/g')${R}\e[K\n"
  body_h=$((H - head_h - 2 - 2 - 1))
  tui_actions
  tui_body $((body_h - ${#ACTS[@]} - 1)) "$W"
  if [ ${#ACTS[@]} -gt 0 ]; then
    BODY+=("")
    for i in "${!ACTS[@]}"; do
      if [ "$i" = "$T_SEL" ]; then BODY+=("  ${YEL}❯ ${B}${ACTS[i]#*:}${R}")
      else BODY+=("    ${ACTS[i]#*:}"); fi
    done
  fi
  for ((i = 0; i < body_h; i++)); do out+="$(fit "$W" "${BODY[i]:-}")\e[K\n"; done
  out+="${D}$(fit "$W" " ←/→ tabs · ↑/↓ choose · enter run · r refresh · q quit${T_MSG:+   ·   $T_MSG}")${R}\e[K"
  printf '\e[H%b\e[J' "$out"
}

tui_run() {
  tui_leave
  printf '\e[H\e[2J%s\n\n' "${B}${YEL}huahua-node${R} ${D}·${R} ${ACT_LABEL:-$1}"
  # Ctrl-C stops the action (the subshell gets the default handler), not the dashboard
  trap ':' INT
  ( set -Eeuo pipefail; trap 'die "failed at line $LINENO: $BASH_COMMAND"' ERR; "$@" ) && T_MSG="done" || T_MSG="${YEL}not completed${R}"
  printf '\n%s' "${D}press enter to go back${R}"
  IFS= read -rs _ < /dev/tty || true
  trap 'exit 0' INT
  tui_enter
  tui_find
}

# the TUI has no visible cursor: an action that may ask for the sudo
# password runs on the normal screen
needs_sudo_prompt() { [ "$INSTALL_TYPE" = native ] && [ "$(id -u)" != 0 ] && ! sudo -n true 2>/dev/null; }

confirm_snapshot() {
  warn "this stops the node, deletes its chain data and restores the latest snapshot from $SNAPSHOT_URL"
  confirm "Continue?" n || die "cancelled"
  if [ "$INSTALL_TYPE" != docker ]; then get_sudo || return 1; fi
  switch_to_snapshot
}

tui_find() {
  restore_presets
  T_NODE='' T_ST_AT=0 T_NET_AT=0 T_SLOW_AT=0 T_HFIRST=0 T_RATE='' T_RATE_AT='' T_BINT='' T_UP=''
  if find_node >/dev/null 2>&1; then T_NODE=1; : "${SYNC:=snapshot}"; fi
}

tui_do() {
  case $1 in
    quit) exit 0 ;;
    start|stop|restart)
      if needs_sudo_prompt; then tui_run service_ctl "$1"
      else
        T_MSG="$1…"; tui_draw
        if service_ctl "$1" >/dev/null 2>&1; then T_MSG="$1: done"; else T_MSG="${RED}$1 failed${R}"; fi
      fi
      T_ST_AT=0 ;;
    cosmovisor) tui_run add_cosmovisor ;;
    status) tui_run cmd_status ;;
    snapshot) tui_run confirm_snapshot ;;
    upgrade) tui_run cmd_upgrade ;;
    consensus) T_CONS=1 T_CONS_AT=0 T_SEL=0; load_validator_names
      [ ${#VNAME[@]} -gt 0 ] || tui_bg names refresh_validator_names ;;
    consback) T_CONS='' T_SEL=0 ;;
    autoon) tui_run auto_upgrade_on; T_SLOW_AT=0 ;;
    autooff) tui_run auto_upgrade_off; T_SLOW_AT=0 ;;
    validator) tui_run cmd_validator ;;
    unjail) tui_run cmd_unjail; T_SLOW_AT=0 ;;
    uninstall) tui_run cmd_uninstall ;;
    setup) tui_run tui_setup ;;
  esac
}

tui_setup() { restore_presets; show_logo; run_setup; }

cmd_tui() {
  tui_init
  tui_find
  T_TAB=0 T_SEL=0 T_MSG='' SPIN='⠋'
  [ -n "$T_NODE" ] || T_TAB=5
  local frames=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏) f=0
  T_TMP=$(mktemp -d)
  trap 'tui_leave; rm -rf "$T_TMP"' EXIT
  trap 'exit 0' INT TERM
  trap - ERR
  set +eu
  tui_enter
  while :; do
    SPIN=${frames[f % 10]}; f=$((f + 1))
    tui_refresh
    tui_draw
    read_key 1
    [ -n "$KEY" ] && T_MSG=''
    case $KEY in
      right|tab|l) T_TAB=$(( (T_TAB + 1) % ${#TUI_TABS[@]} )); T_SEL=0 T_CONS='' ;;
      left|btab|h) T_TAB=$(( (T_TAB + ${#TUI_TABS[@]} - 1) % ${#TUI_TABS[@]} )); T_SEL=0 T_CONS='' ;;
      [1-6]) T_TAB=$((KEY - 1)); T_SEL=0 T_CONS='' ;;
      up|k) [ "$T_SEL" -gt 0 ] && T_SEL=$((T_SEL - 1)) ;;
      down|j) T_SEL=$((T_SEL + 1)); tui_actions; [ "$T_SEL" -lt "${#ACTS[@]}" ] || T_SEL=$((${#ACTS[@]} > 0 ? ${#ACTS[@]} - 1 : 0)) ;;
      enter) tui_actions; [ ${#ACTS[@]} -gt 0 ] && { ACT_LABEL=${ACTS[T_SEL]#*:}; tui_do "${ACTS[T_SEL]%%:*}"; } ;;
      r) T_ST_AT=0 T_NET_AT=0 T_SLOW_AT=0 ;;
      q|Q) exit 0 ;;
    esac
  done
}

cmd_status() {
  load_conf
  local st peers up=''
  say "${B}$MONIKER${R} ($NODE_ROLE, $INSTALL_TYPE): $(service_ctl status)"
  if st=$(rpc_status 2>/dev/null); then
    up=1
    peers=$(curl -fs --max-time 5 "$(local_rpc)/net_info" 2>/dev/null | jq -r '.result.n_peers // "?"' 2>/dev/null || echo "?")
    jq -r --arg peers "$peers" '.result as $r |
      "  height       \($r.sync_info.latest_block_height) (\($r.sync_info.latest_block_time[:19] | sub("T"; " ")) UTC)",
      "  in sync      \(if $r.sync_info.catching_up then "no, catching up" else "yes" end)",
      "  peers        \($peers)",
      "  voting power \($r.validator_info.voting_power)"' <<< "$st"
  fi
  say "  version      $(node_version)$(bin_ok && is_pie "$(readlink -f "$(node_bin)")" && echo " (position independent)")"
  local newer
  newer=$(node_update_available)
  [ -z "$newer" ] || say "  ${YEL}update       chihuahuad $newer is out${R}: it replaces the binary in place, install it with \"huahua-node node-update\""
  say "  disk         $(du -sh "$NODE_HOME/data" 2>/dev/null | cut -f1)"
  [ -n "$up" ] || die "the node RPC does not answer on $(local_rpc): is the node running? (huahua-node logs)"
  local id name height end
  IFS=$'\t' read -r name height <<< "$(upgrade_plan)"
  if [ -n "$name" ]; then
    if [ "$COSMOVISOR" != yes ]; then say "  ${YEL}upgrade      $name at height $height${R}: switch the binary by hand at that height"
    elif upgrade_prepared "$name"; then say "  ${YEL}upgrade      $name at height $height${R}: ${GRN}prepared${R}, cosmovisor switches at the height"
    else say "  ${YEL}upgrade      $name at height $height${R}: ${RED}not prepared${R}, run \"huahua-node upgrade\""; fi
  fi
  while IFS=$'\t' read -r id name height end; do
    [ -n "$id" ] && say "  ${D}in voting${R}    $name at height $height (proposal #$id, voting ends $end UTC): prepare it in advance with \"huahua-node upgrade\""
  done <<< "$(voting_upgrades)"
  case $(auto_upgrade_state) in
    on) say "  auto-upgrade on ($(auto_upgrade_times))" ;;
    off) [ "$COSMOVISOR" = yes ] && say "  auto-upgrade off (turn on: huahua-node auto-upgrade on)" ;;
  esac
  local missed tomb jailed status oper
  IFS=$'\t' read -r missed tomb jailed status oper <<< "$(validator_info)"
  if [ -n "${oper:-}" ]; then
    say "  validator    $oper"
    if [ "$jailed" = true ]; then say "  ${RED}jailed${R}       unjail with \"huahua-node unjail\" once the cause is fixed"
    else say "  missed       $missed blocks in the current signing window"; fi
    [ "$tomb" = true ] && say "  ${RED}tombstoned${R}   this consensus key can never validate again"
  fi
  return 0
}

cmd_watch() {
  load_conf
  watch_sync 86400
}

cmd_logs() {
  load_conf
  show_logs
}

release_for() {
  local tag
  tag=$(curl -fs --max-time 15 "https://api.github.com/repos/$GITHUB_REPO/releases?per_page=50" 2>/dev/null |
    jq -r --arg n "$1" '[.[] | select(.draft | not) | .tag_name | select(. == $n or startswith($n + "."))] | first // empty' 2>/dev/null || true)
  # the API did not answer (rate limit): upgrades are named after their
  # release tag, so look for the release of that name directly
  if [ -z "$tag" ] && [[ $1 =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] &&
     curl -fsIL --max-time 15 -o /dev/null "https://github.com/$GITHUB_REPO/releases/download/$1/chihuahuad_sha256.txt" 2>/dev/null; then
    tag=$1
  fi
  echo "$tag"
}

stage_upgrade() {
  local tag=$1 name=$2 tmp v
  tmp=$(mktemp -d)
  fetch_release "$tag" "$tmp/$DAEMON"
  v=$(bin_version "$tmp/$DAEMON") || { rm -rf "$tmp"; die "the chihuahuad of release $tag does not run on this system: $v"; }
  [[ $v == *"${tag#v}"* ]] || warn "the binary reports version $v, the release is $tag"
  ok "chihuahuad $v verified"
  if [ "$COSMOVISOR" = yes ]; then
    mkdir -p "$NODE_HOME/cosmovisor/upgrades/$name/bin"
    install -m 0755 "$tmp/$DAEMON" "$NODE_HOME/cosmovisor/upgrades/$name/bin/$DAEMON"
    ok "ready: cosmovisor switches to $tag at the upgrade height by itself"
  else
    install -m 0755 "$tmp/$DAEMON" "$NODE_HOME/bin/$DAEMON-$name"
    warn "without cosmovisor: when the node halts at the upgrade height, replace $NODE_HOME/bin/$DAEMON with $NODE_HOME/bin/$DAEMON-$name and restart"
  fi
  rm -rf "$tmp"
}

AUTO_UNIT=huahua-node-upgrade-$(id -un)
auto_upgrade_state() {
  have systemctl || { echo unavailable; return; }
  systemctl is-enabled "$AUTO_UNIT.timer" >/dev/null 2>&1 && echo on || echo off
}
auto_upgrade_times() {
  local last next
  last=$(systemctl show -p LastTriggerUSec --value "$AUTO_UNIT.timer" 2>/dev/null || true)
  next=$(systemctl show -p NextElapseUSecRealtime --value "$AUTO_UNIT.timer" 2>/dev/null || true)
  [ -n "$last" ] && [ "$last" != n/a ] && [ "$last" != 0 ] || last=never
  [ -n "$next" ] && [ "$next" != n/a ] && [ "$next" != 0 ] || next='?'
  echo "last check $last, next $next"
}

auto_upgrade_on() {
  load_conf
  have systemctl || die "automatic upgrades need systemd on this machine"
  [ "$COSMOVISOR" = yes ] || die "automatic upgrades need cosmovisor: add it first (huahua-node, tab Upgrade)"
  local self
  self=$(self_cmd) || die "install the huahua-node command first: run huahua-node once"
  mkdir -p "$NODE_HOME/cosmovisor/upgrades" 2>/dev/null || true
  [ -w "$NODE_HOME/cosmovisor/upgrades" ] || die "$(id -un) cannot write $NODE_HOME/cosmovisor/upgrades: run huahua-node as the user of the node (${NODE_USER:-the owner of $NODE_HOME})"
  get_sudo || return 1
  printf '%s\n' "[Unit]
Description=Huahua Node Manager: prepare the scheduled Chihuahua upgrade ($(id -un))
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
User=$(id -un)
Environment=HOME=$HOME
Environment=HUAHUA_CONF=$CONF_FILE
Environment=HUAHUA_NO_UPDATE=1
Environment=NO_COLOR=1
ExecStart=$self auto-upgrade run" | as_root tee "/etc/systemd/system/$AUTO_UNIT.service" >/dev/null
  printf '%s\n' "[Unit]
Description=Huahua Node Manager: hourly check for scheduled Chihuahua upgrades ($(id -un))

[Timer]
OnBootSec=5min
OnCalendar=hourly
RandomizedDelaySec=10min
Persistent=true

[Install]
WantedBy=timers.target" | as_root tee "/etc/systemd/system/$AUTO_UNIT.timer" >/dev/null
  as_root systemctl daemon-reload
  as_root systemctl enable -q --now "$AUTO_UNIT.timer"
  as_root systemctl start --no-block "$AUTO_UNIT.service" || true
  AUTO_UPGRADE=yes; [ -z "${MANAGED:-}" ] || save_conf
  ok "automatic upgrades on: every hour the scheduled upgrade, if any, is downloaded, verified and placed in cosmovisor"
  info "log: journalctl -u $AUTO_UNIT"
}

auto_upgrade_off() {
  load_conf
  if have systemctl && systemctl cat "$AUTO_UNIT.timer" >/dev/null 2>&1; then
    get_sudo || return 1
    as_root systemctl disable -q --now "$AUTO_UNIT.timer" 2>/dev/null || true
    as_root rm -f "/etc/systemd/system/$AUTO_UNIT.timer" "/etc/systemd/system/$AUTO_UNIT.service"
    as_root systemctl daemon-reload
  fi
  AUTO_UPGRADE=no; [ -z "${MANAGED:-}" ] || save_conf
  ok "automatic upgrades off: prepare each upgrade with \"huahua-node upgrade\""
}

auto_upgrade_run() {
  load_conf
  [ "$COSMOVISOR" = yes ] || { warn "cosmovisor is off: nothing to prepare automatically"; return 0; }
  ARCH=$(arch)
  local name height tag id end
  # with the node down or halted the plan is read from the public REST APIs
  rpc_status >/dev/null 2>&1 || warn "the node RPC does not answer: reading the upgrade plan from the public APIs"
  IFS=$'\t' read -r name height <<< "$(upgrade_plan)"
  if [ -z "$name" ]; then
    while IFS=$'\t' read -r id name height end; do
      [ -n "$id" ] && info "proposal #$id in voting until $end UTC: $name at height $height, prepared once it passes"
    done <<< "$(voting_upgrades)"
    info "no upgrade scheduled"
    return 0
  fi
  if [ -x "$NODE_HOME/cosmovisor/upgrades/$name/bin/$DAEMON" ]; then
    info "upgrade $name at height $height: already prepared"
    return 0
  fi
  info "upgrade $name scheduled at height $height"
  tag=$(release_for "$name")
  [ -n "$tag" ] || { warn "no release found for $name yet: check again at the next run"; return 0; }
  stage_upgrade "$tag" "$name"
}

# is_pie <binary>: a position independent executable (ELF type ET_DYN), loaded
# at a different address at every start
is_pie() { [ "$(od -An -tx1 -j16 -N1 "$1" 2>/dev/null | tr -d ' \n')" = 03 ]; }

# patch_of <running version> <candidate tag>: the candidate when it is a later
# release of the same major.minor line. Such a release replaces the binary in
# place, with no upgrade height; anything else goes through a chain upgrade.
patch_of() {
  local cur=v${1#v} tag=v${2#v}
  [[ $cur =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] && [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  [ "${cur%.*}" = "${tag%.*}" ] && version_gt "${tag#v}" "${cur#v}" || return 1
  echo "$tag"
}

# node_update_available: the tag of a later in-place release than the binary
# of this node, or nothing. The reference is the version the snapshot service
# runs, which follows the public nodes.
node_update_available() {
  local cur tag
  bin_ok && cur=$(bin_version "$(node_bin)" 2>/dev/null) || return 0
  tag=$(curl -fs --max-time 6 "$SNAPSHOT_URL/latest.json" 2>/dev/null | jq -r '.version // empty' 2>/dev/null || true)
  [ -n "$tag" ] || tag=$(latest_tag "$GITHUB_REPO")
  patch_of "$cur" "$tag" 2>/dev/null || true
}

# node_swap_binary <new file>: stop the node, put the file in place of its
# binary, start it again. The binary of a running node is never renamed or
# overwritten: the node is stopped first.
node_swap_binary() {
  local new=$1 bin i
  bin=$(readlink -f "$(node_bin)")
  service_ctl stop
  mv -f "$new" "$bin"
  service_ctl start >/dev/null
  for i in $(seq 1 45); do rpc_status >/dev/null 2>&1 && break; sleep 2; done
  rpc_status >/dev/null 2>&1
}

cmd_node_update() {
  load_conf
  ARCH=$(arch)
  local bin cur tag plan height v
  [ "$INSTALL_TYPE" != manual ] || die "this node was started by hand: add cosmovisor first (huahua-node, tab Upgrade) so that it runs as a service"
  [ "${NODE_USER:-$(id -un)}" = "$(id -un)" ] || die "the node runs as $NODE_USER: run huahua-node as that user"
  bin_ok || die "the node binary cannot be run by $(id -un): $(node_bin)"
  bin=$(readlink -f "$(node_bin)")
  [ -w "$(dirname "$bin")" ] || die "$(id -un) cannot write $(dirname "$bin")"
  cur=$(bin_version "$bin") || die "the node binary does not run: $cur"

  if [ "${1:-}" = --rollback ]; then
    [ -x "$bin.previous" ] || die "no previous binary to go back to ($bin.previous)"
    v=$(bin_version "$bin.previous" || true)
    info "the node runs chihuahuad $cur; the previous binary is $v"
    [ "$NODE_ROLE" = validator ] && warn "the validator misses a few blocks during the restart"
    confirm "Stop the node, go back to $v and start it again?" n || die "cancelled"
    if [ "$INSTALL_TYPE" = native ]; then get_sudo || return 1; fi
    cp -p "$bin.previous" "$bin.new"
    node_swap_binary "$bin.new" || warn "the node does not answer yet: look at the logs (huahua-node logs)"
    ok "chihuahuad $(bin_version "$bin" || true) in place"
    return 0
  fi

  tag=${1:-}
  if [ -z "$tag" ]; then
    tag=$(node_update_available)
    [ -n "$tag" ] || { ok "chihuahuad $cur is the latest release of its line: nothing to do"; return 0; }
  fi
  [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "invalid release tag: $tag"
  patch_of "$cur" "$tag" >/dev/null ||
    die "$tag does not replace chihuahuad $cur in place: only a later release of the same line does. A chain upgrade is prepared with \"huahua-node upgrade\""
  IFS=$'\t' read -r plan height <<< "$(upgrade_plan)"
  [ "${plan:-}" != "$tag" ] || die "$tag is the chain upgrade scheduled at height $height: prepare it with \"huahua-node upgrade\""

  info "chihuahuad $cur -> $tag, a release that replaces the binary in place (no upgrade height, data untouched)"
  fetch_release "$tag" "$bin.new"
  v=$(bin_version "$bin.new") || { rm -f "$bin.new"; die "the chihuahuad of release $tag does not run on this system: $v"; }
  [ "v${v#v}" = "$tag" ] || { rm -f "$bin.new"; die "the downloaded binary reports version $v, not $tag"; }
  ok "chihuahuad $v downloaded and verified"
  [ "$NODE_ROLE" = validator ] && warn "the validator misses a few blocks during the restart"
  confirm "Stop the node, install $tag and start it again?" y || { rm -f "$bin.new"; die "cancelled"; }
  if [ "$INSTALL_TYPE" = native ]; then get_sudo || { rm -f "$bin.new"; return 1; }; fi
  cp -p "$bin" "$bin.previous"
  if node_swap_binary "$bin.new"; then
    v=$(curl -fs --max-time 5 "$(local_rpc)/abci_info" 2>/dev/null | jq -r '.result.response.version // empty' 2>/dev/null || true)
    ok "the node runs chihuahuad ${v:-$tag}$(is_pie "$bin" && echo ", position independent")"
  else
    warn "the node does not answer yet: look at the logs (huahua-node logs)"
  fi
  info "to go back to $cur: huahua-node node-update --rollback"
}

cmd_auto_upgrade() {
  case ${1:-status} in
    on|enable) auto_upgrade_on ;;
    off|disable) auto_upgrade_off ;;
    run) auto_upgrade_run ;;
    status)
      local st; st=$(auto_upgrade_state)
      case $st in
        on) say "automatic upgrades ${GRN}on${R}: $(auto_upgrade_times)"; say "  log: journalctl -u $AUTO_UNIT" ;;
        off) say "automatic upgrades off: turn them on with \"huahua-node auto-upgrade on\"" ;;
        *) say "automatic upgrades unavailable: no systemd on this machine" ;;
      esac ;;
    *) die "usage: huahua-node auto-upgrade [on|off|status]" ;;
  esac
}

cmd_upgrade() {
  load_conf
  ARCH=$(arch)
  local name height tag=${1:-} scheduled=''
  rpc_status >/dev/null 2>&1 || warn "the node RPC does not answer: the scheduled upgrade cannot be read from the chain"
  IFS=$'\t' read -r name height <<< "$(upgrade_plan)"
  [ -n "$name" ] && scheduled=1
  if [ -z "$name" ] && [ -z "${2:-}" ]; then
    local voting id end
    voting=$(voting_upgrades | head -1)
    if [ -n "$voting" ]; then
      IFS=$'\t' read -r id name height end <<< "$voting"
      info "no upgrade scheduled yet: proposal #$id is in voting until $end UTC, $name at height $height"
      confirm "Prepare $name in advance? It is used only if the proposal passes" y || die "cancelled"
    fi
  fi
  if [ -z "$name" ]; then
    [ -n "$tag" ] || die "no upgrade scheduled on chain; to install a release anyway: huahua-node upgrade <tag> <upgrade name>"
    name=${2:-} ; [ -n "$name" ] || die "give the upgrade name too: huahua-node upgrade $tag <upgrade name>"
  elif [ -n "$scheduled" ]; then
    info "upgrade $name scheduled at height $height"
    if [ "$COSMOVISOR" = yes ] && upgrade_prepared "$name"; then
      info "already prepared: $NODE_HOME/cosmovisor/upgrades/$name/bin/$DAEMON ($(bin_version "$NODE_HOME/cosmovisor/upgrades/$name/bin/$DAEMON" || true))"
      confirm "Download it again?" n || return 0
    fi
  fi
  if [ -z "$tag" ]; then
    tag=$(release_for "$name")
    [ -n "$tag" ] || die "no release found for $name: huahua-node upgrade <tag>"
    confirm "Install release $tag for upgrade $name?" y || die "cancelled"
  fi
  stage_upgrade "$tag" "$name"
}

# HUAHUA kept aside for the fee of the create-validator transaction: about
# 300k gas at the TX_GAS_PRICE, with a margin
VALIDATOR_FEE_RESERVE=600

# key_exists: the key is in the keyring. A file keyring stores one <name>.info
# per key, so no password is needed to look; other backends ask through the CLI.
key_exists() {
  if [ "$KEYRING" = file ]; then [ -f "$NODE_HOME/keyring-file/$KEY_NAME.info" ]
  else nd keys show "$KEY_NAME" --keyring-backend "$KEYRING" --home "$NODE_HOME" -a >/dev/null 2>&1 < /dev/tty; fi
}

# wait_tx <hash>: wait for the transaction to be in a block, up to a minute;
# prints its code (0 on success)
wait_tx() {
  local i code
  for i in $(seq 1 12); do
    sleep 5
    code=$(chain_q "/cosmos/tx/v1beta1/txs/$1" tx "$1" | jq -r '(.tx_response // .) | .code // empty' 2>/dev/null || true)
    [ -n "$code" ] && { echo "$code"; return 0; }
  done
  echo ""
}

# broadcast <tx args...>: show the command, ask, sign (the keyring password is
# asked on the terminal), wait for the block
broadcast() {
  local cmd=("$@") out hash code
  say; say "  ${D}chihuahuad ${cmd[*]}${R}"
  confirm "Broadcast this transaction?" n || { info "not sent: the command above does it"; return 1; }
  out=$(nd "${cmd[@]}" -y -o json < /dev/tty) || die "transaction failed"
  hash=$(jq -r .txhash <<< "$out") code=$(jq -r .code <<< "$out")
  [ "$code" = 0 ] || die "transaction rejected: $(jq -r .raw_log <<< "$out")"
  info "tx $hash sent, waiting for the block"
  code=$(wait_tx "$hash")
  case $code in
    0) return 0 ;;
    '') warn "the transaction is not in a block yet: check it later with \"chihuahuad q tx $hash $(node_flag)\""; return 1 ;;
    *) warn "the transaction failed on chain (code $code): chihuahuad q tx $hash $(node_flag)"; return 1 ;;
  esac
}

cmd_validator() {
  load_conf
  ARCH=$(arch)
  local st
  st=$(rpc_status) || die "the node RPC does not answer: is the node running?"
  if [ "$(jq -r .result.validator_info.voting_power <<< "$st")" != 0 ]; then
    ok "this node is already an active validator"; return
  fi
  if [ "$(jq -r .result.sync_info.catching_up <<< "$st")" != false ]; then
    info "the validator can be created once the node is in sync"
    watch_sync 86400 || die "the node is not in sync yet: run \"huahua-node validator\" again later"
  else
    ok "node in sync at block $(jq -r .result.sync_info.latest_block_height <<< "$st")"
  fi

  say; say "${B}Validator key${R} (keyring: $KEYRING, in $NODE_HOME)"
  local kr=(--keyring-backend "$KEYRING" --home "$NODE_HOME")
  if key_exists; then
    ok "using the existing key \"$KEY_NAME\""
  else
    choose KEY_ACTION "The account that creates and funds the validator" new \
      "new:create a new key" "recover:recover a key from its mnemonic"
    info "the keyring is protected by a password: choose one (8 characters or more), it is asked at every transaction"
    if [ "$KEY_ACTION" = recover ]; then nd keys add "$KEY_NAME" --recover "${kr[@]}" < /dev/tty
    else
      warn "write the mnemonic down offline: it is the only way to recover the account"
      nd keys add "$KEY_NAME" "${kr[@]}" < /dev/tty
    fi
  fi
  local addr bal
  addr=$(nd keys show "$KEY_NAME" -a "${kr[@]}" < /dev/tty) || die "cannot read the key \"$KEY_NAME\""
  [ -z "${MANAGED:-}" ] || save_conf
  local min=$(( (VALIDATOR_FEE_RESERVE + 1) * 1000000 ))
  while :; do
    bal=$(chain_q "/cosmos/bank/v1beta1/balances/$addr" bank balances "$addr" | jq -r --arg d "$DENOM" '[.balances[]? | select(.denom == $d) | .amount | tonumber] | add // 0' 2>/dev/null || echo 0)
    [[ $bal =~ ^[0-9]+$ ]] || bal=0
    say "  address  ${B}$addr${R}"
    say "  balance  $(awk -v b="$bal" 'BEGIN { printf "%.6f", b / 1e6 }') HUAHUA"
    [ "$bal" -ge "$min" ] && break
    info "at least $((VALIDATOR_FEE_RESERVE + 1)) HUAHUA are needed: 1 or more to stake, and up to $VALIDATOR_FEE_RESERVE for the transaction fee"
    confirm "Send HUAHUA to this address, then check again?" y || die "fund $addr and run: huahua-node validator"
  done

  say; say "${B}Validator details${R}"
  local max_stake=$(( (bal - VALIDATOR_FEE_RESERVE * 1000000) / 1000000 ))
  while :; do
    ask STAKE "Self-delegation in HUAHUA (1 to $max_stake, the rest stays for the fee):" "$max_stake"
    [[ $STAKE =~ ^[0-9]+$ ]] && [ "$STAKE" -ge 1 ] && [ "$STAKE" -le "$max_stake" ] && break
    warn "a whole number between 1 and $max_stake"; STAKE=''
  done
  ask V_WEBSITE "Website (optional):" ""
  ask V_IDENTITY "Keybase identity for the logo (optional):" ""
  ask V_CONTACT "Security contact email (optional):" ""
  ask V_DETAILS "Description (optional):" ""
  local rate_re='^(0|0?\.[0-9]+|1(\.0+)?)$'
  while :; do
    ask V_RATE "Commission rate (0.05 = 5%):" 0.05
    ask V_MAX_RATE "Maximum commission rate:" 0.20
    ask V_MAX_CHANGE "Maximum daily commission change:" 0.01
    [[ $V_RATE =~ $rate_re && $V_MAX_RATE =~ $rate_re && $V_MAX_CHANGE =~ $rate_re ]] &&
      awk -v r="$V_RATE" -v m="$V_MAX_RATE" -v c="$V_MAX_CHANGE" 'BEGIN { exit !(r <= m && c <= m) }' && break
    warn "rates are numbers between 0 and 1; the rate and the daily change cannot exceed the maximum rate"
    V_RATE='' V_MAX_RATE='' V_MAX_CHANGE=''
  done

  local vj=$NODE_HOME/config/validator.json pubkey
  pubkey=$(validator_pubkey) || die "cannot read the consensus key of the node"
  jq -n --argjson pubkey "$pubkey" --arg amount "$((STAKE * 1000000))$DENOM" --arg moniker "$MONIKER" \
    --arg identity "$V_IDENTITY" --arg website "$V_WEBSITE" --arg security "$V_CONTACT" --arg details "$V_DETAILS" \
    --arg rate "$V_RATE" --arg max "$V_MAX_RATE" --arg change "$V_MAX_CHANGE" \
    '{pubkey: $pubkey, amount: $amount, moniker: $moniker, identity: $identity, website: $website,
      security: $security, details: $details, "commission-rate": $rate, "commission-max-rate": $max,
      "commission-max-change-rate": $change, "min-self-delegation": "1"}' > "$vj"
  say; jq . "$vj" | sed 's/^/  /'
  if broadcast tx staking create-validator "$vj" --from "$KEY_NAME" --chain-id "$CHAIN_ID" "${kr[@]}" \
      --gas auto --gas-adjustment 1.3 --gas-prices "$TX_GAS_PRICE" --node "$(local_rpc)"; then
    ok "validator created: it signs blocks once its stake is in the active set"
  fi
  warn "back up $NODE_HOME/config/priv_validator_key.json offline, and never run the same key on two nodes"
}

# cmd_unjail: send MsgUnjail from the validator account, once the cause of
# the jailing (downtime, usually) is fixed
cmd_unjail() {
  load_conf
  local missed tomb jailed status oper
  rpc_status >/dev/null 2>&1 || die "the node RPC does not answer: is the node running?"
  IFS=$'\t' read -r missed tomb jailed status oper <<< "$(validator_info)"
  [ -n "${oper:-}" ] || die "this node's consensus key belongs to no validator"
  [ "$tomb" != true ] || die "the validator is tombstoned (double signing): this consensus key can never validate again"
  [ "$jailed" = true ] || { ok "the validator $oper is not jailed"; return 0; }
  key_exists || die "the key \"$KEY_NAME\" is not in the keyring of $NODE_HOME: unjail from the machine that holds the validator account"
  info "validator $oper is jailed"
  warn "unjail only once the node is in sync and signing: a validator jailed again for downtime waits longer"
  if broadcast tx slashing unjail --from "$KEY_NAME" --chain-id "$CHAIN_ID" --keyring-backend "$KEYRING" --home "$NODE_HOME" \
      --gas auto --gas-adjustment 1.3 --gas-prices "$TX_GAS_PRICE" --node "$(local_rpc)"; then
    ok "unjailed: the validator is back in the active set at the next block"
  fi
}

cmd_uninstall() {
  load_conf
  [ -n "${MANAGED:-}" ] || die "this node was not installed by huahua-node: remove it the way it was installed"
  warn "this stops and removes the node $MONIKER ($INSTALL_TYPE, $NODE_HOME)"
  confirm "Continue?" n || die "cancelled"
  if [ "$INSTALL_TYPE" = docker ]; then
    (cd "$COMPOSE_DIR" && docker compose down) || true
    rm -f "$COMPOSE_DIR/docker-compose.yml"; rmdir "$COMPOSE_DIR" 2>/dev/null || true
  else
    as_root systemctl disable --now "$SERVICE" 2>/dev/null || true
    as_root rm -f "/etc/systemd/system/$SERVICE.service"
    as_root systemctl daemon-reload
  fi
  if [ -L /usr/local/bin/$DAEMON ]; then try_root rm -f /usr/local/bin/$DAEMON || true; fi
  rm -f "$HOME/.local/bin/$DAEMON"
  [ "$(auto_upgrade_state)" = on ] && { (auto_upgrade_off) >/dev/null || true; }
  backup_keys
  local answer=
  tty_read answer "  Type DELETE to also delete $NODE_HOME (the keys are backed up above): " || true
  rm -f "$CONF_FILE"
  if [ "$answer" = DELETE ]; then
    rm -rf "${NODE_HOME:?}"
    ok "node removed: $([ "$INSTALL_TYPE" = docker ] && echo container || echo service) and $NODE_HOME deleted"
  else
    [ -n "$answer" ] && info "you typed \"$answer\", not DELETE"
    ok "$([ "$INSTALL_TYPE" = docker ] && echo "container" || echo "service $SERVICE") removed; $NODE_HOME is still on disk (delete it by hand when you want)"
  fi
}

cmd_help() {
  cat <<EOF
Huahua Node Manager $SCRIPT_VERSION: set up and manage a Chihuahua node

usage: huahua-node [command]

  (none)      the interactive interface on a terminal, the setup otherwise
  install     the step by step setup (HUAHUA_PLAIN=1: no full screen interface)
  status      height, sync, peers, version, scheduled upgrade, validator state
  watch       live sync progress
  consensus   live votes and voting power on the current block (who is missing at an upgrade)
  logs        follow the node logs
  upgrade     prepare the binary of the scheduled chain upgrade (or of one in voting)
  auto-upgrade [on|off|status]
              hourly check that prepares the scheduled upgrade by itself
  node-update [tag|--rollback]
              install a later chihuahuad release of the same line in place
              (security and hardening releases: no upgrade height), or go back
  update      update the Huahua Node Manager itself to the latest release
  validator   create the validator (key, funds, create-validator)
  unjail      unjail the validator, once the cause of the jailing is fixed
  uninstall   remove the node (keys are backed up first)
  version     print the version

Unattended setup: answer with environment variables, HUAHUA_YES=1 accepts
the defaults of the rest. Variables: SETUP_MODE (easy|advanced), NODE_ROLE
(full|validator), INSTALL_TYPE (native|docker), MONIKER, NODE_HOME, SYNC
(snapshot|statesync), PRUNING (pruned|default|everything|nothing|custom),
KEEP_RECENT, PRUNE_INTERVAL, MIN_RETAIN_BLOCKS, INDEXER (null|kv), LISTEN_IP,
PORT_OFFSET, EXTERNAL_IP, RPC_PUBLIC (yes|no), API (yes|no), MIN_GAS_PRICE,
COSMOVISOR (yes|no), AUTO_DOWNLOAD (yes|no), AUTO_UPGRADE (yes|no), COMPOSE_DIR. HUAHUA_REPLACE=1 replaces an existing node (keys are kept).

At every start the manager installs itself as huahua-node if needed and checks
for a newer release: HUAHUA_NO_UPDATE=1 skips the check, HUAHUA_AUTO_UPDATE=1
updates without asking.
EOF
}

main() {
  local what=${1:-}
  if [ -z "$what" ]; then
    if [ -t 0 ] && [ -t 1 ] && [ -z "${HUAHUA_YES:-}" ] && [ -z "${HUAHUA_PLAIN:-}" ] && [ -n "$R" ]; then what=tui
    else what=install; fi
  fi
  case $what in
    help|-h|--help|version|-v|--version|update) ;;
    install) ensure_installed; update_check "$@" ;;
    *)
      # the other commands read the node through curl and jq: get them first
      if ! have curl || ! have jq; then install_deps quiet; fi
      ensure_installed; update_check "$@" ;;
  esac
  case $what in
    tui) cmd_tui ;;
    install) cmd_install ;;
    status) cmd_status ;;
    watch) cmd_watch ;;
    consensus) cmd_consensus ;;
    logs) cmd_logs ;;
    upgrade) shift; cmd_upgrade "$@" ;;
    auto-upgrade) shift; cmd_auto_upgrade "$@" ;;
    node-update) shift; cmd_node_update "$@" ;;
    validator) cmd_validator ;;
    unjail) cmd_unjail ;;
    uninstall) cmd_uninstall ;;
    update) cmd_update ;;
    version|-v|--version) say "huahua-node $SCRIPT_VERSION" ;;
    help|-h|--help) cmd_help ;;
    *) cmd_help; exit 1 ;;
  esac
}

main "$@"
