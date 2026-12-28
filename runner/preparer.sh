#!/usr/bin/env bash
# Prepare la distribution WSL dediee aux runners. Appele par installer.ps1.
#
#   preparer.sh isoler      coupe l'acces a Windows (relancer la distribution ensuite)
#   preparer.sh installer   paquets, runner verifie, services et cloisonnement reseau
#   preparer.sh verifier    controle que le cloisonnement est effectif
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
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -q
  apt-get install -yq --no-install-recommends "${PAQUETS[@]}"

  local archive="$BASE/runner.tar.gz"
  if ! echo "$RUNNER_SHA256  $archive" | sha256sum --check --status 2>/dev/null; then
    curl -fsSL --retry 3 -o "$archive" \
      "https://github.com/actions/runner/releases/download/v$RUNNER_VERSION/actions-runner-linux-x64-$RUNNER_VERSION.tar.gz"
    echo "$RUNNER_SHA256  $archive" | sha256sum --check
  fi

  arreter_runners  # aucun job pendant qu'on change le cloisonnement
  install -d -m 755 /srv/ci
  install -m 644 "$BASE/cirunners.slice" "$BASE/ci-runner@.service" /etc/systemd/system/
  chmod 755 "$BASE"/*.sh
  fermer_sessions
  systemctl daemon-reload
  session_impossible \
    || { echo "ECHEC : un compte ci-* peut ouvrir une session. Runners laisses arretes." >&2; return 1; }
  demarrer_runners
}

# En cas d'echec plus loin, les runners restent arretes.
arreter_runners() {
  local actifs
  systemctl stop 'ci-runner@*.service'
  actifs=$(systemctl list-units --no-legend --state=active,activating,deactivating,reloading 'ci-runner@*.service')
  [[ -z $actifs ]] || { echo "ECHEC : runner encore actif : $actifs" >&2; return 1; }
}

demarrer_runners() {
  local lien
  for lien in /etc/systemd/system/multi-user.target.wants/ci-runner@*.service; do
    [[ -L $lien ]] || continue
    systemctl restart "${lien##*/}"
  done
}

# Aucun processus ni session persistante ne reste au compte $1.
compte_au_repos() {
  local code=0
  pkill -9 -u "$1" || true  # le controle qui suit fait foi
  sleep 1
  pgrep -u "$1" >/dev/null || code=$?
  [[ $code -eq 1 && ! -e /var/lib/systemd/linger/$1 ]]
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
    systemctl stop 'ci-runner@*.service'
    echec=1
  fi
  [[ $echec -eq 0 ]] && echo "Cloisonnement verifie : ni disques Windows, ni reseau local."
  return "$echec"
}

[[ $EUID -eq 0 ]] || { echo "A lancer en root." >&2; exit 1; }
case "${1:-}" in
  isoler|installer|verifier) "$1" ;;
  *) echo "Usage : preparer.sh isoler|installer|verifier" >&2; exit 2 ;;
esac
