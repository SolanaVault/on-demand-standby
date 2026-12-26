# shellcheck shell=bash
# shellcheck disable=SC2034  # variables are used by the scripts that source this file
# Shared helpers for ods and ods-swap. Sourced, not executed.

ODS_ROOT=${ODS_ROOT:-$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)}
ODS_CONF=${ODS_CONF:-/etc/ods/ods.conf}
ODS_STATE_DIR=${ODS_STATE_DIR:-/var/lib/ods}
ODS_LOG=$ODS_STATE_DIR/ods.log
ODS_STATE=$ODS_STATE_DIR/state.json
PROVIDERS="cherry vultr aws"   # lib/provider-<name>.sh
ODS_KNOWN_HOSTS=$ODS_STATE_DIR/known_hosts

# Fixed layout ON THE STANDBY (independent of the primary's paths; client specifics in lib/standby-*.sh).
S_ACC_MNT=/mnt/ods-accounts
S_LED_MNT=/mnt/ods-ledger
S_STAKED_KEY=/run/ods/staked-identity.json   # tmpfs only: gone on reboot, never on disk

# svi runs without ods' own exported variables (ODS_LOCK_HELD for ods-swap, ODS_SSH_MUX, ...): vkt's
# svi preset accepts only the usual login/sudo/systemd environment and refuses svi otherwise
# ("unexpected environment for a script"), which raised a false key-DENIED alert on every swap.
svi(){ local v u=(); for v in $(compgen -e ODS_); do u+=(-u "$v"); done; command env "${u[@]}" svi "$@"; }

