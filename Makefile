.DEFAULT_GOAL := logs

.PHONY: fast update logs start stop status provision deploy test build

fast update logs start stop status:
	@bash ops/ignition.bash "$@"

provision:
	@bash ops/provision.bash

deploy:
	@bash ops/deploy.bash

test:
	@python3 -B -m unittest discover -s tests -p "test_*.py" -v

build:
	docker build \
		--build-arg IGNITION_UID="$$(id -u)" \
		--build-arg IGNITION_GID="$$(id -g)" \
		-t ignition:local .
