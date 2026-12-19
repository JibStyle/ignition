# Ignition

Dockerized Arma 3 server with AWS EC2 infrastructure and private images in
Amazon ECR.

The operator workflow has been verified on the existing EC2 deployment.
Infrastructure provisioning and application installation remain manual.

## Project Overview

- `cloudformation.yaml`: EC2 host, networking, DNS, and pull-only ECR access.
- `registry.yaml`: Independent private ECR repository stack.
- `Dockerfile`: Debian Bookworm image with SteamCMD and server scripts.
- `scripts/app.bash`: Downloads or updates game files, prepares mods and
  configuration, and launches Arma.
- `config/`: Host-provided server configuration.
- `ops/`: Local operator script, host helper, and example settings.
- `Makefile`: EC2 start/stop, configuration deployment, mode selection, and
  logs.
- `systemd/ignition.service`: Runs the selected existing container on request.
- `verify-host.sh`: Verifies an EC2 SSH host key against its fingerprint
  retrieved through the authenticated AWS API.

The image contains neither Arma 3 nor credentials. It runs as a non-root user,
with default UID/GID `10001`. Build arguments `IGNITION_UID` and `IGNITION_GID`
allow matching a local user's IDs.

### Storage and Configuration

The container uses two bind mounts:

- `/game`: Writable game downloads, mods, and generated runtime files. Managed
  by the container; do not edit manually.
- `/config`: Read-only configuration supplied by the host:
  - `server/arma3-server.sh`: Server launcher; uses `exec` for signal handling.
  - `server/mods.yaml`: Workshop and local mod definitions.
  - `server/server.cfg`: Arma settings.
  - `mods/`: Optional local mods referenced by `mods.yaml`.
  - `profiles/`: Optional defaults seeded only when `/game/profiles` is absent.
  - `mpmissions/`: Optional files copied into `/game/mpmissions`.

Startup normally runs SteamCMD, prepares mods and signing keys, copies
configuration, and launches the server. Passing `-f` skips game and Workshop
updates if `/game/arma3server_x64` exists; preparation still runs.

Never run multiple containers against the same writable game directory. Keep
committed configuration free of credentials and private values.

## Local Development

Requires Docker and a Linux shell, such as Debian under WSL2. Run commands from
the repository root as your normal user.

### Credentials

Create `docker.env.local` for a dedicated Steam account:

```dotenv
STEAM_USERNAME=username
STEAM_PASSWORD=password with spaces
TERM=dumb
```

Values may contain spaces. Do not add shell-style quotes: Docker's `--env-file`
treats them as part of the value. Credentials must be nonempty and cannot
contain double quotes, backslashes, or line breaks.

Restrict access to the file:

```sh
chmod 600 docker.env.local
```

Files matching `*.local` are excluded from Git and the Docker build context.
Root and Docker administrators can still access container credentials,
including those retained in stopped container metadata.

The startup scripts generate an owner-only temporary SteamCMD script, remove it
after use or shell exit, and unset credentials before later preparation and
game startup. Abrupt termination can leave the script in the container.

### Build

Match your host UID/GID for bind-mount access:

```sh
docker build \
  --build-arg IGNITION_UID="$(id -u)" \
  --build-arg IGNITION_GID="$(id -g)" \
  -t ignition:local .
```

Rebuild after changing the Dockerfile or bundled scripts.

### Run

Supply configuration under `./config`, then create the game directory:

```sh
mkdir -p game
```

`./game` is excluded from Git and the Docker build context.

Run in the foreground:

```sh
docker run --rm \
  --name ignition \
  --env-file docker.env.local \
  --mount "type=bind,source=$PWD/game,target=/game" \
  --mount "type=bind,source=$PWD/config,target=/config,readonly" \
  -p "127.0.0.1:2302-2306:2302-2306/udp" \
  ignition:local
```

Steam Guard may require authorization on a new host. SteamCMD authentication
state is not persisted across container recreation.

Ports are published only on the host's loopback address, not to the LAN or
internet. With Docker Desktop's WSL2 backend, connect from Arma 3 on the same
Windows machine using Direct Connect at `127.0.0.1:2302`. Supply the server
password and matching client mods if required.

### Stop

From another terminal:

```sh
docker stop --time 60 ignition
```

Docker allows 60 seconds before forced termination. The container is removed
after exit; the host's `game` and `config` directories remain. Run the same
`docker run` command to start again.

## Operator Commands

For an already-configured EC2 host. Copy `ops/settings.example` to
`ops/settings.local` and customize it. The settings file is sourced as Bash;
keep it trusted and free of Steam credentials.

Requires Bash, Make, AWS CLI, OpenSSH, GNU tar, and flock locally; rsync on
the host.

