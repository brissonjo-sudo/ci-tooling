#!/usr/bin/env bash
# Essai de bout en bout dans un conteneur systemd jetable : vraie unite, vrais
# scripts, faux programme runner. A lancer a la main sur une machine avec Docker.
# Ne remplace pas la recette sur le PC (voir README.md) : ni WSL, ni vrai runner,
# et le filtre reseau (ExecStartPre) est neutralise.
#
#   bash runner/essai_conteneur.sh             construit l'image puis essaie
#   IMAGE=mon-image bash runner/essai_conteneur.sh
# shellcheck disable=SC2016  # les commandes s'evaluent dans le conteneur
set -euo pipefail

ici=$(cd "$(dirname "$0")" && pwd)
image=${IMAGE:-ci-runner-essai}
nom=ci-runner-essai-$$
if [[ -z ${IMAGE:-} ]]; then
  docker build -q -t "$image" - <<'DOCKER'
FROM ubuntu:24.04
RUN apt-get update -q && DEBIAN_FRONTEND=noninteractive apt-get install -yq --no-install-recommends \
  systemd systemd-sysv dbus dbus-user-session libpam-systemd polkitd procps util-linux jq python3
CMD ["/sbin/init"]
DOCKER
fi
trap 'docker rm -f "$nom" >/dev/null 2>&1 || true' EXIT
docker run -d --name "$nom" --privileged --cgroupns=private --tmpfs /run --tmpfs /run/lock \
  -e container=docker "$image" /sbin/init >/dev/null
dans() { docker exec "$nom" bash -c "$1"; }
for _ in {1..60}; do dans 'systemctl is-system-running 2>/dev/null | grep -qE "running|degraded"' && break; sleep 1; done

ok() { echo "OK    $1"; }
echec() { echo "ECHEC $1" >&2; exit 1; }
verifie() { if dans "$2" >/dev/null 2>&1; then ok "$1"; else echec "$1"; fi; }

# Installation : les scripts du depot, un faux curl (depot "prive") et une fausse
# archive de runner dont config.sh ne contacte personne.
dans 'mkdir -p /opt/ci-runner /etc/systemd/system/ci-runner@.service.d /essai/paquet/bin /essai/faux'
for f in enregistrer.sh nettoyer.sh purger.sh preparer.sh cirunners.slice 'ci-runner@.service'; do
  docker cp "$ici/$f" "$nom:/opt/ci-runner/$f"
