#!/usr/bin/env bash
# Execute par le runner avant chaque job (ACTIONS_RUNNER_HOOK_JOB_STARTED).
#
# Une machine GitHub est neuve a chaque job, la notre non : sans ce menage, un
# paquet Python ou un fichier laisse par une PR pourrait faire passer au vert le
# job suivant. Seuls les caches de telechargement sont conserves.
set -euo pipefail

travail="$HOME/runner/_work"
espace=$(realpath -m -- "${GITHUB_WORKSPACE:?}")
[[ "$espace" == "$travail"/?* ]] || { echo "Espace de travail inattendu : $espace" >&2; exit 1; }

# Un job a pu laisser des dossiers en lecture seule (cache de modules Go, etc.).
vider() { [[ -d "$1" ]] || return 0; chmod -R u+rwX -- "$1"; find "$1" -mindepth 1 -delete; }

vider "$espace"
vider "$travail/_tool"
find "$HOME" -mindepth 1 -maxdepth 1 \
  ! -name runner ! -name .cache ! -name .npm -exec rm -rf -- {} +
echo "Environnement nettoye."
