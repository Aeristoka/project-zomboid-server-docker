#!/bin/bash

# An empty folder would otherwise leave the glob unexpanded and the loops would run once
# with a path that ends in a literal "*".
shopt -s nullglob

# Function to recursively search for a folder name
search_folder() {
    local search_dir="$1"
    local items=("$search_dir"/*)
    counter=1

    for item in "${items[@]}"; do

        echo "Searching for maps: ($counter/${#items[@]})"

        # Check if the given directory exists
        if [ -d "$search_dir" ]; then                
            # Check if there is a "maps" folder within the "mods" directory
            if [ -d "$item/mods" ]; then
                for mod_folder in "$item/mods"/*; do
                    # Pick ONE maps folder per mod, most specific first: B42 version folders
                    # (42/, 42.13/, newest first), then common/, any other subfolder, and the
                    # mod root (B41) last. Copying every candidate mixed B41 and B42 files.
                    candidates=()
                    # Sort the folder names alone: sorting whole paths ranks "42/" above "42.9/".
                    while IFS= read -r v; do
                        [ -n "$v" ] && candidates+=("$mod_folder/$v/media/maps")
                    done < <(for d in "$mod_folder"/[0-9]*/; do basename "$d"; done | sort -Vr)
                    candidates+=("$mod_folder/common/media/maps" "$mod_folder"/*/media/maps "$mod_folder/media/maps")

                    for maps_dir in "${candidates[@]}"; do
                        [ -d "$maps_dir" ] || continue

                        map_dir="${STEAMAPPDIR}/media/maps"

                        for source_dir in "$maps_dir"/*/; do
                            source_dir="${source_dir%/}"
                            dir_name=$(basename "$source_dir")
                            target="$map_dir/$dir_name"
                            if [ ! -d "$target" ]; then
                                echo "Found map(s). Copying $dir_name..."
                                cp -r "$source_dir" "$map_dir" && touch "$target/.workshop-copy"
                            elif [ -f "$target/.workshop-copy" ]; then
                                # Copied by this script on an earlier start: pick up workshop updates.
                                # Folders without the marker (vanilla maps) are never touched.
                                cp -ru "$source_dir" "$map_dir"
                            fi
                        done

                        # Adds map names to a semicolon separated list for entry.sh
                        map_list=""
                        for dir in "$maps_dir"/*/; do
                            map_list+="$(basename "$dir");"
                        done
                        echo -n "$map_list" >> "${HOMEDIR}/maps.txt"
                        break
                    done
                done
            fi
        fi
        ((counter++))
    done
}

parent_folder="$1"

if [ ! -d "$parent_folder" ]; then
    exit 1
fi

# Call the search_folder function with the provided arguments
search_folder "$parent_folder"