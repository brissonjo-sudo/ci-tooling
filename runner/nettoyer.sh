#!/usr/bin/env bash
# Execute par le runner avant chaque job (ACTIONS_RUNNER_HOOK_JOB_STARTED).
#
# Une machine GitHub est neuve a chaque job, la notre non : sans ce menage, un
# paquet Python ou un fichier laisse par une PR pourrait faire passer au vert le
# job suivant. Seuls les caches de telechargement sont conserves.
#
# Refuse aussi le job s'il ne vient pas du depot enregistre, si ce depot n'est pas
# prive ou si la PR vient d'un fork. Une donnee absente vaut refus. Ce controle
# s'ajoute a celui des workflows, qu'une PR peut modifier.
set -euo pipefail

# Ecrit par enregistrer.sh, modifiable par root seulement.
depot=$(cat "$(dirname "$0")/depots/$(basename "$HOME")")
jq -e --arg depot "${depot:?}" '
  .repository.private == true
  and (.repository.full_name | ascii_downcase) == ($depot | ascii_downcase)
  and (.pull_request == null
       or (.pull_request.head.repo.full_name | ascii_downcase) == ($depot | ascii_downcase))
' "${GITHUB_EVENT_PATH:?}" >/dev/null 2>&1 \
  || { echo "Job refuse : depot inattendu, non prive, ou PR issue d'un fork." >&2; exit 1; }

travail="$HOME/runner/_work"
espace=$(realpath -m -- "${GITHUB_WORKSPACE:?}")
[[ "$espace" == "$travail"/?* ]] || { echo "Espace de travail inattendu : $espace" >&2; exit 1; }

# Un job a pu laisser des dossiers en lecture seule (cache de modules Go, etc.).
vider() { [[ -d "$1" ]] || return 0; chmod -R u+rwX -- "$1"; find "$1" -mindepth 1 -delete; }

vider "$espace"
vider "$travail/_tool"
find "$HOME" -mindepth 1 -maxdepth 1 \
  ! -name runner ! -name .cache ! -name .npm -exec rm -rf -- {} +

# La mise a jour automatique du runner (constate en 2.338.2) remplace les liens
# npm, npx et corepack du Node embarque par des copies qui ne trouvent plus leurs
# modules. pnpm/action-setup s'en sert : sans reparation, il echoue.
for noeud in "$HOME"/runner/externals/node*/; do
  for outil in npm:npm/bin/npm-cli.js npx:npm/bin/npx-cli.js corepack:corepack/dist/corepack.js; do
    lien="${noeud}bin/${outil%%:*}"
    cible="lib/node_modules/${outil#*:}"
    if [[ -f "$lien" && ! -L "$lien" && -f "$noeud$cible" ]]; then
      ln -sf "../$cible" "$lien"
      echo "Lien repare : $lien"
    fi
  done
done
echo "Environnement nettoye."
