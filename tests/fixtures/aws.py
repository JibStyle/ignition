#!/usr/bin/env python3
import json
import os
import pathlib
import sys


args = sys.argv[1:]

with pathlib.Path(os.environ["TEST_AWS_LOG"]).open("a") as log:
    log.write(json.dumps(args) + "\n")

# Every provisioning call must specify the configured region.
if args[:2] != ["--region", "us-west-1"]:
    sys.exit("Unexpected region arguments")

args = args[2:]
operation = tuple(args[:2])
scenario = os.environ.get("TEST_AWS_SCENARIO", "success")

allowed = {
    ("sts", "get-caller-identity"),
    ("ecr", "describe-repositories"),
    ("cloudformation", "validate-template"),
    ("cloudformation", "create-stack"),
    ("cloudformation", "wait"),
    ("cloudformation", "describe-stacks"),
}

if operation not in allowed:
    sys.exit("Unexpected AWS operation")

if scenario == "existing" and operation == (
    "cloudformation", "create-stack"
):
    sys.exit("AlreadyExistsException: simulated existing stack")

if scenario == "wait-failure" and operation == (
    "cloudformation", "wait"
):
    sys.exit("Simulated waiter failure")

print("{}")
