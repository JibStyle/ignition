.DEFAULT_GOAL := logs

.PHONY: fast update logs start stop status

fast update logs start stop status:
	@bash ops/ignition.bash "$@"
