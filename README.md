# Ignition

Arma 3 game server, wrapped in Docker image, deployed to AWS EC2.

## Current Files

### `cloudformation.yaml`

CloudFormation template provisioning a single EC2 host for ignitionarma.com:

- **Network:** VPC (`10.0.0.0/16`), subnet (`10.0.1.0/24`), internet gateway,
  and routing for internet access.
- **Instance:** An `m6i.large` using Amazon Linux 2023 by default, with an
  existing SSH key pair. The security group permits inbound SSH only from the
  supplied IPv4 CIDR; no application ports are opened.
- **Addressing:** An Elastic IP attached to the instance and a Route 53 `A`
  record pointing the supplied hostname to that IP, with a 60-second TTL.
- **Inputs:** SSH CIDR, existing EC2 key-pair name, existing public hosted-zone
  ID, and hostname. The AMI can be overridden through an SSM parameter.
- **Output:** The instance’s public Elastic IP.

This provisions infrastructure only; it does not install or configure
application software. The instance’s logical resource ID, `Instance`, is also
used by `verify-host.sh`.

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

## Future Milestones

1. Import external project containing Dockerized game server.
2. Push Docker image to ECR and run on EC2 instance.

## Deployment Commands

### Deploy

Requires configured AWS credentials and region, an existing EC2 SSH key pair in
that region, and an existing Route 53 public hosted zone.

Deployment creates billable AWS resources and a public DNS record. SSH access
is restricted to your current public IPv4 address. The IP lookup sends a
request to `checkip.amazonaws.com`.

Replace the placeholder values before running:

```sh
STACK_NAME="my-project"
KEY_NAME="your-ec2-key-pair"
HOSTED_ZONE_ID="your-hosted-zone-id"
HOSTNAME="host.example.com"

MY_IP=$(curl -4 --fail --silent --show-error \
  https://checkip.amazonaws.com)

aws cloudformation deploy \
  --stack-name "$STACK_NAME" \
  --template-file cloudformation.yaml \
  --parameter-overrides \
    SshCidr="${MY_IP}/32" \
    KeyName="$KEY_NAME" \
    HostedZoneId="$HOSTED_ZONE_ID" \
    Hostname="$HOSTNAME"
```

After deployment, verify and save the SSH host key:

```sh
./verify-host.sh "$STACK_NAME" "$HOSTNAME"
```

If boot logs or DNS are not ready, wait briefly and retry.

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
