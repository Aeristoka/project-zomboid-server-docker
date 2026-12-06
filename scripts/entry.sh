#!/bin/bash

cd "${STEAMAPPDIR}" || exit 1

# Until the server is launched (see "Graceful shutdown" below) there is nothing to save, but
# PID 1 ignores signals it has no handler for, so a `docker stop` during the update, the
# map copy or the chown would otherwise hang until the grace period ends and then SIGKILL.
# Long-running steps are started in the background and waited on (EARLY_CHILD) because bash
# only runs a trap between foreground commands, whereas `wait` is interrupted immediately.
EARLY_CHILD=""
early_shutdown() {
  echo "*** INFO: Shutdown signal received during startup, exiting ***"
  if [ -n "${EARLY_CHILD}" ]; then
    kill -TERM "${EARLY_CHILD}" 2>/dev/null
  fi
  exit 143
}
trap early_shutdown TERM INT

# Runs a command in the background and waits for it, so a shutdown signal received while
# it runs is handled straight away by early_shutdown (see above). Returns its exit status.
run_interruptible() {
  "$@" &
  EARLY_CHILD=$!
  wait "${EARLY_CHILD}"
  local status=$?
  EARLY_CHILD=""
  return "${status}"
}

# True for "1" and for "true" in any letter case, the values every boolean variable accepts.
is_true() {
  [ "$1" == "1" ] || [ "${1,,}" == "true" ]
}

# True for "0" and for "false" in any letter case.
is_false() {
  [ "$1" == "0" ] || [ "${1,,}" == "false" ]
}

# Hands the given folders to the server user, touching only what it does not own yet.
# `chown -R` rewrites the owner of every file even when it is already right, and each such
# change updates the file's ctime: a metadata write per file on every start (a copy-on-write
# one on btrfs) for a world of hundreds of thousands of files, and ctime based backup tools
# then see the whole save as changed. Symlinks are changed themselves (-h), never followed.
fix_ownership() {
  find "$@" \( \! -user "${USER}" -o \! -group "${USER}" \) -exec chown -h "${USER}:${USER}" {} +
}

# Where the server keeps its data. CACHEDIR moves it (the -cachedir argument).
ZOMBOID_DIR="${CACHEDIR:-${HOMEDIR}/Zomboid}"

#####################################
#                                   #
# Force an update if the env is set #
#                                   #
#####################################

if is_true "${FORCESTEAMCLIENTSOUPDATE}"; then
  echo "FORCESTEAMCLIENTSOUPDATE variable is set, updating steamclient.so in Zomboid's server"
  cp "${STEAMCMDDIR}/linux64/steamclient.so" "${STEAMAPPDIR}/linux64/steamclient.so"
  cp "${STEAMCMDDIR}/linux32/steamclient.so" "${STEAMAPPDIR}/steamclient.so"
fi

if is_true "${FORCEUPDATE}"; then
  echo "FORCEUPDATE variable is set, so the server will be updated right now"
  # The public branch is not a beta: passing `-beta public` makes SteamCMD look for a
  # non existent beta, so the update silently does nothing and the server keeps running
  # the version baked into the image. This is the same condition the Dockerfile uses at
  # build time.
  if [ -z "${STEAMAPPBRANCH}" ] || [ "${STEAMAPPBRANCH}" == "public" ]; then
    STEAMAPPBRANCH_ARGS=()
  else
    STEAMAPPBRANCH_ARGS=(-beta "${STEAMAPPBRANCH}")
  fi
  UPDATED=false
  for attempt in 1 2 3; do
    if run_interruptible bash "${STEAMCMDDIR}/steamcmd.sh" +force_install_dir "${STEAMAPPDIR}" +login anonymous +app_update "${STEAMAPPID}" "${STEAMAPPBRANCH_ARGS[@]}" validate +quit; then
      UPDATED=true
      break
    fi
    if [ "${attempt}" != "3" ]; then
      echo "*** WARNING: server update failed (attempt ${attempt}/3), retrying in 10s... ***"
      run_interruptible sleep 10
    fi
  done
  if [ "${UPDATED}" != "true" ]; then
    # The update was explicitly requested: starting the old version silently would hide
    # a network or SteamCMD problem instead of letting the operator see it.
    echo "*** ERROR: FORCEUPDATE was set but the server update failed after 3 attempts, aborting ***"
    exit 1
  fi
  # steamcmd runs as root here, so hand the updated game files back to the server user.
  run_interruptible fix_ownership "${STEAMAPPDIR}"
fi


