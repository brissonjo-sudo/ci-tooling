#!/usr/bin/env bash
# Essai de nettoyer.sh dans un dossier personnel factice. Aucun reseau.
# Tous les chemins passes au script, y compris ceux qu'il doit refuser, sont
# dans le dossier jetable : un garde-fou casse n'abimerait rien d'autre.
set -euo pipefail

bac=$(mktemp -d)
trap 'rm -rf -- "$bac"' EXIT
perso="$bac/perso"
script="$bac/nettoyer.sh"
cp "$(dirname "$0")/nettoyer.sh" "$script"
mkdir "$bac/depots"
echo "A/b" > "$bac/depots/perso"
travail="$perso/runner/_work"

mkdir -p "$travail/depot/depot/.git" "$travail/_tool/Python/3.13" "$travail/_temp" \
  "$perso/.cache/ms-playwright" "$perso/.npm" "$perso/.config" "$perso/runner/bin"
touch "$travail/depot/depot/reste" "$travail/_temp/en-cours" "$perso/.bashrc" \
  "$perso/runner/.credentials"

# Node embarque apres une mise a jour : npm est une copie cassee, npx un lien sain.
node="$perso/runner/externals/node24"
mkdir -p "$node/bin" "$node/lib/node_modules/npm/bin"
touch "$node/lib/node_modules/npm/bin/npm-cli.js" "$node/lib/node_modules/npm/bin/npx-cli.js"
echo "require('../lib/cli.js')" > "$node/bin/npm"
ln -s ../lib/node_modules/npm/bin/npx-cli.js "$node/bin/npx"

evenement="$bac/evenement.json"
nettoyer() { env HOME="$perso" GITHUB_WORKSPACE="$1" GITHUB_EVENT_PATH="$evenement" bash "$script"; }
echec() { echo "ECHEC : $1" >&2; exit 1; }
present() { [[ -e "$1" ]] || echec "$1 aurait du etre conserve"; }
absent() { [[ ! -e "$1" ]] || echec "$1 aurait du etre supprime"; }

# Les refus d'abord : rien ne doit avoir bouge.
for json in '{}' '{"repository":{"private":true}}' \
  '{"repository":{"private":true},"pull_request":{"head":{"repo":{}}}}' \
  '{"repository":{"private":true,"full_name":"a/autre"}}' \
  '{"repository":{"private":true,"full_name":""}}' \
  '{"repository":{"full_name":"a/b"}}' \
  '{"repository":{"private":false,"full_name":"a/b"}}' \
  '{"repository":{"private":true,"full_name":"a/b"},"pull_request":{"head":{"repo":{"full_name":"x/b"}}}}' \
  '{"repository":{"private":true,"full_name":"a/b"},"pull_request":{"head":{"repo":null}}}'; do
  echo "$json" > "$evenement"
  if nettoyer "$travail/depot/depot" >/dev/null 2>&1; then echec "evenement accepte a tort : $json"; fi
done
echo '{"repository":{"private":true,"full_name":"a/b"},"pull_request":{"head":{"repo":{"full_name":"a/b"}}}}' > "$evenement"
for interdit in "$perso" "$travail" "$travail/../../.npm" "$perso/runner/bin"; do
  if nettoyer "$interdit" >/dev/null 2>&1; then echec "chemin accepte a tort : $interdit"; fi
done
present "$perso/.bashrc"
present "$travail/_tool/Python"
present "$travail/depot/depot/reste"

mv "$bac/depots/perso" "$bac/depots/ailleurs"
if nettoyer "$travail/depot/depot" >/dev/null 2>&1; then echec "depot non enregistre accepte"; fi
mv "$bac/depots/ailleurs" "$bac/depots/perso"
present "$travail/depot/depot/reste"

echo '{"repository":{"private":true,"full_name":"a/b"}}' > "$evenement"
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
for outil in npm npx; do
  [[ "$(readlink "$node/bin/$outil")" == "../lib/node_modules/npm/bin/$outil-cli.js" ]] || echec "lien $outil non repare"
  present "$node/bin/$outil"
done
absent "$node/bin/corepack"
echo "nettoyer.sh OK"
