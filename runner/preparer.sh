#!/usr/bin/env bash
# Prepare la distribution WSL dediee aux runners. Appele par installer.ps1.
#
#   preparer.sh arreter     arrete et desactive les runners, avant toute modification
#   preparer.sh isoler      coupe l'acces a Windows (relancer la distribution ensuite)
#   preparer.sh installer   paquets, runner, services ; laisse les runners arretes
#   preparer.sh verifier    controle le cloisonnement ; arrete les runners s'il est ouvert
#   preparer.sh demarrer    remet en service, apres controles et recette validee
#   preparer.sh valider <depot-d-essai> <adresses>   note la recette, puis demarre
#
# Appels internes : servir (enregistrer.sh), autorise (unite, avant chaque
# demarrage), qualification (nettoyer.sh).
set -euo pipefail

BASE=/opt/ci-runner
# Version dont l'empreinte est publiee par GitHub. Le runner se met ensuite a
# jour lui-meme : inutile de suivre chaque version ici.
RUNNER_VERSION=2.338.0
RUNNER_SHA256=af4b794c1bc41d73d40535e3fe092a39f9679cd8d965954c2aca25a05ca41d32

PAQUETS=(
  # Runner GitHub
  ca-certificates curl libicu74 libkrb5-3 liblttng-ust1t64 libssl3t64 libatomic1 zlib1g
  # Outils que les workflows trouvent sur ubuntu-latest
  build-essential gh git jq python3 unattended-upgrades unzip xz-utils zip
  # Chromium pour Playwright : les runners n'ont pas sudo, ils ne peuvent pas
  # executer "playwright install --with-deps". Liste reprise de Playwright 1.63.
  fonts-freefont-ttf fonts-ipafont-gothic fonts-liberation fonts-noto-color-emoji
  fonts-tlwg-loma-otf fonts-unifont fonts-wqy-zenhei xfonts-cyrillic xfonts-scalable xvfb
  libasound2t64 libatk-bridge2.0-0t64 libatk1.0-0t64 libatspi2.0-0t64 libcairo2
  libcups2t64 libdbus-1-3 libdrm2 libfontconfig1 libfreetype6 libgbm1
  libglib2.0-0t64 libnspr4 libnss3 libpango-1.0-0 libx11-6 libxcb1 libxcomposite1
  libxdamage1 libxext6 libxfixes3 libxkbcommon0 libxrandr2
)

isoler() {
  # Pas de disques Windows, pas de lancement de programmes Windows.
  cat > /etc/wsl.conf <<'CONF'
[boot]
systemd=true

[automount]
enabled=false
mountFsTab=false

[interop]
enabled=false
appendWindowsPath=false

[user]
default=root
CONF
}

