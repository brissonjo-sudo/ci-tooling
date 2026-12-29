#!/usr/bin/env bash
# Essai de bout en bout dans un conteneur systemd jetable : vraie unite, vrais
# scripts, toute la sequence d'installation et de mise a jour. A lancer a la main
# sur une machine avec Docker. Ne remplace pas la recette sur le PC (voir
# README.md) : ni WSL, ni vrai programme runner, et le controle du filtre reseau
# est simule. Les paquets et le telechargement du runner sont simules aussi.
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

dans 'mkdir -p /opt/ci-runner /essai/paquet/bin /essai/faux'
# Ce que fait installer.ps1 : copier les fichiers du depot.
copier() { for f in "$@"; do docker cp "$ici/$f" "$nom:/opt/ci-runner/$f"; done; }
autres=(enregistrer.sh nettoyer.sh purger.sh cirunners.slice 'ci-runner@.service')
copier preparer.sh "${autres[@]}"
# Le controle du filtre reseau est simule : ouvert si /essai/reseau-ouvert existe.
docker exec -i "$nom" bash -c 'cat > /opt/ci-runner/reseau_bloque.py' <<'PY'
import os, sys
sys.exit(1 if os.path.exists("/essai/reseau-ouvert") else 0)
PY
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
      depot=a/b
      case $HOME in */ci-essai*) depot=a/ci-essai ;; esac
      echo "{\"repository\":{\"private\":true,\"full_name\":\"$depot\"}}" > "$GITHUB_EVENT_PATH"
      # Comme le vrai runner devant une etape "if: always()", le job suit le hook
      # meme s'il echoue : seul l'arret du processus l'en empeche.
      pas='bash -e "$ACTIONS_RUNNER_HOOK_JOB_STARTED"; bash "$1"; exit $?'
      if [ -e "$A/file/sans-worker" ]; then
        bash -c "$pas" _ "$j.encours"
      else
        cp /bin/bash "$A/bin/Runner.Worker"
        "$A/bin/Runner.Worker" -c "$pas" _ "$j.encours"
      fi ) > "$j.log" 2>&1
    echo $? > "$j.rc"
  done
  sleep 0.2
done
FAUX
# Faux programme : il donne la version ecrite a cote de lui.
docker exec -i "$nom" bash -c 'cat > /essai/paquet/bin/Runner.Listener; chmod 755 /essai/paquet/bin/Runner.Listener; echo 2.338.0 > /essai/paquet/bin/version' <<'FAUX'
#!/bin/sh
# Note d ou il est lance : seulement le service du runner est admis.
echo "$(id -un) $(grep '^0::' /proc/self/cgroup)" >> "$HOME/runner/lancements"
cat "$(dirname "$0")/version"
FAUX
# Faux apt-get, curl (depot "prive") et empreinte du runner ; fausse archive dont
# config.sh ne contacte personne.
dans '
  set -e
  printf "#!/bin/sh\ntest ! -e /essai/apt-echec\n" > /usr/local/bin/apt-get
  printf "#!/bin/sh\necho 404\n" > /usr/local/bin/curl
  printf "#!/bin/sh\ncase \"\$*\" in *--check*) exit 0;; esac\nexec /usr/bin/sha256sum \"\$@\"\n" > /usr/local/bin/sha256sum
  printf "#!/bin/sh\necho {\\\"gitHubUrl\\\": \\\"https://github.com/a/b\\\"} > .runner\n" > /essai/paquet/config.sh
  chmod 755 /essai /usr/local/bin/apt-get /usr/local/bin/curl /usr/local/bin/sha256sum /essai/paquet/config.sh
  tar -czf /opt/ci-runner/runner.tar.gz -C /essai/paquet .'
preparer() { dans "bash /opt/ci-runner/preparer.sh $1"; }
actif() { dans "systemctl is-active --quiet ci-runner@$1"; }
arretes() {  # runners arretes et qui ne repartiront pas au redemarrage
  for r in "${@:-b}"; do dans "! systemctl is-active --quiet ci-runner@$r && ! systemctl is-enabled --quiet ci-runner@$r" || return 1; done
}
redemarrer() {  # comme "wsl --terminate" puis une nouvelle session
  docker restart "$nom" >/dev/null
  for _ in {1..60}; do dans 'systemctl is-system-running 2>/dev/null | grep -qE "running|degraded"' && break; sleep 1; done
  sleep 2
}

