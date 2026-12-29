#!/usr/bin/env bash
# Enregistre un runner pour un depot prive. Le jeton est lu sur l'entree
# standard : en argument, il serait visible dans la liste des processus.
#
#   enregistrer.sh proprietaire/depot etiquette < jeton
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "A lancer en root." >&2; exit 1; }
depot="${1:?depot attendu}"
etiquette="${2:?etiquette attendue}"
[[ "$depot" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]] || { echo "Depot invalide : $depot" >&2; exit 2; }
[[ "$etiquette" =~ ^[a-z0-9-]+$ ]] || { echo "Etiquette invalide : $etiquette" >&2; exit 2; }

nom=$(tr '[:upper:]' '[:lower:]' <<< "${depot#*/}" | tr -c 'a-z0-9\n' '-')
compte="ci-$nom"
maison="/srv/ci/$nom"
[[ ${#compte} -le 32 ]] || { echo "Nom de depot trop long pour un compte Linux." >&2; exit 2; }

# Sur un depot public, n'importe qui peut ouvrir une PR et donc executer du code
# ici. L'API repond 404 sans jeton pour un depot prive, 200 pour un public. Un nom
# inexistant donne aussi 404, mais GitHub refuse alors le jeton. Ce controle a lieu
# a chaque passage ; nettoyer.sh le refait avant chaque job.
code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 20 "https://api.github.com/repos/$depot")
case "$code" in
  404) ;;
  200) echo "REFUS : $depot est public." >&2; exit 3 ;;
  *) echo "REFUS : impossible de verifier que $depot est prive (HTTP $code)." >&2; exit 3 ;;
esac

# L'identite du depot vient d'un fichier que seul root ecrit, jamais des fichiers
# du runner, que ses jobs peuvent modifier.
reference="/opt/ci-runner/depots/$nom"
if [[ -f "$reference" ]]; then
  inscrit=$(cat "$reference")
  # Deux noms de depot proches ("a.b" et "a-b") donneraient le meme compte.
  [[ "${inscrit,,}" == "${depot,,}" ]] || { echo "REFUS : $compte sert deja un autre depot." >&2; exit 3; }
fi

# Rien n'est fait en root sur ce dossier tant qu'un processus peut le modifier.
refus() { echo "REFUS : $1" >&2; exit 4; }
systemctl stop "ci-runner@$nom" || refus "arret de ci-runner@$nom impossible."
# Desactive : quoi qu'il arrive ensuite, il ne repart pas seul au redemarrage.
systemctl disable "ci-runner@$nom" || refus "desactivation de ci-runner@$nom impossible."
etat=$(systemctl is-active "ci-runner@$nom" || true)
[[ $etat == inactive || $etat == failed ]] || refus "ci-runner@$nom n'est pas arrete ($etat)."
if id "$compte" >/dev/null 2>&1; then
  pkill -9 -u "$compte" || true  # le controle qui suit fait foi
  sleep 1
  code=0; pgrep -u "$compte" >/dev/null || code=$?
  [[ $code -eq 1 ]] || refus "des processus de $compte tournent encore."
  [[ ! -e "/var/lib/systemd/linger/$compte" ]] || refus "session persistante ouverte pour $compte."
fi

# /srv/ci appartient a root : le compte ne peut pas remplacer son dossier.
if [[ -f "$reference" && -d "$maison/runner" && ! -L "$maison/runner" \
  && -f "$maison/runner/.runner" && ! -L "$maison/runner/.runner" ]]; then
  echo "$depot : deja enregistre."
  exec bash "$(dirname "$0")/preparer.sh" servir "$nom"
fi

IFS= read -r jeton || true
jeton=$(tr -cd 'A-Za-z0-9' <<< "$jeton")
[[ -n "$jeton" ]] || { echo "Jeton vide." >&2; exit 2; }

id "$compte" >/dev/null 2>&1 \
  || useradd --system --user-group --home-dir "$maison" --shell /usr/sbin/nologin "$compte"
# Un enregistrement repart d'un dossier neuf : des jobs ont pu y laisser un lien
# ou des fichiers que config.sh, lance hors du service, lirait. "rm" ne suit pas
# les liens.
rm -rf -- "$maison"
install -d -m 700 -o "$compte" -g "$compte" "$maison" "$maison/runner"
install -d -m 755 /opt/ci-runner/depots
echo "$depot" > "/opt/ci-runner/depots/$nom"
runuser -u "$compte" -- tar -xzf /opt/ci-runner/runner.tar.gz -C "$maison/runner"

cd "$maison/runner"
HOME="$maison" PATH=/usr/local/bin:/usr/bin:/bin ACTIONS_RUNNER_INPUT_TOKEN="$jeton" \
  /usr/sbin/runuser -u "$compte" -- ./config.sh --unattended --replace \
    --url "https://github.com/$depot" --name "$etiquette-$nom" --labels "$etiquette"
unset jeton

echo "$depot : runner enregistre."
# Memes controles et meme porte que pour les autres runners.
exec bash /opt/ci-runner/preparer.sh servir "$nom"
