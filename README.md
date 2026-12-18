<p align="center">
  <img src="assets/logo.png" width="130" alt="Huahua Node Manager">
</p>

<h1 align="center">Huahua Node Manager</h1>

<p align="center">
  Set up and manage a <a href="https://chihuahua.wtf">Chihuahua</a> node from one command:<br>
  snapshot or state sync in minutes, cosmovisor, systemd or Docker, live terminal dashboard.
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-f5c518" alt="License"></a>
  <img src="https://img.shields.io/badge/chain-chihuahua--1-f5c518" alt="chihuahua-1">
  <img src="https://img.shields.io/badge/linux-amd64%20%7C%20arm64-555" alt="Linux amd64 and arm64">
</p>

<p align="center">
  <img src="assets/node.png" width="760" alt="The Huahua Node Manager dashboard">
</p>

## Quick start

```sh
bash <(curl -fsSL https://raw.githubusercontent.com/ChihuahuaChain/huahua-node-manager/main/huahua-node.sh)
```

Choose **Easy**, answer three questions, and a few minutes later you have a node that is:

- synced;
- running under cosmovisor;
- started at boot.

Run the same command again, or `huahua-node`, to open the dashboard.

To read the script before running it:

```sh
curl -fsSLO https://raw.githubusercontent.com/ChihuahuaChain/huahua-node-manager/main/huahua-node.sh
less huahua-node.sh
bash huahua-node.sh
```

## What it does

