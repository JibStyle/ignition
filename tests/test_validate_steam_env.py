import pathlib
import subprocess
import sys
import tempfile
import unittest


VALIDATOR = (
    pathlib.Path(__file__).resolve().parents[1]
    / "ops"
    / "validate-steam-env.py"
)


class ValidateSteamEnvTests(unittest.TestCase):
    def validate(self, data):
        with tempfile.TemporaryDirectory() as directory:
            env_file = pathlib.Path(directory) / "steam.env"
            env_file.write_bytes(data)
            return subprocess.run(
                [sys.executable, str(VALIDATOR), str(env_file)],
                capture_output=True,
                text=True,
                check=False,
            )

    def test_valid_files(self):
        for data in (
            b"STEAM_USERNAME=test\nSTEAM_PASSWORD=password with spaces\n",
            b"# Comment\n\nSTEAM_PASSWORD=test\nSTEAM_USERNAME=user",
            b"STEAM_USERNAME=user\nSTEAM_PASSWORD=a=b\nTERM=dumb\n",
        ):
            with self.subTest(data=data):
                result = self.validate(data)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout, "")

    def test_invalid_files_do_not_disclose_credentials(self):
        secret = b"private-test-value"
        invalid_files = (
            b"",
            b"STEAM_USERNAME=user\n",
            b"STEAM_USERNAME=\nSTEAM_PASSWORD=" + secret,
            b"STEAM_USERNAME=user\nSTEAM_PASSWORD=" + secret + b"\r\n",
            b"STEAM_USERNAME=user\nSTEAM_PASSWORD=" + secret + b"\x00",
            b"STEAM_USERNAME=user\nSTEAM_PASSWORD=" + secret + b"\xff",
            b"STEAM_USERNAME=user\nSTEAM_PASSWORD=" + secret + b'"',
            b"STEAM_USERNAME=user\nSTEAM_PASSWORD=" + secret + b"\\",
            b"STEAM_USERNAME=user\nSTEAM_PASSWORD=" + secret
            + b"\nSTEAM_USERNAME=duplicate",
            b"STEAM_USERNAME=user\nSTEAM_PASSWORD=" + secret
            + b"\nUNEXPECTED=value",
            b"STEAM_USERNAME=user\nSTEAM_PASSWORD=" + secret
            + b"\nunexpected continuation",
        )
        for data in invalid_files:
            with self.subTest(data=data):
                result = self.validate(data)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, "")
                self.assertNotIn(
                    secret.decode(), result.stdout + result.stderr
                )


if __name__ == "__main__":
    unittest.main()
