# Project Zomboid dedicated server container

A Docker image that downloads and runs the **Project Zomboid dedicated server** with
SteamCMD, ready for Docker, Docker Compose and Kubernetes.

The ready-to-use image is published on Docker Hub:

<https://hub.docker.com/r/danixu86/project-zomboid-dedicated-server>

All tags are listed at
<https://hub.docker.com/r/danixu86/project-zomboid-dedicated-server/tags>.

> **Note:** Build 42 is the stable build, so the default image already runs it. The old
> `unstable` Steam branch no longer exists: setting `STEAMAPPBRANCH=unstable` fails with
> `ERROR! Failed to set beta 'unstable'`. When a beta is open, its name is `pre-release`.
> See [SteamDB](https://steamdb.info/app/380870/depots/) for the branches that currently
> exist.

> **Warning:** running the image on Windows through WSL2 in Docker Desktop makes server
> startup significantly slower, especially with many mods (15–40 minutes is possible). Use
> a Linux host or a Linux VM if startup time matters.

## Contents

- [Quick start](#quick-start)
- [Image tags](#image-tags)
- [Run-time environment variables](#run-time-environment-variables)
- [Build-time variables](#build-time-variables)
- [Compose variables](#compose-variables)
- [Persistent data](#persistent-data)
- [Required ports](#required-ports)
- [How startup works](#how-startup-works)
- [Scripts folder](#scripts-folder)
- [Soft reset](#soft-reset)
- [Troubleshooting](#troubleshooting)
- [License](#license)

## Quick start

1. Copy the environment template and edit it:

   ```bash
   cp .env.template .env
   ```

   `ADMINPASSWORD` is mandatory on the first start: replace the `ChangeMePlease` value from
   the template. The rest of the variables are optional; see
   [Run-time environment variables](#run-time-environment-variables).

2. Start the container:

   ```bash
   docker compose up -d
   ```

   Compose uses the published `latest` image. To build the image from this checkout
   instead, add `--build`:

   ```bash
   docker compose up -d --build
   ```

3. Follow the logs:

   ```bash
   docker compose logs -f
   ```

Without Compose, the equivalent command is:

```bash
docker run -d --name pz-server \
  --restart unless-stopped \
  --stop-timeout 120 \
  -p 16261:16261/udp -p 16262:16262/udp \
  -p 8766:8766/udp -p 8767:8767/udp \
  -p 127.0.0.1:27015:27015/tcp \
  -v "$PWD/data:/home/steam/Zomboid" \
  -v "$PWD/workshop-mods:/home/steam/pz-dedicated/steamapps/workshop" \
  --env-file .env \
  danixu86/project-zomboid-dedicated-server:latest
```

The server stores its world, configuration, database and logs in
`/home/steam/Zomboid` (or `CACHEDIR`). Mount that path on a persistent volume (the provided
`docker-compose.yml` uses `./data`) or the world is lost when the container is recreated.

## Image tags

| Tag | Meaning |
|---|---|
| `latest` | Newest stable server image. |
| `latest-release` | Same image as `latest`. |
| `latest-unstable` | Newest beta server image. The tag only moves while a beta is open. |
| `<version>-release` | A specific stable server version. |
| `<version>-release-N` | Rebuild (`-2`, `-3`…) of a version that was already published. |
| `<version>-unstable`, `<version>-unstable-N` | Beta version and its rebuilds. |
| `build-<id>-release`, `build-<id>-unstable` | The image that holds Steam build `<id>`. The CI uses these to know which Steam builds are already published. |

A published version tag is **never overwritten**. Rebuilding an existing version publishes
a new revision (`42.20.4-release-2`, then `-3`…) and moves `latest` and `latest-release`
to it, so a pinned tag always keeps pointing at the same image. A hotfix that keeps the
version number is published the same way, as the next revision.

## Run-time environment variables

The entrypoint accepts the following variables. Values are read on every start, so a
recreated container applies changes (a plain restart keeps the old environment). Boolean variables are enabled with `1` or `true`
(case-insensitive); anything else, including `0` or `false`, leaves them disabled.
`STEAMVAC` is the exception: it only accepts `true` or `false`.
An unset variable usually leaves the value already stored in the server INI untouched;
`MOD_IDS` and `WORKSHOP_IDS` are the exception (see [Mods and Workshop](#mods-and-workshop)).

### Server identity and access

| Variable | Default | Description |
|---|---|---|
| `SERVERNAME` | `servertest` | Server and data profile name. Changing it creates a new world; the old one is kept and is used again if you revert the name. Do not use spaces or special characters. |
| `ADMINUSERNAME` | `admin` | Administrator username. Existing admins are not renamed. |
| `ADMINPASSWORD` | — | Password of the admin account, used to create it on the first start (mandatory then). It is only passed to the server while its player database (`Zomboid/db/<SERVERNAME>.db`) does not exist yet, because the server writes command-line arguments to its logs in clear text. Once the server exists it is ignored and can be removed; change the admin password in game instead. |
| `PASSWORD` | — | Server join password, written to the INI. |
| `RCONPASSWORD` | — | RCON password, written to the INI. Required to use RCON. |
| `DISPLAYNAME` | — | Server name shown in the in-game browser (`PublicName`). |
| `PUBLIC` | INI value | `true` lists the server in the in-game browser, `false` hides it. |
| `DEBUG` | `false` | Starts the server in debug mode. |
| `COOP` | `false` | Runs a co-op server instead of a dedicated server, disabling the default admin. |
| `NOSTEAM` | `false` | Disables Steam integration so non-Steam clients can connect. |

### Network

| Variable | Default | Description |
|---|---|---|
| `IP` | All interfaces | Interface the server listens on (`-ip`). |
| `PORT` | `16261` | Main game port (`-port`). |
| `UDPPORT` | `16262` | Secondary UDP port for direct connections (`UDPPort` in the INI; there is no command-line argument). |
| `STEAMPORT1` | INI value (`8766`) | First additional Steam port (`-steamport1`). `docker-compose.yml` publishes the port it names. |
| `STEAMPORT2` | INI value (`8767`) | Second additional Steam port (`-steamport2`). `docker-compose.yml` publishes the port it names. |
| `STEAMVAC` | INI value | `true` or `false` enables or disables Steam VAC (`-steamvac`). |

### Memory and JVM

| Variable | Default | Description |
|---|---|---|
| `MEMORY` | — | Initial and maximum JVM heap, for example `8192m`, unless `MIN_MEMORY` or `MAX_MEMORY` replaces one of them. |
| `MIN_MEMORY` | — | Initial JVM heap, for example `2048m`. Overrides `MEMORY` for the initial heap. |
| `MAX_MEMORY` | — | Maximum JVM heap, for example `4096m`. Overrides `MEMORY` for the maximum heap. |
| `JVM_ARGS` | Tuned defaults (below) | JVM arguments that **replace** the defaults, so include every flag you want. |
| `JVM_EXTRA_ARGS` | — | JVM arguments **added** after the defaults (or after `JVM_ARGS`). When a flag is given twice the last one wins, so this can also override a default. |

When none of the memory variables is set, the game's own default applies (`-Xmx8g` in
`ProjectZomboid64.json`). The container needs roughly 1 to 1.5 GB on top of the heap, so
keep that headroom if you set a memory limit on it.

The default JVM arguments are:

```
-XX:ReservedCodeCacheSize=512m -Djava.net.preferIPv4Stack=true -XX:+AlwaysPreTouch -XX:+PerfDisableSharedMem -XX:+UseStringDeduplication -XX:+UseCompactObjectHeaders -XX:+ExitOnOutOfMemoryError -Xlog:gc*:file=/home/steam/Zomboid/gc.log:time,uptime,level,tags:filecount=5,filesize=20m
```

The game's `ProjectZomboid64.json` already selects ZGC and sets
`-XX:-OmitStackTraceInFastThrow`. `AlwaysPreTouch` commits the whole initial heap at startup
(a slightly slower boot, RAM in use immediately). The GC log rotates through 5 files of
20 MB in the data folder.

`JVM_ARGS` and `JVM_EXTRA_ARGS` are split on whitespace and quotes are not interpreted, so a
single value cannot contain a space. Before the server starts, the flags are tried on the
bundled JVM: a flag the JVM rejects, or an initial heap larger than the maximum, stops the
container with a clear error instead of a server that never comes up.

#### Transparent huge pages

The heap can be backed by transparent huge pages, which noticeably reduces the cost of
memory access with a large heap. ZGC keeps the heap in shared memory, so the host's
`shmem_enabled` setting has to allow it:

```bash
cat /sys/kernel/mm/transparent_hugepage/shmem_enabled
```

If it shows `[never]` or `[deny]`, switch it to `advise` (only programs that ask for huge
pages use them):

```bash
echo advise | sudo tee /sys/kernel/mm/transparent_hugepage/shmem_enabled
```

That lasts until the next reboot. To keep it, add `transparent_hugepage_shmem=advise` to the
kernel command line, or create a tmpfiles rule:

```bash
echo 'w /sys/kernel/mm/transparent_hugepage/shmem_enabled - - - - advise' | sudo tee /etc/tmpfiles.d/thp-shmem.conf
```

Then set `JVM_EXTRA_ARGS=-XX:+UseTransparentHugePages`. With `-Xlog:gc+init` added too, the
server log shows `Large Page Support: Enabled (Transparent)`, and on the host
`grep ShmemHugePages /proc/meminfo` shows how much of the heap the huge pages back.

### Mods and Workshop

| Variable | Default | Description |
|---|---|---|
| `WORKSHOP_IDS` | — | Semicolon-separated Workshop IDs to install. An empty value clears the existing list. |
| `MOD_IDS` | — | Semicolon-separated Mod IDs written to the INI, in load order. These are the `id=` values of each mod's `mod.info`, not the Workshop IDs: one Workshop item can hold several mods. An empty value clears the existing list. |
| `MODFOLDERS` | `workshop,steam,mods` | Comma-separated mod sources and load order. |
| `SELF_MANAGED_MODS` | `false` | When `true`, the entrypoint does **not** modify `Mods` or `WorkshopItems` in the INI. Use it when another tool manages them. |

An empty or unset `MOD_IDS`/`WORKSHOP_IDS` **clears** the corresponding INI entry on every
start. Set `SELF_MANAGED_MODS=true` when another tool writes those entries.

> In Build 42, mod IDs in the INI need a leading backslash. Write `MOD_IDS` exactly as the
> INI should read, with one backslash per mod: `MOD_IDS=\mod1;\mod2`. Double backslashes,
> which older versions of this README asked for, are folded into single ones.

A commonly misnamed variable (`MODS`, `MOD_ID`, `WORKSHOP_ITEMS`…) set instead of
`MOD_IDS` or `WORKSHOP_IDS` is reported in the log, and the INI entry is then left untouched
instead of being cleared.

[PZMM](https://github.com/SEVNC3/pz-mod-manager) is an example of an external manager that
writes `Mods=` and `WorkshopItems=` from the host (its `Map=` is replaced, see below): `PZ_HOME=./data pzmm server
export <SERVERNAME>`. Pair it with `SELF_MANAGED_MODS=true`.

Maps shipped by the Workshop items listed in `WorkshopItems=` are linked (not copied) into
the game's `media/maps` folder and added to `Map=`. Only the mods enabled in `Mods=` count:
when a Workshop item holds several mods and you enable just one of them, the maps of the
others are left out (a mod's ID is the `id=` line of its `mod.info`).

`Map=` is rebuilt from the enabled mods on every start: the maps of added mods appear, those
of removed mods disappear, and manual edits to the line are discarded. Maps are listed in the
order of `WORKSHOP_IDS`, with `Muldraugh, KY` last; change that order when two maps overlap.
A mod folder named like one of the game's own maps (spawn-location mods do this) is listed in
`Map=` but never replaces the game's folder.

### Updates

| Variable | Default | Description |
|---|---|---|
| `FORCEUPDATE` | `false` | Runs a SteamCMD update on every start. It retries three times and aborts the start if the update keeps failing. |
| `FORCESTEAMCLIENTSOUPDATE` | `false` | Copies fresh `steamclient.so` libraries before starting. Only use it if Workshop downloads are failing. |
| `STEAMAPPBRANCH` | image value (`public`) | Branch used by `FORCEUPDATE`. It is also the build-time branch; see [Build-time variables](#build-time-variables). |

To update the server, the reproducible way is to publish a new image and recreate the
container:

```bash
docker compose pull
docker compose up -d
```

`FORCEUPDATE=true` updates the server copy inside the running container. That copy is not
one of the mounted paths, so the update disappears when the container is recreated.

### Presets and soft reset

| Variable | Default | Description |
|---|---|---|
| `SERVERPRESET` | — (server defaults) | Preset copied to `SandboxVars.lua` when the profile is created. An unknown name aborts the start. |
| `SERVERPRESETREPLACE` | `false` | When `true`, overwrites an existing `SandboxVars.lua` with the selected preset on every start. |
| `SOFTRESET` | `false` | Enables the soft-reset option. See [Soft reset](#soft-reset) before using it. |

Available presets in Build 42: `Apocalypse`, `Extinction`, `Outbreak`, `Rising`,
`SixMonthsLater`.

### Locale and language

| Variable | Default | Description |
|---|---|---|
| `LANG` | `en_US.UTF-8` in `.env.template` | System locale (encoding, collation, date formats) and the source of the PZ language. |
| `PZ_LANGUAGE` | — (derived from `LANG`) | Exact PZ translation folder. Set it when the PZ code does not match the ISO language in `LANG`. |

The image does not set `LANG` itself, so a plain `docker run` without it falls back to the
base image locale. All locales shipped with PZ are generated by default; `EXTRA_LOCALES`
can override that list at build time. A warning is printed when the requested locale is
missing.

PZ reads the translation from the Java `user.language` property, which Java derives from
`LANG`. That only selects the right folder when the ISO language code matches the PZ folder
name (`ES`, `FR`, `DE`…). For the rest, set `PZ_LANGUAGE` to the exact PZ code:

| PZ code | Translation | System locale | How to select |
|---|---|---|---|
| `AR` | Español (Argentina) | `es_AR.UTF-8` | `PZ_LANGUAGE=AR` |
| `CA` | Català | `ca_ES.UTF-8` | `LANG=ca_ES.UTF-8` |
| `CH` | Chinese (Traditional) | `zh_TW.UTF-8` | `PZ_LANGUAGE=CH` |
| `CN` | Chinese (Simplified) | `zh_CN.UTF-8` | `PZ_LANGUAGE=CN` |
| `CS` | Čeština | `cs_CZ.UTF-8` | `LANG=cs_CZ.UTF-8` |
| `DA` | Dansk | `da_DK.UTF-8` | `LANG=da_DK.UTF-8` |
| `DE` | Deutsch | `de_DE.UTF-8` | `LANG=de_DE.UTF-8` |
| `EN` | English | `en_US.UTF-8` | `LANG=en_US.UTF-8` |
| `ES` | Español (España) | `es_ES.UTF-8` | `LANG=es_ES.UTF-8` |
| `ES_CL` | Español (Chile) | `es_CL.UTF-8` | `PZ_LANGUAGE=ES_CL` |
| `ES_MX` | Español (México) | `es_MX.UTF-8` | `PZ_LANGUAGE=ES_MX` |
| `FI` | Suomi | `fi_FI.UTF-8` | `LANG=fi_FI.UTF-8` |
| `FR` | Français | `fr_FR.UTF-8` | `LANG=fr_FR.UTF-8` |
| `HU` | Magyar | `hu_HU.UTF-8` | `LANG=hu_HU.UTF-8` |
| `ID` | Bahasa Indonesia | `id_ID.UTF-8` | `LANG=id_ID.UTF-8` |
| `IT` | Italiano | `it_IT.UTF-8` | `LANG=it_IT.UTF-8` |
| `JP` | Japanese | `ja_JP.UTF-8` | `PZ_LANGUAGE=JP` |
| `KO` | Korean | `ko_KR.UTF-8` | `PZ_LANGUAGE=KO` |
| `NL` | Nederlands | `nl_NL.UTF-8` | `LANG=nl_NL.UTF-8` |
| `NO` | Norsk | `nb_NO.UTF-8` | `PZ_LANGUAGE=NO` |
| `PL` | Polski | `pl_PL.UTF-8` | `LANG=pl_PL.UTF-8` |
| `PT` | Português (Portugal) | `pt_PT.UTF-8` | `LANG=pt_PT.UTF-8` |
| `PTBR` | Português (Brasil) | `pt_BR.UTF-8` | `PZ_LANGUAGE=PTBR` |
| `RO` | Română | `ro_RO.UTF-8` | `LANG=ro_RO.UTF-8` |
| `RU` | Russian | `ru_RU.UTF-8` | `LANG=ru_RU.UTF-8` |
| `STREW` | Strewberrie (joke) | — | `PZ_LANGUAGE=STREW` |
| `TH` | Thai | `th_TH.UTF-8` | `LANG=th_TH.UTF-8` |
| `TR` | Türkçe | `tr_TR.UTF-8` | `LANG=tr_TR.UTF-8` |
| `UA` | Ukrainian | `uk_UA.UTF-8` | `PZ_LANGUAGE=UA` |

`PZ_LANGUAGE` accepts any of these codes and is case-insensitive. The server falls back to
English when the folder does not exist. `STREW` is an intentional joke translation with no
system locale.

You can combine both variables: `LANG` sets the system locale (encoding, collation, date
formats) and `PZ_LANGUAGE` forces the translation folder. For example, `LANG=zh_CN.UTF-8`
and `PZ_LANGUAGE=CN` gives Simplified Chinese text with a matching system locale.

### Data directory

| Variable | Default | Description |
|---|---|---|
| `CACHEDIR` | — (server default: `$HOME/Zomboid`) | Server data directory (`-cachedir`). When set, mount that path on a persistent volume instead of `/home/steam/Zomboid`. The INI, the sandbox preset and the map files are written there too. |

## Build-time variables

| Variable | Default | Description |
|---|---|---|
| `STEAMAPPBRANCH` | `public` | Steam branch to download at build time. Leave it unset for stable; use `pre-release` when a beta is open. See [SteamDB](https://steamdb.info/app/380870/depots/). |
| `EXTRA_LOCALES` | All PZ locales (see [Locale and language](#locale-and-language)) | Space-separated system locales to generate, in addition to the base image's `en_US.UTF-8`. Set it only to override the default list. |

Build directly:

```bash
docker build --build-arg STEAMAPPBRANCH=pre-release -t pz-server .
```

Or let Docker Compose read `STEAMAPPBRANCH` and `EXTRA_LOCALES` from `.env` (an unset
`STEAMAPPBRANCH` means `public`):

```bash
docker compose build
```

`STEAMAPPBRANCH` is also stored in the image environment, so `FORCEUPDATE` keeps updating
the same branch at runtime.

## Compose variables

The provided `docker-compose.yml` also reads these variables from `.env` (Docker Compose
loads that file automatically):

| Variable | Default | Description |
|---|---|---|
| `PROJECT_ZOMBOID_DATA` | `./data` | Host path mounted at `/home/steam/Zomboid`. |
| `PROJECT_ZOMBOID_WORKSHOP_MODS` | `./workshop-mods` | Host path mounted at `/home/steam/pz-dedicated/steamapps/workshop`. |

`PORT` and `UDPPORT` are also used for the published UDP ports, so changing one in `.env`
moves both the server and the host mapping.

## Persistent data

| Host path (compose default) | Container path | Contents |
|---|---|---|
| `./data` | `/home/steam/Zomboid` | World saves, INI files, PZ database, logs and backups. |
| `./workshop-mods` | `/home/steam/pz-dedicated/steamapps/workshop` | Workshop mods and maps. |

The container creates both paths, and Docker creates the host bind directories when they do
not exist. Keep them if you want to preserve the world, users, bans or mods. The server
installation itself (`STEAMAPPDIR`) is part of the image and is not persisted; install a new
image to update it.

> Changing `SERVERNAME` creates a new profile. The previous world is not deleted; switch the
> name back to load it again.

## Required ports

The full list is documented in the
[official wiki](https://pzwiki.net/wiki/Dedicated_server#Forwarding_required_ports). The
image exposes `16261-16262/udp`, `8766-8767/udp` and `27015/tcp`.

| Port | Protocol | Purpose | Configuration |
|---|---|---|---|
| `16261` | UDP | Main game port used by Steam and non-Steam clients. | `PORT` |
| `16262` | UDP | Secondary UDP port for direct connections. | `UDPPORT` |
| `8766`, `8767` | UDP | Additional Steam ports. | `STEAMPORT1`, `STEAMPORT2` |
| `27015` | TCP | RCON. Only needed by external RCON clients. | PZ default; published on the host loopback in `docker-compose.yml` |

The official wiki lists the two UDP ports (`16261` and `16262`) as the required ones. Some
hosting guides also open a few extra UDP ports above `16262` (one per player slot) for
direct connections; adjust that range for a large server if your clients need it. The
provided `docker-compose.yml` publishes the Steam ports named by `STEAMPORT1`/`STEAMPORT2`
(`8766`/`8767` by default).

If you change `PORT` or `UDPPORT`, update the published UDP ports to match. The
`docker-compose.yml` reads both from `.env`.

> RCON is not encrypted. `docker-compose.yml` publishes `27015/tcp` on `127.0.0.1` only;
> remove that prefix to reach it from other hosts, and only on a trusted network.

The image healthcheck probes the main UDP port (`PORT`, default `16261`) every two minutes.

## How startup works

On every start the entrypoint:

1. Optionally updates the server (`FORCEUPDATE`) or the Steam client libraries
   (`FORCESTEAMCLIENTSOUPDATE`).
2. Copies the selected `SERVERPRESET` to `SandboxVars.lua` when the profile is new or
   `SERVERPRESETREPLACE=true`.
3. Builds the argument list from the environment variables, tries the JVM arguments on the
   bundled JVM, and creates the server INI if needed, writing the options that are set
   (`Password`, `RCONPassword`, `Public`, `PublicName`, `UDPPort`, `Mods`, `WorkshopItems`).
4. Detects the maps shipped by the mods enabled in `Mods=` (from the Workshop items in
   `WorkshopItems=`), links them into
   `media/maps` and rebuilds the INI `Map=` line from them. When the spawn-regions file
   already exists, it also adds their spawn regions and removes those of maps that are gone.
5. Warns when the requested `LANG` was not generated in the image.
6. Fixes the ownership of the files in the data and Workshop folders that the `steam`
   user does not own yet.
7. Starts the server as the `steam` user.
8. On `SIGTERM`/`SIGINT` (for example `docker stop`), writes `quit` to the server console,
   waits for the world to be saved and exits with the server status.

The last point is why `docker-compose.yml` uses `stop_grace_period: 120s`: saving a large
world can take longer than Docker's default 10-second grace period. Give the container
that time, or it will be killed mid-save. With plain `docker run`, use
`--stop-timeout 120`.

The server downloads Workshop items on startup. New mods can require an additional restart
to load. The entrypoint scans the Workshop content that is already on disk, so a map
downloaded during a start is detected and added on the next one.

## Scripts folder

| Script | Purpose |
|---|---|
| `entry.sh` | Container entrypoint: configuration, map detection, permissions, server launch and graceful shutdown. |
| `search_folder.sh` | Searches the enabled mods of the Workshop items in use for maps and links them into `media/maps`. |
| `get_updates.sh` | Detects new server builds from Steam (through SteamCMD), builds and publishes the stable image and, while Steam has an open beta (`pre-release`, or `unstable` as it was called before), the beta image. It is meant to run in CI. |

The scheduled `Docker Image CI` workflow runs every six hours. It builds whenever Steam has
a build that is not published yet (its `build-<id>-*` tag is missing), which includes
hotfixes that keep the version number. The version and the build ID are read from the built
image itself, so the tags always describe what the image holds. It also rebuilds the image
when the Dockerfile or the scripts copied into it changed after the published image was
built, so a merged fix reaches Docker Hub without a manual step. If Steam cannot be reached,
the workflow fails rather than silently never building again. To
publish immediately, run the `Docker Image CI` workflow manually with `force_build`
enabled, or locally:

```bash
docker login
FORCE_BUILD=true ./scripts/get_updates.sh
```

## Soft reset

> **Warning:** soft reset is currently unreliable and can crash the server. The tasks below
> are not performed reliably, so the world may not change as expected.

According to the original announcement, a soft reset should:

- Remove items from the ground and from containers (including player-made containers), then
  respawn loot.
- Remove corpses and zombified players, and reset zombies.
- Remove blood splatter and reset building alarms.
- Reset the game clock, restoring water and electricity.
- Keep player-made buildings and player inventories.

It is implemented by switching on `-Dsoftreset`, which removes files such as
`zombie_X_Y.bin`, `map_t.bin`, `map_meta.bin` and `reanimated.bin` from the server data
folder.

## Troubleshooting

### The server does not start on the first run

`ADMINPASSWORD` is mandatory until the server has created its data at least once. Set it and
start the container; without it the entrypoint stops with an error. It is ignored from then
on, and can be removed.

### `ERROR! Failed to set beta 'unstable'`

That branch no longer exists on Steam. Leave `STEAMAPPBRANCH` unset for the stable build, or
set it to `pre-release` only while a beta is open.

### RCON does not connect

Check that `RCONPASSWORD` is set and that the RCON client points at the right port.
`docker-compose.yml` publishes `27015/tcp` on the host loopback only; remove the
`127.0.0.1:` prefix to reach it from other hosts.

### A locale warning appears at startup

The requested `LANG` was not generated in the image. Every PZ locale is included by
default, so this is probably a locale outside that list. Add it to the `EXTRA_LOCALES`
build argument (or to `EXTRA_LOCALES` in `.env` for Compose), keeping the existing entries,
and rebuild the image.

### Startup is very slow on Windows

Running through WSL2 and Docker Desktop is significantly slower than a Linux host,
especially with many mods. Use a Linux host or VM where possible.

### Changes to environment variables are not applied

Some variables only write their value when they are set, so unset variables keep whatever
is already in the server INI. `MOD_IDS` and `WORKSHOP_IDS` are the exception: an empty value
clears the corresponding entry. Set the variable explicitly and recreate the container:
a plain restart keeps the environment the container was created with, so changes to `.env`
only apply with `docker compose up -d --force-recreate`.

## License

GNU General Public License v3.0. See [LICENSE](LICENSE).

Project Zomboid is a trademark of The Indie Stone. This project is not affiliated with or
endorsed by The Indie Stone.
