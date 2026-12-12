#!/bin/sh

# Verify and save an EC2 instance's SSH host key.
#
# Retrieve the instance's ED25519 host-key fingerprint from AWS boot logs,
# compare it with the key offered by the hostname, and update known_hosts only
# if they match. Use after recreating the CloudFormation stack.

set -eu

STACK_NAME="${1:?Usage: $0 STACK_NAME HOSTNAME}"
HOST="${2:?Usage: $0 STACK_NAME HOSTNAME}"

INSTANCE_ID=$(aws cloudformation describe-stack-resource \
  --stack-name "$STACK_NAME" \
  --logical-resource-id Instance \
  --query "StackResourceDetail.PhysicalResourceId" \
  --output text)

CONSOLE_OUTPUT=$(aws ec2 get-console-output \
  --instance-id "$INSTANCE_ID" \
  --latest \
  --query "Output" \
  --output text)

EXPECTED=$(printf "%s\n" "$CONSOLE_OUTPUT" |
  sed -n "/BEGIN SSH HOST KEY FINGERPRINTS/,/END SSH HOST KEY FINGERPRINTS/p" |
  awk '/\(ED25519\)/ {
    for (i = 1; i <= NF; i++)
      if ($i ~ /^SHA256:/) print $i
  }')

if [ -z "$EXPECTED" ]; then
  printf "%s\n" "No trusted ED25519 fingerprint available; try again later." >&2
  exit 1
fi

KEY_FILE=$(mktemp)
trap 'rm -f "$KEY_FILE"' EXIT
trap 'exit 1' HUP INT TERM

ssh-keyscan -H -T 10 -t ed25519 "$HOST" > "$KEY_FILE"
sed -i "/^#/d" "$KEY_FILE"

FINGERPRINT=$(ssh-keygen -lf "$KEY_FILE" -E sha256)
ACTUAL=$(printf "%s\n" "$FINGERPRINT" | awk '{print $2}')

if [ "$ACTUAL" != "$EXPECTED" ]; then
  printf "%s\n" "Host-key verification FAILED; known_hosts unchanged." >&2
  exit 1
fi

KNOWN_HOSTS="$HOME/.ssh/known_hosts"

mkdir -p "$HOME/.ssh"
(umask 077; touch "$KNOWN_HOSTS")

if [ -s "$KNOWN_HOSTS" ]; then
  ssh-keygen -f "$KNOWN_HOSTS" -R "$HOST" > /dev/null
fi

cat "$KEY_FILE" >> "$KNOWN_HOSTS"

printf "Verified and saved %s: %s\n" "$HOST" "$ACTUAL"