ods_load_config(){
  [ -r "$ODS_CONF" ] || { echo "missing $ODS_CONF (see config/ods.conf.example)" >&2; exit 2; }
  # shellcheck disable=SC1090
  . "$ODS_CONF"
  # svi (sealed-validator-identity) keeps the staked key and the provider API tokens encrypted on
  # disk; they are in plaintext only in RAM, and the tokens only while a standby is rented.
  type -P svi >/dev/null || { echo "ods needs svi (sealed-validator-identity): https://github.com/SolanaVault/sealed-validator-identity" >&2; exit 2; }
  PRIMARY_STAKED_KEY=${PRIMARY_STAKED_KEY:-$(svi path identity)}
  CHERRY_SECRET=${CHERRY_SECRET:-cherry-api-token}; VULTR_SECRET=${VULTR_SECRET:-vultr-api-key}; AWS_SECRET=${AWS_SECRET:-aws-access-key}
  CHERRY_TOKEN_FILE=${CHERRY_TOKEN_FILE:-$(svi path "$CHERRY_SECRET")}
  VULTR_KEY_FILE=${VULTR_KEY_FILE:-$(svi path "$VULTR_SECRET")}
  AWS_KEY_FILE=${AWS_KEY_FILE:-$(svi path "$AWS_SECRET")}
  AWS_UBUNTU_RELEASES=${AWS_UBUNTU_RELEASES:-26.04 24.04}; AWS_ROOT_GB=${AWS_ROOT_GB:-60}
  AWS_MAX_PRICE_PER_HOUR=${AWS_MAX_PRICE_PER_HOUR:-5.0}
  STANDBY_LAST_PROVIDERS=${STANDBY_LAST_PROVIDERS-aws}   # tried only after every other provider
  ODS_WIPE_TOKENS=${ODS_WIPE_TOKENS:-1}
  : "${STAKED_PUBKEY:?set STAKED_PUBKEY in $ODS_CONF}" "${PRIMARY_STAKED_KEY:?}"
  PRIMARY_CLIENT=${PRIMARY_CLIENT:-firedancer}
  case "$PRIMARY_CLIENT" in firedancer|agave) ;; *) echo "PRIMARY_CLIENT must be firedancer or agave" >&2; exit 2;; esac
  STANDBY_CLIENT=${STANDBY_CLIENT:-$PRIMARY_CLIENT}   # an Agave primary gets an Agave standby unless set
  case "$STANDBY_CLIENT" in firedancer|agave) ;; *) echo "STANDBY_CLIENT must be firedancer or agave" >&2; exit 2;; esac
  # Firedancer's own coordinated handoff (`firedancer failover promote`) instead of set-identity
  FD_NATIVE_FAILOVER=${FD_NATIVE_FAILOVER:-0}; FD_FAILOVER_TUNNEL_PORT=${FD_FAILOVER_TUNNEL_PORT:-18010}; FD_PROMOTE_TIMEOUT=${FD_PROMOTE_TIMEOUT:-120}
  case "$FD_NATIVE_FAILOVER" in 0|1) ;; *) echo "FD_NATIVE_FAILOVER must be 0 or 1" >&2; exit 2;; esac
  if [ "$FD_NATIVE_FAILOVER" = 1 ] && { [ "$PRIMARY_CLIENT" != firedancer ] || [ "$STANDBY_CLIENT" != firedancer ]; }; then
    echo "FD_NATIVE_FAILOVER=1 needs Firedancer on both nodes (PRIMARY_CLIENT=firedancer, STANDBY_CLIENT=firedancer)" >&2; exit 2; fi
  if [ -z "${CANDIDATES_FILE:-}" ]; then
    if [ "$STANDBY_CLIENT" = agave ]; then CANDIDATES_FILE=/etc/ods/candidates-agave.conf; else CANDIDATES_FILE=/etc/ods/candidates.conf; fi; fi
  # the private key for standbys. SSH_SECRET=NAME keeps it sealed with svi (plaintext only in RAM,
  # and under vkt readable only by ods's own ssh): root on this machine then can't log in to a
  # standby that holds the staked key. Its public half stays on disk (SSH_KEY_PUB).
  SSH_SECRET=${SSH_SECRET:-}
  if [ -n "$SSH_SECRET" ]; then
    SSH_KEY=$(svi path "$SSH_SECRET")
    : "${SSH_KEY_PUB:?set SSH_KEY_PUB (the public half of $SSH_SECRET) in $ODS_CONF}"
  else
    SSH_KEY=${SSH_KEY:-/root/.ssh/id_ed25519_ods}; SSH_KEY_PUB=${SSH_KEY_PUB:-$SSH_KEY.pub}
  fi
  # one shared SSH connection per swap (faster, see sshs). Its socket would let any root process
  # on this machine run commands on the standby without the key: off when the key is sealed
  SSH_MUX=${SSH_MUX:-$([ -n "$SSH_SECRET" ] && echo 0 || echo 1)}
  case "$SSH_MUX" in 0|1) ;; *) echo "SSH_MUX must be 0 or 1" >&2; exit 2;; esac
  # regional endpoint table (shipped with the code; set REGIONAL_ENDPOINTS to use your own copy)
  REGIONAL_ENDPOINTS=${REGIONAL_ENDPOINTS:-$ODS_ROOT/config/regional-endpoints.conf}
  MAX_PRICE_PER_HOUR=${MAX_PRICE_PER_HOUR:-3.0}; USD_TO_EUR=${USD_TO_EUR:-0.92}
  DELIVERY_MAX_S=${DELIVERY_MAX_S:-2700}; CATCHUP_MAX_S=${CATCHUP_MAX_S:-3600}; SETUP_MAX_S=${SETUP_MAX_S:-7200}; SWAP_MAX_LAG=${SWAP_MAX_LAG:-30}
  AUTO_RESTAKE=${AUTO_RESTAKE:-0}; AUTO_RESTAKE_QUIET_SLOTS=${AUTO_RESTAKE_QUIET_SLOTS:-150}
  # a standby without SSH this long during setup/catch-up is lost (deleted; next candidate), and at
  # most this many servers are rented per `ods up`
  QUALIFY_WATCH_S=${QUALIFY_WATCH_S:-600}   # ods qualify: watch the lag this long after the cold restart
  [[ "$QUALIFY_WATCH_S" =~ ^[0-9]+$ ]] || { echo "QUALIFY_WATCH_S must be a whole number of seconds" >&2; exit 2; }
  DARK_MAX_S=${DARK_MAX_S:-120}; STANDBY_MAX_TRIES=${STANDBY_MAX_TRIES:-3}
  WATCHDOG_ALERT_AFTER_H=${WATCHDOG_ALERT_AFTER_H:-3}; WATCHDOG_DELETE_AFTER_H=${WATCHDOG_DELETE_AFTER_H:-6}
  PUBLIC_RPCS=${PUBLIC_RPCS:-https://api.mainnet-beta.solana.com}
  ALERT_CMD=${ALERT_CMD:-logger -t ods}
  STANDBY_CONFIGURE_STAGES=${STANDBY_CONFIGURE_STAGES:-hugetlbfs sysctl irq-affinity irq-balance kworkers cpuset console snapshots}
  [[ -z "${STANDBY_MAX_RX_MBIT:-}" || "$STANDBY_MAX_RX_MBIT" =~ ^[1-9][0-9]*$ ]] || { echo "STANDBY_MAX_RX_MBIT must be a whole number of Mbit/s" >&2; exit 2; }
  OCS_GUARD_CONFIG=${OCS_GUARD_CONFIG:-/etc/ocs/guard.json}; OCS_PAUSE_CMD=${OCS_PAUSE_CMD:-}; OCS_RESUME_CMD=${OCS_RESUME_CMD:-}
  mkdir -p "$ODS_STATE_DIR"; chmod 700 "$ODS_STATE_DIR"
  [[ "$STAKED_PUBKEY" =~ ^[1-9A-HJ-NP-Za-km-z]{32,44}$ ]] || { echo "STAKED_PUBKEY is not a base58 pubkey" >&2; exit 2; }
  [[ "$SWAP_MAX_LAG" =~ ^[0-9]+$ && "$AUTO_RESTAKE_QUIET_SLOTS" =~ ^[0-9]+$ && "$DELIVERY_MAX_S" =~ ^[0-9]+$ && "$CATCHUP_MAX_S" =~ ^[0-9]+$ && "$FD_FAILOVER_TUNNEL_PORT" =~ ^[0-9]+$ && "$FD_PROMOTE_TIMEOUT" =~ ^[0-9]+$ && "$DARK_MAX_S" =~ ^[0-9]+$ && "$STANDBY_MAX_TRIES" =~ ^[1-9][0-9]*$ ]] || { echo "numeric settings must be integers" >&2; exit 2; }
  # shellcheck source=primary-firedancer.sh
  . "$ODS_ROOT/lib/primary-$PRIMARY_CLIENT.sh"
  p_load_config        # primary adapter: validates its settings, sets P_* (+ STANDBY_FD_* for a Firedancer primary)
  # shellcheck source=standby-firedancer.sh
  . "$ODS_ROOT/lib/standby-$STANDBY_CLIENT.sh"
  s_load_config        # standby adapter: S_* layout on the standby
  ODS_OWNER_TAG=ods-${STAKED_PUBKEY:0:12}   # provider tag: which validator a standby belongs to
}