# Les fonctions d installation, sans le reste de preparer.sh (apt, telechargement).
prep='set -euo pipefail; eval "$(sed -n "/^# Aucun processus ne reste au compte/,/^# Lance une commande/p" /opt/ci-runner/preparer.sh)"'
enregistrer='echo jeton | bash /opt/ci-runner/enregistrer.sh a/b maison'
essai='echo jeton | bash /opt/ci-runner/enregistrer.sh a/ci-essai maison'

preparer arreter || echec "arret sur une distribution neuve"; ok "arret sur une distribution neuve"
preparer isoler || echec "isoler"
preparer installer >/dev/null || echec "installation"; ok "installation"
preparer demarrer >/dev/null || echec "demarrer sans runner"
verifie "session refusee a un compte ci-*" "$prep; session_impossible"
verifie "sans la regle, l essai de session est detecte" \
  "mv /etc/polkit-1/rules.d/10-ci-runner.rules /essai/regle && systemctl restart polkit && { $prep; ! session_impossible; }"
dans 'mv /essai/regle /etc/polkit-1/rules.d/10-ci-runner.rules; systemctl restart polkit'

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

# Chaque chemin de demarrage d un depot courant, sans recette.
verifie "neuf, sans recette : enregistre" "$enregistrer"
arretes b || echec "runner courant demarre sans recette"; ok "neuf, sans recette : ni actif ni relance"
dans 'systemctl start ci-runner@b >/dev/null 2>&1 || true; sleep 1'
if actif b; then echec "systemctl start accepte sans recette"; fi; ok "systemctl start sans recette : refuse par l unite"
dans 'systemctl stop ci-runner@b'
preuve=https://github.com/a/ci-essai/actions/runs/1
E=/srv/ci/ci-essai/runner
valide="valider ci-essai $preuve"
if preparer "$valide" >/dev/null 2>&1; then echec "validation sans depot d essai"; fi; ok "validation sans depot d essai : refus"
jouer_essai() {  # un job reussi sur le depot d essai, comme pendant la recette
  dans "systemctl start ci-runner@ci-essai; rm -f $E/file/essai.job.*; echo true > $E/file/essai.job; chown ci-ci-essai $E/file/essai.job"
  attendre "$E/file/essai.job.rc" || echec "job d essai sans fin"
  dans "test \$(cat $E/file/essai.job.rc) = 0" || { dans "cat $E/file/essai.job.log"; echec "job d essai refuse"; }
}
valider() { jouer_essai; preparer "$valide" >/dev/null; }

