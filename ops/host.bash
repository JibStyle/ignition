#!/bin/bash
set -euo pipefail

readonly DOCKER="/usr/bin/docker"
readonly MODE_FILE="/etc/ignition/mode"
readonly FAST_CONTAINER="ignition-fast"
readonly UPDATE_CONTAINER="ignition-update"
readonly RUNTIME_LOCK="/run/lock/ignition-runtime.lock"
readonly OPERATION_LOCK="/run/lock/ignition-operation.lock"
readonly SERVICE="ignition.service"
readonly CONFIG_DIR="/srv/ignition/config"

fail() {
    printf "ignition: %s\n" "$*" >&2
    exit 1
}

require_root() {
    [[ "$EUID" -eq 0 ]] || fail "This command requires root."
}

read_mode() {
    mode="fast"
    if [[ -e "$MODE_FILE" ]]; then
        mode=$(cat "$MODE_FILE")
    fi

    case "$mode" in
        fast) container="$FAST_CONTAINER" ;;
        update) container="$UPDATE_CONTAINER" ;;
        *) fail "Invalid mode in $MODE_FILE: $mode" ;;
    esac
}

check_containers_stopped() {
    local name running

    for name in "$FAST_CONTAINER" "$UPDATE_CONTAINER"; do
        if ! running=$(
            "$DOCKER" inspect --format "{{.State.Running}}" "$name"
        ); then
            fail "Cannot inspect $name; check container deployment."
        fi

        [[ "$running" == "false" ]] ||
            fail "$name is already running; stop it before starting."
    done
}

run_server() {
    require_root

    # Keep this descriptor open across exec to retain the runtime lock.
    exec 9>"$RUNTIME_LOCK"
    flock --nonblock 9 ||
        fail "Another managed server session is already running."

    read_mode
    check_containers_stopped

    printf "ignition: Starting %s mode (%s).\n" "$mode" "$container"
    exec "$DOCKER" start --attach "$container"
}

stop_server() {
    require_root

    # Stop both names so shutdown does not depend on the saved mode.
    # Stopping an already-stopped container is harmless.
    "$DOCKER" stop --time 60 "$FAST_CONTAINER" "$UPDATE_CONTAINER"
}

show_status() {
    require_root
    read_mode
    printf "Selected application mode: %s\n" "$mode"

    "$DOCKER" inspect \
        --format "{{.Name}}: {{.State.Status}}" \
        "$FAST_CONTAINER" "$UPDATE_CONTAINER"
}

activate_config() (
    require_root

    local requested_mode="$1"
    local staged_directory="$2"
    local snapshot=""
    local temporary_mode=""

    case "$requested_mode" in
        fast|update) ;;
        *) fail "Expected mode: fast or update." ;;
    esac

    command -v rsync >/dev/null ||
        fail "Host dependency missing: rsync."

    [[ -d "$CONFIG_DIR" && ! -L "$CONFIG_DIR" ]] ||
        fail "Configuration destination must be an existing directory."

    exec 8>"$OPERATION_LOCK"
    flock --nonblock 8 ||
        fail "Another management operation is in progress."

    trap '
        if [[ -n "$snapshot" ]]; then
            rm -rf -- "$snapshot"
        fi
        if [[ -n "$temporary_mode" ]]; then
            rm -f -- "$temporary_mode"
        fi
    ' EXIT

    validate_config "$staged_directory"

    # Work from a private copy, not the upload directory.
    snapshot=$(mktemp -d /srv/ignition/.config-snapshot.XXXXXX)
    cp -R --no-dereference -- "$staged_directory/." "$snapshot/"
    chmod 700 "$snapshot"
    validate_config "$snapshot"

    # Prepare the mode file before interrupting the application.
    temporary_mode=$(mktemp "${MODE_FILE}.XXXXXX")
    printf "%s\n" "$requested_mode" > "$temporary_mode"
    chmod 600 "$temporary_mode"

    systemctl stop "$SERVICE"
    check_containers_stopped

    # Mirror configuration while both containers are stopped.
    rsync --recursive --ignore-times --delete -- \
        "$snapshot/" "$CONFIG_DIR/"

    chown -R root:10001 "$CONFIG_DIR"
    find "$CONFIG_DIR" -type d -exec chmod 750 {} +
    find "$CONFIG_DIR" -type f -exec chmod 640 {} +
    chmod 750 "$CONFIG_DIR/server/arma3-server.sh"

    mv -f -- "$temporary_mode" "$MODE_FILE"
    temporary_mode=""

    printf "ignition: Configuration deployed; starting %s mode.\n" \
        "$requested_mode"
    systemctl start "$SERVICE"
)

validate_config() {
    local directory="$1"
    local relative invalid

    [[ -d "$directory" && ! -L "$directory" ]] ||
        fail "Configuration must be a directory, not a symbolic link."

    if ! invalid=$(
        find "$directory" -mindepth 1 \
            ! -type d ! -type f -print -quit
    ); then
        fail "Cannot inspect staged configuration."
    fi

    [[ -z "$invalid" ]] ||
        fail "Configuration contains a link or special file: $invalid"

    for relative in \
        server/arma3-server.sh \
        server/server.cfg \
        server/mods.yaml
    do
        [[ -f "$directory/$relative" ]] ||
            fail "Missing configuration file: $relative"
    done

    bash -n "$directory/server/arma3-server.sh" ||
        fail "Server launcher failed Bash syntax validation."

    printf "ignition: Configuration structure validated.\n"
}

stream_logs() {
    require_root
    read_mode

    printf "ignition: Streaming logs for %s.\n" "$container"
    exec "$DOCKER" logs --follow --tail 100 "$container"
}

case "${1:-}" in
    run)
        [[ "$#" -eq 1 ]] || fail "Usage: $0 run"
        run_server
        ;;
    stop)
        [[ "$#" -eq 1 ]] || fail "Usage: $0 stop"
        stop_server
        ;;
    status)
        [[ "$#" -eq 1 ]] || fail "Usage: $0 status"
        show_status
        ;;
    activate)
        [[ "$#" -eq 3 ]] ||
            fail "Usage: $0 activate {fast|update} DIRECTORY"
        activate_config "$2" "$3"
        ;;
    validate-config)
        [[ "$#" -eq 2 ]] ||
            fail "Usage: $0 validate-config DIRECTORY"
        validate_config "$2"
        ;;
    logs)
        [[ "$#" -eq 1 ]] || fail "Usage: $0 logs"
        stream_logs
        ;;
    *)
        printf "Usage: %s COMMAND [ARGS]\n" "$0" >&2
        printf "%s\n" \
            "Commands: run, stop, status, validate-config DIRECTORY," \
            "          activate {fast|update} DIRECTORY, logs" >&2
        exit 2
        ;;
esac