# On-crash standby (OCS, a separate project) moves the staked key by itself when votes stop. While its
# guard is installed here: no auto-restake, and OCS is paused from before a swap to a standby until
# this primary votes again (SAFETY.md, "Together with an on-crash standby").
ocs_guard(){ [ -e "$OCS_GUARD_CONFIG" ]; }
ocs_run(){ timeout 60 env -u ODS_LOCK_HELD bash -c "$1" </dev/null 9>&- >/dev/null; }
ocs_pause(){ ocs_guard || return 0
  [ -n "$OCS_PAUSE_CMD" ] && [ -n "$OCS_RESUME_CMD" ] || return 1
  : > "$ODS_STATE_DIR/ocs-paused" && ocs_run "$OCS_PAUSE_CMD"; }
ocs_resume(){ [ -e "$ODS_STATE_DIR/ocs-paused" ] || return 0      # not paused by ods
  if ocs_run "$OCS_RESUME_CMD"; then rm -f "$ODS_STATE_DIR/ocs-paused"; say "on-crash standby (OCS) resumed"
  else alert "could not resume the on-crash standby (OCS): it stays paused and does NOT protect this validator - resume it by hand: $OCS_RESUME_CMD"; return 1; fi; }

valid_ip(){ [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; }

# One mutating ods operation at a time (failover, failback, up, down, qualify, swap, watchdog).
# ods takes the lock and exports ODS_LOCK_HELD for the ods-swap it calls.
ods_lock_or_exit(){
  [ "${ODS_LOCK_HELD:-0}" = 1 ] && return 0
  exec 9>"$ODS_STATE_DIR/lock"
  flock -n 9 || { echo "another ods operation is running (lock $ODS_STATE_DIR/lock)" >&2; exit 75; }
  touch "$ODS_STATE_DIR/lock"; export ODS_LOCK_HELD=1
}

# ask on the terminal itself (read -p would print to stderr, which callers may have redirected)
ask_yes(){ local a=""
  { printf '  >>> %s [yes/NO] ' "$*" > /dev/tty; } 2>/dev/null || return 1
  IFS= read -r a < /dev/tty || return 1
  [ "$a" = yes ]; }
say(){ printf '[%s] %s\n' "$(date -u +%T)" "$*" | tee -a "$ODS_LOG" >&2; }
# ALERT_CMD runs as its own program (env), never as a builtin or function inside ods: ods may read
# the staked key, the alert command must not be able to.
alert(){ say "ALERT: $*"; env -- $ALERT_CMD "ods: $*" >/dev/null 2>&1 || true; }
die(){ say "ABORT: $*"; alert "aborted: $*"; exit 1; }

# ------------------------------------------------------------------ secrets (svi)
# is PATH (or, while it doesn't exist yet, its nearest existing parent) on tmpfs/ramfs?
on_ram(){ local p=$1; while [ ! -e "$p" ] && [ "$p" != / ]; do p=$(dirname "$p"); done
  case "$(findmnt -no FSTYPE --target "$p" 2>/dev/null | head -1)" in tmpfs|ramfs) return 0 ;; esac; return 1; }
