#!/bin/bash
#
# Builds and publishes the images whenever there is something new to publish:
#  - Steam has a build of the server that has not been published yet. Steam's build ID is
#    what decides, so hotfixes that keep the version number are picked up too, and there is
#    no forum or website to scrape.
#  - The Dockerfile or the scripts copied into the image changed after the published image
#    was built.
#  - FORCE_BUILD=true.
#
# Every published image gets these tags:
#  - <version>-release, or <version>-release-<n> when that version is already published, so
#    a pinned version tag never changes. The version is read from the built image itself.
#  - build-<steam build id>-release, the marker that tells later runs this Steam build is
#    already published. Never overwritten either.
#  - latest and latest-release, which move to the newest image.
# The unstable image gets the same with "unstable", and latest-unstable, while Steam has a
# public beta branch (see STEAM_BETA_BRANCHES) that differs from the stable one.

DOCKER_IMAGE="danixu86/project-zomboid-dedicated-server"
STEAMAPPID=380870
# The Steam beta branches the unstable image can follow. The developers have used both
# names: "unstable" for the Build 42 beta, "pre-release" since. Whichever public one exists
# is used; when several do, the one with the newest build (build IDs only grow).
STEAM_BETA_BRANCHES="pre-release unstable"
STEAMCMD_IMAGE="cm2network/steamcmd:root-trixie"
BUILD_UNSTABLE_VERSIONS=true
# Build even when nothing new was detected. The result is published as a new revision of
# the current version, never on top of an existing version tag.
FORCE_BUILD="${FORCE_BUILD:-false}"

# Fail at once on a missing tool instead of halfway through a run.
for dependency in curl jq git docker awk; do
  if ! command -v "${dependency}" >/dev/null 2>&1; then
    echo "*** ERROR: ${dependency} is required but was not found, aborting ***"
    exit 1
  fi
done

SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
cd "${SCRIPT_DIR}/../" || exit 1

# True when the argument is a version number such as 42, 42.13 or 42.13.1.
isVersion() {
  [[ "$1" =~ ^[0-9]+(\.[0-9]+)*$ ]]
}

# True when the given tag is published.
tagExists() {
  echo "${LATEST_IMAGES}" | grep -qx "\"$1\""
}

##########################################
##                                      ##
## Checking the published images        ##
##                                      ##
##########################################
# Docker Hub caps page_size at 100, so follow the "next" link until there are no more pages.
# A failed or malformed page aborts the run: a truncated tag list would break the check that
# keeps already published tags from being overwritten.
LATEST_IMAGES=""
TAGS_URL="https://registry.hub.docker.com/v2/repositories/${DOCKER_IMAGE}/tags?page_size=100"
TAGS_PAGES=0
while [ -n "${TAGS_URL}" ] && [ "${TAGS_PAGES}" -lt 50 ]; do
  TAGS_PAGE=$(curl -L -s --max-time 30 "${TAGS_URL}")
  if ! echo "${TAGS_PAGE}" | jq -e '.results' >/dev/null 2>&1; then
    echo "*** ERROR: could not read the tag list of ${DOCKER_IMAGE} from Docker Hub (${TAGS_URL}), aborting ***"
    exit 1
  fi
  LATEST_IMAGES+="$(echo "${TAGS_PAGE}" | jq '.results[]["name"]')"$'\n'
  TAGS_URL=$(echo "${TAGS_PAGE}" | jq -r '.next // empty')
  TAGS_PAGES=$((TAGS_PAGES + 1))
done
LATEST_IMAGES=$(echo "${LATEST_IMAGES}" | grep -v '^$' | sort -V)
# An empty answer (registry outage, rate limit) must stop the run: with no tags known the
# script would think nothing is published and push over the existing version tag.
if [ -z "${LATEST_IMAGES}" ]; then
  echo "*** ERROR: could not read the tag list of ${DOCKER_IMAGE} from Docker Hub, aborting ***"
  exit 1
fi
echo "Published images:"
echo -e "\tRELEASE: $(echo "${LATEST_IMAGES}" | grep -E '^"[0-9.]+-release(-[0-9]+)?"$' | tail -n1)"
echo -e "\tUNSTABLE: $(echo "${LATEST_IMAGES}" | grep -E '^"[0-9.]+-unstable(-[0-9]+)?"$' | tail -n1)"

