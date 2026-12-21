# Registry and Image Lifecycle Automation

## Goal and Context

In a two-hour implementation cycle, automate ECR registry creation, image
publishing, and EC2 image upgrades, including review, live verification, and
commits.

Provisioning and fresh-host deployment were live-verified on 2026-12-21. `make
build` creates a local image with the operator's UID/GID; EC2 requires Linux
amd64 and UID/GID `10001:10001`. Existing containers are pinned by digest.
Editing `IMAGE_DIGEST` does not replace them; `make update` updates game and
Workshop content, not the container image. Discover current resources through
AWS using trusted local settings. Keep the existing production registry.

## Commands

- `make registry`: Create a registry stack using `REGISTRY_STACK_NAME`.
  Validate the template, show AWS identity, wait, and report repository
  outputs. Never update/delete existing stacks; failures require inspection.
- `make publish`: Require an explicit unused tag. Build an EC2-compatible image
  independently of `ignition:local`, authenticate with temporary Docker
  configuration, push, and report the remote digest/full reference. Do not move
  `latest`, edit deployment settings, or modify production. Address tag
  overwrite races rather than relying solely on a preflight existence check.
- `make upgrade`: Require running EC2 and an explicit target digest. Acquire
  the host operation lock, pull through the instance role, and validate image
  architecture and numeric runtime identity before stopping Arma. Retain old
  containers under backup names, create both replacements, preserve selected
  mode, and leave the application stopped.

Share container-creation code between deployment and upgrade to preserve
credentials, mounts, ports, signals, timeouts, restart policy, and log
rotation. Preserve game/config data; refuse overlapping or ambiguous upgrades.

## Safety and Recovery

Never print credentials or full container environments. Remove temporary ECR
authentication on exit. Separately approve live downloads, publishing,
production changes, and destructive cleanup.

Provide explicit recovery for partial replacement and rollback to retained
containers. Never remove them automatically: they contain credentials.
Container rollback does not reverse changes to shared game data.

## Plan and Acceptance

- 0–15 min: Review implementation/settings and approve live actions.
- 15–45 min: Implement and verify registry creation and publishing.
- 45–85 min: Implement shared container creation, upgrade, and rollback.
- 85–110 min: Run existing tests, focused failure checks, and live
  verification.
- 110–120 min: Documentation, review/commits, and context refresh.

Verify temporary registry creation and approved empty-stack deletion. Publish
to the existing repository and confirm digest and runtime identity without
changing production. Live-test upgrade, explicit startup/client join, and
rollback; confirm data preservation and stopped defaults. Finish with EC2
stopped, temporary resources/authentication removed, and a clean working tree.