installer() {
  systemctl is-system-running --wait >/dev/null || true  # fin du demarrage
  arreter_runners
  rm -f /srv/ci/*/version-executee  # les essais precedents ne valent plus
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -q
  apt-get install -yq --no-install-recommends "${PAQUETS[@]}"

  local archive="$BASE/runner.tar.gz"
  if ! echo "$RUNNER_SHA256  $archive" | sha256sum --check --status 2>/dev/null; then
    curl -fsSL --retry 3 -o "$archive" \
      "https://github.com/actions/runner/releases/download/v$RUNNER_VERSION/actions-runner-linux-x64-$RUNNER_VERSION.tar.gz"
    echo "$RUNNER_SHA256  $archive" | sha256sum --check
  fi

  install -d -m 755 /srv/ci
  install -m 644 "$BASE/cirunners.slice" "$BASE/ci-runner@.service" /etc/systemd/system/
  chmod 755 "$BASE"/*.sh
  fermer_sessions
  systemctl daemon-reload
  session_impossible \
    || { echo "ECHEC : un compte ci-* peut ouvrir une session. Runners laisses arretes." >&2; return 1; }
}

# Aucun processus ne reste au compte $1.
sans_processus() {
  local code=0
  pkill -9 -u "$1" || true  # le controle qui suit fait foi
  sleep 1
  pgrep -u "$1" >/dev/null || code=$?
  [[ $code -eq 1 ]]
}

# Ni processus ni session persistante.
compte_au_repos() {
  sans_processus "$1" && [[ ! -e /var/lib/systemd/linger/$1 ]]
}

# Arrete et desactive tous les runners : aucun ne repart, meme apres un
# redemarrage, tant que "demarrer" n'a pas reussi. Echoue si ce n'est pas constate.
arreter_runners() {
  local lien actifs comptes compte
  [[ -d /run/systemd/system ]] || return 0  # sans systemd, aucun service ne tourne
  systemctl stop 'ci-runner@*.service' || return 1
  for lien in /etc/systemd/system/multi-user.target.wants/ci-runner@*.service; do
    [[ -L $lien ]] || continue
    systemctl disable "${lien##*/}" || return 1
  done
  actifs=$(systemctl list-units --no-legend --state=active,activating,deactivating,reloading 'ci-runner@*.service') \
    || return 1
  [[ -z $actifs ]] || { echo "ECHEC : runner encore actif : $actifs" >&2; return 1; }
  ! compgen -G '/etc/systemd/system/multi-user.target.wants/ci-runner@*.service' >/dev/null \
    || { echo "ECHEC : un runner repartirait au redemarrage." >&2; return 1; }
  comptes=$(getent passwd | cut -d: -f1) || return 1
  for compte in $comptes; do
    [[ $compte == ci-* ]] || continue
    sans_processus "$compte" || { echo "ECHEC : $compte garde un processus." >&2; return 1; }
  done
}

# Depot jetable reserve a la recette : "ci-essai" ou "ci-essai-..." seulement. Son
# runner sert sans recette validee, mais n'est jamais relance au redemarrage.
pilote() { [[ $1 == ci-essai || $1 == ci-essai-* ]]; }