```sh
make start    # Start EC2 and wait for SSH; does not start Arma
make fast     # Deploy configuration and start/restart Arma with -f
make update   # Deploy configuration and start/restart Arma without -f
make status   # Show EC2 state and, when running, application status
make logs     # Follow logs; disconnecting leaves Arma running
make stop     # Shut down EC2 normally and wait until stopped
```

Plain `make` streams logs. Run targets individually. `fast` and `update`
require running EC2 and always restart the application.

Configuration deployment exactly mirrors the local source, excluding `*~`.
Host-only configuration files are removed. Configuration mirroring does not
modify `/game`; subsequent application startup prepares game files normally.
Links and special files are rejected. Upload and validation precede shutdown,
but activation failures can leave partial configuration and Arma stopped.

These commands do not provision infrastructure or install the application.

## AWS Operations

### Infrastructure and Persistence

`cloudformation.yaml` provisions:

- A VPC, public subnet, internet gateway, and routing.
- An `m6i.large` with a supplied, pinned Amazon Linux 2023 x86-64 AMI.
- SSH restricted to a supplied IPv4 CIDR; public IPv4 UDP ports 2302–2306.
- A gp3 root volume, defaulting to 300 GiB.
- Docker installation on first boot, enabled for subsequent boots.
- An Elastic IP and Route 53 `A` record with a 60-second TTL.
- An instance role allowing authentication and image pulls from one ECR
  repository in the same account and region, without push, delete, or
  secret-reading permissions.

IMDSv2 is required with response hop limit 1. This restricts typical
bridge-network containers from retrieving instance-role credentials; it is not
complete container isolation.

The root volume survives stop/start but is deleted on instance termination. It
holds all application data unless separately backed up.

The template outputs the instance ID and Elastic IP. Its logical resource ID
`Instance` is also used by `verify-host.sh`.

CloudFormation installs Docker but does not deploy the application. It neither
waits for Docker installation nor reports bootstrap failure as a stack
deployment failure.

### Registry

`registry.yaml` creates an independent private ECR repository and outputs its
name and URI. It uses mutable tags, including `latest`; overwriting a tag can
leave untagged images consuming storage. Automatic image cleanup is not
configured.

Deleting the registry stack deletes its repository and all images. Deleting the
EC2 stack does not delete this separate registry stack.

Published images use UID/GID `10001`. Deploy images by digest for
reproducibility.

### Provision the Host

Requires:

- Configured AWS credentials and region.
- An existing EC2 SSH key pair in that region.
- An existing ECR repository in the deployment account and region.
- An existing Route 53 public hosted zone.
- Permission to create the template's resources, including IAM resources, and
  pass the instance role to EC2.

Deployment creates billable resources and a public DNS record. The public IP
lookup below contacts `checkip.amazonaws.com`.

Look up an Amazon Linux 2023 x86-64 AMI:

```sh
aws ssm get-parameter \
  --name \
    "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64" \
  --query "Parameter.Value"
```

Save the returned ID rather than resolving it on every deployment. Changing the
AMI replaces the instance and deletes its root volume. Back up required data
before any replacement.

Replace the placeholders:

```sh
STACK_NAME="my-project"
KEY_NAME="your-ec2-key-pair"
HOSTED_ZONE_ID="your-hosted-zone-id"
HOSTNAME="host.example.com"
AMI_ID="ami-replace-with-pinned-value"
ECR_REPOSITORY_NAME="your-existing-ecr-repository"

MY_IP=$(curl -4 --fail --silent --show-error \
  https://checkip.amazonaws.com)

aws cloudformation deploy \
  --stack-name "$STACK_NAME" \
  --template-file cloudformation.yaml \
  --capabilities CAPABILITY_IAM \
  --parameter-overrides \
    SshCidr="${MY_IP}/32" \
    KeyName="$KEY_NAME" \
    HostedZoneId="$HOSTED_ZONE_ID" \
    Hostname="$HOSTNAME" \
    AmiId="$AMI_ID" \
    EcrRepositoryName="$ECR_REPOSITORY_NAME"
```

`CAPABILITY_IAM` acknowledges creation of IAM resources. SSH ingress is
restricted to the public IPv4 address obtained above.

Verify and save the SSH host key before connecting:

```sh
./verify-host.sh "$STACK_NAME" "$HOSTNAME"
```

The script compares the hostname's scanned ED25519 key against the fingerprint
in EC2 boot logs retrieved through the authenticated AWS API. Only a match
replaces that hostname's `known_hosts` entry, using hostname hashing. Failure
leaves `known_hosts` unchanged.

This requires permission to read the stack resource and EC2 console output,
plus network access to SSH. If boot logs or DNS are not ready, retry later.

Connect as `ec2-user` with the configured key, then verify bootstrap:

```sh
sudo cloud-init status --wait
sudo systemctl is-enabled docker
sudo systemctl is-active docker
sudo docker version
```