######################################
#                                    #
# Process the arguments in variables #
#                                    #
######################################
# Arguments are collected in an array so that every value is passed to the server as a
# single argument, no matter what characters it contains.
#
# The ProjectZomboid64 launcher (run by start-server.sh) hands everything before "--" to
# the JVM, after the vmArgs of ProjectZomboid64.json, and everything after it to the game.
# When a JVM flag is given twice the last one wins, so these override the JSON file.
JVM_OPTS=()

# Set the server memory. Units are accepted (1024m=1Gig, 2048m=2Gig, 4096m=4Gig): Example: 1024m
# MIN_MEMORY and MAX_MEMORY each override MEMORY on their own. With none of them set, the
# -Xmx8g of ProjectZomboid64.json applies.
if [ -n "${MIN_MEMORY:-${MEMORY}}" ]; then
  JVM_OPTS+=("-Xms${MIN_MEMORY:-${MEMORY}}")
fi
if [ -n "${MAX_MEMORY:-${MEMORY}}" ]; then
  JVM_OPTS+=("-Xmx${MAX_MEMORY:-${MEMORY}}")
fi

# Tuned JVM defaults. The JSON file already selects ZGC (generational on the bundled JDK 25)
# and sets -XX:-OmitStackTraceInFastThrow, so neither is repeated here.
#  - UseCompactObjectHeaders: smaller objects (JDK 25), typically 10-20% less heap in use.
#  - ExitOnOutOfMemoryError: exit instead of limping on, so the restart policy recovers it.
#  - The GC log rotates through 5 files of 20 MB in the data folder.
DEFAULT_JVM_ARGS=(
  "-XX:ReservedCodeCacheSize=512m"
  "-Djava.net.preferIPv4Stack=true"
  "-XX:+AlwaysPreTouch"
  "-XX:+PerfDisableSharedMem"
  "-XX:+UseStringDeduplication"
  "-XX:+UseCompactObjectHeaders"
  "-XX:+ExitOnOutOfMemoryError"
  "-Xlog:gc*:file=${ZOMBOID_DIR}/gc.log:time,uptime,level,tags:filecount=5,filesize=20m"
)

# JVM_ARGS replaces the defaults; JVM_EXTRA_ARGS is appended to whichever list is used.
# Both are split on whitespace and quotes are not interpreted, so no value can contain a space.
if [ -n "${JVM_ARGS}" ]; then
  read -ra CUSTOM_JVM_ARGS <<< "${JVM_ARGS}"
  JVM_OPTS+=("${CUSTOM_JVM_ARGS[@]}")
else
  JVM_OPTS+=("${DEFAULT_JVM_ARGS[@]}")
fi
if [ -n "${JVM_EXTRA_ARGS}" ]; then
  read -ra EXTRA_JVM_ARGS <<< "${JVM_EXTRA_ARGS}"
  JVM_OPTS+=("${EXTRA_JVM_ARGS[@]}")
fi

# Option to perform a Soft Reset
if is_true "${SOFTRESET}"; then
  JVM_OPTS+=("-Dsoftreset")
fi

# Project Zomboid reads the translation from the Java user.language property, which Java
# derives from LANG. That only selects the right folder when the ISO language code matches
# the folder name under media/lua/shared/Translate (ES, FR, DE...). Codes such as JP, KO,
# CN, CH, UA, NO, PTBR, ES_MX, ES_CL and AR need to be set explicitly.
if [ -n "${PZ_LANGUAGE}" ]; then
  PZ_LANGUAGE="${PZ_LANGUAGE^^}"
  if [[ ! "${PZ_LANGUAGE}" =~ ^[A-Z][A-Z_]*$ ]]; then
    echo "*** ERROR: PZ_LANGUAGE='${PZ_LANGUAGE}' is not a valid language code ***"
    exit 1
  fi
  if [ ! -d "${STEAMAPPDIR}/media/lua/shared/Translate/${PZ_LANGUAGE}" ]; then
    echo "*** WARNING: PZ_LANGUAGE='${PZ_LANGUAGE}' has no translation folder, the server will fall back to English ***"
  fi
  JVM_OPTS+=("-Duser.language=${PZ_LANGUAGE}")
fi

# A JVM flag the JVM rejects stops the server from starting, and with a restart policy the
# container then restarts over and over with the cause buried in the log. Try the flags on
# the bundled JVM first and stop with a clear message instead. The trial run must not cost
# anything: -Xmx only reserves address space, but ZGC really allocates -Xms, so -Xms and
# pre-touch are left out (and -Xms is compared with -Xmx here instead). Log files go to a
# throwaway path so the real GC log is not rotated.

