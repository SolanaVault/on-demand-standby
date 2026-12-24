# on-demand-standby

**Zero-downtime maintenance for a single Solana validator, Agave or Firedancer, with a standby you rent by the hour.**

Commands: `ods` (**o**n-**d**emand **s**tandby) and `ods-swap`. A community tool provided by
Rockooor and the Vault. Battle-tested on mainnet on **mesh**, with real swaps of its staked identity
key (`meshRrDTME9cL2FSQ9E56EncfkZ7vL8apwcCFsw3o6Y`).

You run one validator. Before you take it down (an upgrade, a reboot, a disk swap, anything) you run
**`ods failover`**:

1. it rents a bare-metal server by the hour (only server types that are **in stock right now** and
   **proven to work** with your client),
2. sets it up automatically as a node of **your client, with your exact binary and configuration**
   (Agave: your `agave-validator` build and running command line; Firedancer: your binary and TOML),
   on a throwaway identity,
3. waits until it has caught up with the cluster and rehearses an identity switch on it with
   throwaway keys,
4. moves your **staked identity**, with its fresh vote history, to it.

Now the standby votes and you do whatever you need on your primary. **What happens in between is
up to you; ods does not touch your primary.** The only requirement: when you are done, the
primary's validator is running again on its **junk** identity (which is what a restart does, see
[Requirements](#requirements)) and has caught up. Then **`ods failback`**:

5. checks that the primary is ready (or waits for it with `--wait`),
6. moves the staked identity back, shreds the key copy on the standby and verifies that,
7. deletes the rented server and verifies it is gone.

A typical maintenance window costs **one to two euros** (one hour of a server). No second validator
machine is needed for planned maintenance.

**Voting gap per swap** (measured on mainnet, Nov/Dec 2026):

| Client (primary and standby) | Gap | Measured how |
|---|---|---|
| Firedancer, native handoff (`FD_NATIVE_FAILOVER=1`, v26.11.2) | **0.15–0.16 s, no missed slot** | holder's "switching the identity" -> taker's "promotion success", from both validators' logs; the old voter's last vote was slot N, the new one voted from N+1 |
| Agave (Jito-Agave 4.4.0) | 0.6–1.1 s | votor log lines of both validators |
| Firedancer, set-identity (FireBAM v26.10.8, v26.11.2) | 2.8–4.4 s | wall clock from "old voter to junk" to "new voter staked" |

Example (Firedancer primary, a real run; some lines left out):

```
$ ods failover --yes
[10:54:58] creating cherry amd-threadripper-pro-7965wx in LT-Siauliai (~1.676/h)
[11:05:29] delivered in 10 min: 198.51.100.7
[11:05:31] firewall loaded (SSH only from 203.0.113.10); waiting for confirmation
[11:05:36] endpoints: jito: region frankfurt (29.5 ms; ... measured: frankfurt=29 amsterdam=36 ...)
...
[11:29:34] 3/5 primary: switch to junk (voting stops)
[11:29:35] 4/5 fresh vote history -> standby, standby -> STAKED
  voting gap ~3.3 s
[11:30:31] FAILED OVER: standby 198.51.100.7 (...) votes with <staked pubkey>.

$ systemctl restart firedancer        # <- your maintenance: upgrade, reboot, whatever

$ ods failback --wait
[11:37:09] primary ready
[11:37:38] 4/4 primary: switch to STAKED
  voting gap ~2.8 s
  OK standby key shredded (verified)
[11:38:30] server 1075173 deleted (http 204) and gone
```

### Your part, between failover and failback

| Task | Agave primary | Firedancer primary |
|---|---|---|
| Client upgrade | install the new build, restart the validator | install the new binary, restart Firedancer |
| Config change | edit the command line / service file, restart | edit the TOML, restart |
| Reboot / kernel / BIOS | reboot | reboot |
| Longer work | anything; the watchdog alerts after 3 h but never deletes a standby that votes | same |

In every case the validator must come back on its own (systemd) and on its **junk** identity:
Agave with `--identity` pointing at the junk key, Firedancer with `[paths] identity_key` = junk key.
The standby keeps running the *old* build meanwhile (it was shipped at failover).

Failback always returns to the machine `failover` was run on. Moving to a *new* primary server is
not automated yet (set up the new box, then `ods-swap` from it; open an issue if you need this).

## Status

**Early but real.** Both clients have been run against mainnet under Alpenglow with real staked
swaps, each on one validator so far:

| Primary → standby | Status |
|---|---|
| Agave → Agave (Jito-Agave 4.4.0) | **Proven**: failover, primary restart, failback with the staked key |
| Firedancer → Firedancer (FireBAM v26.10.8) | **Proven**: several full maintenance runs with the staked key |
| Firedancer → Firedancer, native handoff (v26.11.2, `FD_NATIVE_FAILOVER=1`) | **Proven**: full failover/failback with the staked key (Dec 2026), gaps 0.15 s / 0.16 s |
| Agave → Firedancer | Works in principle; the vote history crosses clients. Agave → Firedancer has been used on mainnet, **Firedancer → Agave has not** (failback). Prove it on testnet first |
| Firedancer → Agave | **Untested**: `STANDBY_AGAVE_BIN` + `STANDBY_AGAVE_ARGS_FILE`. Agave 4.5 loads Firedancer v26.11 vote-history files (offline check); no mainnet swap yet |

Read [SAFETY.md](SAFETY.md) before using it on a staked validator. Report security issues privately, see [SECURITY.md](SECURITY.md).

## Qualified servers

Only qualified types are rented. Server types are qualified **per standby client**, because the
clients need different hardware and setups: each one was **actually tested** with `ods qualify`
(or a full real maintenance run): delivered, set up automatically, caught up, swap rehearsal with
throwaway keys, timed cold restart, deleted. Same plan = same hardware, so a plan proven in one
region is allowed in every region where the provider offers it.

### Firedancer standby

<!-- QUALIFIED-TABLE-FIREDANCER:BEGIN -->
| Provider | Plan | CPU | RAM | Disks | €/h | Regions | Evidence |
|---|---|---|---|---|---|---|---|
| cherry | `amd-epyc-9275f` | AMD EPYC 9275F (24c/48t, 4.10 GHz) | 384 GB | 2x NVMe 1TB + 2x NVMe 2TB | 1.50 | DE-Frankfurt, JP-Tokyo, LT-Siauliai, NL-Amsterdam, SG-Singapore | qualified 2026-11-24 in LT-Siauliai: delivered 14 min, cold restart 157 s; 2026-11-24 real failover/failback (LT): delivered 13 min, caught up 153 s, gaps 4.0 s / 4.4 s |
| cherry | `amd-threadripper-pro-7965wx` | AMD Threadripper PRO 7965WX (24c/48t, 4.20 GHz) | 512 GB | 2x NVMe 1TB + 2x NVMe 4TB | 1.68 | DE-Frankfurt, JP-Tokyo, LT-Siauliai, NL-Amsterdam, SE-Stockholm, US-Chicago | qualified 2026-11-23 (LT): delivered 10-12 min, cold restart 137 s, 4 real staked swaps + 1 full maintenance; 2026-11-25 full maintenance (ods): delivered 10 min, gaps 3.3 s / 2.8 s; 2026-12-06 native handoff (ods, NL-Amsterdam): delivered 10 min, gaps 0.15 s / 0.16 s |
| cherry | `amd-threadripper-pro-7975wx` | AMD Threadripper PRO 7975WX (32c/64t, 4.00 GHz) | 768 GB | 2x NVMe 1TB + 2x NVMe 4TB | 2.14 | DE-Frankfurt, JP-Tokyo, LT-Siauliai, NL-Amsterdam, SE-Stockholm, US-Chicago | qualified 2026-11-24 in DE-Frankfurt: delivered 11 min, cold restart 286 s |
| cherry | `amd-epyc-9575F` | AMD EPYC 9575F (64c/128t, 3.30 GHz) | 384 GB | 2x NVMe 1TB + 2x NVMe 3TB | 2.31 | DE-Frankfurt, JP-Tokyo, LT-Siauliai, NL-Amsterdam, SE-Stockholm, SG-Singapore, US-Chicago | qualified 2026-11-24 in LT-Siauliai: delivered 13 min, cold restart 140 s (128 threads) |
| aws | `r8id.12xlarge` | Intel Xeon 6 (Granite Rapids) (24c/48t, 3.90 GHz) | 384 GB | 1x NVMe 2.85TB | 3.67 | ap-northeast-1, ap-south-1, ap-southeast-2, ca-central-1, eu-central-1, eu-north-1, eu-west-1, eu-west-2, us-east-1, us-east-2, us-west-2 | qualified 2026-12-23 in us-east-1: delivered 1 min, caught up 6.5 min after the order, cold restart 322s, lag max 8 slots over 10 min |
<!-- QUALIFIED-TABLE-FIREDANCER:END -->

### Agave standby

<!-- QUALIFIED-TABLE-AGAVE:BEGIN -->
| Provider | Plan | CPU | RAM | Disks | €/h | Regions | Evidence |
|---|---|---|---|---|---|---|---|
| cherry | `amd-epyc-9354p` | AMD EPYC 9354P (32c/64t, 3.25 GHz) | 192 GB | 2x NVMe 1TB | 0.94 | DE-Frankfurt, LT-Siauliai, NL-Amsterdam, SE-Stockholm, SG-Singapore, US-Chicago | qualified 2026-12-18 in US-Chicago by hand (rehearsal + cold restart, not ods qualify), cold restart 689s; 188 GiB RAM: needs STANDBY_MIN_RAM_GIB<=180 |
| cherry | `amd-threadripper-pro-7965wx` | AMD Threadripper PRO 7965WX (24c/48t, 4.20 GHz) | 512 GB | 2x NVMe 1TB + 2x NVMe 4TB | 1.68 | DE-Frankfurt, JP-Tokyo, LT-Siauliai, NL-Amsterdam, SE-Stockholm, US-Chicago | qualified 2026-11-25 in LT-Siauliai, cold restart 352s |
| cherry | `amd-threadripper-pro-7975wx` | AMD Threadripper PRO 7975WX (32c/64t, 4.00 GHz) | 768 GB | 2x NVMe 1TB + 2x NVMe 4TB | 2.14 | DE-Frankfurt, JP-Tokyo, LT-Siauliai, NL-Amsterdam, SE-Stockholm, US-Chicago | qualified 2026-11-25 in DE-Frankfurt, cold restart 312s |
| cherry | `amd-epyc-9575F` | AMD EPYC 9575F (64c/128t, 3.30 GHz) | 384 GB | 2x NVMe 1TB + 2x NVMe 3TB | 2.31 | DE-Frankfurt, JP-Tokyo, LT-Siauliai, NL-Amsterdam, SE-Stockholm, SG-Singapore, US-Chicago | qualified 2026-11-25 in DE-Frankfurt, cold restart 190s |
| aws | `r8id.12xlarge` | Intel Xeon 6 (Granite Rapids) (24c/48t, 3.90 GHz) | 384 GB | 1x NVMe 2.85TB | 3.67 | ap-northeast-1, ap-south-1, ap-southeast-2, ca-central-1, eu-central-1, eu-north-1, eu-west-1, eu-west-2, us-east-1, us-east-2, us-west-2 | qualified 2026-12-23 in us-east-1: delivered 1 min, caught up 12 min after the order, cold restart 468s, lag max 5 slots over 10 min |
<!-- QUALIFIED-TABLE-AGAVE:END -->

"Cold restart" = the standby's validator restarted with no local snapshot until caught up, snapshot
from [snappie.sh](https://snappie.sh). Delivery times are what Cherry needed for that order (Cherry
quotes 15–30 minutes for in-stock standard plans). The tables are generated from
[config/candidates.conf](config/candidates.conf) (Firedancer) and
[config/candidates-agave.conf](config/candidates-agave.conf) (Agave) by `tools/render-qualified.py`.
An Agave primary with a Firedancer standby uses the Firedancer table.

Types listed as `no` there are eligible on paper but not yet tested. **The community is very
welcome to add qualified types**: run `ods qualify` and open a pull request with the evidence line
(see [CONTRIBUTING.md](CONTRIBUTING.md)). The more types are qualified, the more likely one is in
stock when you need it.

## Providers

| Provider | Status |
|---|---|
| [Cherry Servers](https://www.cherryservers.com) | **Working.** Hourly billing, API with live per-region stock. Most qualified types above. |
| [AWS EC2](https://aws.amazon.com/ec2/) | **Working.** Qualified with both clients (throwaway keys; not yet used in a real failover). Last resort when no other provider has stock, see [AWS](#aws). |
| [Vultr](https://www.vultr.com) bare metal | **Implemented, untested.** New Vultr accounts have a monthly-fee limit below the price of one bare-metal server, and Vultr declined to raise it for an account without history with them. The API calls were verified up to that refusal. If you have an established Vultr account, please qualify a plan and send a PR. |

Adding a provider = one file `lib/provider-NAME.sh` implementing six functions
(`_enabled`, `_stock`, `_create`, `_state`, `_destroy`, `_list_tagged`; see
[lib/provider-cherry.sh](lib/provider-cherry.sh)). PRs for other hourly bare-metal providers are welcome.

### AWS

AWS rarely runs out of servers, but costs more, and it bills **outbound traffic** (about $0.09/GB in
the US and EU, far more in some regions) on top of the hourly price that `ods stock` shows. A voting
standby can send tens of GB per hour. ods therefore tries AWS only after every other provider
(`STANDBY_LAST_PROVIDERS`), with its own price cap (`AWS_MAX_PRICE_PER_HOUR`).

1. **Quota:** in Service Quotas > Amazon EC2, request at least 48 vCPUs for "Running On-Demand
   Standard (A, C, D, H, I, M, R, T, Z) instances", in every region you want to use. New accounts
   often start far below that.
2. **IAM user** (not a role: ods runs outside AWS) without console access. Give it only the policy
   [config/aws-iam-policy.json](config/aws-iam-policy.json): rent the two listed server types, and
   delete or change only what is tagged `role=ods`. Create an access key for it.
   Add a second inline policy so that the key works only from your primary's public IP (several
   primaries: one user and key each, so that one can be revoked alone):
   ```json
   {"Version":"2012-10-17","Statement":[{"Sid":"OnlyFromThisPrimary","Effect":"Deny","Action":"*","Resource":"*",
     "Condition":{"NotIpAddress":{"aws:SourceIp":"192.0.2.10/32"}}}]}
   ```
   Without it, a leaked key can rent as many of these servers as your quota allows.
3. **Seal the key** as one line, `ACCESS_KEY_ID:SECRET_ACCESS_KEY`, without writing it to disk:
   ```bash
   sudo sh -c 'umask 077; cat > /dev/shm/aws-key'     # paste the line, Enter, Ctrl-D
   sudo svi seal --secret aws-access-key /dev/shm/aws-key --remove-plaintext
   ```
4. `ods qualify aws r8id.12xlarge us-east-1`

Each region needs its default VPC (every account has one unless it was deleted). ods creates one
security group per validator there and leaves it in place; it costs nothing.

## Requirements

**Both clients:**
- The validator **starts on a junk (unstaked) identity**. The staked keypair lives in a separate
  root-only file in RAM (`PRIMARY_STAKED_KEY`, held by svi) and is applied at runtime with `set-identity`. This is what
  makes every restart safe: a node always comes back unstaked. Consequence: after a restart
  *outside* ods you switch to the staked key yourself.
- Your service manager restarts the validator on failure: after your maintenance it must come back
  by itself for `failback`.
- `python3` ≥ 3.11, `curl`, `ssh`, `tar`; an API token of a supported provider.
- [svi](https://github.com/SolanaVault/sealed-validator-identity) holding the staked key and the
  provider tokens (see [Keys and tokens](#keys-and-tokens)).
- `ods doctor` checks all of this and changes nothing.

**Agave primary** (`PRIMARY_CLIENT=agave` and the `AGAVE_*` settings in `ods.conf`). Developed
against Jito-Agave v4.4.0; every subcommand and flag used was checked against that binary's `--help`
and source.
- `--identity` points at a junk keypair (a symlink to one is fine, but nothing may ever point it at
  the staked key). The staked key is given to the validator over the admin socket, on stdin
  (`authorized-voter add`, then `set-identity`). Agave does not vote on a junk identity (votor
  "hot spare"). `ods doctor` checks what the running process's `--identity` points to now.
- The validator writes a readable `--log` file: a swap confirms in it that votor really stopped
  voting as the old identity before the vote history is copied.
- **Admin socket**: ods runs as root but calls `agave-validator --ledger <AGAVE_LEDGER> ...` as the
  owner of `<ledger>/admin.rpc` (the agave CLI cannot use the socket as root).
- **Local RPC** (`AGAVE_RPC_URL`, default `http://127.0.0.1:8899`): caught-up check (finalized slot).
- **Safe window**: `wait-for-restart-window --min-idle-time AGAVE_MIN_IDLE_MIN` (minutes; it also
  requires delinquent stake ≤ 5 % and a healthy node).
- **Vote history**: Agave reads `<ledger>/vote_history-<pubkey>.bin` (there is no
  `--vote-history-file`). The incoming file is installed there (the previous one is kept as
  `….bin.ods-replaced`) and `set-identity` is called without `--do-not-require-vote-history`, so
  Agave refuses the switch, and changes nothing, if it cannot load it; the swap then restores the
  previous voter automatically.

**Firedancer primary** (`PRIMARY_CLIENT=firedancer`, the default). Tested with FireBAM v26.10.8
(Ubuntu 26.04) and Firedancer v26.11.2 (Ubuntu 24.04).
- `[paths] identity_key` in your TOML points to the junk key.
- ods talks to it with `firedancer get-identity / set-identity / wait` using your config file; it
  does not care how you run it (systemd, script, ...). The vote history is handed over with
  `set-identity --vote-history-file`.
- Its systemd unit must run `ods-fd-junk-vh` before every start (`ods doctor` checks it and prints
  the line). After a failback the junk key's `vote_history-<junk>.bin` has been renamed to `.bak`,
  and votor refuses to boot on the junk key without it: without the guard, any restart (crash,
  reboot, needrestart after an upgrade) crash-loops. See SAFETY.md, "Lessons".
  ```ini
  ExecStartPre=/usr/local/sbin/ods-fd-junk-vh --config <your.toml> --junk <junk pubkey> --staked <STAKED_PUBKEY>
  ```
- Optional `AUTO_RESTAKE=1`: a primary that restarted while it voted switches itself back to the
  staked key once it has caught up and no votes have been seen on chain for ~1 min. A deliberate
  switch to junk is never undone; `touch /var/lib/ods/no-restake` pauses it (SAFETY.md, "Auto-restake").
  Firedancer and Agave primaries; on Agave the validator `--log` must be readable (logrotate:
  keep `delaycompress`), since a restart is told from a deliberate switch by votor's log lines.
- **Native handoff (`FD_NATIVE_FAILOVER=1`, Firedancer v26.11+ on both nodes, recommended):** the
  switch itself is Firedancer's coordinated failover instead of two `set-identity` calls. The node
  that takes the identity runs `firedancer failover promote`; the two validators authenticate each
  other with the identity key, the old holder steps down at a safe point and sends its final vote
  history, the new one adopts it and votes. ods reaches the other node's failover listener through
  an SSH port forward, so port 8010 stays closed on both nodes. Needs `[failover] enabled = true`
  and `boot_to_standby = false` in your TOML (`ods doctor` checks both). Every ods check before and
  after the switch stays the same. Measured on mainnet (v26.11.2, primary and standby
  ~240 ms apart): **0.15–0.16 s** from the holder stepping down to the taker's promotion, with no voted slot lost,
  vs ~4 s with `set-identity` (most of that is the CLI's start-up time, ~0.6 s per call).

**Standby (rented):** chosen and verified automatically: enough threads and RAM for the client
(Firedancer: ≥ 48 threads, ≥ 240 GiB; Agave: ≥ 360 GiB by default, `STANDBY_MIN_RAM_GIB`), the CPU
features your binary needs, ≥ 900 GB + 500 GB free disk, Ubuntu with glibc ≥ 2.38. The OS disks are
never touched; data disks are found by "whole disk, no partitions, no signature, not mounted".
Plans with only two disks (< 2 TB each) are ordered with a 50 GB OS partition
(`CHERRY_OS_PARTITION_GB`); the setup then *adds* one data partition in the unallocated space
behind the existing partitions (GPT only, table backed up first) and never modifies existing ones.
**This 2-disk path is experimental**: no 2-disk plan has been qualified with it yet.

## Quick start

```bash
# 1. svi: keys and API tokens sealed on disk, plaintext only in RAM (see "Keys and tokens" below)
git clone https://github.com/SolanaVault/sealed-validator-identity /opt/src/svi && sudo /opt/src/svi/install.sh
sudo svi init                                                   # choose the svi passphrase
sudo svi seal /path/to/staked-identity.json --remove-plaintext
sudo svi seal --secret cherry-api-token /path/to/token --remove-plaintext
sudo svi unseal identity                                        # the staked key, into RAM
# 2. ods
git clone https://github.com/SolanaVault/on-demand-standby /opt/src/ods && cd /opt/src/ods
sudo ./install.sh                     # code -> /opt/ods, config skeleton, SSH key, watchdog timer
sudo $EDITOR /etc/ods/ods.conf        # PRIMARY_CLIENT=agave|firedancer and its settings
sudo ods doctor                # checks everything, changes nothing, spends nothing
sudo ods stock                 # qualified types in stock right now, cheapest first
sudo ods failover              # the real thing (svi passphrase, then asks once before renting; run it in tmux/screen)
#   ... your maintenance on the primary ...
sudo ods failback --wait       # waits until the primary is caught up, moves back, deletes the standby
```

Other commands: `status`, `up`, `down`, `qualify PROVIDER PLAN REGION`, `qualify-queue`,
`watchdog`, and `ods-swap {status|to-standby|to-primary|rehearse} HOST [--dry-run]`.

## Keys and tokens

ods requires [svi](https://github.com/SolanaVault/sealed-validator-identity) (sealed-validator-identity).
Two kinds of secrets sit on the primary, and both are worth stealing from a server whose disk your
hosting provider controls (a rescue boot or a disk image reads every file without logging in):

| Secret | Without svi | With svi |
|---|---|---|
| Staked identity | plaintext file on disk, for years | sealed on disk; in RAM (`/run/svi/identity.json`) after `svi unseal`, until reboot |
| Provider API tokens | plaintext files on disk, always | sealed on disk; in RAM **only while a standby is rented** |
| SSH key for standbys (`SSH_SECRET`) | plaintext file on disk: anyone with root here can log in to a standby that holds the staked key | sealed on disk; in RAM only while a standby is rented; under vkt only ods's own `ssh` may read it |

- `ods failover` (and `up`, `qualify`) unseals the provider token(s) it needs, and the staked key if
  it is still sealed: on a terminal svi asks for the passphrase once. Without a terminal (`--yes` in
  the background, timers) ods stops and tells you to run `sudo svi unseal` first.
- When the standby is deleted (`failback`, `down`, a failed failover), ods wipes the tokens from RAM
  again. `ODS_WIPE_TOKENS=0` keeps them until reboot.
- The watchdog alerts when a standby exists but its token is sealed (after a reboot mid-maintenance):
  it can't check or delete that server until you unseal.
- `ods doctor` fails while the staked key or a token is plaintext on disk.
- On the standby nothing changes: the staked key was always in tmpfs only and is shredded on hand-back.

After a reboot of the primary, `sudo svi unseal identity` before anything needs the staked key
(this is also when your validator would come back on its junk key anyway).

**With [vkt](https://github.com/SolanaVault/validator-key-tripwire)** guarding the unsealed key
(`VKT_ALLOW_PRESETS=svi ods`): `ods` and `ods-swap` read the key and the tokens themselves; nothing
they start may, except your validator binary through its own rule. The `ods` preset also locks
`/etc/ods` and the ods checkout while vkt runs, because ods runs what its config says (`ALERT_CMD`,
`FD_BIN`, ...): changing the config takes `sudo vkt disable` first. `ALERT_CMD` always runs as a
separate program, never inside ods.

**Where the staked key may go.** `ods-swap to-standby` sends the key only to the standby ods rented
itself: the server in ods's state file (from `ods up`), which the provider's API must still list as
yours (tagged `ODS_OWNER_TAG`), reached with the host key pinned at its first login
(`StrictHostKeyChecking=yes` from then on). An address passed on the command line is refused. Under
vkt, seal the standby SSH key too, so root on the primary can't simply log in to that standby:

```
sudo svi seal --secret ods-ssh-key /root/.ssh/id_ed25519_ods --remove-plaintext
# /etc/ods/ods.conf:
SSH_SECRET=ods-ssh-key
SSH_KEY_PUB=/root/.ssh/id_ed25519_ods.pub
```

With `SSH_SECRET` set, ods unseals the key for maintenance with the tokens and wipes it with them,
and swaps use one SSH connection per step instead of a shared one (`SSH_MUX=0`): a shared
connection's socket would let any root process run commands on the standby. That costs about one
round trip per remote step. Every ssh call ignores `~/.ssh/config`, `/etc/ssh/ssh_config` and the
global known_hosts file (`-F none`), where root could otherwise switch sharing back on.

## How it works

- **Bundle.** Every run ships what the primary runs *now*, so upgrades carry over automatically:
  - Agave: your `agave-validator` + `solana-keygen`, and a standby command line derived from your
    *running* validator. Identity/vote-account keypairs, all paths, public addresses, port range,
    `--no-snapshot-fetch` and multicast shred receivers (DoubleZero) are removed; the standby
    layout, a junk `--identity` and `--vote-account <VOTE_PUBKEY>` are added. `ods doctor` prints
    the result. Anything it cannot place (another path flag, this host's IP) stops the bundle: list
    it in `STANDBY_AGAVE_DROP_ARGS`, add replacements with `STANDBY_AGAVE_EXTRA_ARGS`. Programs that
    run next to the validator against its ledger (e.g. Harmonic's `harmonic-scheduler`) are found
    automatically and run on the standby too, same binary and arguments
    (`STANDBY_AGAVE_COMPANIONS`). File capabilities (`setcap`) are copied, and so is
    `SOLANA_METRICS_CONFIG`, so metrics reporting goes on while the standby votes
    (`STANDBY_AGAVE_METRICS`).
    With a Firedancer primary there is nothing to mirror: set `STANDBY_AGAVE_BIN` and
    `STANDBY_AGAVE_ARGS_FILE` (a command-line template, checked the same way) instead.
  - Firedancer: your binary, and a standby TOML derived from yours (throwaway identity, standby
    paths, socket network provider, multicast destinations such as DoubleZero dropped).
- **Standby setup** (`standby/standby-init.sh`): hardware check → firewall first (SSH only from
  the primary; automatic rollback unless a new login works) → data disks by discovery, labelled
  and mounted by label → client, sysctl, CPU governor, units → start, wait until caught up. If
  systemd gives up on the validator while it catches up (e.g. a snapshot source stalls), ods
  restarts it up to `CATCHUP_RESTARTS` times. A standby that stops answering SSH for `DARK_MAX_S`
  (120 s) during setup or catch-up - typically null-routed by the provider's DDoS filter - is
  deleted with an alert, and the next candidate is tried (at most `STANDBY_MAX_TRIES` servers). On an Agave standby every
  node operation runs through `ods-node`, which uses the same code (`lib/primary-agave.sh`) as the primary.
- **Swap** (`bin/ods-swap`): wait for a safe window → old voter to junk → copy its vote history →
  new voter `set-identity` with that history and the staked key. Before every staked switch the
  other node must positively report its junk identity. One multiplexed SSH connection per swap.
  Everything client-specific lives in `lib/primary-*.sh` (this machine) and `lib/standby-*.sh`
  (the rented one).
- **Watchdog** (systemd timer): alerts on standbys older than 3 h, deletes unstaked ones older
  than 6 h, never deletes one that is voting.

## The standby mirrors the primary

Whatever block-building setup the primary runs, the standby runs the same, on both clients:
Jito block engine, Jito BAM, Harmonic (Salsa / Samba), other shred relays, or none of them.
Nothing is added and nothing is removed (except multicast destinations such as DoubleZero,
`STANDBY_DROP_MULTICAST`).

Only the *region* changes, and it is **never configured: it is always measured from the box
itself**. During setup the standby pings every region of every provider the primary uses and
re-points that provider's endpoints (block engine, BAM, remote TPU, shred receiver) to the closest
one, all from the same region. Scheme, port and path stay as configured. `ods doctor` runs the same
measurement on the primary and warns when the primary's own config does not use the closest region.
The list of endpoints per region is `config/regional-endpoints.conf` (sources and dates inside; add
providers or regions there). A host under a known provider domain that is not in that list is kept
and reported by `doctor`/`bundle`. Global endpoints (`mainnet.block-engine.jito.wtf`,
`mainnet.bam.jito.wtf`) are left alone. Services that whitelist validator identities (BAM,
Harmonic) see the standby's junk identity until the swap; after the swap the standby connects with
your staked identity like the primary did.

## Snapshots

**Agave standby:** before the first start it downloads the newest full + incremental snapshot from
the servers in `STANDBY_SNAPSHOT_SOURCES` (default: snappie.sh's gossip identity; its current RPC
address is looked up in gossip when the bundle is built) and from `STANDBY_SNAPSHOT_URLS`. If your
command line uses `--known-validator`, the sources are added as known validators, so a later
self-fetch may use them too. No source answers: the validator fetches its own as configured.

**Firedancer standby:** downloads a fresh snapshot on every start from the sources in your TOML,
which the standby inherits (we use [snappie.sh](https://snappie.sh) as the only trusted source:
`[snapshots.sources.gossip] allow_any = false`, `allow_list = ["snappie..."]`), with a raised TCP
receive window (`standby/60-ods-tcp-rmem.conf`).

**Known effect of a single snapshot source:** snappie publishes a new full snapshot every 25,000
slots (~1.5 h), and its incrementals always build on the newest one. If that rollover happens while
a node downloads the previous full snapshot, no matching incremental exists anymore and the start
fails; the next start downloads the new full snapshot and works. A stalled download has the same
effect. A second trusted source reduces it.

## Costs (Cherry, Nov 2026)

1.26–2.31 €/h for qualified types; a maintenance run uses about one hour. `MAX_PRICE_PER_HOUR` caps
what may be rented. A forgotten server is deleted by the watchdog after 6 h (if unstaked).

## Privacy note

The standby runs a config derived from your primary's Agave command line (and its companion
programs' command lines) or Firedancer TOML. Anything in there (RPC or snapshot URLs with tokens,
BAM/relayer settings) is copied to the rented server for the duration of the run. Keep secrets out
of them.

## Not covered

- **Unplanned crashes.** Renting and syncing a standby takes 20 minutes or more; a crashed primary
  restarts faster on its own (systemd). ods is for planned maintenance.
- **Hardware loss of the primary.** Use the same tooling to build a replacement, but that is a
  manual decision.
- **An Agave standby for a Firedancer primary.**

## License

Apache-2.0, see [LICENSE](LICENSE).
