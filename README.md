# Ignition

Dockerized Arma 3 server with AWS EC2 infrastructure and private images in ECR.

## Configuration and Storage

The image includes SteamCMD, not game content or credentials. Default runtime
UID/GID: `10001:10001`. Never run containers sharing writable game storage
simultaneously. Keep committed configuration free of credentials/private
values.
- `/game`: Writable downloads, mods, profiles, and generated runtime files.
- `/config`: Read-only host configuration from `config/`.
  - `server/`: Launcher (`arma3-server.sh`), settings, and `mods.yaml`.
  - `mods/`, `mpmissions/`: Optional local mods and missions.
  - `profiles/`: Defaults seeded only when `/game/profiles` is absent.

Startup updates content, prepares mods/signing keys, copies configuration and
missions, and launches Arma. Fast mode (`-f`) skips game/Workshop updates when
the executable exists; configuration/mod setup and profile seeding still run.

## Local Development

Requires Docker, Make, and a Linux shell. Run from the repository root. Create
`docker.env.local` for a dedicated Steam account:

```dotenv
STEAM_USERNAME=username
STEAM_PASSWORD=password with spaces
TERM=dumb
```

Restrict file permissions to `600`. Root/Docker administrators can read Steam
credentials in stored container configuration, even while stopped. Temporary
SteamCMD credential scripts may survive abrupt termination.

`make build` creates `ignition:local` with your UID/GID for bind mounts.
Rebuild after Dockerfile/script changes; published EC2 images use
`10001:10001`.

```sh
mkdir -p game
docker run --rm --name ignition --env-file docker.env.local \
  --mount "type=bind,source=$PWD/game,target=/game" \
  --mount "type=bind,source=$PWD/config,target=/config,readonly" \
  -p "127.0.0.1:2302-2306:2302-2306/udp" ignition:local
```

Connect at `127.0.0.1:2302` with Docker Desktop's WSL2 backend. Steam Guard may
require authorization. Stop with `docker stop --time 60 ignition`; data
remains.

## EC2 Setup

Requires Bash, Make, AWS CLI, OpenSSH, GNU tar, flock, and Python 3 locally.
Copy `ops/settings.example` to `ops/settings.local`; it is trusted Bash code.
Supply a pinned AMI/image digest, SSH `/32`, Steam file, existing key pair,
hosted zone, and compatible ECR repository. Review account, costs, and
settings. Run `make provision`, then `make deploy`, with a new stack and unused
hostname. Provisioning is create-only: m6i.large, default 100 GiB gp3,
restricted SSH, public UDP 2302–2306, DNS, and repository-scoped pulls. IMDSv2
is not isolation. Deployment requires running EC2; it verifies SSH trust
through AWS, waits for bootstrap, installs dependencies, pulls via the instance
role, and transfers Steam credentials over SSH. Both containers remain stopped;
mode is `update`. Existing installations are refused. Inspect partial failures
before retrying.

## Sessions and Recovery

Run targets individually: `make start` starts EC2, not Arma; `make fast` or
`make update` mirrors configuration and restarts Arma. Host-only config is
deleted; activation failure can leave partial config and Arma stopped. `make
status` shows state, not readiness. `make logs` (default) follows rotated logs;
closing it leaves Arma running. `make stop` gracefully stops EC2. Boot starts
Docker only; no application crash restart. Image/credential changes require
container recreation. Steam credentials remain in root-only
`/etc/ignition/steam.env` and Docker's stored container configuration. Run
`make test`. Backup/restore is manual and untested: preserve all game profiles
while cleanly stopped; restore before first start as `10001:10001`.
Termination/replacement deletes root data; stopped EBS/public IPv4 still cost.
The separate registry survives EC2 deletion; deleting it destroys its images.