Expect Docker to be enabled and active, with client and server information. For
bootstrap failures, inspect `/var/log/cloud-init-output.log`. Docker
administration requires `sudo`.

### Application Setup

Application deployment remains manual. The host layout and two-container
service setup below were verified on EC2 on 2026-12-19. This is a runtime
contract, not a complete installation procedure.

#### Host Layout

- `/etc/ignition`: `root:root`, mode `700`.
- `/etc/ignition/steam.env`: `root:root`, mode `600`; Steam environment
  variables for downloads and updates.
- `/srv/ignition`: `root:root`, mode `755`.
- `/srv/ignition/config`: `root:10001`, mounted read-only at `/config`.
  Directories use `750`; files use `640`, except `server/arma3-server.sh`,
  which uses `750`.
- `/srv/ignition/game`: `10001:10001`, mode `755`, mounted writable at `/game`.

Numeric ownership applies across bind mounts. Exclude editor backup files such
as `*~` when transferring configuration.

#### Container Settings

The intended EC2 setup uses two reusable containers, `ignition-fast` and
`ignition-update`, sharing the same game and configuration directories. Both
use:

- An image pinned by digest.
- `--init`, `--stop-signal SIGINT`, and `--stop-timeout 60`.
- The bind mounts above.
- Public UDP publishing: `-p "2302-2306:2302-2306/udp"`.
- Docker log rotation: `max-size=10m`, `max-file=3`.
- Docker restart policy `no`; systemd manages startup.

Both containers receive credentials from `/etc/ignition/steam.env` when
created. `ignition-fast` runs with `-f`; `ignition-update` runs without it,
updating content before launching Arma. Fast mode also attempts downloads
when the game executable is absent.

Credentials remain in both containers' Docker metadata, even while stopped.
Recreate containers when changing credentials or other creation-time settings.
Never run both containers simultaneously.

#### Service Setup

Before using the operator commands:

- Create both containers with the settings above.
- Install `ops/host.bash` as `/usr/local/sbin/ignition-host`, owned by
  `root:root`, mode `644`.
- Install `systemd/ignition.service` in `/etc/systemd/system`.
- Ensure Bash, Docker, flock, GNU tar, and rsync are available on the host.
- Remove the previous service's boot enablement and reload systemd.
- Keep Docker enabled at boot, but do not enable `ignition.service`.

The helper runs through Bash as root for Docker and filesystem access; the
containers remain non-root. It records the selected mode in
`/etc/ignition/mode` and prevents overlapping managed application sessions.

The service starts only when requested. Once started, it participates in normal
host shutdown, allowing 90 seconds for the container's 60-second stop timeout.
There is no automatic crash restart.

An active service does not establish that Steam updates succeeded or Arma is
ready for players.

### Session Lifecycle and Logs

Use `make start` to start EC2, then `make fast` or `make update` to deploy
configuration and start Arma. After any host reboot, explicitly start Arma
again. Use `make stop` between sessions.

Stopping EC2 ends compute charges, but EBS storage and public IPv4 charges
continue. Normal shutdown requests graceful application termination; forced
stops and host failures are not covered.

`make logs` shows the selected container's last 100 lines and follows output.
Run it again after switching modes. Closing the viewer does not stop Arma.

For older retained output, run these read-only commands on the host, including
from an asynchronous Emacs shell command in a TRAMP directory:

```sh
sudo -n docker logs ignition-fast
sudo -n docker logs ignition-update
sudo -n journalctl -u ignition.service --no-pager
```

Docker logs are separate per container and subject to rotation. The journal
contains service output across mode switches and has independent retention.
Neither guarantees a complete historical log.

### Backup and Recovery

Full provisioning and restoration after stack recreation remain manual. Define
backup scope and test restoration before destructive infrastructure changes.
Stopping EC2 is not a backup.

For profile recovery, back up the entire host directory
`/srv/ignition/game/profiles` while the server is stopped cleanly. Restore it
before the first application start and ensure ownership is `10001:10001`.
Restored profiles take precedence over the initial files in `/config/profiles`.

### Teardown

Deleting the EC2 stack terminates the instance and deletes its root volume,
including game data, configuration, containers, credentials, and the installed
service. It also releases the Elastic IP and removes the stack's DNS record and
network resources. The existing key pair, hosted zone, and separate registry
stack remain.

Only after saving required data and confirming teardown:

```sh
aws cloudformation delete-stack --stack-name "$STACK_NAME"

aws cloudformation wait stack-delete-complete \
  --stack-name "$STACK_NAME"
```

## Next Milestones

1. Implement and test profile backup/restoration, then automate new-stack
   provisioning and application deployment.
2. Add TeamSpeak with its own configuration, storage, and ports.
3. Measure real-session resource use and costs before changing instance sizing
   or making commitments.
