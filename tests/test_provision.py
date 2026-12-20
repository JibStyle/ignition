import json
import os
import pathlib
import shutil
import subprocess
import tempfile
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[1]

SETTINGS = """
AWS_REGION="us-west-1"
STACK_NAME="test-new-stack"
SERVER_HOST="test.example.com"
AMI_ID="ami-0123456789abcdef0"
KEY_NAME="test-key"
SSH_CIDR="203.0.113.1/32"
HOSTED_ZONE_ID="TESTZONE"
ECR_REPOSITORY_NAME="test-repository"
"""


class ProvisionTests(unittest.TestCase):
    def run_provision(self, scenario="success", extra_settings=""):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            (root / "ops").mkdir()
            (root / "bin").mkdir()

            shutil.copy2(
                ROOT / "ops/provision.bash", root / "ops/provision.bash"
            )
            shutil.copy2(
                ROOT / "cloudformation.yaml", root / "cloudformation.yaml"
            )
            fixture = root / "bin/aws.py"
            shutil.copy2(ROOT / "tests/fixtures/aws.py", fixture)
            fixture.chmod(0o700)
            (root / "bin/aws").symlink_to(fixture)

            (root / "ops/settings.local").write_text(
                SETTINGS + extra_settings
            )
            log = root / "aws-calls.jsonl"
            environment = dict(os.environ)
            environment.update(
                PATH=str(root / "bin") + os.pathsep + os.environ["PATH"],
                TEST_AWS_LOG=str(log),
                TEST_AWS_SCENARIO=scenario,
            )
            result = subprocess.run(
                ["bash", str(root / "ops/provision.bash")],
                env=environment,
                capture_output=True,
                text=True,
                check=False,
            )
            calls = (
                [json.loads(line) for line in log.read_text().splitlines()]
                if log.exists() else []
            )
            return result, calls

    def test_success_is_create_only(self):
        result, calls = self.run_provision()
        self.assertEqual(result.returncode, 0, result.stderr)
        operations = [call[2:4] for call in calls]
        self.assertEqual(
            operations,
            [
                ["sts", "get-caller-identity"],
                ["ecr", "describe-repositories"],
                ["cloudformation", "validate-template"],
                ["cloudformation", "create-stack"],
                ["cloudformation", "wait"],
                ["cloudformation", "describe-stacks"],
            ],
        )
        create = calls[3]
        self.assertIn(
            "ParameterKey=RootVolumeSize,ParameterValue=100", create
        )
        self.assertIn("--capabilities", create)
        self.assertIn("CAPABILITY_IAM", create)
        self.assertIn("stack-create-complete", calls[4])

    def test_existing_stack_stops_without_waiting(self):
        result, calls = self.run_provision("existing")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(
            calls[-1][2:4], ["cloudformation", "create-stack"]
        )

    def test_wait_failure_stops_without_reporting_outputs(self):
        result, calls = self.run_provision("wait-failure")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(calls[-1][2:4], ["cloudformation", "wait"])
        self.assertIn("Inspect stack events", result.stderr)

    def test_small_volume_rejected_before_aws(self):
        result, calls = self.run_provision(
            extra_settings='\nROOT_VOLUME_SIZE="99"\n'
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(calls, [])


if __name__ == "__main__":
    unittest.main()