- **Fast sync:**
  - downloads the latest snapshot from [snapshots.chihuahua.wtf](https://snapshots.chihuahua.wtf), refreshed every 12 hours: a synced node in about a minute;
  - or restores the state from the network peers with state sync.
- **Verified downloads:** the `chihuahuad` release, cosmovisor and the genesis are checked against their sha256 before use. The snapshot is checked against the sha256 in its own index, which detects a corrupt download but does not authenticate the snapshot host; only chain data is extracted from it.
- **Automatic upgrades:** an hourly check prepares the upgrade scheduled by governance, and cosmovisor switches the binary at the upgrade height. It can be turned on and off at any time; `huahua-node upgrade` prepares an upgrade by hand, even while its proposal is still in voting.
- **Two ways to run:** a systemd service, or a Docker container (`docker compose`, host network).
- **Networking:**
  - finds live peers and picks free ports;
  - announces the public IP;
  - opens the P2P port on ufw or firewalld;
  - checks from the internet that the port is reachable.
- **Existing nodes:** finds a node already running on the machine (systemd, Docker or started by hand) and manages it. It can move it under cosmovisor.
- **Validators:** a guided `create-validator`, from the key to the broadcast. It always asks before sending.
- **Live dashboard:** block, sync, peers and logs in the terminal, with the node actions one key away.

## The dashboard

On a terminal, `huahua-node` opens a full screen dashboard. The logo and the node state stay on top; six tabs sit below.

| Tab | Shows | Actions |
|---|---|---|
| **1 Node** | name, type, directory, version, cosmovisor, ports, disk | start, stop, restart, add cosmovisor, full status |
| **2 Sync** | block, network height, blocks behind, speed, progress bar, time left, state sync phase | restart from the snapshot (state sync nodes) |
| **3 Logs** | the live node log, errors in red and warnings in yellow | |
| **4 Upgrade** | running version, scheduled upgrade with whether its binary is prepared and the blocks left, upgrade proposals in voting, binaries prepared for cosmovisor, automatic upgrades on/off with the last and next check | live consensus view (votes and voting power on the current block), prepare the scheduled upgrade (or the one in voting), turn automatic upgrades on or off |
| **5 Validator** | operator address, state (active, not in the active set, jailed, tombstoned), voting power, missed blocks | create the validator, unjail it |
| **6 Setup** | | set up another node, uninstall |

Keys:

- `←` `→`, `Tab` or `1`…`6` switch tabs;
- `↑` `↓` and `Enter` run an action;
- `r` refreshes;
- `q` quits.

Steps that ask questions run on the normal screen, then come back to the dashboard.

<p align="center">
  <img src="assets/sync.png" width="49%" alt="Sync tab">
  <img src="assets/logs.png" width="49%" alt="Logs tab">
</p>

## Setup

<p align="center">
  <img src="assets/wizard.png" width="620" alt="The setup">
</p>

**Easy** asks for the node type, systemd or Docker, and the node name. **Advanced** asks for every option below.

| Option | Default | Choices |
|---|---|---|
| Node type | full node | full node, validator |
| Runs with | systemd service | systemd service, Docker |
| Directory | `~/.chihuahuad` | any path |
| Sync | snapshot | snapshot, state sync |
| Pruning | pruned: keep the last 100 states | pruned, default, everything, nothing, custom |
| Blocks to keep (`min-retain-blocks`) | all | any number |
| Transaction indexing | on for full nodes, off for validators | on, off |
| P2P interface | all interfaces | each interface of the machine |
| Ports | 26656 / 26657, or the first free offset | offset of 1000, 2000… |
| RPC | this machine only | this machine, the network |
| REST API and gRPC | off | on, off |
| Minimum gas price | `500uhuahua` | any price |
| Cosmovisor | on | on, off |

The setup runs in eight steps:

1. **System check:** installs the missing tools (`curl`, `jq`, `lz4`) and checks CPU, RAM and disk.
2. **Settings:** the options above.
3. **Summary:** shows every choice and asks to proceed.
4. **Binaries:** downloads and verifies `chihuahuad` and cosmovisor.
5. **Configuration:** writes `config.toml`, `app.toml` and `client.toml`, with peers, ports, pruning and gas price.
6. **Chain state:** downloads the snapshot, or prepares the state sync.
7. **Service:** starts the systemd service or the container.
8. **Checks:** RPC and P2P port, then live sync progress until the node is in sync.

**If the sync stalls.** With no progress for 5 minutes, or on `Ctrl-C` while watching, the setup asks what to do:

- keep watching;
- let the node sync in the background;
- restart from the snapshot;
- abort and remove everything it downloaded.

**sudo.** The systemd service needs `sudo` once. The setup explains why and asks for the password. If `sudo` fails it offers to try again, or to run the node with Docker instead.

**Replacing a node.** When the node directory already exists, the setup asks before replacing it. The keys and the node identity are kept. Whatever runs that directory, service or container, is stopped first.

**A second node.** When `chihuahuad.service` (or the `chihuahuad` container) already runs a node in another directory, the new node gets the next free name, `chihuahuad-2`, and the first node is left alone. The manager keeps track of one node per user, the last one set up; the others are still found when they run.

## Existing nodes

When a node is already on the machine, `huahua-node` shows it and offers the actions on it.

It detects, for the user running it:

- the nodes it installed, running or not;
- any `chihuahua-1` node of this user running as a systemd service, as a Docker container, or started by hand;
- a node of this user in `~/.chihuahuad` that is not running (name and ports from `config.toml`, and the systemd unit that runs that directory, if any).

Nodes of other networks, and nodes of other users, are ignored: run `huahua-node` as the user of the node to manage.

**Add cosmovisor** puts an existing node under cosmovisor:

- it keeps the start flags of the current command;
- it backs up the systemd unit;
- it respects the `upgrade-info.json` left by past upgrades, so cosmovisor does not apply an old upgrade again;
- a node started by hand becomes a systemd service.

## Commands

| Command | |
|---|---|
| `huahua-node` | the dashboard on a terminal, the setup otherwise |
| `huahua-node install` | the step by step setup |
| `huahua-node status` | height, sync, peers, version, disk, scheduled upgrade, upgrade proposals in voting, automatic upgrades |
| `huahua-node watch` | live sync progress |
| `huahua-node consensus` | live votes and voting power on the current block: who is still missing for the 2/3 |
| `huahua-node logs` | follow the node log |
| `huahua-node upgrade [tag [name]]` | fetch the binary of the scheduled upgrade (or of the one in voting) into cosmovisor |
| `huahua-node auto-upgrade [on\|off\|status]` | turn the automatic upgrades on or off, or show their state |
| `huahua-node node-update [tag\|--rollback]` | install a later `chihuahuad` release of the same line in place, or go back to the previous binary |
| `huahua-node validator` | create the validator |
| `huahua-node unjail` | unjail the validator, once the cause of the jailing is fixed |
| `huahua-node uninstall` | remove the node, backing up the keys first |
| `huahua-node update` | update the Huahua Node Manager itself to the latest release |
| `huahua-node version` | print the version |
| `huahua-node help` | usage and variables |

The manager installs itself as `/usr/local/bin/huahua-node` (or `~/.local/bin/huahua-node` without sudo) the first time it runs.

At every start it checks the [latest release](https://github.com/ChihuahuaChain/huahua-node-manager/releases/latest). When a newer one is out it asks whether to update, then downloads it, checks its sha256 and restarts on it. `HUAHUA_NO_UPDATE=1` skips the check, and `HUAHUA_AUTO_UPDATE=1` updates without asking (for scripts). Without a terminal it only prints a notice.

## Unattended installs

Every question can be answered with an environment variable. `HUAHUA_YES=1` takes the default for the rest.

```sh
# a full node with Docker, on the first free ports
HUAHUA_YES=1 INSTALL_TYPE=docker MONIKER=my-node \
  bash huahua-node.sh install

# a validator, systemd service, no transaction index, custom pruning
HUAHUA_YES=1 NODE_ROLE=validator MONIKER=my-validator \
  SETUP_MODE=advanced PRUNING=custom KEEP_RECENT=1000 PRUNE_INTERVAL=10 INDEXER=null \
  bash huahua-node.sh install

# RPC open to the network, REST API and gRPC on this machine, synced with state sync
HUAHUA_YES=1 MONIKER=my-rpc SETUP_MODE=advanced SYNC=statesync \
  RPC_PUBLIC=yes API=yes INDEXER=kv \
  bash huahua-node.sh install
```

Without a terminal, the systemd mode needs `sudo` without a password. Otherwise use `INSTALL_TYPE=docker`.

Setup variables:

| Variable | Values |
|---|---|
| `SETUP_MODE` | `easy`, `advanced` |
| `NODE_ROLE` | `full`, `validator` |
| `INSTALL_TYPE` | `native`, `docker` |
| `MONIKER` | node name |
| `NODE_HOME` | node directory |
| `COMPOSE_DIR` | Docker compose directory, default `~/chihuahua-node` |
| `SYNC` | `snapshot`, `statesync` |
| `PRUNING` | `pruned`, `default`, `everything`, `nothing`, `custom` (with `KEEP_RECENT`, `PRUNE_INTERVAL`) |
| `MIN_RETAIN_BLOCKS` | number, `0` keeps every block |
| `INDEXER` | `kv`, `null` |
| `LISTEN_IP` | P2P listen address |
| `PORT_OFFSET` | `auto`, `0`, `1000`, … |
| `EXTERNAL_IP` | address announced to peers |
| `RPC_PUBLIC` | `yes`, `no` |
| `API` | `yes`, `no` |
| `MIN_GAS_PRICE` | e.g. `500uhuahua` |
| `COSMOVISOR` | `yes`, `no` |
| `AUTO_DOWNLOAD` | `yes`, `no`: cosmovisor downloads upgrade binaries by itself |
| `AUTO_UPGRADE` | `yes` (default with cosmovisor and systemd), `no`: the hourly check that prepares scheduled upgrades |

Behaviour variables:

| Variable | Effect |
|---|---|
| `HUAHUA_YES=1` | take the defaults, never wait for an answer |
| `HUAHUA_REPLACE=1` | replace an existing node directory (keys are kept) |
| `HUAHUA_ACTION` | one action on the node found: `status`, `watch`, `logs`, `start`, `stop`, `restart`, `cosmovisor`, `upgrade`, `auto-on`, `auto-off`, `validator`, `uninstall`, `setup` |
| `HUAHUA_SYNC_ACTION` | when the sync stalls: `wait`, `background`, `snapshot`, `abort` |
| `STALL_SECS` | seconds without progress before asking, default `300` |
| `HUAHUA_PLAIN=1` | no full screen dashboard |
| `HUAHUA_SNAPSHOT_URL` | another snapshot server |
| `HUAHUA_REST_APIS` | the public REST APIs used for the chain queries when the node binary cannot be run by this user and the node's own API is off |

## Upgrades

Chain upgrades are decided by governance: a software upgrade proposal names the upgrade (for example `v10.0.0`) and the block height where it happens. When the proposal passes, the upgrade is **scheduled**. At that height every node stops, and must restart on the new `chihuahuad`.

With cosmovisor, the switch at the height happens by itself. The node only needs the new binary in `cosmovisor/upgrades/<name>/bin` before the height: preparing it is what the Huahua Node Manager does.

### Automatic upgrades

When automatic upgrades are on, a systemd timer runs `huahua-node auto-upgrade run` every hour (and 5 minutes after boot). Each run:

1. asks the node, or the public REST APIs when it does not answer, whether an upgrade is scheduled;
2. if one is, and its binary is not prepared yet, finds the matching `chihuahuad` release on GitHub, downloads it, checks its sha256 and that it runs, and places it in `cosmovisor/upgrades/<name>/bin`;
3. if none is, only logs the upgrade proposals still in voting: nothing is installed before governance has approved it.

It never restarts the node and never touches the running binary: cosmovisor still does the switch, at the height decided on chain. If the node RPC does not answer, the scheduled upgrade is read from the public REST APIs, so the binary is prepared also for a node that is stopped. If the release is not published yet, the run logs it and tries again an hour later.

Why hourly: an expedited proposal gives only a few hours between the end of the vote and the upgrade height, so a daily check could come too late. Compared with letting cosmovisor download the binary at the height (`AUTO_DOWNLOAD`), the binary is in place and verified hours before, and the upgrade does not depend on GitHub answering at that exact moment.

Turn them on or off at any time:

```sh
huahua-node auto-upgrade on       # install and start the hourly timer
huahua-node auto-upgrade off      # remove the timer: upgrades are prepared by hand again
huahua-node auto-upgrade status   # on or off, last and next check
journalctl -u huahua-node-upgrade-$USER   # what each check did
```

Or from the dashboard: tab **4 Upgrade**, "Turn automatic upgrades on/off".

- New nodes: the setup turns them on when the node uses cosmovisor and the machine has systemd (in the advanced setup you choose; `AUTO_UPGRADE=no` for an unattended install without them).
- Nodes installed before 0.3.2, or adopted nodes: off until you turn them on.
- The timer runs as the user who turned it on, who must be able to write the node directory. The units are `/etc/systemd/system/huahua-node-upgrade-<user>.{service,timer}`; `huahua-node uninstall` removes them.
- Docker nodes: the timer runs on the host and writes into the node directory mounted in the container.

### By hand

1. `huahua-node status`, and the dashboard, show the scheduled upgrade and the upgrade proposals in voting.
2. `huahua-node upgrade` does the rest:
   - reads the upgrade name from the chain, or from the proposal in voting when nothing is scheduled yet (it asks first: the binary is used only if the proposal passes);
   - finds the matching release, for example `v10` becomes `v10.0.0`;
   - verifies the binary and registers it with cosmovisor.

At the upgrade height the node stops, cosmovisor switches the binary and the node starts again, with no one watching.

```sh
huahua-node upgrade                    # the scheduled upgrade, or the one in voting
huahua-node upgrade v10.0.0 v10.0.0    # a given release for a given upgrade name
```

### Releases that replace the binary in place

Some releases have no upgrade height: a security fix, or a hardened build such as v10.1.2. They are fully compatible with the release the chain is on, and each node installs them on its own. `huahua-node status` says when one is out:

```sh
huahua-node node-update             # download, verify, stop the node, replace the binary, start it
huahua-node node-update --rollback  # go back to the previous binary
```

Only a later release of the same line is accepted (v10.1.1 to v10.1.2, not to v10.2.0 or v11.0.0): anything else is a chain upgrade and goes through `huahua-node upgrade`. The binary is replaced while the node is stopped, the data directory and the signing state are not touched, and the previous binary is kept next to the new one. A validator misses a few blocks during the restart. It works for systemd and Docker nodes, with or without cosmovisor.

### Watching the upgrade

At the upgrade height the chain stops until **more than 2/3 of the voting power** (66.7%) runs the new binary and precommits the next block. The **Consensus** view, from the Upgrade tab or with `huahua-node consensus`, follows it live:

- block, round and step of the consensus, and for how long;
- the voting power that has prevoted and precommitted, as bars with the 2/3 mark, and what is still missing;
- the validators that have not voted yet, by voting power, with their names.

It reads `/consensus_state` from this node and, while the node is restarting on the new binary, from the public RPCs. Validator names are cached in `~/.huahua-node.validators` while the node is up, so they are there during the halt. The same view shows why a chain is halted at any other time.

## Becoming a validator

1. Set up a node as **Validator**, or use a synced full node.
2. Run `huahua-node validator`, or open the **Validator** tab.
3. The guide:
   - waits for the node to be in sync;
   - creates or recovers the key, in a password protected `file` keyring in the node directory;
   - shows the address and waits for funds: at least 601 HUAHUA, 600 of which stay aside for the transaction fee (at the chain's gas price a transaction costs a few hundred HUAHUA; what is not spent stays in the account);
   - asks for the self-delegation, commission, website, identity and contact;
   - writes `validator.json`, shows the transaction and asks before broadcasting it.

Back up `config/priv_validator_key.json` offline, and never run the same key on two nodes.

Afterwards the dashboard header, the Validator tab and `huahua-node status` show the validator's state: active, not in the active set, jailed or tombstoned, with the blocks missed in the current signing window. A validator jailed for downtime comes back with `huahua-node unjail` (or from the Validator tab) once the node is in sync and signing again.

## Files

| Path | |
|---|---|
| `~/.chihuahuad` | node directory: `config`, `data`, `cosmovisor`, `bin` |
| `/etc/systemd/system/chihuahuad.service` | the systemd service |
| `~/chihuahua-node/docker-compose.yml` | the Docker setup |
| `~/.huahua-node.env` | the settings of the installation |
| `~/chihuahua-backup-<date>` | key backups made before a replace or an uninstall |

## Security

- Every download is checked against its sha256 before it is used. The snapshot's sha256 comes from the same host as the snapshot, so it proves integrity, not origin: the extraction accepts only regular files and directories under `data/`, and the version in the index must be a release tag of `ChihuahuaChain/chihuahua`. Use a snapshot host you trust, or state sync.
- Keys never leave the machine. A replace or an uninstall backs them up to a `chmod 700` directory first.
- `sudo` is only needed for the systemd service, the missing packages and the firewall port. The Docker mode runs as the current user.
- The validator transaction is shown in full and sent only after an explicit yes.

## Troubleshooting

**No peers.** Outbound TCP may be blocked. Or another node is already running behind the same public IP: peers refuse a second connection from the same address.

**P2P port not reachable from the internet.** Forward the port on the router or firewall. The node syncs without it, but gets no inbound peers.

**State sync does not progress.** From the Sync tab, or from the question the setup asks, restart from the snapshot.

**Empty Logs tab (systemd).** Reading the journal needs the `systemd-journal` group:

```sh
sudo usermod -aG systemd-journal $USER
```

**Docker permission denied.** Add the user to the `docker` group:

```sh
sudo usermod -aG docker $USER
```

Log in again after either `usermod`.

## Requirements

| | |
|---|---|
| System | Linux, amd64 or arm64 |
| Runs with | systemd and sudo, or Docker with the compose plugin |
| Recommended | 4 CPU, 8 GB RAM, 50 GB of free disk |
| Tools | `bash`, `curl`, `jq`, `lz4`, `tar`: missing ones are installed |

## License

[Apache License 2.0](LICENSE)
