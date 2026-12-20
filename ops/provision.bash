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

[[ "$#" -eq 0 ]] || fail "Usage: $0"

: "${AWS_REGION:?Set AWS_REGION in ops/settings.local}"
: "${STACK_NAME:?Set STACK_NAME in ops/settings.local}"
: "${SERVER_HOST:?Set SERVER_HOST in ops/settings.local}"
: "${AMI_ID:?Set AMI_ID in ops/settings.local}"
: "${KEY_NAME:?Set KEY_NAME in ops/settings.local}"
: "${SSH_CIDR:?Set SSH_CIDR in ops/settings.local}"
: "${HOSTED_ZONE_ID:?Set HOSTED_ZONE_ID in ops/settings.local}"
: "${ECR_REPOSITORY_NAME:?Set ECR_REPOSITORY_NAME in ops/settings.local}"

ROOT_VOLUME_SIZE="${ROOT_VOLUME_SIZE:-100}"

[[ "$ROOT_VOLUME_SIZE" =~ ^[0-9]+$ ]] ||
    fail "ROOT_VOLUME_SIZE must be an integer."

[[ "$ROOT_VOLUME_SIZE" -ge 100 ]] ||
    fail "Keep at least 100 GiB of root storage."

[[ "$AMI_ID" =~ ^ami-[0-9a-f]+$ ]] ||
    fail "AMI_ID must be an explicit AMI ID."

[[ "$SSH_CIDR" =~ ^[0-9.]+/32$ ]] ||
    fail "SSH_CIDR must be an explicit single IPv4 address with /32."

command -v aws >/dev/null || fail "Local dependency missing: aws."
command -v flock >/dev/null || fail "Local dependency missing: flock."

exec 7>"$REPO_ROOT/ops/operation-lock.local"
flock --nonblock 7 ||
    fail "Another operation from this checkout is in progress."

aws_cli() {
    aws --region "$AWS_REGION" "$@"
}

printf "ignition: AWS identity for provisioning:\n"
aws_cli sts get-caller-identity

## Check that the existing registry is accessible before creating resources.

aws_cli ecr describe-repositories \
    --repository-names "$ECR_REPOSITORY_NAME" \
    --query "repositories[0].repositoryUri"

aws_cli cloudformation validate-template \
    --template-body "file://$REPO_ROOT/cloudformation.yaml" >/dev/null

printf "ignition: Creating stack %s in %s for %s.\n" \
    "$STACK_NAME" "$AWS_REGION" "$SERVER_HOST"
printf "%s\n" \
    "ignition: This creates billable resources; Arma will not start."

aws_cli cloudformation create-stack \
    --stack-name "$STACK_NAME" \
    --template-body "file://$REPO_ROOT/cloudformation.yaml" \
    --capabilities CAPABILITY_IAM \
    --parameters \
        "ParameterKey=SshCidr,ParameterValue=$SSH_CIDR" \
        "ParameterKey=KeyName,ParameterValue=$KEY_NAME" \
        "ParameterKey=AmiId,ParameterValue=$AMI_ID" \
        "ParameterKey=RootVolumeSize,ParameterValue=$ROOT_VOLUME_SIZE" \
        "ParameterKey=HostedZoneId,ParameterValue=$HOSTED_ZONE_ID" \
        "ParameterKey=Hostname,ParameterValue=$SERVER_HOST" \
        "ParameterKey=EcrRepositoryName,ParameterValue=$ECR_REPOSITORY_NAME"

printf "ignition: Waiting for stack creation...\n"

if ! aws_cli cloudformation wait stack-create-complete \
    --stack-name "$STACK_NAME"
then
    printf "%s\n" \
        "ignition: Creation failed or waiting timed out." \
        "ignition: Inspect stack events before taking further action." >&2
    exit 1
fi

aws_cli cloudformation describe-stacks \
    --stack-name "$STACK_NAME" \
    --query "Stacks[0].Outputs"

printf "%s\n" \
    "ignition: Infrastructure created; host bootstrap may still be running." \
    "ignition: Next: review deployment settings, then make deploy."
