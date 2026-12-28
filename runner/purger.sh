#!/usr/bin/env bash
# Fonctions chargees par nettoyer.sh : tuer les processus laisses par un job
# precedent, puis vider les dossiers temporaires. A n'appeler que sous le compte
# dedie d'un runner : elles visent tout ce qui appartient au compte courant.

# Numeros des processus du compte. La liste du cgroup complete /proc : le
# service ne voit pas dans /proc un processus qui s'est rendu inobservable
# (ssh-agent le fait). /proc complete le cgroup : il montre aussi un processus
# du compte lance hors du service.
candidats() {
  local groupe
  find /proc -mindepth 1 -maxdepth 1 -name '[0-9]*' -user "$(id -u)" -printf '%f\n' 2>/dev/null || true
  groupe=$(sed -n 's|^0::\(.*\.service\)$|/sys/fs/cgroup\1|p
                   s|^[0-9]*:name=systemd:\(.*\.service\)$|/sys/fs/cgroup/systemd\1|p' /proc/self/cgroup)
  local g
  for g in $groupe; do cat "$g/cgroup.procs" 2>/dev/null || true; done
}

# "etat parent" d'un processus, lus dans /proc. Echoue s'il est illisible.
etat_et_parent() {
  local ligne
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
  local pid infos
  for pid in $(candidats | sort -un); do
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
    cibles=$(restes)
    [[ -n $cibles ]] || return 0
    for pid in $cibles; do
      echo "Processus laisse par un job precedent : $pid $(cat "/proc/$pid/comm" 2>/dev/null || true)"
      kill -9 "$pid" 2>/dev/null || true
    done
    sleep 0.2
  done
  echo "Des processus resistent apres $essai essais." >&2
  return 1
}

# Supprime, sous chaque dossier, tout ce qui appartient au compte. Echoue s'il en
# reste : mieux vaut refuser le job que lui transmettre les fichiers d'un autre.
vider_temporaires() {
  local racine moi laisse
  moi=$(id -u)
  for racine; do
    [[ -d $racine ]] || continue
    # "\;" rend le droit d'entrer dans un dossier avant que find n'y descende.
    find "$racine" -mindepth 1 -user "$moi" -type d -exec chmod u+rwx {} \; 2>/dev/null || true
    find "$racine" -mindepth 1 -user "$moi" -delete 2>/dev/null || true
    laisse=$(find "$racine" -mindepth 1 -user "$moi" -print 2>/dev/null || true)
    [[ -z $laisse ]] || { echo "Impossible d'effacer : $laisse" >&2; return 1; }
  done
}