##########################################
##                                      ##
## Checking if the images are outdated  ##
##                                      ##
##########################################
# A change to what goes into the images (the Dockerfile or the scripts it copies) has to
# reach Docker Hub without waiting for a new server build. Compare the last change to those
# files with the date of the published tag, and rebuild whenever the code is newer.
#
# --first-parent dates a merged pull request by when it landed on the branch, not by when
# its commits were written, which can be days earlier than the image it has to beat.
# This needs the full history, hence `fetch-depth: 0` in the workflow: in a shallow clone
# the only commit looks like it touched every file, and every run would rebuild.
IMAGE_SOURCES="Dockerfile scripts/entry.sh scripts/search_folder.sh"
LAST_SOURCE_CHANGE=$(git log -1 --first-parent --format=%ct -- ${IMAGE_SOURCES} 2>/dev/null)

# Prints true when the given tag was published before the last change to the image sources.
# Any missing piece of data answers false: a failed lookup must never turn into a rebuild on
# every single run.
image_is_outdated() {
  local published published_ts
  published=$(curl -L -s "https://registry.hub.docker.com/v2/repositories/${DOCKER_IMAGE}/tags/$1" | jq -r '.last_updated // empty' 2>/dev/null)
  published_ts=$(date -d "${published}" +%s 2>/dev/null)
  if [ -z "${published}" ] || [ -z "${published_ts}" ] || [ -z "${LAST_SOURCE_CHANGE}" ]; then
    echo false
  elif [ "${LAST_SOURCE_CHANGE}" -gt "${published_ts}" ]; then
    echo true
  else
    echo false
  fi
}

STABLE_OUTDATED=$(image_is_outdated latest-release)
UNSTABLE_OUTDATED=$(image_is_outdated latest-unstable)
echo -e "\n\nLast change to the image sources: $(date -u -d "@${LAST_SOURCE_CHANGE:-0}" '+%Y-%m-%d %H:%M UTC')"
echo -e "\tRELEASE image outdated: ${STABLE_OUTDATED}"
echo -e "\tUNSTABLE image outdated: ${UNSTABLE_OUTDATED}"

##########################################
##                                      ##
## Checking the builds on Steam         ##
##                                      ##
##########################################
# Prints the app info of the server as SteamCMD reports it. SteamCMD sometimes answers
# without the depot data on the first try, so it is asked a few times.
steam_app_info() {
  local attempt info
  for attempt in 1 2 3; do
    info=$(docker run --rm --entrypoint bash "${STEAMCMD_IMAGE}" -c \
      "\"\${STEAMCMDDIR}/steamcmd.sh\" +login anonymous +app_info_update 1 +app_info_print ${STEAMAPPID} +quit" 2>/dev/null)
    if echo "${info}" | grep -q '"branches"'; then
      echo "${info}"
      return 0
    fi
    echo "SteamCMD returned no branch data (attempt ${attempt}), retrying in 10s..." >&2
    sleep 10
  done
  return 1
}