# Empreinte des fichiers et de la configuration que la recette eprouve. La regle
# polkit, illisible pour les runners, est ecrite par ce script et son effet
# eprouve par "verifier".
empreinte() {
  (cd / && LC_ALL=C && find "${BASE#/}"/*.sh "${BASE#/}/reseau_bloque.py" etc/systemd/system/ci-runner@* \
    etc/systemd/system/cirunners.slice* etc/wsl.conf \
    -type f -print0 | sort -z | xargs -0 sha256sum)
}

# Version du programme place dans le dossier $2, demandee a lui-meme. Ce programme
# vit dans un dossier que les jobs peuvent modifier : il n'est lance que sous le
# compte du runner et depuis son service (unite et hook), jamais par les commandes
# d'administration en root. Indeterminable vaut echec : aucune valeur supposee.
version_de() {
  local sortie
  [[ $EUID -ne 0 ]] || return 1
  sortie=$(HOME="/srv/ci/$1" timeout 60 "$2/Runner.Listener" --version </dev/null 2>/dev/null) || return 1
  [[ $sortie =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  echo "$sortie"
}

version_eprouvee() { sed -n 's/^version=//p' "$BASE/recette"; }

# La recette validee vaut-elle pour les fichiers installes ?
validee() {
  local actuelle
  [[ -f $BASE/recette ]] || return 1
  actuelle=$(empreinte) || return 1
  [[ $(sed 1,4d "$BASE/recette") == "$actuelle" ]]
}

# Controle de l'unite : le runner $1 peut-il demarrer ? Une version plus recente
# que l'eprouvee ne demarre pas. Une plus ancienne demarre, sans servir de job
# (voir "qualification") : le runner se met a jour des qu'il se connecte et ne
# rejoindrait sinon jamais l'eprouvee.
version_admise() {
  local version eprouvee
  version=$(version_de "$1" "/srv/ci/$1/runner/bin") || return 1
  eprouvee=$(version_eprouvee)
  [[ -n $eprouvee && $(printf '%s\n' "$version" "$eprouvee" | sort -V | tail -n 1) == "$eprouvee" ]]
}

# A chaque job, avec le dossier $2 du programme qui l'execute : hors depot d'essai,
# seule la version exactement eprouvee sert des jobs.
qualification() {
  local version
  version=$(version_de "$1" "$2") \
    || { echo "Version du runner indeterminable : job refuse." >&2; return 1; }
  echo "Version du runner : $version."
  rm -f "$HOME/version-executee"
  echo "$version" > "$HOME/version-executee"  # relue par "valider"
  pilote "$1" || { validee && [[ $version == "$(version_eprouvee)" ]]; } \
    || { echo "Recette a rejouer pour cette version ou ces fichiers : job refuse." >&2; return 1; }
}

# Porte de chaque demarrage, boot et "systemctl restart" compris : lancee par
# l'unite, sous le compte du runner.
autorise() {
  # shellcheck source=runner/purger.sh
  . "$BASE/purger.sh"
  attester_cloisonnement "$(id -un)" || return 1
  pilote "$1" || { validee && version_admise "$1"; } \
    || { echo "Recette non validee pour ces fichiers ou cette version : demarrage refuse." >&2; return 1; }
}

# Seul endroit qui demarre un runner. L'appelant a fait les controles ; la version
# est jugee par l'unite elle-meme (voir "autorise").
mettre_en_service() {
  if pilote "$1"; then
    systemctl start "ci-runner@$1"
  elif validee; then
    systemctl enable --now "ci-runner@$1" && return 0
    systemctl disable --now "ci-runner@$1"
    echo "ci-runner@$1 : demarrage refuse, voir journalctl -u ci-runner@$1." >&2
    return 1
  else
    echo "ci-runner@$1 : laisse arrete, recette non validee pour ces fichiers."
  fi
}

# Demarrage demande par enregistrer.sh : memes controles, meme porte.
servir() {
  verifier || return 1
  mettre_en_service "$1" || { systemctl disable --now "ci-runner@$1"; return 1; }
}

# Remise en service de tous les runners enregistres.
demarrer() {
  local reference nom
  verifier || return 1
  for reference in "$BASE"/depots/*; do
    [[ -f $reference ]] || continue
    nom=${reference##*/}
    [[ -f /srv/ci/$nom/runner/.runner ]] || { echo "ci-runner@$nom : non enregistre, ignore."; continue; }
    mettre_en_service "$nom" || { arreter_runners; return 1; }
  done
}