# Prints a JVM size (1024k, 2048m, 8g, 1t, or plain bytes) in bytes, nothing if malformed.
jvm_size_bytes() {
  local value="${1,,}" factor=1
  case "${value}" in
    *k) factor=1024; value="${value%k}" ;;
    *m) factor=$((1024 ** 2)); value="${value%m}" ;;
    *g) factor=$((1024 ** 3)); value="${value%g}" ;;
    *t) factor=$((1024 ** 4)); value="${value%t}" ;;
  esac
  [[ "${value}" =~ ^[0-9]+$ ]] && echo $((10#${value} * factor))
}

check_jvm_options() {
  local java="${STEAMAPPDIR}/jre64/bin/java"
  local check_log="/tmp/pz-jvm-check.log"
  local opts=("-XX:+UseZGC") opt selectors output rest output_text
  local xms="" xmx="" xms_bytes xmx_bytes

  # The last occurrence wins, as in the JVM.
  for opt in "${JVM_OPTS[@]}"; do
    case "${opt}" in
      -Xms*) xms="${opt#-Xms}" ;;
      -Xmx*) xmx="${opt#-Xmx}" ;;
    esac
  done
  if [ -n "${xms}" ] && [ -n "${xmx}" ]; then
    xms_bytes=$(jvm_size_bytes "${xms}")
    xmx_bytes=$(jvm_size_bytes "${xmx}")
    if [ -n "${xms_bytes}" ] && [ -n "${xmx_bytes}" ] && [ "${xms_bytes}" -gt "${xmx_bytes}" ]; then
      echo "*** ERROR: the initial heap (-Xms${xms}) is larger than the maximum heap (-Xmx${xmx}), so the server cannot start. Check MEMORY, MIN_MEMORY and MAX_MEMORY ***"
      exit 1
    fi
  fi

  if [ ! -x "${java}" ]; then
    echo "*** WARNING: ${java} not found, skipping the JVM options check ***"
    return 0
  fi

  for opt in "${JVM_OPTS[@]}"; do
    case "${opt}" in
      -Xms*|-XX:+AlwaysPreTouch) continue ;;
      -Xlog:*:*)
        # -Xlog:<selectors>:<output>:<decorators>:<options>. Any output but stdout or stderr
        # is a file, written as file=<path> or as a bare path.
        IFS=":" read -r selectors output rest <<< "${opt#-Xlog:}"
        if [ -n "${output}" ] && [ "${output}" != "stdout" ] && [ "${output}" != "stderr" ]; then
          opt="-Xlog:${selectors}:file=${check_log}${rest:+:${rest}}"
        fi
        ;;
    esac
    opts+=("${opt}")
  done

  if ! output_text=$(runuser -u "${USER}" -- "${java}" "${opts[@]}" -Xms16m -version 2>&1); then
    echo "*** ERROR: the JVM refused the JVM options, so the server cannot start. Check JVM_ARGS, JVM_EXTRA_ARGS and the memory variables ***"
    echo "*** JVM options: ${JVM_OPTS[*]} ***"
    echo "*** JVM output (log file paths are replaced for this check): ***"
    echo "${output_text}"
    rm -f "${check_log}"*
    exit 1
  fi
  rm -f "${check_log}"*
}
check_jvm_options

# Java arguments, then the game arguments after "--"
ARGS=("${JVM_OPTS[@]}" "--")

# Runs a coop server instead of a dedicated server. Disables the default admin from being accessible.
# - Default: Disabled
if is_true "${COOP}"; then
  ARGS+=("-coop")
fi

# Disables Steam integration on server.
# - Default: Enabled
if is_true "${NOSTEAM}"; then
  ARGS+=("-nosteam")
fi

# Sets the path for the game data cache dir.
# - Default: ~/Zomboid
# - Example: /server/Zomboid/data
if [ -n "${CACHEDIR}" ]; then
  ARGS+=("-cachedir=${CACHEDIR}")
fi

# Option to control where mods are loaded from and the order. Any of the 3 keywords may be left out and may appear in any order.
# - Default: workshop,steam,mods
# - Example: mods,steam
if [ -n "${MODFOLDERS}" ]; then
  ARGS+=("-modfolders" "${MODFOLDERS}")
fi

# Launches the game in debug mode.
# - Default: Disabled
if is_true "${DEBUG}"; then
  ARGS+=("-debug")
fi

# You can choose a different servername by using this option when starting the server.
if [ -n "${SERVERNAME}" ]; then
  ARGS+=("-servername" "${SERVERNAME}")
