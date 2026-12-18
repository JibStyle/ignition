#!/bin/bash
set -eo pipefail

while getopts "f" opt; do
    case $opt in
        f)
            fast_mode=true
            ;;
        *)
            echo "Invalid option"
            ;;
    esac
done

# Variables
dir_workshop=/game/steamapps/workshop/content/107410
id_game=107410
id_server=233780

# Activate python venv
source ~/.venv/bin/activate

# Run SteamCMD
echo "hambone: Running Steamcmd..."
if [ -z "$fast_mode" ] || [ ! -f /game/arma3server_x64 ]; then
    steamcmd_script=$(mktemp /tmp/ignition-steamcmd.XXXXXX)
    trap 'rm -f -- "$steamcmd_script"' EXIT

    python generate_steamcmd_script.py \
        /config/server/mods.yaml /game \
        "$id_server" "$id_game" \
        > "$steamcmd_script"

    ~/steam/steamcmd.sh +runscript "$steamcmd_script"

    rm -f -- "$steamcmd_script"
    trap - EXIT
fi

# Do not pass Steam credentials to subsequent preparation or the game.
unset STEAM_USERNAME STEAM_PASSWORD

# Gather mods
echo "hambone: Gathering mods..."
rm -rf /game/mods
mkdir -p /game/mods
python get_mod_ids.py /config/server/mods.yaml | \
    while read id name; do
        ln -s $dir_workshop/"$id" /game/mods/"$name"
    done
python get_mod_paths.py /config/server/mods.yaml | \
    while read path name; do
        cp -r /config/mods/"$path" /game/mods/"$name"
    done

# Gather keys
echo "hambone: Gathering keys..."
if [ ! -d /game/keys-vanilla ]; then
    cp -r /game/keys /game/keys-vanilla
fi
rm -rf /game/keys
cp -r /game/keys-vanilla /game/keys
python get_mod_ids.py /config/server/mods.yaml | \
    while read id name; do
        find -L /game/mods/"$name" -iname "*.bikey" -exec \
             cp {} /game/keys/ \;
    done
python get_mod_paths.py /config/server/mods.yaml | \
    while read path name; do
        find -L /game/mods/"$name" -iname "*.bikey" -exec \
             cp {} /game/keys/ \;
    done

# Lowercase files
echo "hambone: Lowercasing files..."
./lowercase-file-paths.bash /game/mods
./lowercase-file-paths.bash /game/keys

# Gather server files
echo "hambone: Gathering server files..."
python generate_par_file.py /config/server/mods.yaml mods > /game/arma.par
cp /config/server/server.cfg /game/server.cfg
cp /config/server/arma3-server.sh /game/arma3-server.sh
# Seed defaults only on first initialization; preserve existing profiles.
if [ ! -e /game/profiles ] && [ ! -L /game/profiles ]; then
    mkdir -p /game/profiles/home
    if [ -d /config/profiles ]; then
        cp -R /config/profiles/. /game/profiles/home/
    fi
fi
# Copy supplied missions on every startup, including hidden files.
if [ -d /config/mpmissions ]; then
    mkdir -p /game/mpmissions
    cp -R /config/mpmissions/. /game/mpmissions/
fi

# Run arma server
echo "hambone: Running arma server..."
cd /game
exec ./arma3-server.sh