# NAME...: make sure these svi secrets are unsealed. On a terminal svi asks for the passphrase
# (once for all of them); without one (timers, --yes in the background) this stops with the command.
need_secrets(){ local n miss=()
  for n in "$@"; do [ -s "$(svi path "$n")" ] || miss+=("$n"); done
  [ ${#miss[@]} -eq 0 ] && return 0
  if { : </dev/tty; } 2>/dev/null && [ -t 2 ]; then
    say "unsealing with svi: ${miss[*]}"; svi unseal "${miss[@]}" </dev/tty >&2 || die "svi unseal failed"
  else die "sealed with svi: ${miss[*]} - run first: sudo svi unseal ${miss[*]}"; fi; }
# the staked key (if svi holds it) + the tokens of the given providers (default: all configured)
unseal_for_maintenance(){ local names=() p
  [ "$PRIMARY_STAKED_KEY" = "$(svi path identity)" ] && names+=(identity)
  [ -n "$SSH_SECRET" ] && [ ! -s "$SSH_KEY" ] && names+=("$SSH_SECRET")
  for p in ${1:-$PROVIDERS}; do "${p}_enabled" && ! "${p}_unlocked" && names+=("$("${p}_secret")"); done
  [ ${#names[@]} -eq 0 ] || need_secrets "${names[@]}"; }
# after the last standby is gone: wipe the provider tokens svi unsealed (ODS_WIPE_TOKENS=0 keeps them)
wipe_tokens(){ local p n f names=()
  [ "$ODS_WIPE_TOKENS" = 1 ] || return 0
  for p in $PROVIDERS; do n=$("${p}_secret"); f=$(svi path "$n")
    [ -e "$f" ] && [ "$f" = "$("${p}_token_file")" ] && svi is-sealed "$n" && names+=("$n"); done
  [ -n "$SSH_SECRET" ] && [ -e "$SSH_KEY" ] && svi is-sealed "$SSH_SECRET" && names+=("$SSH_SECRET")
  [ ${#names[@]} -eq 0 ] && return 0
  svi wipe "${names[@]}" >/dev/null && say "provider token(s) sealed again: ${names[*]} (wiped from RAM)"; }

# Read a Firedancer TOML (python3 >= 3.11 for tomllib). Prints shell assignments with prefix $2:
# <P>_NAME <P>_USER <P>_BASE <P>_VH_DIR <P>_LOG <P>_JUNK_KEY <P>_METRICS_PORT
fd_toml_info(){
  python3 -I - "$1" "$2" <<'PY'
import sys, tomllib, shlex
c = tomllib.load(open(sys.argv[1], 'rb')); pre = sys.argv[2]
name = c.get('name', 'fd1'); user = c.get('user', '')
p = c.get('paths', {})
base = p.get('base', '/home/{user}/.firedancer/{name}').replace('{name}', name).replace('{user}', user)
vh = p.get('vote_history', base).replace('{name}', name).replace('{user}', user)
log = c.get('log', {}).get('path', '').replace('{name}', name).replace('{user}', user) or base + '/firedancer.log'
port = c.get('tiles', {}).get('metric', {}).get('prometheus_listen_port', 7999)
fo = c.get('failover', {})   # Firedancer >= v26.11 defaults: enabled, 0.0.0.0:8010
for k, v in dict(NAME=name, USER=user, BASE=base, VH_DIR=vh, LOG=log,
                 JUNK_KEY=p.get('identity_key', ''), METRICS_PORT=port,
                 FAILOVER_ENABLED=str(fo.get('enabled', True)).lower(),
                 FAILOVER_BOOT_TO_STANDBY=str(fo.get('boot_to_standby', False)).lower(),
                 FAILOVER_LISTEN=fo.get('listen_address', '0.0.0.0'),
                 FAILOVER_PORT=fo.get('listen_port', 8010)).items():
    print(f'{pre}_{k}={shlex.quote(str(v))}')
PY
}

primary_ip(){ ip -o route get 1.1.1.1 | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}'; }

# --- SSH to the standby
# ServerAlive*: a silently dead link fails within ~15 s instead of blocking for hours.
# Providers reuse IP addresses, so host keys are pinned PER SERVER (provider+id from the state
# file), never per IP: the first login to a newly delivered server records its key, every later
# login to that same server must match it.
# the same, with an SSH port forward (-L/-R/-N ...) and its own connection (never the mux master):
# the forward must exist before the remote command runs, else ssh exits 255 and nothing ran
sshs_fwd(){ local h=$1; shift; local opts=() base; while [[ "${1:-}" == -* ]]; do opts+=("$1"); [[ "$1" == -[LR] ]] && { opts+=("$2"); shift; }; shift; done
  mapfile -t base < <(ssh_opts "$h")
  ssh "${base[@]}" -o ControlMaster=no -o ControlPath=none -o ExitOnForwardFailure=yes "${opts[@]}" "root@$h" "$@" </dev/null; }
# options every ssh call uses: no ~/.ssh/config or /etc/ssh/ssh_config (root could switch a shared
# connection on there, or add hosts), no global known_hosts, only our key. ODS_SSH_STRICT=1
# (ods-swap, once it has confirmed the standby): the pinned host key must match, never learn one.
ssh_opts(){ local h=$1
  printf '%s\n' -F none -i "$SSH_KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 \
    -o ServerAliveInterval=5 -o ServerAliveCountMax=3 -o GlobalKnownHostsFile=/dev/null \
    -o UserKnownHostsFile="$(known_hosts_for "$h")" \
    -o StrictHostKeyChecking="$([ "${ODS_SSH_STRICT:-0}" = 1 ] && echo yes || echo accept-new)"; }
known_hosts_for(){ local h=$1
  if [ -s "$ODS_STATE" ] && [ "$(state_get ip)" = "$h" ]; then echo "$ODS_STATE_DIR/known_hosts.$(state_get provider)-$(state_get id)"
  else echo "$ODS_KNOWN_HOSTS"; fi; }
# SSHS_TIMEOUT=N: kill the ssh client after N seconds (timeout cannot run shell functions)
# kill a process and all its descendants (children first found, then killed parent-first so none respawn)
kill_tree(){ local c; kill -STOP "$1" 2>/dev/null; for c in $(pgrep -P "$1"); do kill_tree "$c"; done; kill -KILL "$1" 2>/dev/null; }
# ODS_SSH_MUX=PATH (set by ods-swap): reuse ONE connection per host for every call (ControlMaster):
# a new SSH connection costs ~6 round trips (~1 s at 190 ms), a multiplexed call ~1. If the master
# is gone, ssh silently opens a normal connection (ControlMaster=auto).
sshs(){ local h=$1 mux=(-o ControlMaster=no -o ControlPath=none) base; shift
  [ -n "${ODS_SSH_MUX:-}" ] && mux=(-o ControlMaster=auto -o "ControlPath=$ODS_SSH_MUX-%C" -o ControlPersist=120)
  mapfile -t base < <(ssh_opts "$h")
  ${SSHS_TIMEOUT:+timeout -s KILL "$SSHS_TIMEOUT"} ssh "${base[@]}" "${mux[@]}" "root@$h" "$@"; }

# --- regional endpoints (standby/localize-endpoints.py): "provider: role@region, ..." per line
endpoints_plan(){ python3 -I "$ODS_ROOT/standby/localize-endpoints.py" "$REGIONAL_ENDPOINTS" "$@" --plan; }
# measured from THIS machine: exit 1 if a provider's endpoints are not in the closest region
endpoints_check(){ python3 -I "$ODS_ROOT/standby/localize-endpoints.py" "$REGIONAL_ENDPOINTS" "$@" --check; }
endpoints_providers(){ endpoints_plan "$@" 2>/dev/null | cut -d: -f1 | sort | tr '\n' ' '; }

# --- public RPC
rpc_call(){  # method [params-json] -> result JSON on stdout, empty on failure
  local m=$1 p=${2:-[]} u r i
  for i in 1 2 3; do for u in $PUBLIC_RPCS; do
    r=$(curl -s -m 8 -X POST -H 'Content-Type: application/json' -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$m\",\"params\":$p}" "$u" \
        | python3 -I -c 'import json,sys
try:
    d=json.load(sys.stdin); print(json.dumps(d["result"]))
except Exception: pass' 2>/dev/null)
    [ -n "$r" ] && { echo "$r"; return 0; }; done; sleep 1; done; return 1; }
cluster_slot(){ rpc_call getSlot '[{"commitment":"processed"}]'; }
vote_state(){
  [ -n "${VOTE_PUBKEY:-}" ] || { echo "(VOTE_PUBKEY not set)"; return; }
  rpc_call getVoteAccounts "[{\"votePubkey\":\"$VOTE_PUBKEY\"}]" | python3 -I -c 'import json,sys
r=json.load(sys.stdin)
for k in ("current","delinquent"):
    for v in r[k]: print(k, v["nodePubkey"], v["lastVote"])' 2>/dev/null || echo "(rpc unavailable)"; }

# --- clients (primary: lib/primary-$PRIMARY_CLIENT.sh, standby: lib/standby-$STANDBY_CLIENT.sh)
metric(){ awk -v m="$1" '$1 ~ "^"m {print $2; exit}'; }
B58='[1-9A-HJ-NP-Za-km-z]{32,44}'
# get-identity must exit 0 and its LAST line must be exactly one base58 pubkey; anything else = "" (unknown)
_last_pubkey(){ local out rc; out=$("$@"); rc=$?; ((rc==0)) || return 0; out=$(printf '%s\n' "$out" | tail -1 | tr -d '[:space:]'); [[ "$out" =~ ^$B58$ ]] && echo "$out"; return 0; }
# Firedancer's CLI sandbox refuses unknown open fds ("unexpected file descriptor 9"): never let it
# inherit our lock (fd 9). Every local client invocation closes fd 9 and 3.
SETID_TIMEOUT=${SETID_TIMEOUT:-60}
native_failover(){ [ "$FD_NATIVE_FAILOVER" = 1 ]; }
# "listen_address:port" an SSH forward on that node must target to reach its failover listener
fd_failover_target(){ local a=$1; [ "$a" = 0.0.0.0 ] && a=127.0.0.1; echo "$a:$2"; }
# shell snippet: epoch seconds (with ns) of the LAST line of Firedancer log $1 containing text $2
fd_log_ts_sh(){ echo "tac $(printf %q "$1") 2>/dev/null | grep -m1 -F -- $(printf %q "$2") | awk '{print \$2\" \"\$3\" \"\$4}' | { read -r l && [ -n \"\$l\" ] && date -d \"\$l\" +%s.%N; }"; }   # every set-identity runs under timeout -s KILL (no late, in-flight switches)

# lag = public cluster slot - local slot. 999999 = unknown (fails every check).
lag_of(){ local mine=$1 c
  c=$(cluster_slot) || { echo 999999; return; }     # no public reference = cannot prove "caught up"
  [[ "$mine" =~ ^[0-9]+$ && "$c" =~ ^[0-9]+$ ]] || { echo 999999; return; }
  local d=$((c-mine)); ((d<-50)) && d=999999; ((d<0)) && d=0; echo $d; }

state_get(){ [ -s "$ODS_STATE" ] && python3 -I -c "import json,sys;print(json.load(open(sys.argv[1])).get(sys.argv[2],''))" "$ODS_STATE" "$1"; }
state_put(){ python3 -I -c "import json,sys;json.dump(dict(zip(['provider','id','ip','plan','region','created'],sys.argv[2:])),open(sys.argv[1],'w'))" "$ODS_STATE" "$@"; }