else
  # If not servername is set, use the default name in the next steps
  SERVERNAME="servertest"
fi

# Option to set the admin username. Current admins will not be changed.
if [ -n "${ADMINUSERNAME}" ]; then
  ARGS+=("-adminusername" "${ADMINUSERNAME}")
fi

# Option to bypasses the enter-a-password prompt when creating a server.
# It is only needed on the first start, while the server creates its player database and
# the admin account in it. The server logs its arguments in clear text and every process
# in the container can read them, so it is only passed while that database does not exist.
SERVER_DB="${ZOMBOID_DIR}/db/${SERVERNAME}.db"
if [ -n "${ADMINPASSWORD}" ]; then
  if [ -f "${SERVER_DB}" ]; then
    echo "*** INFO: ADMINPASSWORD is ignored because the server already exists (${SERVER_DB}). It is only used to create the admin account on the first start, so you can remove it from your env file. Change the admin password in game instead ***"
  else
    ARGS+=("-adminpassword" "${ADMINPASSWORD}")
    if [ "${ADMINPASSWORD}" == "ChangeMePlease" ]; then
      echo "*** WARNING: ADMINPASSWORD is still the default value from .env.template, and the admin account is about to be created with it. Change it before starting a new server ***"
    fi
  fi
fi

# Server password (Doesn't work)
#if [ -n "${PASSWORD}" ]; then
#  ARGS+=("-password" "${PASSWORD}")
#fi

# If preset is set, then the config file is generated when it doesn't exists or SERVERPRESETREPLACE is set to True.
if [ -n "${SERVERPRESET}" ]; then
  # If preset file doesn't exists then show an error and exit
  if [ ! -f "${STEAMAPPDIR}/media/lua/shared/Sandbox/${SERVERPRESET}.lua" ]; then
    echo "*** ERROR: the preset ${SERVERPRESET} doesn't exists. Please fix the configuration before start the server ***"
    exit 1
  # If SandboxVars files doesn't exists or replace is true, copy the file
  elif [ ! -f "${HOMEDIR}/Zomboid/Server/${SERVERNAME}_SandboxVars.lua" ] || is_true "${SERVERPRESETREPLACE}"; then
    echo "*** INFO: New server will be created using the preset ${SERVERPRESET} ***"
    echo "*** Copying preset file from \"${STEAMAPPDIR}/media/lua/shared/Sandbox/${SERVERPRESET}.lua\" to \"${HOMEDIR}/Zomboid/Server/${SERVERNAME}_SandboxVars.lua\" ***"
    mkdir -p "${HOMEDIR}/Zomboid/Server/"
    cp -f "${STEAMAPPDIR}/media/lua/shared/Sandbox/${SERVERPRESET}.lua" "${HOMEDIR}/Zomboid/Server/${SERVERNAME}_SandboxVars.lua"
    sed -i "1s/return.*/SandboxVars = \{/" "${HOMEDIR}/Zomboid/Server/${SERVERNAME}_SandboxVars.lua"
    # Remove carriage return
    dos2unix "${HOMEDIR}/Zomboid/Server/${SERVERNAME}_SandboxVars.lua"
    # I have seen that the file is created in execution mode (755). Change the file mode for security reasons.
    chmod 644 "${HOMEDIR}/Zomboid/Server/${SERVERNAME}_SandboxVars.lua"
  fi
fi

# Option to handle multiple network cards. Example: 127.0.0.1
if [ -n "${IP}" ]; then
  ARGS+=("-ip" "${IP}")
fi

# Set the DefaultPort for the server. Example: 16261
if [ -n "${PORT}" ]; then
  ARGS+=("-port" "${PORT}")
fi

# Option to enable/disable VAC on Steam servers. On the server command-line use -steamvac true/false. In the server's INI file, use STEAMVAC=true/false.
if [ -n "${STEAMVAC}" ] && { [ "${STEAMVAC,,}" == "true" ] || [ "${STEAMVAC,,}" == "false" ]; }; then
  ARGS+=("-steamvac" "${STEAMVAC,,}")
fi

# Steam servers require two additional ports to function (I'm guessing they are both UDP ports, but you may need TCP as well).
# These are in addition to the DefaultPort= setting. These can be specified in two ways:
#  - In the server's INI file as SteamPort1= and SteamPort2=.
#  - Using STEAMPORT1 and STEAMPORT2 variables.
if [ -n "${STEAMPORT1}" ]; then
  ARGS+=("-steamport1" "${STEAMPORT1}")
fi
if [ -n "${STEAMPORT2}" ]; then
  ARGS+=("-steamport2" "${STEAMPORT2}")
