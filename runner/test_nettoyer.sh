#!/usr/bin/env bash
# Essai de nettoyer.sh dans un dossier personnel factice. Aucun reseau.
# Tous les chemins passes au script, y compris ceux qu'il doit refuser, sont
# dans le dossier jetable : un garde-fou casse n'abimerait rien d'autre.
set -euo pipefail

script="$(cd "$(dirname "$0")" && pwd)/nettoyer.sh"
bac=$(mktemp -d)
trap 'rm -rf -- "$bac"' EXIT
perso="$bac/perso"
travail="$perso/runner/_work"

mkdir -p "$travail/depot/depot/.git" "$travail/_tool/Python/3.13" "$travail/_temp" \
  "$perso/.cache/ms-playwright" "$perso/.npm" "$perso/.config" "$perso/runner/bin"
touch "$travail/depot/depot/reste" "$travail/_temp/en-cours" "$perso/.bashrc" \
  "$perso/runner/.credentials"

nettoyer() { env HOME="$perso" GITHUB_WORKSPACE="$1" bash "$script"; }
echec() { echo "ECHEC : $1" >&2; exit 1; }
present() { [[ -e "$1" ]] || echec "$1 aurait du etre conserve"; }
absent() { [[ ! -e "$1" ]] || echec "$1 aurait du etre supprime"; }

# Les refus d'abord : rien ne doit avoir bouge.
for interdit in "$perso" "$travail" "$travail/../../.npm" "$perso/runner/bin"; do
  if nettoyer "$interdit" >/dev/null 2>&1; then echec "chemin accepte a tort : $interdit"; fi
done
present "$perso/.bashrc"
present "$travail/_tool/Python"

nettoyer "$travail/depot/depot"
present "$travail/depot/depot"
present "$travail/_temp/en-cours"
present "$perso/.cache/ms-playwright"
present "$perso/.npm"
present "$perso/runner/.credentials"
absent "$travail/depot/depot/reste"
absent "$travail/depot/depot/.git"
absent "$travail/_tool/Python"
absent "$perso/.bashrc"
absent "$perso/.config"
echo "nettoyer.sh OK"
