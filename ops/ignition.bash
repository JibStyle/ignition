#!/bin/bash
set -euo pipefail

fail() {
    printf "ignition: %s\n" "$*" >&2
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

: "${AWS_REGION:?Set AWS_REGION in ops/settings.local}"
: "${STACK_NAME:?Set STACK_NAME in ops/settings.local}"

aws_cli() {
    aws --region "$AWS_REGION" "$@"
}

find_instance() {
    instance_id=$(aws_cli cloudformation describe-stack-resource \
        --stack-name "$STACK_NAME" \
        --logical-resource-id Instance \
        --query "StackResourceDetail.PhysicalResourceId" \
        --output text)

    [[ "$instance_id" == i-* ]] ||
        fail "No valid instance found for stack $STACK_NAME."
}

read_instance_state() {
    instance_state=$(aws_cli ec2 describe-instances \
        --instance-ids "$instance_id" \
        --query "Reservations[0].Instances[0].State.Name" \
        --output text)
}

ssh_host() {
    : "${SERVER_HOST:?Set SERVER_HOST in ops/settings.local}"
    : "${SSH_USER:?Set SSH_USER in ops/settings.local}"
    : "${SSH_KEY:?Set SSH_KEY in ops/settings.local}"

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

wait_for_ssh() {
    local attempt
    local last_error=""

    printf "ignition: Waiting for SSH...\n"

    for ((attempt = 1; attempt <= 30; attempt++)); do
        if last_error=$(ssh_host true 2>&1); then
            printf "ignition: SSH is ready.\n"
            return
        fi
        sleep 5
    done

    printf "%s\n" "$last_error" >&2
    fail "SSH unavailable; check connectivity and the trusted host key."
}

start_instance() {
    find_instance
    read_instance_state

    case "$instance_state" in
        stopped)
            aws_cli ec2 start-instances \
                --instance-ids "$instance_id" >/dev/null
            ;;
        pending|running)
            ;;
        *)
            fail "Cannot start instance in state: $instance_state"
            ;;
    esac

    printf "ignition: Waiting for EC2 to run and pass health checks...\n"

    aws_cli ec2 wait instance-running \
        --instance-ids "$instance_id"
    aws_cli ec2 wait instance-status-ok \
        --instance-ids "$instance_id"

    printf "ignition: EC2 is running and health checks passed.\n"

    wait_for_ssh
}

stop_instance() {
    find_instance
    read_instance_state

    case "$instance_state" in
        pending|running)
            aws_cli ec2 stop-instances \
                --instance-ids "$instance_id" >/dev/null
            ;;
        stopping)
            ;;
        stopped)
            printf "ignition: EC2 is already stopped.\n"
            return
            ;;
        *)
            fail "Cannot stop instance in state: $instance_state"
            ;;
    esac

    printf "ignition: Waiting for EC2 to stop...\n"
    aws_cli ec2 wait instance-stopped \
        --instance-ids "$instance_id"
    printf "ignition: EC2 is stopped.\n"
}

require_running_instance() {
    find_instance
    read_instance_state

    [[ "$instance_state" == "running" ]] ||
        fail "EC2 is $instance_state; run make start first."
}

show_status() {
    find_instance
    read_instance_state

    printf "EC2 instance: %s\nEC2 state: %s\n" \
        "$instance_id" "$instance_state"

    if [[ "$instance_state" != "running" ]]; then
        return
    fi

    ssh_host \
        "sudo -n systemctl show ignition.service \
             -p ActiveState -p SubState -p Result -p UnitFileState &&
         sudo -n /bin/bash /usr/local/sbin/ignition-host status"
}

stream_logs() {
    require_running_instance

    ssh_host \
        "sudo -n /bin/bash /usr/local/sbin/ignition-host logs"
}

deploy_config() (
    local requested_mode="$1"
    local staging_directory=""

    : "${CONFIG_SOURCE:?Set CONFIG_SOURCE in ops/settings.local}"

    # Validate locally before connecting or interrupting the application.
    bash "$REPO_ROOT/ops/host.bash" \
        validate-config "$CONFIG_SOURCE"

    require_running_instance

    cleanup_staging() {
        if [[ -n "$staging_directory" ]]; then
            if ! ssh_host "rm -rf -- '$staging_directory'"; then
                printf "ignition: Could not remove staging: %s\n" \
                    "$staging_directory" >&2
            fi
        fi
    }

    staging_directory=$(
        ssh_host "umask 077; mktemp -d /tmp/ignition-config.XXXXXXXXXX"
    )

    # Restrict the returned path before embedding it in shell commands.
    [[ "$staging_directory" =~ ^/tmp/ignition-config\.[a-zA-Z0-9]{10}$ ]] ||
        fail "Unexpected staging directory returned by host."

    trap cleanup_staging EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP

    printf "ignition: Uploading configuration...\n"

    tar \
        --create \
        --file=- \
        --directory="$CONFIG_SOURCE" \
        --exclude="*~" \
        . |
        ssh_host \
            "tar --extract --no-same-owner --file=- \
                 --directory='$staging_directory'"

    printf "ignition: Activating %s mode...\n" "$requested_mode"

    ssh_host \
        "sudo -n /bin/bash /usr/local/sbin/ignition-host \
              activate '$requested_mode' '$staging_directory'"
)

run_operation() (
    exec 7>"$REPO_ROOT/ops/operation-lock.local"
    flock --nonblock 7 ||
        fail "Another operation from this checkout is in progress."

    "$@"
)

[[ "$#" -eq 1 ]] || fail "Usage: $0 {fast|update|logs|start|stop|status}"

case "$1" in
    fast) run_operation deploy_config fast ;;
    update) run_operation deploy_config update ;;
    status) show_status ;;
    logs) stream_logs ;;
    start) run_operation start_instance ;;
    stop) run_operation stop_instance ;;
    *) fail "Usage: $0 {fast|update|logs|start|stop|status}" ;;
esac
