#!/usr/bin/env bash
# Execute par le runner avant chaque job (ACTIONS_RUNNER_HOOK_JOB_STARTED).
#
# Une machine GitHub est neuve a chaque job, la notre non : sans ce menage, un
# paquet Python, un fichier ou un processus laisse par une PR pourrait faire
# passer au vert le job suivant. Restent les caches de telechargement et les
# fichiers du runner (voir README.md).
#
# Refuse aussi le job s'il ne vient pas du depot enregistre, si ce depot n'est pas
# prive ou si la PR vient d'un fork. Une donnee absente vaut refus. Ce controle
# s'ajoute a celui des workflows, qu'une PR peut modifier.
set -euo pipefail

# Un code d'erreur ne suffit pas a refuser un job : le runner execute encore ses
# etapes "if: always()". Il faut arreter le processus qui les execute. S'il n'est
# pas reconnu sur le PC, tout ce qu'execute le compte est arrete, runner compris.
refuser() {
  [[ $? -ne 0 ]] || return 0
  trap '' INT TERM HUP
  if [[ $(cat "/proc/$PPID/comm" 2>/dev/null) == Runner.Worker ]]; then
    echo "Job arrete avant sa premiere etape." >&2
    sleep 3  # le temps que le journal parte
    kill -9 "$PPID" && return 0
  fi
  if [[ $0 == /opt/ci-runner/* && $EUID -ne 0 ]]; then
    echo "Processus du job non reconnu : arret du runner." >&2
    kill -9 -1
  fi
}
trap refuser EXIT
# Une annulation pendant le menage est aussi un refus.
trap 'exit 1' INT TERM HUP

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

# Processus et fichiers temporaires d'abord, pour que rien ne reecrive derriere le
# menage. Seulement pour le script installe, sous le compte d'un runner : ailleurs
# (essais, poste de travail) il viserait la session courante. L'un sans l'autre est
# une installation inattendue, donc un refus.
compte=$(id -un)
production=0
if [[ $compte == ci-* || $0 == /opt/ci-runner/* ]]; then
  [[ $compte == ci-* && $0 == /opt/ci-runner/* ]] \
    || { echo "Installation inattendue : $0 sous le compte $compte." >&2; exit 1; }
  # shellcheck source=runner/purger.sh
  . "$(dirname "$0")/purger.sh"
  attester_cloisonnement "$compte"
  tuer_restes
  vider_temporaires /tmp /var/tmp /dev/shm
  [[ ! -d /dev/mqueue ]] || vider_temporaires /dev/mqueue
  vider_ipc
  echo "Processus et fichiers temporaires purges."
  production=1
fi

# Un job a pu laisser des dossiers en lecture seule (cache de modules Go, etc.).
# Un lien est retire, jamais suivi.
retirer() {
  [[ -L "$1" ]] || [[ ! -e "$1" ]] || chmod -R u+rwX -- "$1"
  rm -rf -- "$1"
}
vider() {
  [[ -L "$1" ]] && { rm -f -- "$1"; return 0; }
  [[ -d "$1" ]] || return 0
  chmod -R u+rwX -- "$1"
  find "$1" -mindepth 1 -delete
}
# Retire tout ce que contient le dossier $1, hors les noms qui suivent.
retirer_sauf() {
  local dossier=$1 entree nom laisse exclus=()
  shift
  [[ -d "$dossier" ]] || return 0
  chmod u+rwx -- "$dossier"
  for nom; do exclus+=(! -name "$nom"); done
  while IFS= read -r -d '' entree; do
    retirer "$entree"
  done < <(find "$dossier" -mindepth 1 -maxdepth 1 "${exclus[@]}" -print0)
  # La boucle ignore un echec de find : controler qu'il ne reste rien.
  laisse=$(find "$dossier" -mindepth 1 -maxdepth 1 "${exclus[@]}" -print)
  [[ -z $laisse ]] || { echo "Impossible d'effacer : $laisse" >&2; return 1; }
}

vider "$espace"
vider "$travail/_tool"
# Autour de l'espace de travail, seuls restent les dossiers du runner : Node
# cherche aussi ses modules dans les dossiers parents.
IFS=/ read -r -a etapes <<< "${espace#"$travail/"}"
niveau=$travail
internes=(_actions _PipelineMapping _temp _tool _update)
for etape in "${etapes[@]}"; do
  retirer_sauf "$niveau" "$etape" "${internes[@]}"
  internes=()
  niveau+="/$etape"
done
retirer "$HOME/runner/node_modules"
retirer "$HOME/.npm/_npx"  # paquets installes par npx, pas un cache de telechargement
retirer_sauf "$HOME" runner .cache .npm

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

# En dernier, apres le menage de HOME : le runner se met a jour sans redemarrer le
# service, chaque job redemande donc la version du programme qui l'execute.
if [[ $production == 1 ]]; then
  programme=$(dirname "$(readlink "/proc/$PPID/exe")")
  bash "$(dirname "$0")/preparer.sh" qualification "$(basename "$HOME")" "$programme"
fi
