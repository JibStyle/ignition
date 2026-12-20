import pathlib
import sys


def fail(message):
    sys.exit("ignition-deploy: " + message)


def main():
    if len(sys.argv) != 2:
        fail("Usage: validate-steam-env.py ENV_FILE")

    data = pathlib.Path(sys.argv[1]).read_bytes()
    if any(char in data for char in (b"\x00", b"\r")):
        fail("Environment file must not contain NUL or CR characters.")

    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        fail("Environment file must be UTF-8.")

    values = {}
    for line in text.split("\n"):
        if not line or line.startswith("#"):
            continue

        key, separator, value = line.partition("=")
        if not separator or key not in (
            "STEAM_USERNAME", "STEAM_PASSWORD", "TERM"
        ):
            fail("Expected only STEAM_USERNAME, STEAM_PASSWORD, and TERM.")

        if key in values:
            fail("Duplicate environment variable.")
        values[key] = value

    for key in ("STEAM_USERNAME", "STEAM_PASSWORD"):
        value = values.get(key, "")
        if not value:
            fail("Both Steam credentials must be nonempty.")
        if any(char in value for char in ("\"", "\\", "\r", "\n")):
            fail("Steam credentials contain unsupported characters.")


if __name__ == "__main__":
    main()
