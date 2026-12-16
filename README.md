# Ignition

Dockerized Arma 3 game server with AWS EC2 infrastructure and private image
publishing to Amazon ECR. Local gameplay and manual EC2 deployment have been
tested, including public player connectivity. A systemd service provides
automatic startup and graceful shutdown across normal EC2 stop/start cycles.
Complete application deployment and teardown recovery are not yet automated.

## Project Structure

The following files and directories define the infrastructure, container image,
server configuration, and startup workflow.

### `cloudformation.yaml`

CloudFormation template provisioning a single EC2 host for ignitionarma.com:

- **Network:** VPC (`10.0.0.0/16`), subnet (`10.0.1.0/24`), internet gateway,
  and routing for internet access.
- **Instance:** An `m6i.large` using a supplied, pinned Amazon Linux 2023
  x86-64 AMI and an existing SSH key pair. Inbound SSH is restricted to the
  supplied IPv4 CIDR. UDP ports 2302–2306 are publicly accessible over IPv4 for
  Arma 3.
- **Storage:** A gp3 root volume, defaulting to 300 GiB. Data survives instance
  stops, but the volume is deleted when the instance is terminated.
- **Bootstrap:** Installs Docker on first boot and enables it to start on
  subsequent boots. Docker administration requires `sudo`.
- **Addressing:** An Elastic IP attached to the instance and a Route 53 `A`
  record pointing the supplied hostname to that IP, with a 60-second TTL.
- **ECR access:** An instance role permits ECR authentication and image pulls
  from one supplied repository in the same account and region. It grants no
  push, delete, or secret-reading permissions.
- **Metadata:** Requires IMDSv2 with a response hop limit of 1. This supports
  host-side role credentials while restricting typical Docker bridge-network
  containers from retrieving them; it is not complete container isolation.
- **Inputs:** SSH CIDR, existing EC2 key-pair name, pinned AMI ID, root-volume
  size, existing public hosted-zone ID, hostname, and ECR repository name.
- **Outputs:** The instance’s public Elastic IP and instance ID.

This provisions the host and installs Docker; it does not yet deploy the
application container. The instance’s logical resource ID, `Instance`, is also
used by `verify-host.sh`.

CloudFormation does not wait for Docker installation to finish or report
bootstrap failures as stack deployment failures.

### `systemd/ignition.service`

Manages an existing Docker container named `ignition`:

- Starts automatically at host boot when enabled.
- Requires Docker and starts after it.
- Stops before Docker during normal host shutdown.
- Runs `docker start --attach ignition` to track the container's lifetime.
- Runs `docker stop ignition` for graceful shutdown.
- Allows 90 seconds for the stop command, exceeding the container's tested
  60-second timeout.
- Does not automatically restart after a crash.

The service requires an existing container configured with `--init`,
`--stop-signal SIGINT`, and `--stop-timeout 60`. It does not pull images,
create containers, restore data, or supply Steam credentials.

The host-side service runs as root for Docker access; the container retains
its configured non-root user. An active service indicates the attached
Docker client is running, not that Arma has finished loading.

### `verify-host.sh`

Verifies and saves the instance’s SSH host key after stack recreation, without
disabling SSH host-key checking.

Usage: `./verify-host.sh STACK_NAME HOSTNAME`

The script:

1. Resolves the stack’s `Instance` resource to its current EC2 instance ID.
2. Retrieves the instance’s ED25519 host-key fingerprint from boot logs through
   the authenticated AWS API.
3. Uses `ssh-keyscan` to fetch the hostname’s ED25519 public key and compares
   its SHA-256 fingerprint with the trusted fingerprint.
4. Only after a match, replaces that hostname’s entry in `~/.ssh/known_hosts`
   with the verified, hostname-hashed key.

If the trusted fingerprint is unavailable or the fingerprints differ, it exits
without changing `known_hosts`. Requires configured AWS credentials with
permission to read the stack resource and EC2 console output, plus network
access to the host’s SSH port.

### `registry.yaml`

Separate CloudFormation stack for the private Amazon ECR repository:

- Uses a mutable `latest` tag.
- Remains independent of the EC2 stack.
- Deletes the repository and all its images when the registry stack is deleted.
- Outputs the repository name and URI.

