#!/bin/bash
#
# Usage: ENABLED_MODS="<Mods= value>" search_folder.sh <workshop content folder> [workshop id...]
#
# Makes the maps shipped by the enabled mods of the given workshop items available in
# ${STEAMAPPDIR}/media/maps and appends their names, semicolon separated, to
# ${HOMEDIR}/maps.txt for entry.sh. ENABLED_MODS is the Mods= line of the server INI: a mod
# that is not in it is not loaded by the game, so its maps are skipped.
#
# The maps are symlinked rather than copied: media/maps is inside the container, not on a
# volume, so copies were made again (gigabytes for big maps) every time the container was
# recreated and kept a second copy of every map on disk. A symlink is created instantly.
#
# Only the workshop items the server is configured to use are scanned. Steam keeps the
# files of an unsubscribed item, so scanning the whole content folder kept adding the maps
# of mods that had been removed from the server.

# An empty folder would otherwise leave the glob unexpanded and the loops would run once
# with a path that ends in a literal "*".
shopt -s nullglob

parent_folder="$1"
shift
map_dir="${STEAMAPPDIR}/media/maps"

# Start from a clean slate on every run, so the maps of a removed mod disappear too:
#  - every symlink in media/maps was made by this script (the game's own maps are folders);
#  - folders holding the .workshop-copy marker were copied by older versions of it.
# The game's own maps are never touched.
for entry in "$map_dir"/*; do
    if [ -L "$entry" ]; then
        rm -f "$entry"
    elif [ -f "$entry/.workshop-copy" ]; then
        echo "Removing the copy of $(basename "$entry") made by an older version of this script, it will be linked instead"
        rm -rf "$entry"
    fi
done

if [ ! -d "$parent_folder" ] || [ "$#" -eq 0 ]; then
    exit 0
fi

# The enabled mod IDs, one per line. Build 42 writes each ID with a leading backslash
# ("\modA;\modB"), Build 41 without one: compare the bare IDs.
enabled_ids=$(tr ';' '\n' <<< "${ENABLED_MODS}" | sed 's/^[[:space:]]*\\*//; s/[[:space:]]*$//' | grep -v '^$')

# Succeeds when the mod in folder $1 is enabled. Its ID is the id= line of a mod.info,
# found in the mod root (Build 41) or in a version or common folder (Build 42); every
# mod.info of the mod is checked, since a mod can give each build its own.
mod_enabled() {
    local id
    while IFS= read -r id; do
        if grep -Fxq -- "$id" <<< "$enabled_ids"; then
            return 0
        fi
    done < <(cat "$1/mod.info" "$1"/*/mod.info 2>/dev/null | tr -d '\r' \
             | sed -n 's/^[[:space:]]*id[[:space:]]*=[[:space:]]*//p' | sed 's/[[:space:]]*$//')
    return 1
}

# Links the maps of one workshop item, and lists them in maps.txt.
search_item() {
    local item="$1"

    # Check if there is a "maps" folder within the "mods" directory
    [ -d "$item/mods" ] || return

    for mod_folder in "$item/mods"/*; do
        if ! mod_enabled "$mod_folder"; then
            echo "Skipping mod folder $(basename "$mod_folder"): its mod ID is not in Mods="
            continue
        fi

        # Pick ONE maps folder per mod, most specific first: B42 version folders
        # (42/, 42.13/, newest first), then common/, any other subfolder, and the
        # mod root (B41) last. Linking every candidate mixed B41 and B42 files.
        candidates=()
        # Sort the folder names alone: sorting whole paths ranks "42/" above "42.9/".
        while IFS= read -r v; do
            [ -n "$v" ] && candidates+=("$mod_folder/$v/media/maps")
        done < <(for d in "$mod_folder"/[0-9]*/; do basename "$d"; done | sort -Vr)
        candidates+=("$mod_folder/common/media/maps" "$mod_folder"/*/media/maps "$mod_folder/media/maps")

        for maps_dir in "${candidates[@]}"; do
            [ -d "$maps_dir" ] || continue

            map_list=""
            for source_dir in "$maps_dir"/*/; do
                source_dir="${source_dir%/}"
                dir_name=$(basename "$source_dir")
                target="$map_dir/$dir_name"
                if [ ! -e "$target" ] && [ ! -L "$target" ]; then
                    echo "Found map $dir_name, linking it"
                    ln -s "$source_dir" "$target"
                elif [ -L "$target" ]; then
                    # Two mods ship a folder with the same name: the first one listed wins.
                    echo "Map $dir_name is already provided by another mod, keeping that one"
                else
                    # Mods that add spawn points or patches to a game map ship a folder with
                    # the game map's name. The game's own folder is never replaced; the name
                    # still goes to Map= below, as the mod expects.
                    echo "Map $dir_name has the same name as a game map, not linked (the game's own folder is used)"
                fi
                # Adds map names to a semicolon separated list for entry.sh
                map_list+="$dir_name;"
            done

            echo -n "$map_list" >> "${HOMEDIR}/maps.txt"
            break
        done
    done
}

counter=1
for workshop_id in "$@"; do
    echo "Searching for maps: ($counter/$#)"
    if [ -d "$parent_folder/$workshop_id" ]; then
        search_item "$parent_folder/$workshop_id"
    fi
    ((counter++))
done