fi

#############################################
#                                           #
# Server INI file settings                  #
#                                           #
#############################################

# The settings below live in the server INI file, which the server only creates on its
# first boot. Previously the sed commands silently did nothing on a fresh server (the
# file didn't exist yet), so these variables required a manual restart to take effect.
# Pre-creating an empty INI file fixes that: the server loads it on first boot, keeps
# the options set here and fills in every missing option with its default value.
SERVERINI="${HOMEDIR}/Zomboid/Server/${SERVERNAME}.ini"
if [ ! -f "${SERVERINI}" ]; then
  mkdir -p "${HOMEDIR}/Zomboid/Server/"
  touch "${SERVERINI}"
fi

# Escape the characters that are special in a sed replacement. Map names and mod-provided
# values reach sed, so `&` (whole match), `\` and the `|` delimiter have to be quoted.
escape_sed_replacement() {
  printf '%s' "$1" | sed 's/[&|\\]/\\&/g'
}

# Set an option in the server INI file: replace it when present, append it when missing.
set_ini_option() {
  local key="$1"
  local value="$2"

  if grep -q "^${key}=" "${SERVERINI}"; then
    value=$(escape_sed_replacement "$value")
    sed -i "s|^${key}=.*|${key}=${value}|" "${SERVERINI}"
  else
    printf '%s=%s\n' "$key" "$value" >> "${SERVERINI}"
  fi
}

if [ -n "${PASSWORD}" ]; then
  set_ini_option "Password" "${PASSWORD}"
fi

if [ -n "${RCONPASSWORD}" ]; then
  set_ini_option "RCONPassword" "${RCONPASSWORD}"
fi

# Shows the server on the in-game browser.
if is_true "${PUBLIC}"; then
  set_ini_option "Public" "true"
elif is_false "${PUBLIC}"; then
  set_ini_option "Public" "false"
fi

# Set the display name for the server.
if [ -n "${DISPLAYNAME}" ]; then
  set_ini_option "PublicName" "${DISPLAYNAME}"
fi

# Set the second UDP port used for direct connections (UDPPort INI setting, by default 16262).
# There is no command line argument for this port, so it can only be set through the INI file.
if [ -n "${UDPPORT}" ]; then
  set_ini_option "UDPPort" "${UDPPORT}"
fi

# Prints the first of the given variable names that is set to a non empty value. Used to
# spot a list stored under a wrong name (MODS= instead of MOD_IDS=): the right variable is
# then empty, and clearing the INI entry would silently disable every mod.
first_set_variable() {
  local name
  for name in "$@"; do
    if [ -n "${!name}" ]; then
      echo "${name}"
      return 0
    fi
  done
  return 1
}

if is_true "${SELF_MANAGED_MODS}"; then
  echo "*** INFO: SELF_MANAGED_MODS is set; leaving Mods and WorkshopItems untouched ***"
else
  if [ -n "${MOD_IDS}" ]; then
    # The README used to ask for two backslashes before every mod ID. The value is written
    # to the INI as it is now, so that would give "\\mod" where Build 42 expects "\mod".
    # No mod ID contains a double backslash, so fold them back into one.
    if [[ "${MOD_IDS}" == *'\\'* ]]; then
      MOD_IDS="${MOD_IDS//\\\\/\\}"
      echo "*** INFO: MOD_IDS has double backslashes, written with single ones instead. Use a single backslash before each mod ID (\\mod1;\\mod2) ***"
    fi
    echo "*** INFO: Found Mods including ${MOD_IDS} ***"
    set_ini_option "Mods" "${MOD_IDS}"
  elif misnamed=$(first_set_variable MODS MOD_ID MODIDS MODSIDS MOD_LIST Mods); then
    echo "*** WARNING: MOD_IDS is empty but ${misnamed} is set. The mod list must be in MOD_IDS: rename ${misnamed} to MOD_IDS. Leaving the Mods entry of the INI file untouched until then ***"
  else
    echo "*** INFO: Mod IDs is empty, clearing configuration ***"
    set_ini_option "Mods" ""
  fi

  if [ -n "${WORKSHOP_IDS}" ]; then
    echo "*** INFO: Found Workshop IDs including ${WORKSHOP_IDS} ***"
    set_ini_option "WorkshopItems" "${WORKSHOP_IDS}"
  elif misnamed=$(first_set_variable WORKSHOP_ID WORKSHOPIDS WORKSHOP_ITEMS WORKSHOPITEMS WorkshopItems); then
    echo "*** WARNING: WORKSHOP_IDS is empty but ${misnamed} is set. The workshop item list must be in WORKSHOP_IDS: rename ${misnamed} to WORKSHOP_IDS. Leaving the WorkshopItems entry of the INI file untouched until then ***"
  else
    echo "*** INFO: Workshop IDs is empty, clearing configuration ***"
    set_ini_option "WorkshopItems" ""
  fi