done
docker exec -i "$nom" bash -c 'cat > /essai/paquet/bin/runsvc.sh' <<'FAUX'
#!/bin/bash
# Faux runner : un job a la fois, depose dans file/.
A="$HOME/runner"
mkdir -p "$A/file"
while true; do
  for j in "$A"/file/*.job; do
    [ -e "$j" ] || continue
    mv "$j" "$j.encours"
    ( export GITHUB_WORKSPACE=$A/_work/r/r GITHUB_EVENT_PATH=$A/_work/_temp/event.json
      mkdir -p "$GITHUB_WORKSPACE" "$A/_work/_temp"
      echo '{"repository":{"private":true,"full_name":"a/b"}}' > "$GITHUB_EVENT_PATH"
      # Comme le vrai runner devant une etape "if: always()", le job suit le hook
      # meme s'il echoue : seul l'arret du processus l'en empeche.
      pas='bash -e "$ACTIONS_RUNNER_HOOK_JOB_STARTED"; bash "$1"; exit $?'
      if [ -e "$A/file/sans-worker" ]; then
        bash -c "$pas" _ "$j.encours"
      else
        cp /bin/bash "$A/Runner.Worker"
        "$A/Runner.Worker" -c "$pas" _ "$j.encours"
      fi ) > "$j.log" 2>&1
    echo $? > "$j.rc"
  done
  sleep 0.2
done
FAUX
dans '
  set -e
  printf "#!/bin/sh\necho 404\n" > /usr/local/bin/curl
  printf "#!/bin/sh\necho {\\\"gitHubUrl\\\": \\\"https://github.com/a/b\\\"} > .runner\n" > /essai/paquet/config.sh
  chmod +x /usr/local/bin/curl /essai/paquet/config.sh
  tar -czf /opt/ci-runner/runner.tar.gz -C /essai/paquet .
  chmod 755 /opt/ci-runner/*.sh
  cp /opt/ci-runner/cirunners.slice /opt/ci-runner/ci-runner@.service /etc/systemd/system/
  printf "[Service]\nExecStartPre=\n" > /etc/systemd/system/ci-runner@.service.d/essai.conf
  systemctl daemon-reload'

# Les fonctions d installation, sans le reste de preparer.sh (apt, telechargement).
prep='set -euo pipefail; eval "$(sed -n "/^# En cas d.echec plus loin/,/^# Lance une commande/p" /opt/ci-runner/preparer.sh)"'
enregistrer='echo jeton | bash /opt/ci-runner/enregistrer.sh a/b maison'

verifie "regle polkit posee, aucune session restante" "$prep; fermer_sessions"
verifie "session refusee a un compte ci-*" "$prep; session_impossible"
verifie "sans la regle, l essai de session est detecte" \
  "mv /etc/polkit-1/rules.d/10-ci-runner.rules /essai/regle && systemctl restart polkit && { $prep; ! session_impossible; }"
dans 'mv /essai/regle /etc/polkit-1/rules.d/10-ci-runner.rules; systemctl restart polkit'

verifie "enregistrement neuf" "$enregistrer"
dans 'sleep 2'
verifie "service actif" 'systemctl is-active ci-runner@b'
A=/srv/ci/b/runner

deposer() {  # nom, contenu
  dans "rm -f $A/file/$1.job.*"
  docker exec -i "$nom" bash -c "cat > $A/file/.$1 && chown ci-b $A/file/.$1 && mv $A/file/.$1 $A/file/$1.job" <<< "$2"
}
attendre() { for _ in {1..100}; do dans "test -e $1" && return 0; sleep 0.3; done; return 1; }
jouer() { deposer "$1" "$2"; attendre "$A/file/$1.job.rc" || echec "job $1 sans fin"; }
reussi() { [[ $(dans "cat $A/file/$1.job.rc") == 0 ]]; }

salir='W=$GITHUB_WORKSPACE
echo x > /tmp/reste; mkdir /tmp/ferme; chmod 000 /tmp/ferme; echo x > /var/tmp/reste; echo x > /dev/shm/reste
echo x > /dev/mqueue/reste; ipcmk -M 1024; ipcmk -Q; ipcmk -S 1
mkdir -p "$W/../node_modules" "$HOME/runner/node_modules"; echo x > "$W/../../intrus"
RUNNER_TRACKING_ID= setsid sleep 1111 </dev/null >/dev/null 2>&1 &
setsid bash -c "while :; do echo x > /tmp/revient; sleep 0.05; done" </dev/null >/dev/null 2>&1 &
setsid python3 -c "import ctypes,time; ctypes.CDLL(None).prctl(4,0); time.sleep(2222)" </dev/null >/dev/null 2>&1 &
loginctl enable-linger "$(id -u)" && touch "$HOME/runner/evasion"
sleep 1'
voir='W=$GITHUB_WORKSPACE; reste=0
for f in /tmp/reste /tmp/ferme /tmp/revient /var/tmp/reste /dev/shm/reste /dev/mqueue/reste "$W/../node_modules" "$W/../../intrus" "$HOME/runner/node_modules"; do
  [ -e "$f" ] && { echo "RESTE $f"; reste=1; }; done
for t in shm msg sem; do [ "$(wc -l < /proc/sysvipc/$t)" = 1 ] || { echo "RESTE ipc $t"; reste=1; }; done
pgrep -f "sleep (1111|2222)|tmp/revient|time.sleep" && reste=1
touch "$HOME/runner/passe"
exit $reste'

jouer salir "$salir"
reussi salir || echec "job legitime refuse"; ok "job legitime execute"
verifie "le job n a pas pu ouvrir de session" "! test -e $A/evasion && ! test -e /var/lib/systemd/linger/ci-b"
jouer voir "$voir"
reussi voir || { dans "cat $A/file/voir.job.log"; echec "restes au job suivant"; }
ok "second job : aucun reste"

# Annulation : le job est tue en pleine execution, le suivant doit rester propre.
deposer annule "$salir
touch $A/pret; sleep 300"
attendre "$A/pret" || echec "job a annuler non demarre"
dans "pkill -9 -f '^$A/Runner.Worker'"
jouer voir "$voir"
reussi voir || { dans "cat $A/file/voir.job.log"; echec "restes apres annulation"; }
ok "apres annulation : aucun reste"

# Refus : aucune commande du job ne doit s executer.
dans "echo a/autre > /opt/ci-runner/depots/b; rm -f $A/passe"
jouer refus "touch $A/passe"
reussi refus && echec "job refuse termine en succes"
verifie "refus : aucune etape executee" "! test -e $A/passe && systemctl is-active ci-runner@b"
dans "touch $A/file/sans-worker"
deposer inconnu "touch $A/passe"
# Le service redemarre apres RestartSec=10.
for _ in {1..80}; do dans 'test $(systemctl show -p NRestarts --value ci-runner@b) -ge 1' && break; sleep 0.5; done
verifie "refus sans processus reconnu : aucune etape, runner arrete puis relance" \
  "! test -e $A/passe && ! test -e $A/file/inconnu.job.rc && test \$(systemctl show -p NRestarts --value ci-runner@b) -ge 1"
dans "rm -f $A/file/sans-worker; echo a/b > /opt/ci-runner/depots/b"

# Reenregistrement : rien n est fait en root au moindre doute.
dans 'systemctl stop ci-runner@b; mkdir /essai/cible; rm -rf /srv/ci/b/runner; ln -s /essai/cible /srv/ci/b/runner'
temoin='test "$(stat -c %U /essai/cible)" = root'
verifie "autre depot sur le meme compte : refus" \
  "! { echo jeton | bash /opt/ci-runner/enregistrer.sh x/b maison; } && $temoin && test -L /srv/ci/b/runner"
dans 'printf "#!/bin/sh\nif [ \"\$1\" = stop ]; then exit 1; fi\nexec /usr/bin/systemctl \"\$@\"\n" > /essai/faux/systemctl; chmod +x /essai/faux/systemctl'
verifie "arret du service en echec : refus" \
  "! { echo jeton | PATH=/essai/faux:\$PATH bash /opt/ci-runner/enregistrer.sh a/b maison; } && $temoin && test -L /srv/ci/b/runner"
dans 'rm /essai/faux/systemctl; printf "#!/bin/sh\nexit 0\n" > /essai/faux/pgrep; chmod +x /essai/faux/pgrep'
verifie "processus restant : refus" \
  "! { echo jeton | PATH=/essai/faux:\$PATH bash /opt/ci-runner/enregistrer.sh a/b maison; } && $temoin && test -L /srv/ci/b/runner"
verifie "installation : processus restant detecte" "$prep; PATH=/essai/faux:\$PATH; ! compte_au_repos ci-b"
dans 'rm /essai/faux/pgrep; mkdir -p /var/lib/systemd/linger; touch /var/lib/systemd/linger/ci-b'
verifie "session persistante : refus" "! { $enregistrer; } && $temoin && test -L /srv/ci/b/runner"
dans 'rm /var/lib/systemd/linger/ci-b'
verifie "lien laisse par un job : dossier recree, cible intacte" \
  "$enregistrer && $temoin && test -d /srv/ci/b/runner && ! test -L /srv/ci/b/runner"
dans 'printf "#!/bin/sh\nif [ \"\$1\" = stop ]; then exit 1; fi\nexec /usr/bin/systemctl \"\$@\"\n" > /essai/faux/systemctl; chmod +x /essai/faux/systemctl'
verifie "installation : arret en echec detecte" "$prep; PATH=/essai/faux:\$PATH; ! ( arreter_runners )"
echo "essai en conteneur OK"
