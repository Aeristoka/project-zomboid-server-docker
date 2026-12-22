# CLAUDE.md

Docker image for a Project Zomboid dedicated server. README.MD covers usage and startup order.

## Fork
- Fork of Danixu/project-zomboid-server-docker (`upstream`). Work happens on `Aeris_Fixes`; `main` mirrors upstream.
- When merging upstream, keep this fork's version of: map handling, Steam build ID detection, published Steam ports with RCON on loopback only, and the healthcheck.
- Leave out upstream's manager image, FUNDING.yml and issue forms.

## Publishing
- Never run `scripts/get_updates.sh` to test: it builds and pushes to Docker Hub.
- Published version and `build-*` tags are never overwritten.

## Keep in sync
- `EXTRA_LOCALES` default: Dockerfile and docker-compose.yml
- SteamCMD base tag: Dockerfile and `STEAMCMD_IMAGE` in get_updates.sh
- New file copied into the image: also add it to `IMAGE_SOURCES` in get_updates.sh, or changes to it won't trigger a rebuild
- Environment variables: entry.sh, .env.template and README.MD

## entry.sh
- Runs as root (PID 1) until `runuser` starts the server as `steam`.
- Run slow pre-launch steps through `run_interruptible`, or `docker stop` hangs.
- Write INI values with `set_ini_option`. An empty variable means "leave the INI alone", except `MOD_IDS` and `WORKSHOP_IDS`, where it clears the entry.
- `Map=` is rebuilt from the enabled mods on every start, so adding or removing mods fixes up the server by itself. Manual edits to it are discarded on purpose.

## Testing
- No test suite. Run `bash -n` on each script in `scripts/` (one file per call); use `docker build .` for image changes (downloads the full game server).