Overwriting `latest` can leave older images untagged and consuming storage;
automatic image cleanup is not configured.

Published images use the default UID/GID `10001`. Bind-mounted game storage
must be writable by that user.

### `Dockerfile`

Builds a Debian Bookworm-based image containing SteamCMD, Python with PyYAML,
runtime libraries, and the server startup scripts.

Runs as a non-root `ignition` user. Build arguments `IGNITION_UID` and
`IGNITION_GID` let the host supply matching user and group IDs for bind-mount
permissions.

The image does not include Arma 3 or credentials. At startup, `app.bash` uses
the supplied Steam credentials to download or update game files under `/game`,
reads host-provided configuration from `/config`, and launches the server.

Documents UDP ports 2302–2306 with `EXPOSE`; this does not publish ports or
change firewall rules.

### `scripts/`

Scripts that install, configure, and launch the Arma 3 server inside the
container.

#### `app.bash`

Container entrypoint that prepares and launches the Arma 3 server:

1. Runs SteamCMD using `STEAM_USERNAME` and `STEAM_PASSWORD` to install or
   update the server and Workshop mods under `/game`.
2. Rebuilds `/game/mods` from Workshop symlinks and copies of local mods.
3. Rebuilds `/game/keys` from saved vanilla keys and mod signing keys.
4. Lowercases mod and key paths for Linux compatibility.
5. Generates launch parameters and copies server configuration, profiles, and
   missions from `/config` into `/game`.
6. Launches `/game/arma3-server.sh` using `exec` for signal handling.

Accepts `-f` to skip SteamCMD when `/game/arma3server_x64` already exists. Mod
preparation and configuration still run in this mode.

Requires writable `/game` storage and readable configuration under `/config`.

#### Helper Scripts

Called by `app.bash`:

- `generate_steamcmd_script.py`: Generates SteamCMD installation and update
  commands.
- `get_mod_ids.py`: Lists Workshop mod IDs and names.
- `get_mod_paths.py`: Lists local mod paths and names.
- `generate_par_file.py`: Generates the server’s launch parameter file.
- `lowercase-file-paths.bash`: Normalizes mod and key paths to lowercase for
  Linux compatibility.

### `config/`

Host-supplied configuration, mounted read-only at `/config`:

- `server/arma3-server.sh`: Launches the game server with the desired
  arguments, using `exec` so it receives container stop signals.
- `server/mods.yaml`: Defines Workshop and local mods used by the preparation
  scripts.
- `server/server.cfg`: Arma 3 server settings.
- `mods/` (optional): Local mod files referenced by `mods.yaml`.
- `profiles/` (optional): Profile files copied into `/game/profiles/home`.
- `mpmissions/` (optional): Mission files copied into `/game/mpmissions`.

Keep committed configuration free of credentials and other private values.

## Local Development

Requires Docker and a Linux shell, such as Debian under WSL2. Run commands from
the repository root as your normal user, not root.

### Configuration

Supply the game configuration files under `./config`.

Create `docker.env.local` with credentials for a dedicated Steam account:

```dotenv
STEAM_USERNAME=username
STEAM_PASSWORD=password with spaces
TERM=dumb
```

Values may contain spaces; do not add shell-style quotes, because `docker run
--env-file` treats them as part of the value.

Restrict access to the credentials file:

```sh
chmod 600 docker.env.local
```

Files matching `*.local` are excluded from Git and the Docker build context.
Credentials remain accessible to Docker administrators.

The startup scripts read credentials from the environment and generate an
owner-only temporary SteamCMD script. That file is removed after SteamCMD
finishes or when the startup shell exits; abrupt termination can leave it
behind in the container. Credentials are unset before subsequent preparation
and game startup.

Credentials must be nonempty and cannot contain double quotes, backslashes, or
line breaks. Spaces are supported.

### Build

Build with your host user’s UID and GID so the container can access the
bind-mounted files using the same permissions:

```sh
docker build \
  --build-arg IGNITION_UID="$(id -u)" \
  --build-arg IGNITION_GID="$(id -g)" \
  -t ignition:local .
```

Rebuild after changing the Dockerfile or bundled scripts.

### Run

Create the directory for downloaded game files:

```sh
mkdir -p game
```