fi

# Check 'search_folder.sh' script for details
# Workshop content lives under the game's app id (108600), not under STEAMAPPID, which is
# the dedicated server app (380870).
WORKSHOP_CONTENT_DIR="${STEAMAPPDIR}/steamapps/workshop/content/108600"
MAPS_FILE="${HOMEDIR}/maps.txt"
SPAWNREGIONS_FILE="${HOMEDIR}/Zomboid/Server/${SERVERNAME}_spawnregions.lua"
# The maps this script added to Map= on the previous start, one per line. It is what lets a
# map leave Map= again once its mod is removed, without touching the entries added by hand.
AUTOMAPS_FILE="${HOMEDIR}/Zomboid/Server/${SERVERNAME}_automaps.txt"

# Only the workshop items the server actually uses are scanned. They are read back from the
# INI so that SELF_MANAGED_MODS setups, whose list is not in WORKSHOP_IDS, work the same way.
workshop_items=""
if grep -q "^WorkshopItems=" "${SERVERINI}"; then
  workshop_items="$(grep -m1 "^WorkshopItems=" "${SERVERINI}" | cut -d "=" -f2-)"
fi
IFS=";" read -ra workshop_item_ids <<< "${workshop_items}"

# A workshop item often holds several mods (a map plus a vehicle pack, or one variant of the
# map per mod), and only the ones listed in Mods= are loaded. Their maps are the only ones
# linked and added to Map=: a map whose mod is not enabled cannot be loaded by the game.
enabled_mods=""
if grep -q "^Mods=" "${SERVERINI}"; then
  enabled_mods="$(grep -m1 "^Mods=" "${SERVERINI}" | cut -d "=" -f2- | tr -d '\r')"
fi

# Run the script as a child process instead of sourcing it, so an `exit` in it cannot tear
# down this entrypoint. It always runs, even with no workshop items, because it is also what
# removes the links of maps whose mod is gone.
# The script only ever appends to the file, so drop any leftover from a previous run.
map_list=""
rm -f "${MAPS_FILE}"
ENABLED_MODS="${enabled_mods}" run_interruptible bash /server/scripts/search_folder.sh "${WORKSHOP_CONTENT_DIR}" "${workshop_item_ids[@]}"

# The file is only written when at least one of the scanned mods ships maps.
if [ -f "${MAPS_FILE}" ]; then
  map_list=$(<"${MAPS_FILE}")
  rm -f "${MAPS_FILE}"
fi

previous_auto_maps=""
if [ -f "${AUTOMAPS_FILE}" ]; then
  previous_auto_maps=$(<"${AUTOMAPS_FILE}")
fi