# Note que la recette a reussi : $1 le depot d'essai qui l'a jouee, puis les
# adresses de ses executions. Atteste par un humain, ce n'est pas un test.
valider() {
  local essai=${1:-} adresse actuelle version='' temoin
  if [[ $# -lt 2 ]] || ! pilote "$essai" || [[ ! -f $BASE/depots/$essai ]]; then
    echo "Usage : preparer.sh valider <depot-d-essai> <adresse des executions>..." >&2
    return 1
  fi
  shift
  for adresse; do
    [[ $adresse =~ ^https://github\.com/[^[:space:]]+$ ]] \
      || { echo "Adresse attendue en https://github.com/ : $adresse" >&2; return 1; }
  done
  verifier || return 1
  # La version est celle que le dernier job de l'essai a notee, dans son service.
  # Le fichier est lu comme une donnee : rien n'est execute ici.
  temoin=/srv/ci/$essai/version-executee
  [[ ! -f $temoin || -L $temoin ]] || version=$(head -c 32 "$temoin")
  [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || { echo "$essai n'a execute aucun job depuis l'installation : rejouer la recette." >&2; return 1; }
  actuelle=$(empreinte) || return 1
  printf 'date=%s\nversion=%s\nessai=%s\nexecutions=%s\n%s\n' \
    "$(date -I)" "$version" "$essai" "$*" "$actuelle" > "$BASE/recette"
  chmod 644 "$BASE/recette"
  echo "Recette notee : $essai, version $version du runner."
  demarrer
}

# Vrai si polkit refuse effectivement une session a un compte ci-*. La presence de
# la regle ne le prouve pas : on essaie avec un compte jetable.
session_impossible() {
  local temoin=ci-controle-polkit sortie ouverte=0
  id "$temoin" >/dev/null 2>&1 \
    || useradd --system --no-create-home --shell /usr/sbin/nologin "$temoin" || return 1
  sortie=$(LC_ALL=C runuser -u "$temoin" -- loginctl enable-linger "$(id -u "$temoin")" 2>&1) && ouverte=1
  [[ $ouverte -eq 0 ]] || loginctl disable-linger "$temoin"
  userdel "$temoin" || true
  # Un echec pour une autre raison (bus absent, par exemple) ne prouve rien.
  [[ $ouverte -eq 0 && ( $sortie == *"Access denied"* || $sortie == *"authentication required"* ) ]]
}

# Interdit aux comptes des runners toute demande a polkit, dont le "linger" qui
# lance une session hors du service, et ferme celles qui existeraient.
fermer_sessions() {
  install -d /etc/polkit-1/rules.d
  cat > /etc/polkit-1/rules.d/10-ci-runner.rules <<'REGLE'
polkit.addRule(function(action, subject) {
  if (subject.user.indexOf("ci-") === 0) return polkit.Result.NO;
});
REGLE
  chmod 644 /etc/polkit-1/rules.d/10-ci-runner.rules
  systemctl try-restart polkit.service
  local temoin compte comptes
  for temoin in /var/lib/systemd/linger/ci-*; do
    [[ -e "$temoin" ]] || continue
    compte=${temoin##*/}
    echo "ATTENTION : un job avait ouvert une session persistante pour $compte, fermee." >&2
    loginctl disable-linger "$compte"
    loginctl terminate-user "$compte" 2>/dev/null || true  # controle ci-dessous
  done
  comptes=$(getent passwd | cut -d: -f1)
  for compte in $comptes; do
    [[ $compte == ci-* ]] || continue
    compte_au_repos "$compte" \
      || { echo "ECHEC : $compte garde un processus ou une session." >&2; return 1; }
  done
}

# Lance une commande dans les memes conditions reseau que les runners.
dans_la_tranche() {
  systemd-run --quiet --wait --pipe --collect --slice=cirunners.slice \
    -p DynamicUser=yes "$@"
}

verifier() {
  local echec=0 ouvert=0
  if ls /mnt/c/Windows >/dev/null 2>&1; then
    echo "ECHEC : les disques Windows sont visibles." >&2; ouvert=1
  fi
  if ! dans_la_tranche curl -sS -o /dev/null --max-time 20 https://github.com; then
    echo "ECHEC : GitHub injoignable depuis les runners." >&2; echec=1
  fi
  if ! dans_la_tranche python3 "$BASE/reseau_bloque.py"; then
    echo "ECHEC : le reseau local reste joignable depuis les runners." >&2; ouvert=1
  fi
  if compgen -G '/var/lib/systemd/linger/ci-*' >/dev/null || ! session_impossible; then
    echo "ECHEC : un compte de runner peut ouvrir une session hors de son service." >&2; ouvert=1
  fi
  # Cloisonnement ouvert : les runners sont mis hors service.
  if [[ $ouvert -eq 1 ]]; then
    arreter_runners || echo "ECHEC : arret des runners non constate." >&2
    echec=1
  fi
  [[ $echec -eq 0 ]] && echo "Cloisonnement verifie : ni disques Windows, ni reseau local."
  return "$echec"
}

case "${1:-}" in
  autorise) autorise "${2:?nom du runner attendu}"; exit ;;  # sans root
  qualification) qualification "${2:?nom du runner attendu}" "${3:?dossier attendu}"; exit ;;
esac
[[ $EUID -eq 0 ]] || { echo "A lancer en root." >&2; exit 1; }
case "${1:-}" in
  arreter) systemctl is-system-running --wait >/dev/null || true; arreter_runners ;;
  isoler|installer|verifier|demarrer) "$1" ;;
  valider) valider "${@:2}" ;;
  servir) servir "${2:?nom du runner attendu}" ;;
  *) echo "Usage : preparer.sh arreter|isoler|installer|verifier|demarrer|valider" >&2; exit 2 ;;
esac