# Prints the build ID of a Steam branch from the app info on stdin. Prints nothing when the
# branch does not exist or needs a password (a private beta).
branch_buildid() {
  awk -v want="\"$1\"" '
    !inb && $1 == "\"branches\"" { inb = 1; depth = 0; next }
    !inb { next }
    $1 == "{" { depth++; next }
    $1 == "}" {
      if (depth == 2 && cur == want) { if (!pwd && id != "") print id; exit }
      depth--
      if (depth <= 0) exit
      next
    }
    depth == 1 { cur = $1; id = ""; pwd = 0; next }
    depth == 2 && cur == want && $1 == "\"buildid\"" { id = $2; gsub(/"/, "", id) }
    depth == 2 && cur == want && $1 == "\"pwdrequired\"" { v = $2; gsub(/"/, "", v); if (v == "1") pwd = 1 }
  '
}

STEAM_PUBLIC_BUILD=""
STEAM_UNSTABLE_BUILD=""
STEAM_UNSTABLE_BRANCH=""
if STEAM_INFO=$(steam_app_info); then
  STEAM_PUBLIC_BUILD=$(echo "${STEAM_INFO}" | branch_buildid public)
  for beta_branch in ${STEAM_BETA_BRANCHES}; do
    beta_build=$(echo "${STEAM_INFO}" | branch_buildid "${beta_branch}")
    if [ -n "${beta_build}" ] && { [ -z "${STEAM_UNSTABLE_BUILD}" ] || [ "${beta_build}" -gt "${STEAM_UNSTABLE_BUILD}" ]; }; then
      STEAM_UNSTABLE_BUILD="${beta_build}"
      STEAM_UNSTABLE_BRANCH="${beta_branch}"
    fi
  done
fi
echo -e "\n\nSteam builds:"
echo -e "\tRELEASE (public): ${STEAM_PUBLIC_BUILD:-unknown}"
echo -e "\tUNSTABLE (${STEAM_UNSTABLE_BRANCH:-no beta branch}): ${STEAM_UNSTABLE_BUILD:-none}"

##################################
##                              ##
## Building the required images ##
##                              ##
##################################

# Prints the version of the server in the given image. The server logs it within the first
# second of starting, long before the world is loaded, so it is started on a throwaway data
# folder and stopped as soon as the line shows up.
image_version() {
  local container version
  container=$(docker run -d --user steam --entrypoint bash "$1" -c \
    'cd "${STEAMAPPDIR}" && exec ./start-server.sh -nosteam -cachedir=/tmp/versioncheck -servername versioncheck -adminpassword versioncheck </dev/null') || return 1
  version=$(timeout 300 docker logs -f "${container}" 2>&1 | grep -m1 -oE 'version=[0-9]+(\.[0-9]+)+' | cut -d "=" -f2)
  docker rm -f "${container}" >/dev/null 2>&1
  isVersion "${version}" && echo "${version}"
}

# Prints the Steam build ID of the server in the given image, from its Steam manifest.
image_buildid() {
  docker run --rm --entrypoint cat "$1" "/home/steam/pz-dedicated/steamapps/appmanifest_${STEAMAPPID}.acf" 2>/dev/null |
    awk '$1 == "\"buildid\"" { gsub(/"/, "", $2); print $2; exit }'
}

# Builds one image and publishes it. Stops at the first failure instead of pushing tags that
# were never built.
#   $1: release or unstable
#   $2: the Steam branch to install
publish_image() {
  local kind="$1" branch="$2"
  local build_args=() moving_tags=() push_tags=()
  local build_image version buildid version_tag revision tag

  if [ "${kind}" == "release" ]; then
    moving_tags=("latest" "latest-release")
  else
    moving_tags=("latest-unstable")
    build_args=(--build-arg "STEAMAPPBRANCH=${branch}")
  fi
  build_image="${DOCKER_IMAGE}:${moving_tags[-1]}"

  docker build --compress --no-cache "${build_args[@]}" -t "${build_image}" . || exit 1

  # What is actually in the image, which can differ from what Steam reported a few minutes
  # earlier if a new build came out in between.
  buildid=$(image_buildid "${build_image}")
  if ! [[ "${buildid}" =~ ^[0-9]+$ ]]; then
    echo "*** ERROR: the built image has no Steam build ID, so the game was not installed correctly. Nothing was published ***"
    exit 1
  fi
  version=$(image_version "${build_image}")
  echo "The built image holds version ${version:-unknown}, Steam build ${buildid}"

  # Never overwrite a version tag that is already published: whoever pinned 42.20.4-release
  # has to keep getting the very same image. A rebuild of a published version (a hotfix
  # that kept the version number, or a change to the Dockerfile or the scripts) goes out as
  # the next revision of that version instead, and the moving tags follow it.
  if [ -n "${version}" ]; then
    version_tag="${version}-${kind}"
    if tagExists "${version_tag}"; then
      revision=2
      while tagExists "${version}-${kind}-${revision}"; do
        revision=$((revision + 1))
      done
      version_tag="${version}-${kind}-${revision}"
      echo "Version ${version} is already published, publishing it as ${version_tag} to leave the existing tag untouched"
    fi
    push_tags+=("${version_tag}")
  else
    echo "*** WARNING: could not read the server version from the built image, publishing it without a version tag ***"
  fi

  # The build tag marks this Steam build as published. It is only ever pushed once.
  if ! tagExists "build-${buildid}-${kind}"; then
    push_tags+=("build-${buildid}-${kind}")
  fi

  push_tags+=("${moving_tags[@]}")
  for tag in "${push_tags[@]}"; do
    docker tag "${build_image}" "${DOCKER_IMAGE}:${tag}" || exit 1
  done
  for tag in "${push_tags[@]}"; do
    docker push "${DOCKER_IMAGE}:${tag}" || exit 1
  done
  echo "Published ${DOCKER_IMAGE} as: ${push_tags[*]}"
}

# Prints why an image has to be built, or nothing when it is up to date.
#   $1: release or unstable
#   $2: true when the published image is older than the image sources
#   $3: the Steam build ID of its branch, empty when unknown
build_reason() {
  local kind="$1" outdated="$2" steam_build="$3"
  if [ "${FORCE_BUILD}" == "true" ]; then
    echo "FORCE_BUILD is set"
  elif ! echo "${LATEST_IMAGES}" | grep -qE "^\"([0-9.]+-${kind}(-[0-9]+)?|build-[0-9]+-${kind})\"$"; then
    echo "no ${kind} image is published yet"
  elif [ "${outdated}" == "true" ]; then
    echo "the published image is older than the last change to the Dockerfile or the scripts"
  elif [ -n "${steam_build}" ] && ! tagExists "build-${steam_build}-${kind}"; then
    echo "Steam build ${steam_build} is not published yet"
  fi
}

UNSTABLE_FAILED=false
if [ "${BUILD_UNSTABLE_VERSIONS}" == true ]; then
  echo -e "\n\n****************************************************************************"
  echo "Checking the unstable image..."
  # Project Zomboid does not always have an open beta. Building one while Steam has no such
  # branch fails with "ERROR! Failed to set beta", and a branch that holds the very same
  # build as the stable one is not worth a second image.
  if [ -z "${STEAM_UNSTABLE_BUILD}" ]; then
    echo "Steam has no public beta branch (${STEAM_BETA_BRANCHES}) right now, or it could not be read. Skipping the unstable image."
  elif [ "${STEAM_UNSTABLE_BUILD}" == "${STEAM_PUBLIC_BUILD}" ]; then
    echo "The ${STEAM_UNSTABLE_BRANCH} branch holds the same build as the stable one (${STEAM_PUBLIC_BUILD}), skipping the unstable image."
  else
    REASON=$(build_reason unstable "${UNSTABLE_OUTDATED}" "${STEAM_UNSTABLE_BUILD}")
    if [ -n "${REASON}" ]; then
      echo -e "Building the unstable image from the ${STEAM_UNSTABLE_BRANCH} branch: ${REASON}.\n"
      # In a subshell, so a broken beta does not stop the stable image from being built. The
      # run is still reported as failed at the end.
      if ! ( publish_image unstable "${STEAM_UNSTABLE_BRANCH}" ); then
        echo "*** ERROR: the unstable image could not be published, continuing with the stable one ***"
        UNSTABLE_FAILED=true
      fi
    else
      echo "Steam build ${STEAM_UNSTABLE_BUILD} of the ${STEAM_UNSTABLE_BRANCH} branch is already published."
    fi
  fi
  echo "****************************************************************************"
fi

echo -e "\n\n****************************************************************************"
echo "Checking the stable image..."
REASON=$(build_reason release "${STABLE_OUTDATED}" "${STEAM_PUBLIC_BUILD}")
if [ -n "${REASON}" ]; then
  echo -e "Building the stable image: ${REASON}.\n"
  publish_image release public
elif [ -z "${STEAM_PUBLIC_BUILD}" ]; then
  # Without the Steam build there is no telling whether a new build is out. Fail the run, so
  # a lookup that stays broken shows up as a failed workflow instead of silently never
  # building again.
  echo "*** ERROR: could not read the Steam build of the public branch, so new builds cannot be detected ***"
  exit 1
else
  echo "Steam build ${STEAM_PUBLIC_BUILD} of the stable branch is already published."
fi
echo "****************************************************************************"

if [ "${UNSTABLE_FAILED}" == "true" ]; then
  echo "*** ERROR: the unstable image was not published, see above ***"
  exit 1
fi