if [ -n "${map_list}" ] || [ -n "${previous_auto_maps}" ]; then
  [ -n "${map_list}" ] && echo "*** INFO: Found maps including ${map_list} ***"
  # set_ini_option appends the Map= line when a brand new INI does not have it yet.
  # Merge the detected maps into the Map= line instead of rebuilding it from the scan.
  # Rebuilding threw away every manual edit on each start: a map folder shipped by two
  # mod folders (a map plus its patch mod, or a B41 and a B42 copy inside one workshop
  # item) landed in the line twice, e.g. "Map=AZSpawn;AZSpawn;Muldraugh, KY"; map folders
  # the scan cannot see (a mod that is not laid out as mods/<mod>/media/maps) were
  # dropped; and the load order the admin chose was replaced by the order the folders
  # happen to be read in.
  BASE_MAP="Muldraugh, KY"
  current_maps=""
  if grep -q "^Map=" "${SERVERINI}"; then
    current_maps="$(grep -m1 "^Map=" "${SERVERINI}" | cut -d "=" -f2-)"
  fi

  IFS=";" read -ra found_entries <<< "${map_list}"
  mapfile -t previous_auto_entries <<< "${previous_auto_maps}"

  # True when the first argument is one of the following ones.
  in_list() {
    local needle="$1" item
    shift
    for item in "$@"; do
      [ "${item}" == "${needle}" ] && return 0
    done
    return 1
  }

  merged_maps=""
  add_map() {
    [ -z "${1}" ] && return
    [ "${1}" == "${BASE_MAP}" ] && return
    case ";${merged_maps}" in *";${1};"*) return;; esac
    merged_maps+="${1};"
  }

  # What the INI already lists keeps its place, except the maps this script added before
  # whose mod no longer provides them. Anything newly found is appended after it, and the
  # base map stays last where the game expects it.
  IFS=";" read -ra current_entries <<< "${current_maps}"
  unknown_entries=""
  for entry in "${current_entries[@]}"; do
    if in_list "${entry}" "${previous_auto_entries[@]}" && ! in_list "${entry}" "${found_entries[@]}"; then
      echo "*** INFO: Removing map ${entry} from Map=, the mod that provided it is no longer used ***"
      continue
    fi
    if [ -n "${entry}" ] && [ "${entry}" != "${BASE_MAP}" ] && ! in_list "${entry}" "${found_entries[@]}"; then
      unknown_entries+="${entry};"
    fi
    add_map "${entry}"
  done
  for entry in "${found_entries[@]}"; do
    add_map "${entry}"
  done

  set_ini_option "Map" "${merged_maps}${BASE_MAP}"

  # Tracking starts with this version of the script, so on the first start with it nothing
  # is known about the entries already in Map=. List the ones no used mod provides: they
  # were added by hand, belong to a game map, or are left over from a removed mod.
  if [ ! -f "${AUTOMAPS_FILE}" ] && [ -n "${unknown_entries}" ]; then
    echo "*** INFO: These Map= entries are not provided by any workshop item in use: ${unknown_entries} If any of them is left over from a removed mod, remove it from Map= by hand once. From now on, maps of removed mods are removed automatically ***"
  fi

  if [ -n "${map_list}" ]; then
    printf '%s\n' "${found_entries[@]}" > "${AUTOMAPS_FILE}"
  else
    rm -f "${AUTOMAPS_FILE}"
  fi

  # Checks which added maps have spawnpoints.lua files and adds them to the spawnregions file if they aren't already added
  # The server writes the spawnregions file itself on its first run, so it may not be
  # there yet. Editing it unconditionally failed with an error on every new server.
  if [ -n "${map_list}" ] && [ -f "${SPAWNREGIONS_FILE}" ]; then
    for string in "${found_entries[@]}"; do
        [ -z "${string}" ] && continue
        # Match the file field literally instead of the bare map name: a loose match can
        # mistake "Map" for "Map2", and a regex match breaks on names with dots or
        # brackets.
        if ! grep -Fq "media/maps/${string}/spawnpoints.lua" "${SPAWNREGIONS_FILE}"; then
          if [ -e "${STEAMAPPDIR}/media/maps/$string/spawnpoints.lua" ]; then
            result="{ name = \"$string\", file = \"media/maps/$string/spawnpoints.lua\" },"
            result=$(escape_sed_replacement "$result")
            sed -i "/function SpawnRegions()/,/return {/ {    /return {/ a\
            \\\t\t$result
            }" "${SPAWNREGIONS_FILE}"
          fi
        fi
    done
  elif [ -n "${map_list}" ]; then
    echo "*** INFO: The spawn regions file does not exist yet, the spawn points of the new maps will be added on the next start ***"
  fi
fi

# The server picks its language from LANG, but a locale that was never generated in the
# image is silently ignored by glibc, so the language change looks like it did nothing.
# Warn about it instead, pointing at the build argument that generates extra locales.
if [ -n "${LANG}" ] && ! locale -a 2>/dev/null | sed -E 's/\.utf-?8$/.utf8/I' | grep -Fxiq "$(printf '%s' "${LANG}" | sed -E 's/\.utf-?8$/.utf8/I')"; then
  echo "*** WARNING: the locale ${LANG} is not generated in this image, so the server will fall back to the default one. Rebuild the image with --build-arg EXTRA_LOCALES=\"${LANG}\" to add it ***"
fi

# Fix to a bug in start-server.sh that causes to no preload a library:
# ERROR: ld.so: object 'libjsig.so' from LD_PRELOAD cannot be preloaded (cannot open shared object file): ignored.
export LD_LIBRARY_PATH="${STEAMAPPDIR}/jre64/lib:${LD_LIBRARY_PATH}"

## Fix the permissions in the data and workshop folders
# Create both roots first: a fresh container has no steamapps/workshop directory yet.
mkdir -p "${STEAMAPPDIR}/steamapps/workshop" "${HOMEDIR}/Zomboid"
# Every file is still checked, so a mod added from outside the container and owned by
# another user is fixed even when the root folder already belongs to steam.
run_interruptible fix_ownership "${STEAMAPPDIR}/steamapps/workshop" "${HOMEDIR}/Zomboid"
# When binding a host folder with Docker to the container, the resulting folder has these permissions "d---" (i.e. NO `rwx`) 
# which will cause runtime issues after launching the server.
# Fix it the adding back `rwx` permissions for the file owner (steam user)
chmod 755 "${HOMEDIR}/Zomboid"

