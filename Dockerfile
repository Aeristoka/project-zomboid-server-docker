###########################################################
# Dockerfile that builds a Project Zomboid Gameserver
###########################################################
# Pinned to the Debian release explicitly: ":root" follows whatever release the
# upstream image currently defaults to, which would change the OS silently.
FROM cm2network/steamcmd:root-trixie

# The upstream image is republished only now and then, so upgrade the packages it
# ships first, to pick up Debian security fixes released since its last build.
RUN apt-get update && apt-get -y upgrade && rm -rf /var/lib/apt/lists/*

LABEL maintainer="daniel.carrasco@electrosoftcloud.com"

ENV STEAMAPPID=380870
ENV STEAMAPP=pz
ENV STEAMAPPDIR="${HOMEDIR}/${STEAMAPP}-dedicated"
# Fix for a new installation problem in the Steamcmd client
ENV HOME="${HOMEDIR}"

# Receive the value from docker-compose as an ARG
ARG STEAMAPPBRANCH="public"
# Promote the ARG value to an ENV for runtime
ENV STEAMAPPBRANCH=$STEAMAPPBRANCH

# Install required packages
RUN apt-get update \
  && apt-get install -y --no-install-recommends --no-install-suggests \
  ca-certificates \
  dos2unix \
  netcat-traditional \
  && update-ca-certificates \
  && apt-get clean \
  && rm -rf /var/lib/apt/lists/*

# Generate locales to allow other languages in the PZ Server.
# The base image already generates en_US.UTF-8. This list covers every language shipped
# with Project Zomboid's media/lua/shared/Translate folder, except the STREW joke
# translation (it has no system locale). Keep it in sync with the default of
# EXTRA_LOCALES in docker-compose.yml.
ARG EXTRA_LOCALES="es_AR.UTF-8 ca_ES.UTF-8 zh_TW.UTF-8 zh_CN.UTF-8 \
cs_CZ.UTF-8 da_DK.UTF-8 de_DE.UTF-8 en_US.UTF-8 es_ES.UTF-8 \
es_CL.UTF-8 es_MX.UTF-8 fi_FI.UTF-8 fr_FR.UTF-8 hu_HU.UTF-8 \
id_ID.UTF-8 it_IT.UTF-8 ja_JP.UTF-8 ko_KR.UTF-8 nl_NL.UTF-8 \
nb_NO.UTF-8 pl_PL.UTF-8 pt_PT.UTF-8 pt_BR.UTF-8 ro_RO.UTF-8 \
ru_RU.UTF-8 th_TH.UTF-8 tr_TR.UTF-8 uk_UA.UTF-8"
RUN for extra_locale in ${EXTRA_LOCALES}; do \
      sed -i "s/^# *\(${extra_locale}\)/\1/" /etc/locale.gen; \
    done \
  # Generate locale
  && locale-gen

# Make sure SteamCMD itself is up to date before touching the app. The base
# image ships a steamcmd copy that can be stale, and steamcmd self-updates on
# launch; doing it in its own step, retrying, makes the later app download
# reliable. The real check is the app download below, so a self-update failure
# here does not abort the build on its own.
RUN for attempt in 1 2 3; do \
       bash "${STEAMCMDDIR}/steamcmd.sh" +quit && break; \
       echo "steamcmd self-update failed (attempt ${attempt}), retrying in 10s..."; \
       sleep 10; \
     done || true

# Download the Project Zomboid dedicated server app using the steamcmd app.
# SteamCMD sometimes fails on the first attempt with "Missing configuration"
# (exit code 8) until the app info is cached, and succeeds when run again, so
# the download is retried a few times before failing the build.
RUN set -x \
  && mkdir -p "${STEAMAPPDIR}" \
  # Before the download: SteamCMD switches to the steam user even when started as root, and
  # silently installs into ~/Steam instead when it cannot write to this folder.
  && chown -R "${USER}:${USER}" "${STEAMAPPDIR}" \
  && if [ -z "${STEAMAPPBRANCH}" ] || [ "${STEAMAPPBRANCH}" = "public" ]; then BETA_ARGS=""; \
     else BETA_ARGS="-beta ${STEAMAPPBRANCH}"; fi \
  && for attempt in 1 2 3; do \
       bash "${STEAMCMDDIR}/steamcmd.sh" +force_install_dir "${STEAMAPPDIR}" \
         +login anonymous \
         +app_update "${STEAMAPPID}" ${BETA_ARGS} validate \
         +quit \
       && break; \
       if [ "${attempt}" = "3" ]; then \
         echo "steamcmd failed after 3 attempts; dumping SteamCMD logs before failing the build"; \
         echo "===== SteamCMD log directory ====="; \
         find "${HOME}/Steam" -maxdepth 3 -type f -path '*/logs/*' -print 2>/dev/null || true; \
         echo "===== SteamCMD logs ====="; \
         tail -n 200 "${HOME}/Steam/logs/"* 2>/dev/null || true; \
         echo "===== SteamCMD stderr ====="; \
         tail -n 200 "${HOME}/Steam/logs/stderr.txt" 2>/dev/null || true; \
         exit 1; \
       fi; \
       echo "steamcmd failed (attempt ${attempt}), retrying in 10s..."; \
       sleep 10; \
     done \
  # Drop what the download leaves behind and the server never reads: SteamCMD logs and the
  # staging folders. The app info cache is kept, a runtime FORCEUPDATE relies on it.
  && rm -rf "${STEAMAPPDIR}/steamapps/downloading" "${STEAMAPPDIR}/steamapps/temp" \
     "${STEAMCMDDIR}/logs" "${HOMEDIR}/Steam/logs"

# Copy the entry point and the map search scripts. Their line endings are kept as LF by
# .gitattributes, so they no longer need converting at runtime.
COPY --chown=${USER}:${USER} --chmod=550 scripts/entry.sh scripts/search_folder.sh /server/scripts/

# Create required folders to keep their permissions on mount
RUN mkdir -p "${HOMEDIR}/Zomboid" && chown "${USER}:${USER}" "${HOMEDIR}/Zomboid"

WORKDIR ${HOMEDIR}
# Expose ports
EXPOSE 16261-16262/udp \
  8766-8767/udp \
  27015/tcp
HEALTHCHECK --interval=2m --timeout=3s --start-period=10m --retries=5 \
  CMD nc -z -u -w 2 "${IP:-127.0.0.1}" "${PORT:-16261}" || exit 1
ENTRYPOINT ["/server/scripts/entry.sh"]
