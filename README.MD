# Project Zomboid dedicated server container

This Dockerfile downloads the Project Zomboid dedicated server using SteamCMD. Will allow you to deploy with ease a server in Kubernetes, Docker...

The ready to use image is available here:

https://hub.docker.com/r/danixu86/project-zomboid-dedicated-server

> **Note:** Build 42 is now the stable build, so the default image already runs it. The beta branch is now called `pre-release` (build with `STEAMAPPBRANCH=pre-release` to try it). The `unstable` branch this note used to point at no longer exists on Steam: setting `STEAMAPPBRANCH` to it today fails the build with `ERROR! Failed to set beta 'unstable'`. See [SteamDB](https://steamdb.info/app/380870/depots/) for the branches that currently exist.

**WARNING:** Running the image on Windows using WSL2 in Docker Desktop will make the server startup times significantly slower. This is fine unless you are running alot of mods in which case server startup times may vary from 15 - 40 minutes. The best way to solve this problem is to run your container on a Linux based system or in a Linux VM.

## Run time environment variables

This image uses some env variables as arguments in the server command, allowing to configure it. The image supports the following environment variables:

`ADMINUSERNAME:` Sets the administrator username, otherwise `admin` will be used.

`ADMINPASSWORD:` Sets the password of the admin account when the server is created. Is mandatory at first startup or will fail. It is only passed to the server while the server's player database (`Zomboid/db/<SERVERNAME>.db`) does not exist yet, because the server logs every argument in clear text; once the server exists it is ignored, and you can remove it. Change the admin password in game after that.

`PASSWORD:` Sets or changes server password. Is optional.

`RCONPASSWORD:` Sets or changes RCON  password. Must be secure.

`PUBLIC:` Shows the server on the in-game browser if `true`, Hides it if `false`. Keeps the setting in the setting file if unset (`false` at first start). 

`DISPLAYNAME:` Sets or changes the servers name in the server browser. Keeps the setting in the setting file if unset.  

`CACHEDIR:` Set the folder where the data will be stored. By default the server stores the data in the Zomboid folder in home directory (/home/steam/Zomboid). Is recommended to store this data into a persistent volume to keep the server state.

`COOP:` Runs a coop server instead of a dedicated server. Disables the default admin from being accessible. Disabled by default.

`DEBUG:` Enable the debug mode in server

`FORCEUPDATE:` Force a server update on every start. This process can be slow if the image is old.

`FORCESTEAMCLIENTSOUPDATE:` Forcibly update the steamclient.so libraries in the pz-dedicated directory before starting the server. May help with Workshop item downloads. Do not set if everything works fine.

`IP:` Set the interface IP where the server will listen. By default all the interfaces.

`MIN_MEMORY:` Initial memory allocation for the JVM (e.g., 2048m). Overrides `MEMORY` for the initial heap.

`MAX_MEMORY:` Maximum memory limit for the JVM (e.g., 4096m). Overrides `MEMORY` for the maximum heap.

`MEMORY:` Amount of memory to use in the server JVM (e.g., 8192m), used as both the initial and the maximum heap unless `MIN_MEMORY` or `MAX_MEMORY` replaces one of them. When none of the three is set, the game's own default applies (`-Xmx8g` in `ProjectZomboid64.json`). The container needs roughly 1 to 1.5 GB on top of the heap, so keep that headroom if you set a memory limit on it.

`JVM_ARGS:` Custom Java Virtual Machine arguments to pass to the server on startup. When set, these replace the built-in tuned defaults instead of adding to them, so include every flag you want. If left unset, the defaults are used. To add a flag to the defaults, use `JVM_EXTRA_ARGS` instead. The defaults are:

```
-XX:ReservedCodeCacheSize=512m -Djava.net.preferIPv4Stack=true -XX:+AlwaysPreTouch -XX:+PerfDisableSharedMem -XX:+UseStringDeduplication -XX:+UseCompactObjectHeaders -XX:+ExitOnOutOfMemoryError -Xlog:gc*:file=/home/steam/Zomboid/gc.log:time,uptime,level,tags:filecount=5,filesize=20m
```

The game's own `ProjectZomboid64.json` already selects ZGC and sets `-XX:-OmitStackTraceInFastThrow`. The GC log rotates through 5 files of 20 MB in the data folder.

`JVM_EXTRA_ARGS:` JVM arguments added after the defaults (or after `JVM_ARGS` when it is set). When a flag is given twice the last one wins, so this can also override a default. For example `JVM_EXTRA_ARGS=-XX:+UseTransparentHugePages` (see [Transparent huge pages](#transparent-huge-pages)).

`JVM_ARGS` and `JVM_EXTRA_ARGS` are split on whitespace and quotes are not interpreted, so a single value cannot contain a space. Before the server starts, the flags are tried on the bundled JVM: a flag the JVM rejects stops the container with a clear error instead of a server that never comes up.

`MODFOLDERS`: Mod folders to use to load the game mods. Allowed options are workshop, steam, and mods. Options must be separated by comma, for example: workshop,steam,mods

`NOSTEAM:` Starts the server in NoSteam mode, allowing to non steam users to connect.

`PORT:` Set the server port. By default 16261

`UDPPORT:` Set the second UDP port used by the server for direct connections (the `UDPPort` setting in the server INI file). By default 16262. This setting has no command line argument, so it is applied through the INI file.

`SERVERNAME:` Set the server name, which allows you to have multiple server versions. Changing the name will create a new server data, so current progress will not be available. Also will not be lost, just reverting the server name change will load it again. **NOTE: Don't use spaces or special characters or admin user will fail**

`SERVERPRESET:` Set the new servers default preset. If not set, the default is apocalypse. Allowed options are Apocalypse, Beginner, Builder, FirstWeek, SixMonthsLater, Survival and Survivor.

`SERVERPRESETREPLACE:` Replace the server preset by the one seted by the SERVERPRESET variable. By default false to avoid to replace custom configurations once the server has started.

`SOFTRESET:` Performs a soft reset in the server. More info in the Soft Reset section.

`STEAMPORT1 & STEAMPORT2:` Sets the two additional UDP ports Steam uses (the `SteamPort1` and `SteamPort2` INI settings, 8766 and 8767 by default). `docker-compose.yml` publishes whichever ports these variables name, so change them here rather than only in the INI file.

`STEAMVAC:` Enables or disables de SteamVac protection in server

`WORKSHOP_IDS:` Semicolon separated list of Workshop IDs to install to the server. Leaving this empty will clear any existing value!

`MOD_IDS:` Semicolon separated list of Mod IDs to install to the server, in load order. These are the `id=` values of each mod's `mod.info`, not the workshop IDs: one workshop item can hold several mods. Build 42 expects every mod ID to start with a single backslash, exactly as it appears in the server INI file, for example `MOD_IDS=\mod1;\mod2`. Write it with one backslash, the value is copied into the INI file as it is. Leaving this empty will clear any existing value, the same way `WORKSHOP_IDS` does. Use `SELF_MANAGED_MODS` if you want to keep the value written in the INI file. A commonly misnamed variable (`MODS`, `MOD_ID`, `Mods`...) set instead of this one is reported in the log, and the INI value is then left untouched instead of cleared.

`SELF_MANAGED_MODS:` When set to `1` or `true`, the container will NOT modify the `Mods` or `WorkshopItems` entries in the server INI. Use this if you manage mods/workshop items externally (for example via bind mounts or an external workshop manager). Default behavior (when unset or `false`) is for the entrypoint script to update `Mods` and `WorkshopItems` based on `MOD_IDS`/`WORKSHOP_IDS`.

For example, [PZMM](https://github.com/SEVNC3/pz-mod-manager) (free, open source) writes a mod profile's `Mods=`, `WorkshopItems=` and `Map=` lines into the INI from the host: `PZ_HOME=./data pzmm server export <SERVERNAME>`.

`LANG:` This env variable will set the container locales, which will be used by the pz server to set the language. Example (en_US.UTF-8, es_ES.UTF-8...). Only the locales generated in the image can be used: the base image provides `en_US.UTF-8` and the image adds the ones listed in the `EXTRA_LOCALES` build argument. A warning is printed on startup when the requested locale is missing.

Mods will install on second server start

Maps are added on the same start on which the mods are detected, right after the workshop items have been downloaded. Only the workshop items listed in `WorkshopItems=` are scanned, and their map folders are linked (not copied) into the game's `media/maps` folder. The maps added this way are remembered in `Zomboid/Server/<SERVERNAME>_automaps.txt`, so when a mod is removed its maps are removed from `Map=` too, while the entries you added by hand are kept.

## Build time environment variables

This env variables will be used at build time to generate the image.

`STEAMAPPBRANCH:` Sets the Project Zomboid beta branch to download. If not set, the stable (public) branch is used, which is what you want unless a beta is currently open. You can see a list of branches in the [SteamDB website](https://steamdb.info/app/108600/depots/).

This will work only when using the `docker compose` command. If you are building the image using the `docker build` command, then must be passed as argument, for example:

```bash
docker build --compress --no-cache --build-arg STEAMAPPBRANCH=<branch-name> .
```

## Transparent huge pages

The server's heap can be backed by transparent huge pages, which noticeably reduces the cost of memory access with a large heap. ZGC keeps the heap in shared memory, so this needs the host's `shmem_enabled` setting to allow it:

```bash
cat /sys/kernel/mm/transparent_hugepage/shmem_enabled
```

If it shows `[never]` or `[deny]`, switch it to `advise` (only programs that ask for huge pages use them):

```bash
echo advise | sudo tee /sys/kernel/mm/transparent_hugepage/shmem_enabled
```

That lasts until the next reboot. To keep it, add `transparent_hugepage_shmem=advise` to the kernel command line, or create a tmpfiles rule:

```bash
echo 'w /sys/kernel/mm/transparent_hugepage/shmem_enabled - - - - advise' | sudo tee /etc/tmpfiles.d/thp-shmem.conf
```

Then add `-XX:+UseTransparentHugePages` to `JVM_EXTRA_ARGS`. With `-Xlog:gc+init` added too, the server log shows `Large Page Support: Enabled (Transparent)`, and on the host `grep ShmemHugePages /proc/meminfo` shows how much of the heap the huge pages back.

## Soft Reset

Soft reset will perform the following tasks:

* Removes items from the ground.
* Removes items from containers and replaces them with new loot. This includes player-made containers.
* Removes corpses and zombified players.
* Resets zombies.
* Removes blood splatter.
* Resets building alarms.
* Resets the game clock. I’m not positive if this resets to day 1, but the original blog post implies that it does. So this would bring water and electricity back. Assuming your server settings have them * available at day 1.
* Player-made buildings won’t be deleted.
* Player inventories won’t reset.

Removing the following files in the Server data folder (ToDo: I have to search the equivalent files in modern version):

* all zombie_X_Y.bin files
* map_t.bin
* map_meta.bin
* reanimated.bin

Currently is not working correctly and will cause the server to crash when it is active. Also the above points are not performed so nothign will change in the server.

## Required ports

The required ports are docummented in the [Official wiki](https://pzwiki.net/wiki/Dedicated_Server#Forwarding_Required_Ports)

For now the ports are the following, but it can change.

### Steam clients ports

This ports are used by the Steam clients to connect with the server, so it must be opened in firewall and configured in NAT.

* 8766 UDP
* 8767 UDP
* 16261 UDP (configurable)

### Non Steam clients ports

This ports are used by the No Steam clients to connect with the server, so it must be opened in firewall and configured in NAT.

* 8766 UDP
* 8767 UDP
* 16261 UDP (configurable)
* 16262 - 16272 TCP (range depends of the above port and the clients slots)

### Notes

* The 16261 port can be changed using the PORT environment variable. This will affect at the TCP ports range, changing it to the next port. For example, if PORT is set to 12234, the TCP range will be 12234 - 12244.
* The TCP ports range is used by the clients, so every client slot will need a port. If your server plans to host 50 clients, then you will need to open 50 ports in firewall/nat... (16262 - 16312).
* The Wiki says that Non Steam ports is supposed to be for non steam clients, but I am using the steam client and those ports are used too.

## How to use the image

To setup the server you can use the docker-compose program:

* Copy the .env.template to .env and edit it with the settings you want. The only mandatory variable is ADMINPASSWORD and just the first time the server is executed (once is started at least once, it can be removed). The other variables are optional.
* Run the `docker-compose up -d` command to start the server.

## Scripts folder

In the scripts folders there are three scripts:

* entry.sh: The script used in the image to start the server
* search_folder.sh: Script to search through mod folders for any maps
* get_updates.sh: builds and publishes the stable image, and the unstable one while Steam has an open beta (the `pre-release` branch, or `unstable` as it was called before), whenever there is something new to publish. It needs Docker, and pushing needs Docker Hub permissions for the image.

The scheduled workflow asks Steam (through SteamCMD) for the current build ID of each branch, and builds whenever a build is not published yet. That includes hotfixes that keep the version number. It also rebuilds the image whenever the Dockerfile or the scripts copied into it changed after the published image was built, so a merged fix reaches Docker Hub within six hours without any manual step. To publish right away instead of waiting, run the `Docker Image CI` workflow manually with the `force_build` option ticked, or run the script by hand with `FORCE_BUILD=true ./scripts/get_updates.sh`. If Steam cannot be reached, the workflow fails rather than silently never building again.

Every image is tagged with:

* `<version>-release`: the server version, read from the built image itself (for example `42.22.2-release`).
* `build-<Steam build ID>-release`: the Steam build it holds. This tag is how the workflow knows a build is already published.
* `latest` and `latest-release`: these move to the newest image.

The unstable image gets the same tags with `unstable`, and `latest-unstable`.

A version that is already published is never overwritten: rebuilding it publishes a new revision of that version (`42.20.4-release-2`, then `-3`, and so on) and moves `latest` and `latest-release` to it, so a pinned version tag always keeps pointing at the same image.