The container uses two bind mounts:

- `./game` → `/game`, writable. Stores downloaded game files and generated
  runtime files. Entirely managed by the container; do not edit manually.
  Excluded from Git and the Docker build context.
- `./config` → `/config`, read-only inside the container. Files remain writable
  from the host.

Run in the foreground, with logs displayed in the terminal:

```sh
docker run --rm \
  --name ignition \
  --env-file docker.env.local \
  --mount "type=bind,source=$PWD/game,target=/game" \
  --mount "type=bind,source=$PWD/config,target=/config,readonly" \
  -p "127.0.0.1:2302-2306:2302-2306/udp" \
  ignition:local
```

Startup runs SteamCMD to install or update the game and mods, generates runtime
configuration, and launches the server. Steam Guard may require authorization
on a new host. SteamCMD authentication state is not currently persisted across
container recreation.

UDP ports 2302–2306 are published on the host’s loopback address only, not
exposed to the LAN or internet. With Docker Desktop’s WSL2 backend, connect
from Arma 3 on the same Windows machine using **Direct Connect**, address
`127.0.0.1`, and port `2302`. Supply the configured server password and
matching client mods, if required.

### Stop

From another terminal:

```sh
docker stop --time 60 ignition
```

Docker allows up to 60 seconds for graceful shutdown before forcibly
terminating the container.

The container is automatically removed after it exits. The host’s `game` and
`config` directories remain. Run the same `docker run` command to start again.

## AWS Infrastructure

### Deploy

Requires configured AWS credentials and region, an existing EC2 SSH key pair
in that region, an existing ECR repository in the deployment account and
region, and an existing Route 53 public hosted zone.

The deployment identity must be permitted to create the template's resources,
including IAM roles, policies, and instance profiles, and pass the instance
role to EC2.

Deployment creates billable AWS resources and a public DNS record. SSH access
is restricted to your current public IPv4 address. The IP lookup sends a
request to `checkip.amazonaws.com`.

Supply an Amazon Linux 2023 x86-64 AMI ID. To look up the current image:

```sh
aws ssm get-parameter \
  --name \
    "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64" \
  --query "Parameter.Value"
```

Save the returned ID in your deployment configuration rather than resolving it
on every deployment. Changing the AMI ID replaces the instance and deletes its
root volume; treat AMI upgrades as planned maintenance.

Replace the placeholder values before running:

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

`CAPABILITY_IAM` acknowledges that this template creates IAM resources.

The instance can authenticate to ECR and pull images from the supplied
repository. Deployment does not automatically log Docker in, pull an image, or
start a container.

After deployment, verify and save the SSH host key:

```sh
./verify-host.sh "$STACK_NAME" "$HOSTNAME"
```

If boot logs or DNS are not ready, wait briefly and retry.

Connect over SSH and verify initial bootstrap:

```sh
sudo cloud-init status --wait
sudo systemctl is-enabled docker
sudo systemctl is-active docker
sudo docker version
```

Docker should report `enabled` and `active`, with both client and server
information available. If bootstrap fails, inspect
`/var/log/cloud-init-output.log`.

### Container Deployment Status

Manual EC2 deployment has been verified end to end:

- Steam authentication and game/Workshop downloads.
- Configuration delivery and persistent game storage.
- Fast-mode startup without supplying Steam credentials.
- Public player connection and BattlEye verification.
- Graceful container shutdown.

#### Host Layout

- `/etc/ignition/steam.env`: root-owned, mode `600`, inside a root-owned
  directory with mode `700`. Used for runs that perform SteamCMD updates.
- `/srv/ignition/config`: owned by `root:10001`, mounted read-only at
  `/config`. Directories use mode `750`; files use `640`, except
  `server/arma3-server.sh`, which uses `750`.
- `/srv/ignition/game`: owned by `10001:10001`, mounted writable at `/game`.

Numeric UID/GID permissions apply across bind mounts. The container reads
configuration through group `10001` and owns writable game storage.

These directories reside on the instance's root volume. They survive stop/start
but are deleted on instance termination with the current template.

Configuration is transferred manually. Exclude editor backup files such as `*~`
when synchronizing it. Root and Docker administrators can access Steam
credentials, including credentials retained in stopped container metadata.