# Le programme du dossier des jobs n a ete lance que dans le service de son runner.
oublier_lancements() { dans 'rm -f /srv/ci/*/runner/lancements'; }
confine() {  # $1 chemin d administration eprouve
  dans 'for f in /srv/ci/*/runner/lancements; do
      [ -e "$f" ] || continue
      r=${f#/srv/ci/}; r=${r%%/*}
      ! grep -v "^ci-$r .*/ci-runner@$r.service$" "$f" || exit 1
    done' || { dans 'grep . /srv/ci/*/runner/lancements'; echec "$1 : programme lance hors du service"; }
  ok "$1 : programme du runner lance seulement dans son service"
  oublier_lancements
}

verifie "depot d essai : enregistre sans recette" "$essai"
dans 'sleep 2'
verifie "depot d essai : actif, jamais relance seul" \
  'systemctl is-active ci-runner@ci-essai && ! systemctl is-enabled --quiet ci-runner@ci-essai'
redemarrer
arretes b ci-essai || echec "runner parti au redemarrage sans recette"; ok "redemarrage sans recette : rien ne repart"
preparer demarrer >/dev/null || echec "demarrer"
{ actif ci-essai && arretes b; } || echec "demarrer sans recette"
ok "demarrer sans recette : le seul depot d essai"

if preparer "$valide" >/dev/null 2>&1; then echec "validation sans job execute"; fi; ok "validation sans job d essai execute : refus"
jouer_essai
if preparer "valider ci-essai" >/dev/null 2>&1; then echec "validation sans adresse"; fi
if preparer "valider b $preuve" >/dev/null 2>&1; then echec "validation par un depot courant"; fi
ok "validation sans adresse ou par un depot courant : refus"
preparer "$valide" >/dev/null || echec "validation de la recette"
actif b || echec "validation"
dans '! systemctl is-enabled --quiet ci-runner@ci-essai' || echec "depot d essai active"
ok "recette validee : runner courant en service, essai non permanent"
# Chaque commande d administration, recette valide : aucune ne lance le programme
# hors du service. Le temoin enregistre bien les lancements du service.
oublier_lancements
dans 'systemctl stop ci-runner@b'
preparer demarrer >/dev/null || echec "demarrer"
verifie "le temoin voit le lancement par le service" 'test -s /srv/ci/b/runner/lancements'
confine "demarrer, runner arrete"
preparer demarrer >/dev/null || echec "demarrer"
confine "demarrer, runner actif"
preparer verifier >/dev/null || echec "verifier"
confine "verifier"
dans "$enregistrer" >/dev/null || echec "reenregistrement"
confine "enregistrement"
jouer_essai
preparer "$valide" >/dev/null || echec "validation"
confine "valider"
verifie "version jamais demandee en root" "$prep; ! version_de b /srv/ci/b/runner/bin"
redemarrer
verifie "runner valide reparti apres redemarrage" 'systemctl is-active ci-runner@b'
confine "redemarrage du PC"
verifie "recette : date, version, depot d essai, adresses" \
  'grep -q "^date=20" /opt/ci-runner/recette && grep -q "^version=2\.338\.0$" /opt/ci-runner/recette && grep -q "^essai=ci-essai$" /opt/ci-runner/recette && grep -q "^executions=https" /opt/ci-runner/recette'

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
dans "pkill -9 -f '^$A/bin/Runner.Worker'"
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
verifie "installation : processus restant detecte" "$prep; PATH=/essai/faux:\$PATH; ! sans_processus ci-b"
dans 'rm /essai/faux/pgrep; mkdir -p /var/lib/systemd/linger; touch /var/lib/systemd/linger/ci-b'
verifie "session persistante : refus" "! { $enregistrer; } && $temoin && test -L /srv/ci/b/runner"
dans 'rm /var/lib/systemd/linger/ci-b'
verifie "lien laisse par un job : dossier recree, cible intacte" \
  "$enregistrer && $temoin && test -d /srv/ci/b/runner && ! test -L /srv/ci/b/runner"
dans 'printf "#!/bin/sh\nif [ \"\$1\" = stop ]; then exit 1; fi\nexec /usr/bin/systemctl \"\$@\"\n" > /essai/faux/systemctl; chmod +x /essai/faux/systemctl'
verifie "arret en echec detecte" "$prep; PATH=/essai/faux:\$PATH; ! ( arreter_runners )"
dans 'rm /essai/faux/systemctl'

# Toute la sequence d une mise a jour : arret, copie, redemarrage, installation,
# controles, recette. Les runners ne repartent qu a la derniere etape.
valider || echec "remise en service"
preparer arreter || echec "arret avant mise a jour"
arretes || echec "runner non arrete ou non desactive"; ok "mise a jour : arretes avant toute copie"
redemarrer
arretes || echec "runner reparti au redemarrage"; ok "mise a jour : arretes apres redemarrage"
copier "${autres[@]}"
dans 'echo "# nouvelle version" >> /opt/ci-runner/purger.sh; touch /essai/apt-echec'
if preparer installer >/dev/null 2>&1; then echec "installation en echec acceptee"; fi
redemarrer
arretes || echec "runner reparti apres une installation en echec"; ok "etape en echec : arretes, meme apres redemarrage"
dans 'rm /essai/apt-echec'
preparer installer >/dev/null || echec "installation"
arretes || echec "installer a redemarre un runner"; ok "installation : arretes jusqu aux controles"
preparer demarrer >/dev/null || echec "demarrer"
arretes || echec "runner reparti sans recette"; ok "fichiers modifies : arretes faute de recette"
verifie "runner existant non relance par un reenregistrement" "$enregistrer"
arretes || echec "enregistrer.sh a relance un runner sans recette"
jouer_essai
dans 'touch /essai/reseau-ouvert'
if preparer "$valide" >/dev/null 2>&1; then echec "validation acceptee reseau ouvert"; fi
arretes || echec "runner reparti reseau ouvert"; ok "controle en echec : validation refusee, arretes"
dans 'rm /essai/reseau-ouvert'
valider || echec "validation"
verifie "controles et recette reussis : en service" 'systemctl is-active ci-runner@b && systemctl is-enabled ci-runner@b'
# Reenregistrement : memes controles et meme porte.
dans 'touch /essai/reseau-ouvert'
if dans "$enregistrer" >/dev/null 2>&1; then echec "reenregistrement accepte reseau ouvert"; fi
arretes b || echec "runner actif apres un reenregistrement refuse"; ok "reutilisation, reseau ouvert : refus, rien ne repartira"
dans 'rm /essai/reseau-ouvert; rm /srv/ci/b/runner/.runner; echo "# autre version" >> /opt/ci-runner/nettoyer.sh'
verifie "recreation sans recette : enregistre" "$enregistrer"
arretes b || echec "runner recree demarre sans recette"; ok "recreation sans recette : ni actif ni relance"
valider || echec "validation"
# Un fichier change alors que le runner est deja active.
dans 'echo "# encore" >> /opt/ci-runner/purger.sh'
redemarrer
if actif b; then echec "runner reparti avec des fichiers non eprouves"; fi; ok "redemarrage, fichiers changes : refus"
verifie "reutilisation d un runner active, sans recette" "$enregistrer"
arretes b || echec "runner reste active sans recette"; ok "reutilisation sans recette : arrete et desactive"
valider || echec "validation"
# Mise a jour automatique du programme runner : bin devient un lien. Le service ne
# redemarre pas : chaque job doit etre refuse sur une autre version que l eprouvee.
dans 'cd /srv/ci/b/runner && mv bin bin.2.999.0 && ln -s bin.2.999.0 bin && echo 2.999.0 > bin/version'
refuse_au_job() {  # $1 etiquette
  dans "rm -f $A/passe"
  jouer maj "touch $A/passe"
  reussi maj && echec "$1 : job accepte"
  verifie "$1 : job refuse, aucune etape" "! test -e $A/passe && grep -q 'job refuse' $A/file/maj.job.log"
}
refuse_au_job "version plus recente, sans redemarrage"
dans 'systemctl restart ci-runner@b >/dev/null 2>&1 || true; sleep 1'
if actif b; then echec "version non eprouvee acceptee au redemarrage"; fi; ok "version plus recente : redemarrage refuse"
dans 'systemctl stop ci-runner@b; cd /srv/ci/b/runner && rm bin && mv bin.2.999.0 bin.2.0.0 && ln -s bin.2.0.0 bin && echo 2.0.0 > bin/version'
preparer demarrer >/dev/null || echec "demarrer"
verifie "version plus ancienne : demarre pour se mettre a jour" 'systemctl is-active ci-runner@b'
refuse_au_job "version plus ancienne"
dans 'echo inconnue > /srv/ci/b/runner/bin/version'
refuse_au_job "version indeterminable"
dans 'systemctl restart ci-runner@b >/dev/null 2>&1 || true; sleep 1'
if actif b; then echec "version indeterminable acceptee au redemarrage"; fi; ok "version indeterminable : redemarrage refuse"
dans 'systemctl stop ci-runner@b; echo 2.338.0 > /srv/ci/b/runner/bin/version'
preparer demarrer >/dev/null || echec "demarrer"
jouer retour 'true'
reussi retour || echec "version eprouvee refusee"; ok "version eprouvee : job servi"

dans 'touch /essai/reseau-ouvert'
if preparer verifier >/dev/null 2>&1; then echec "cloisonnement ouvert accepte"; fi
arretes || echec "runner actif avec un cloisonnement ouvert"; ok "cloisonnement ouvert : mis hors service"
echo "essai en conteneur OK"
