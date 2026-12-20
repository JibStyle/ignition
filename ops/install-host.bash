#!/bin/bash
set -euo pipefail
umask 077

# Reserve SSH standard input for credentials, not installation commands.
exec 3<&0
exec </dev/null

fail() {
    printf "ignition-install: %s\n" "$*" >&2
    exit 1
}

[[ "$EUID" -eq 0 ]] || fail "Run as root."
[[ "$#" -eq 3 ]] ||
    fail "Usage: $0 STAGING_DIRECTORY IMAGE_URI AWS_REGION"

readonly STAGING="$1"
readonly IMAGE="$2"
readonly REGION="$3"
readonly REGISTRY="${IMAGE%%/*}"

[[ "$STAGING" =~ ^/tmp/ignition-deploy\.[a-zA-Z0-9]{10}$ ]] ||
    fail "Unexpected staging directory."

[[ "$REGION" =~ ^[a-z0-9-]+$ ]] || fail "Invalid AWS region."

[[ "$IMAGE" =~ ^[0-9]{12}\.dkr\.ecr\.[a-z0-9-]+\.amazonaws\.com/[a-z0-9._/-]+@sha256:[0-9a-f]{64}$ ]] ||
    fail "Expected a private ECR image pinned by digest."

for dependency in aws docker flock tar; do
    command -v "$dependency" >/dev/null ||
        fail "Missing host dependency: $dependency"
done

exec 8>/run/lock/ignition-operation.lock
flock --nonblock 8 || fail "Another host operation is in progress."

### A dangling link also counts as an existing installation.

for path in \
    /etc/ignition \
    /srv/ignition \
    /usr/local/sbin/ignition-host \
    /etc/systemd/system/ignition.service
do
    [[ ! -e "$path" && ! -L "$path" ]] ||
        fail "Existing installation path: $path"
done

systemctl cat ignition.service >/dev/null 2>&1 &&
    fail "An ignition service is already installed."

systemctl is-active --quiet docker ||
    fail "Docker is not active."

container_names=$(docker container ls --all --format "{{.Names}}")
for name in ignition ignition-fast ignition-update; do
    if grep -Fxq "$name" <<< "$container_names"; then
        fail "Existing application container: $name"
    fi
done

for path in ops/host.bash systemd/ignition.service; do
    [[ -f "$STAGING/$path" && ! -L "$STAGING/$path" ]] ||
        fail "Missing installation input: $path"
done

bash -n "$STAGING/ops/host.bash"
bash "$STAGING/ops/host.bash" validate-config "$STAGING/config"

### This occurs before any application directories or credentials are written.

if ! command -v rsync >/dev/null; then
    dnf install -y rsync
fi
command -v rsync >/dev/null || fail "rsync installation failed."

docker_config=$(mktemp -d /run/ignition-docker.XXXXXXXXXX)

cleanup() {
    rm -rf -- "$docker_config"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

printf "ignition-install: Authenticating and pulling pinned image...\n"

aws --region "$REGION" ecr get-login-password |
    docker --config "$docker_config" login \
        --username AWS --password-stdin "$REGISTRY"

docker --config "$docker_config" pull "$IMAGE"

install -d -o root -g root -m 700 /etc/ignition
install -d -o root -g root -m 755 /srv/ignition
install -d -o 10001 -g 10001 -m 755 /srv/ignition/game
install -d -o root -g 10001 -m 750 /srv/ignition/config

cp -R --no-dereference -- "$STAGING/config/." /srv/ignition/config/
chown -R root:10001 /srv/ignition/config
find /srv/ignition/config -type d -exec chmod 750 {} +
find /srv/ignition/config -type f -exec chmod 640 {} +
chmod 750 /srv/ignition/config/server/arma3-server.sh

## Standard input is the environment file, never shell source.

cat <&3 > /etc/ignition/steam.env
exec 3<&-
chmod 600 /etc/ignition/steam.env
[[ -s /etc/ignition/steam.env ]] || fail "Empty Steam environment file."

install -o root -g root -m 644 \
    "$STAGING/ops/host.bash" /usr/local/sbin/ignition-host

install -o root -g root -m 644 \
    "$STAGING/systemd/ignition.service" \
    /etc/systemd/system/ignition.service

printf "update\n" > /etc/ignition/mode

create_container() {
    local mode="$1"
    shift

    docker create \
        --name "ignition-$mode" \
        --init \
        --stop-signal SIGINT \
        --stop-timeout 60 \
        --restart no \
        --env-file /etc/ignition/steam.env \
        --mount \
            "type=bind,source=/srv/ignition/game,target=/game" \
        --mount \
            "type=bind,source=/srv/ignition/config,target=/config,readonly" \
        -p "2302-2306:2302-2306/udp" \
        --log-driver json-file \
        --log-opt max-size=10m \
        --log-opt max-file=3 \
        "$IMAGE" "$@"
}

create_container fast -f
create_container update

systemctl daemon-reload

printf "%s\n" \
    "ignition-install: Installation complete. Arma has not been started." \
    "ignition-install: Run make update for the initial content download."