#### Tested Runtime Settings

The EC2 container uses:

- An image pinned by digest.
- `--init`.
- `--stop-signal SIGINT`.
- `--stop-timeout 60`.
- UDP publishing with `-p "2302-2306:2302-2306/udp"`.
- Docker log rotation with `max-size=10m` and `max-file=3`.

The initial default shutdown timed out and required forced termination. With
the init process and SIGINT configured, shutdown completed in about three
seconds with exit code `0`. These settings were tested together.

Arma stdout is captured by Docker. Follow it with:

```sh
sudo -n docker logs --follow --tail 100 ignition
```

##### Fast Mode and Updates

Passing `-f` to the image skips SteamCMD when `/game/arma3server_x64` exists.
Mod preparation and configuration still run. This mode has been tested without
supplying Steam credentials.

Fast mode skips both game and Workshop updates. For updates, create a container
without `-f` and supply the protected Steam environment file. Do not run
multiple containers against the same writable game directory.

Managed startup and shutdown are provided by `systemd/ignition.service`.
Automatic crash recovery is deliberately disabled.

#### Service Installation

First provision the host data and create the `ignition` container with the
tested runtime settings. Keep its Docker restart policy set to `no`.

Copy `systemd/ignition.service` to
`/etc/systemd/system/ignition.service` as root, with mode `644`. Validate it
before enabling:

```sh
sudo -n systemd-analyze verify \
  /etc/systemd/system/ignition.service
sudo -n systemctl daemon-reload
sudo -n systemctl enable --now ignition.service
```

Enabling the service makes Arma start on subsequent host boots; `--now` also
starts it immediately. The container uses its existing public ports.

A warning about the vendor-provided `acpid.socket` using `/var/run` instead of
`/run` was observed during validation. It is unrelated to this service; systemd
normalizes that legacy path automatically.

Inspect service status and logs:

```sh
systemctl --no-pager --full status ignition.service
sudo -n journalctl -u ignition.service -b --no-pager -n 50
```

Arma output is available through both the journal and Docker logs. Docker log
rotation settings do not control journal retention.

Before running a separate update container, stop `ignition.service`. Never run
multiple containers against the same writable game directory.

### Session Lifecycle

Stop EC2 between sessions and start it when needed. Stopping preserves the
root volume, Elastic IP, and DNS record, and stops instance compute charges.
EBS storage and public IPv4 charges continue.

With `ignition.service` enabled, normal EC2 shutdown gracefully stops Arma,
and EC2 startup starts it automatically. This lifecycle and a subsequent
public player connection have been tested.

Use systemd for manual game control:

```sh
sudo -n systemctl stop ignition.service
sudo -n systemctl start ignition.service
sudo -n systemctl restart ignition.service
```

Stopping the service manually does not disable automatic startup on the next
host boot. There is no automatic restart after a game crash.

The standalone service stop test completed in approximately 2.7 seconds, with
container exit code `0` and `OOMKilled=false`. During normal EC2 shutdown, the
previous boot's journal recorded successful service shutdown in approximately
three seconds.

These guarantees apply to normal shutdown, not forced stops or host failures.

Reserve stack deletion for teardown. Stopping is not a backup. The current
template deletes the root volume on instance termination, including game data,
configuration, containers, credentials, and the installed service. Full
application restoration after stack recreation is not yet automated.

### Delete

**Destructive:** This terminates the instance, deletes its default root volume
and any data stored there, releases the Elastic IP, and removes the stack’s DNS
record and network resources. The existing key pair and hosted zone remain.

After saving any needed data, delete the stack and wait for completion:

```sh
aws cloudformation delete-stack --stack-name "$STACK_NAME"

aws cloudformation wait stack-delete-complete \
  --stack-name "$STACK_NAME"
```

## Future Milestones

1. Automate full application deployment and teardown recovery, including
   configuration/data restoration, host permissions, pinned-image pulls,
   container creation, service installation, and separate update workflows.
   Define and test backups before destructive infrastructure changes.
2. Run a TeamSpeak container alongside Arma 3, with its own configuration,
   persistent storage, and required ports.
3. Measure CPU, memory, storage, and costs during real sessions to guide
   instance sizing and operating schedule.
