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

# Autour de l'espace de travail : les dossiers du runner restent, le reste part,
# y compris un dossier en lecture seule. Un lien est retire sans etre suivi.
dehors="$bac/dehors"
mkdir -p "$dehors" "$travail/_actions/a" "$travail/_PipelineMapping/a" "$travail/_update" \
  "$travail/node_modules/piege" "$travail/depot/node_modules" "$travail/_autre" \
  "$perso/runner/node_modules" "$perso/.npm/_npx/abc" "$perso/go/pkg/mod"
touch "$dehors/intact" "$travail/intrus" "$travail/depot/intrus" "$perso/go/pkg/mod/f"
chmod 500 "$perso/go/pkg/mod" "$perso/go/pkg" "$travail/node_modules/piege"
ln -s "$dehors" "$travail/lien"
ln -s "$dehors" "$perso/lien"
rm -rf -- "$travail/_tool" && ln -s "$dehors" "$travail/_tool"
nettoyer "$travail/depot/depot" >/dev/null
present "$dehors/intact"
present "$travail/depot/depot"
present "$travail/_actions/a"
present "$travail/_PipelineMapping/a"
present "$travail/_update"
present "$travail/_temp/en-cours"
present "$perso/runner/.credentials"
for chemin in "$travail/node_modules" "$travail/depot/node_modules" "$travail/_autre" \
  "$travail/intrus" "$travail/depot/intrus" "$travail/lien" "$travail/_tool" "$perso/lien" \
  "$perso/runner/node_modules" "$perso/.npm/_npx" "$perso/go"; do
  [[ ! -L "$chemin" ]] || echec "lien $chemin aurait du etre retire"
  absent "$chemin"
done

# purger.sh : fichiers temporaires, dans un dossier factice.
purger="$(cd "$(dirname "$0")" && pwd)/purger.sh"
mkdir -p "$bac/tmp/ferme/dedans"
touch "$bac/tmp/reste" "$bac/tmp/ferme/dedans/f"
chmod 000 "$bac/tmp/ferme"
ln -s "$dehors" "$bac/tmp/lien"
bash -c '. "$1"; vider_temporaires "$2"' _ "$purger" "$bac/tmp"
present "$bac/tmp"
present "$dehors/intact"
[[ -z $(ls -A "$bac/tmp") ]] || echec "dossier temporaire non vide"

# purger.sh : processus. La liste des candidats est limitee a des processus crees
# ici : un garde-fou casse ne tuerait qu'eux.
cat > "$bac/job.sh" <<'JOB'
. "$1"
# Detache comme un demon : son parent s'arrete aussitot.
demon=$(setsid sleep 60 >/dev/null 2>&1 & echo $!)
sleep 60 & enfant=$!
candidats() { printf '%s\n' "$PPID" "$$" "$enfant" "$demon"; }
tuer_restes >/dev/null
sleep 0.2
[[ $(etat_et_parent "$demon" || echo Z) == Z* ]] || { echo "demon encore vivant"; kill -9 "$demon"; exit 1; }
kill -0 "$PPID" "$enfant" || { echo "lignee tuee"; exit 1; }
kill "$enfant"
JOB
# Un parent jetable tient lieu de runner : la commande finale l'empeche d'etre
# remplace par son enfant.
bash -c 'bash "$1" "$2"; code=$?; exit "$code"' _ "$bac/job.sh" "$purger" \
  || echec "purge des processus"
# Un refus arrete le processus du job, sinon ses etapes "if: always()" tourneraient.
# Un faux Runner.Worker, copie de bash, tient lieu de ce processus.
cp "$(command -v bash)" "$bac/Runner.Worker"
suite() {  # evenement ; vrai si le faux processus du job a continue
  rm -f -- "$bac/suite"
  echo "$1" > "$evenement"
  # Le bloc fait taire aussi le "Killed" que bash affiche.
  # shellcheck disable=SC2016
  { HOME="$perso" GITHUB_WORKSPACE="$travail/depot/depot" GITHUB_EVENT_PATH="$evenement" \
    "$bac/Runner.Worker" -c 'bash "$1"; touch "$2"' _ "$script" "$bac/suite"; } >/dev/null 2>&1 || true
  [[ -e "$bac/suite" ]]
}
suite '{"repository":{"private":true,"full_name":"a/b"}}' || echec "job legitime arrete"
if suite '{"repository":{"private":false,"full_name":"a/b"}}'; then echec "job refuse non arrete"; fi
echo "nettoyer.sh OK"
