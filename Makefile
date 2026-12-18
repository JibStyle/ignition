.DEFAULT_GOAL := logs

.PHONY: fast update logs start stop

fast update logs start stop:
	@bash ops/ignition.bash "$@"
