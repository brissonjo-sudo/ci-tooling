#!/usr/bin/env bash
# Fonctions chargees par nettoyer.sh : attester le cloisonnement, tuer les
# processus laisses par un job precedent, vider les dossiers temporaires et les IPC.
# A n'appeler que sous le compte dedie d'un runner : elles visent tout ce qui
# appartient au compte courant.
#
# Regle : un inventaire impossible vaut refus. Une liste vide ne prouve rien tant
# que la commande qui la produit peut avoir echoue.

# Le job ne doit avoir aucun moyen de sortir du service, et aucune session du
# compte ne doit exister hors de lui. Arguments facultatifs pour les essais :
# socket du bus systeme, dossier des sessions persistantes, racine des cgroups.
attester_cloisonnement() {
  local compte=$1 bus=${2:-/run/dbus/system_bus_socket} linger=${3:-/var/lib/systemd/linger}
  local cgroups=${4:-/sys/fs/cgroup} uid tranche
  uid=$(id -u) || return 1
  [[ ! -S $bus ]] || { echo "Le bus systeme est visible : unite non appliquee." >&2; return 1; }
  [[ ! -e $linger/$compte ]] || { echo "Session persistante ouverte pour $compte." >&2; return 1; }
  for tranche in "$cgroups/user.slice/user-$uid.slice" "$cgroups/systemd/user.slice/user-$uid.slice"; do
    [[ ! -d $tranche ]] || { echo "Session utilisateur ouverte pour $compte." >&2; return 1; }
  done
}

# Dossiers cgroup du service courant, selon la hierarchie montee.
dossiers_du_service() {
  sed -n 's|^0::\(.*\.service\)$|/sys/fs/cgroup\1|p
          s|^[0-9]*:name=systemd:\(.*\.service\)$|/sys/fs/cgroup/systemd\1|p' /proc/self/cgroup
}

# Numeros des processus du compte, pris a deux sources dont chacune doit
# repondre sans erreur et contenir ce script :
# - le cgroup du service, sous-groupes compris, seul a montrer un processus qui
#   s'est rendu inobservable dans /proc (ssh-agent le fait) ;
# - pgrep, seul a montrer un processus du compte lance hors du service.
# Un processus a la fois hors service et inobservable echappe aux deux : c'est
# le cloisonnement, et non cet inventaire, qui doit l'empecher.
candidats() {
  local moi dossiers dossier fichiers fichier contenu service='' compte
  moi=$(id -u) || return 1
  dossiers=$(dossiers_du_service) || return 1
  for dossier in $dossiers; do
    [[ -d $dossier ]] || continue  # hierarchie non montee
    fichiers=$(find "$dossier" -name cgroup.procs) || { echo "Cgroup du service illisible." >&2; return 1; }
    for fichier in $fichiers; do
      contenu=$(cat "$fichier") || { echo "Cgroup du service illisible." >&2; return 1; }
      service+="$contenu"$'\n'
    done
  done
  grep -qx "$$" <<< "$service" || { echo "Inventaire du service indisponible." >&2; return 1; }
  compte=$(pgrep -u "$moi") || { echo "Inventaire du compte indisponible." >&2; return 1; }
  grep -qx "$$" <<< "$compte" || { echo "Inventaire du compte incomplet." >&2; return 1; }
  printf '%s\n%s\n' "$service" "$compte"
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
