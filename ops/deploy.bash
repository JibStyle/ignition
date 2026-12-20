#!/bin/bash
set -euo pipefail
umask 077

fail() {
    printf "ignition-deploy: %s\n" "$*" >&2
    exit 1
}

REPO_ROOT=$(
    cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
    pwd
)
readonly REPO_ROOT

readonly SETTINGS_FILE="$REPO_ROOT/ops/settings.local"
[[ -f "$SETTINGS_FILE" ]] ||
    fail "Create ops/settings.local with your deployment settings."

source "$SETTINGS_FILE"

[[ "$#" -eq 0 ]] || fail "Usage: $0"

: "${AWS_REGION:?Set AWS_REGION in ops/settings.local}"
: "${STACK_NAME:?Set STACK_NAME in ops/settings.local}"
: "${SERVER_HOST:?Set SERVER_HOST in ops/settings.local}"
: "${SSH_USER:?Set SSH_USER in ops/settings.local}"
: "${SSH_KEY:?Set SSH_KEY in ops/settings.local}"
: "${CONFIG_SOURCE:?Set CONFIG_SOURCE in ops/settings.local}"
: "${ECR_REPOSITORY_NAME:?Set ECR_REPOSITORY_NAME in ops/settings.local}"
: "${IMAGE_DIGEST:?Set IMAGE_DIGEST in ops/settings.local}"
: "${STEAM_ENV_FILE:?Set STEAM_ENV_FILE in ops/settings.local}"

[[ "$IMAGE_DIGEST" =~ ^sha256:[0-9a-f]{64}$ ]] ||
    fail "IMAGE_DIGEST must be a pinned SHA-256 image digest."

[[ -f "$SSH_KEY" ]] || fail "SSH key file is missing."
[[ -f "$STEAM_ENV_FILE" ]] || fail "Steam environment file is missing."

for dependency in aws ssh tar flock python3; do
    command -v "$dependency" >/dev/null ||
        fail "Local dependency missing: $dependency"
done

exec 7>"$REPO_ROOT/ops/operation-lock.local"
flock --nonblock 7 ||
    fail "Another operation from this checkout is in progress."

local_staging=""
remote_staging=""

aws_cli() {
    aws --region "$AWS_REGION" "$@"
}

ssh_host() {
    ssh \
        -i "$SSH_KEY" \
        -o BatchMode=yes \
        -o IdentitiesOnly=yes \
        -o StrictHostKeyChecking=yes \
        -o ConnectTimeout=5 \
        -o ConnectionAttempts=1 \
        -o ServerAliveInterval=15 \
        -o ServerAliveCountMax=3 \
        "$SSH_USER@$SERVER_HOST" "$@"
}

cleanup() {
    if [[ -n "$remote_staging" ]]; then
        if ! ssh_host "rm -rf -- '$remote_staging'" </dev/null; then
            printf "ignition-deploy: Could not remove staging: %s\n" \
                   "$remote_staging" >&2
        fi
    fi
    if [[ -n "$local_staging" ]]; then
        rm -rf -- "$local_staging"
    fi
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

## Validate the source before copying; validate the snapshot again afterward.

bash "$REPO_ROOT/ops/host.bash" validate-config "$CONFIG_SOURCE"

local_staging=$(mktemp -d /tmp/ignition-deploy-local.XXXXXXXXXX)

install -m 600 "$STEAM_ENV_FILE" "$local_staging/steam.env"

python3 "$REPO_ROOT/ops/validate-steam-env.py" "$local_staging/steam.env"

mkdir "$local_staging/payload"
mkdir "$local_staging/payload/ops" "$local_staging/payload/systemd"

cp -- "$REPO_ROOT/ops/host.bash" \
    "$REPO_ROOT/ops/install-host.bash" "$local_staging/payload/ops/"
cp -- "$REPO_ROOT/systemd/ignition.service" \
    "$local_staging/payload/systemd/"

mkdir "$local_staging/payload/config"
tar --create --file=- --directory="$CONFIG_SOURCE" --exclude="*~" . |
    tar --extract --no-same-owner --file=- \
        --directory="$local_staging/payload/config"

bash "$REPO_ROOT/ops/host.bash" \
    validate-config "$local_staging/payload/config"

instance_id=$(aws_cli cloudformation describe-stack-resource \
    --stack-name "$STACK_NAME" \
    --logical-resource-id Instance \
    --query "StackResourceDetail.PhysicalResourceId" \
    --output text)

[[ "$instance_id" == i-* ]] || fail "No valid stack instance found."

instance_state=$(aws_cli ec2 describe-instances \
    --instance-ids "$instance_id" \
    --query "Reservations[0].Instances[0].State.Name" \
    --output text)

[[ "$instance_state" == "running" ]] ||
    fail "EC2 must already be running."

repository_uri=$(aws_cli ecr describe-repositories \
    --repository-names "$ECR_REPOSITORY_NAME" \
    --query "repositories[0].repositoryUri" \
    --output text)

[[ "$repository_uri" =~ ^[0-9]{12}\.dkr\.ecr\.[a-z0-9-]+\.amazonaws\.com/[a-z0-9._/-]+$ ]] ||
    fail "Unexpected ECR repository URI."

image="$repository_uri@$IMAGE_DIGEST"

printf "ignition-deploy: Waiting for trusted SSH host key...\n"

verified=false
for ((attempt = 1; attempt <= 30; attempt++)); do
    if AWS_REGION="$AWS_REGION" AWS_DEFAULT_REGION="$AWS_REGION" \
        sh "$REPO_ROOT/verify-host.sh" "$STACK_NAME" "$SERVER_HOST"
    then
        verified=true
        break
    fi
    sleep 5
done

[[ "$verified" == "true" ]] ||
    fail "Host-key verification failed; no installation attempted."

printf "ignition-deploy: Waiting up to 10 minutes for cloud-init...\n"

ssh_host \
    "sudo -n timeout 600 cloud-init status --wait &&
     sudo -n systemctl is-active --quiet docker" </dev/null

remote_staging=$(
    ssh_host "umask 077; mktemp -d /tmp/ignition-deploy.XXXXXXXXXX" \
        </dev/null
)

[[ "$remote_staging" =~ ^/tmp/ignition-deploy\.[a-zA-Z0-9]{10}$ ]] || {
    remote_staging=""
    fail "Unexpected staging directory returned by host."
}

printf "ignition-deploy: Uploading installation files...\n"

tar --create --file=- --directory="$local_staging/payload" . |
    ssh_host \
        "tar --extract --no-same-owner --file=- \
             --directory='$remote_staging'"

## Validate values before embedding them in the remote shell command.

[[ "$AWS_REGION" =~ ^[a-z0-9-]+$ ]] || fail "Invalid AWS region."

printf "ignition-deploy: Installing host; application remains stopped...\n"

ssh_host \
    "sudo -n /bin/bash '$remote_staging/ops/install-host.bash' \
         '$remote_staging' '$image' '$AWS_REGION'" \
    < "$local_staging/steam.env"

printf "%s\n" \
    "ignition-deploy: Deployment complete; Arma remains stopped." \
    "ignition-deploy: Run make update when ready for content downloads."
