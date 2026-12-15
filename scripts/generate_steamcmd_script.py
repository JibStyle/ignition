import os
import sys

import yaml


def generate_steamcmd_script(
        yaml_file, install_dir, server_id, game_id, username, password
):
    for value in (username, password):
        if not value:
            raise ValueError("Steam credentials must not be empty")
        if any(char in value for char in ("\"", "\\", "\r", "\n")):
            raise ValueError(
                "Steam credentials must not contain double quotes, "
                "backslashes, or line breaks"
            )

    with open(yaml_file, "r") as file:
        data = yaml.safe_load(file)

    output = (
        f"force_install_dir {install_dir}\n"
        f'login "{username}" "{password}"\n'
        f"app_update {server_id} -beta creatordlc validate\n"
    )
    mod_ids = [
        mod["id"] for mod in data["mod"] + data["serverMod"] + data["key"]
        if "id" in mod
    ]
    for mod_id in mod_ids:
        output += f"workshop_download_item {game_id} {mod_id}\n"

    output += "quit\n"
    return output


if __name__ == "__main__":
    if len(sys.argv) != 5:
        print(
            f"Usage: python {os.path.basename(__file__)} "
            "YAML_FILE INSTALL_DIR SERVER_ID GAME_ID",
            file=sys.stderr,
        )
        sys.exit(1)

    try:
        username = os.environ["STEAM_USERNAME"]
        password = os.environ["STEAM_PASSWORD"]
        output = generate_steamcmd_script(
            *sys.argv[1:], username, password
        )
    except KeyError:
        print("Missing Steam credential environment variable", file=sys.stderr)
        sys.exit(1)
    except ValueError as error:
        print(error, file=sys.stderr)
        sys.exit(1)

    print(output, end="")