#############################################
#                                           #
# Graceful shutdown                         #
#                                           #
#############################################

# Docker delivers SIGTERM to PID 1 only (this script) and never to the rest of the
# process tree, and bash does not relay signals to its children. Previously the server
# was launched as a plain foreground child, so the JVM never learned that a shutdown was
# happening: `docker compose stop`, `docker compose down` and Ctrl+C all ended in a
# SIGKILL after the grace period, losing every unsaved world change.
#
# The server reads console commands from stdin, and its `quit` command saves the world
# and exits. So stdin is wired to a FIFO that this script keeps open, and a SIGTERM
# handler writes `quit` into it and waits for the server to finish saving.
#
# NOTE: saving a large world can take well over Docker's default 10s grace period, so
# `stop_grace_period` is raised in docker-compose.yml to match.
SERVER_CONSOLE="/tmp/pz-console"
rm -f "${SERVER_CONSOLE}"
mkfifo "${SERVER_CONSOLE}"

# Open the FIFO read-write and hold it for the lifetime of this script. Without a writer
# held open, the server would read EOF on stdin as soon as it started and stop accepting
# console commands.
exec {CONSOLE_FD}<>"${SERVER_CONSOLE}"

shutdown_server() {
  # A second signal while the world is still saving must not restart the handler.
  if [ -n "${SHUTDOWN_STARTED}" ]; then
    return
  fi
  SHUTDOWN_STARTED=1

  echo "*** INFO: Shutdown signal received, sending 'quit' to the server console to save the world ***"
  printf 'quit\n' >&"${CONSOLE_FD}"

  # Block until the server has written everything out and exited on its own.
  #
  # `wait` also returns 128+signal when *it* gets interrupted by a further signal, which
  # is indistinguishable by status alone from the server having been killed. Retrying
  # while the process is still alive is what keeps an impatient second Ctrl+C from
  # abandoning a save that is still in progress. Once `wait` reaps the server the PID is
  # gone, so `kill -0` fails and the loop ends.
  while true; do
    wait "${SERVER_PID}"
    SHUTDOWN_EXIT=$?
    if [ "${SHUTDOWN_EXIT}" -le 128 ] || ! kill -0 "${SERVER_PID}" 2>/dev/null; then
      break
    fi
    echo "*** INFO: Still saving, waiting for the server to finish ***"
  done
  echo "*** INFO: Server stopped cleanly with exit code ${SHUTDOWN_EXIT} ***"
}

# `su -c` hands its argument to a shell, which parses it a second time and splits every
# value on whitespace. `runuser -u ... --` execs the command directly instead, so each
# element of ARGS reaches the server as one argument. It also keeps the environment (and
# so LANG and LD_LIBRARY_PATH, exported above) instead of resetting it like `su -` does.
#
# The redirection below is opened by this shell (still root) before privileges are
# dropped, so the server inherits an already-open descriptor and the FIFO's ownership is
# irrelevant.
export LANG
cd "${STEAMAPPDIR}" || exit 1

# Until the server PID exists the real handler cannot wait for it, but a signal in that
# small window must not kill this script and leave an orphaned server behind. Park the
# request in a flag and shut the server down as soon as it has been started.
SERVER_PID=""
SHUTDOWN_REQUESTED=0
pre_launch_shutdown() {
  SHUTDOWN_REQUESTED=1
}
trap pre_launch_shutdown TERM INT

runuser -u steam -- ./start-server.sh "${ARGS[@]}" <"${SERVER_CONSOLE}" &
SERVER_PID=$!

# Installed only once the PID is known, so the handler can never reference an unset PID.
trap shutdown_server TERM INT

if [ "${SHUTDOWN_REQUESTED}" == "1" ]; then
  shutdown_server
fi

wait "${SERVER_PID}"
SERVER_EXIT=$?

# If the handler ran, it already waited for the server's real exit status. The `wait`
# above only reports 128+signal in that case, or an error if the handler reaped first.
if [ -n "${SHUTDOWN_STARTED}" ]; then
  SERVER_EXIT=${SHUTDOWN_EXIT:-0}
fi

rm -f "${SERVER_CONSOLE}"
exit "${SERVER_EXIT}"
