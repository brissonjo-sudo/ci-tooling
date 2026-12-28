#!/usr/bin/env bash
# Fonctions chargees par nettoyer.sh : attester le cloisonnement, tuer les
# processus laisses par un job precedent, vider les dossiers temporaires et les IPC.
# A n'appeler que sous le compte dedie d'un runner : elles visent tout ce qui
# appartient au compte courant.
#
# Regle : un inventaire impossible vaut refus. Une liste vide ne prouve rien tant
# que la commande qui la produit peut avoir echoue.

# Le job ne doit avoir aucun moyen de sortir du service. Arguments facultatifs
# pour les essais : socket du bus systeme, dossier des sessions persistantes.
attester_cloisonnement() {
  local compte=$1 bus=${2:-/run/dbus/system_bus_socket} linger=${3:-/var/lib/systemd/linger}
  [[ ! -S $bus ]] || { echo "Le bus systeme est visible : unite non appliquee." >&2; return 1; }
  [[ ! -e $linger/$compte ]] || { echo "Session persistante ouverte pour $compte." >&2; return 1; }
}

# Fichiers cgroup.procs du service courant.
listes_du_service() {
  sed -n 's|^0::\(.*\.service\)$|/sys/fs/cgroup\1/cgroup.procs|p
          s|^[0-9]*:name=systemd:\(.*\.service\)$|/sys/fs/cgroup/systemd\1/cgroup.procs|p' /proc/self/cgroup
}

# Numeros des processus du compte. La liste du cgroup complete /proc : le
# service ne voit pas dans /proc un processus qui s'est rendu inobservable
# (ssh-agent le fait). /proc complete le cgroup : il montre aussi un processus
# du compte lance hors du service.
candidats() {
  local fichier contenu liste='' dossier
  for fichier in $(listes_du_service); do
    contenu=$(cat "$fichier" 2>/dev/null) && liste+="$contenu"$'\n'
  done
  # Temoin : un inventaire complet contient au moins ce script.
  grep -qx "$$" <<< "$liste" || { echo "Inventaire des processus du service indisponible." >&2; return 1; }
  for dossier in /proc/[0-9]*; do
    [[ -O $dossier ]] && liste+="${dossier#/proc/}"$'\n'
  done
  printf '%s' "$liste"
}

# "etat parent" d'un processus, lus dans /proc. Echoue s'il est illisible.
etat_et_parent() {
  local ligne champs
  { ligne=$(< "/proc/$1/stat"); } 2>/dev/null || return 1
  ligne=${ligne##*) }
  read -r -a champs <<< "$ligne"
  echo "${champs[0]} ${champs[1]}"
}

# Vrai si $1 descend de $2 (ou est $2).
descend_de() {
  local p=$1 infos
  while [[ $p -gt 1 ]]; do
    [[ $p -eq $2 ]] && return 0
    infos=$(etat_et_parent "$p") || return 1
    p=${infos#* }
  done
  return 1
}

# Processus vivants du compte, hors de la lignee du script : ses parents (le
# runner et le job en cours) et ses propres enfants.
restes() {
  local liste pid infos
  liste=$(candidats) || return 1
  for pid in $liste; do
    kill -0 "$pid" 2>/dev/null || continue
    descend_de "$$" "$pid" && continue
    descend_de "$pid" "$$" && continue
    infos=$(etat_et_parent "$pid") && [[ $infos == Z* ]] && continue
    echo "$pid"
  done
}

tuer_restes() {
  local essai cibles pid infos
  # Sans toute la chaine de ses parents, le script pourrait tuer le runner.
  pid=$$
  while [[ $pid -gt 1 ]]; do
    infos=$(etat_et_parent "$pid") || { echo "Parents du script illisibles." >&2; return 1; }
    pid=${infos#* }
  done
  for essai in {1..20}; do
    cibles=$(restes) || return 1
    [[ -n $cibles ]] || return 0
    cibles=$(sort -un <<< "$cibles")
    for pid in $cibles; do
      echo "Processus laisse par un job precedent : $pid $(cat "/proc/$pid/comm" 2>/dev/null || true)"
      kill -9 "$pid" 2>/dev/null || true  # le tour suivant controle qu'il est mort
    done
    sleep 0.2
  done
  echo "Des processus resistent apres $essai essais." >&2
  return 1
}

# Supprime, sous chaque dossier, tout ce qui appartient au compte, puis le
# controle. Un dossier absent ou illisible vaut refus.
vider_temporaires() {
  local racine moi laisse
  moi=$(id -u) || return 1
  for racine; do
    [[ -d $racine ]] || { echo "Dossier temporaire introuvable : $racine" >&2; return 1; }
    # Les deux passes peuvent echouer sur un fichier d'autrui : seul le controle
    # qui suit fait foi. "\;" rend le droit d'entrer avant que find ne descende.
    find "$racine" -mindepth 1 -user "$moi" -type d -exec chmod u+rwx {} \; 2>/dev/null || true
    find "$racine" -mindepth 1 -user "$moi" -delete 2>/dev/null || true
    laisse=$(find "$racine" -mindepth 1 -user "$moi" -print) \
      || { echo "Controle impossible : $racine" >&2; return 1; }
    [[ -z $laisse ]] || { echo "Impossible d'effacer : $laisse" >&2; return 1; }
  done
}

# Aucun objet System V ne doit rester au compte. Argument facultatif pour les essais.
# shellcheck disable=SC2120
ipc_vide() {
  local dossier=${1:-/proc/sysvipc} moi table nombre
  moi=$(id -u) || return 1
  for table in shm msg sem; do
    nombre=$(awk -v moi="$moi" '
      NR == 1 { for (i = 1; i <= NF; i++) if ($i == "uid") c = i; if (!c) exit 2; next }
      $c == moi { n++ }
      END { if (c) print n + 0 }' "$dossier/$table") || nombre=illisible
    [[ $nombre == 0 ]] || { echo "IPC restantes ou illisibles : $table" >&2; return 1; }
  done
}

# Memoire partagee, files et semaphores System V, propres au service.
vider_ipc() {
  ipcrm --all >/dev/null 2>&1 || true  # le controle qui suit fait foi
  # shellcheck disable=SC2119
  ipc_vide
}
