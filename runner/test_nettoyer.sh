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
# Un faux Runner.Worker, copie de bash, tient lieu de ce processus. Ce temoin ne
# prouve pas le comportement du vrai runner : voir la recette du README.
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
bon='{"repository":{"private":true,"full_name":"a/b"}}'
suite "$bon" || echec "job legitime arrete"
if suite '{"repository":{"private":false,"full_name":"a/b"}}'; then echec "job refuse non arrete"; fi

# Des outils defaillants, places devant les vrais. Ils simulent un inventaire
# indisponible et une annulation pendant le menage.
faux="$bac/faux"
mkdir -p "$faux"
printf '#!/bin/sh\nexit 1\n' > "$faux/find"
chmod +x "$faux/find"
if PATH="$faux:$PATH" suite "$bon"; then echec "inventaire des dossiers indisponible : job non arrete"; fi
rm -- "$faux/find"
# shellcheck disable=SC2016
printf '#!/bin/sh\nkill -TERM "$PPID"\nexit 0\n' > "$faux/jq"
chmod +x "$faux/jq"
if PATH="$faux:$PATH" suite "$bon"; then echec "annulation pendant le menage : job non arrete"; fi

# Chaque controle de purger.sh refuse quand son inventaire manque ou n'est pas vide.
controle() { bash -c '. "$1"; shift; eval "$1"' _ "$purger" "$1" >/dev/null 2>&1; }
refuse() { if controle "$1"; then echec "accepte a tort : $2"; fi; }
accepte() { controle "$1" || echec "refuse a tort : $2"; }

refuse "vider_temporaires '$bac/absent'" "dossier temporaire absent"
refuse "find() { return 1; }; vider_temporaires '$bac/tmp'" "controle des fichiers impossible"

# Chaque source de l'inventaire doit repondre et contenir le script.
cg="$bac/cgroup"
mkdir -p "$cg/sous-groupe"
avec="dossiers_du_service() { echo '$cg'; }"
refuse "dossiers_du_service() { :; }; candidats" "cgroup introuvable"
refuse "dossiers_du_service() { echo '$bac/absent'; }; candidats" "cgroup absent"
echo 1 > "$cg/cgroup.procs"
refuse "$avec; candidats" "inventaire sans le script"
accepte "echo \$\$ > '$cg/cgroup.procs'; $avec; candidats" "inventaire complet"
accepte "echo 1 > '$cg/cgroup.procs'; echo \$\$ > '$cg/sous-groupe/cgroup.procs'; $avec; candidats" "sous-groupe lu"
refuse "echo \$\$ > '$cg/cgroup.procs'; $avec; find() { return 1; }; candidats" "cgroup illisible"
refuse "echo \$\$ > '$cg/cgroup.procs'; $avec; cat() { return 1; }; candidats" "liste du cgroup illisible"
refuse "echo \$\$ > '$cg/cgroup.procs'; $avec; pgrep() { return 3; }; candidats" "pgrep en echec"
refuse "echo \$\$ > '$cg/cgroup.procs'; $avec; pgrep() { echo 1; }; candidats" "pgrep incomplet"
refuse "candidats() { return 1; }; tuer_restes" "inventaire des processus en echec"

moi=$(id -u)
ipc="$bac/ipc"
mkdir -p "$ipc"
for table in shm msg sem; do echo "key uid" > "$ipc/$table"; done
accepte "ipc_vide '$ipc'" "tables IPC vides"
echo "0 $moi" >> "$ipc/msg"
refuse "ipc_vide '$ipc'" "IPC restante"
echo "key" > "$ipc/msg"
refuse "ipc_vide '$ipc'" "table IPC sans colonne uid"
rm -- "$ipc/msg"
refuse "ipc_vide '$ipc'" "table IPC absente"

mkdir -p "$bac/linger" "$bac/racine"
libre="'$bac/pas-de-bus' '$bac/linger' '$bac/racine'"
accepte "attester_cloisonnement ci-x $libre" "cloisonnement en place"
python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$bac/bus"
refuse "attester_cloisonnement ci-x '$bac/bus' '$bac/linger' '$bac/racine'" "bus systeme visible"
mkdir -p "$bac/racine/user.slice/user-$moi.slice"
refuse "attester_cloisonnement ci-x $libre" "session utilisateur ouverte"
rmdir "$bac/racine/user.slice/user-$moi.slice"
touch "$bac/linger/ci-x"
refuse "attester_cloisonnement ci-x $libre" "session persistante"
echo "nettoyer.sh OK"
