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

if [[ -f "$maison/runner/.runner" ]]; then
  # Deux noms de depot proches ("a.b" et "a-b") donneraient le meme compte.
  grep -qiF "\"https://github.com/$depot\"" "$maison/runner/.runner" \
    || { echo "REFUS : $compte sert deja un autre depot." >&2; exit 3; }
  echo "$depot : deja enregistre."
  systemctl enable --now "ci-runner@$nom"
  exit 0
fi

IFS= read -r jeton || true
jeton=$(tr -cd 'A-Za-z0-9' <<< "$jeton")
[[ -n "$jeton" ]] || { echo "Jeton vide." >&2; exit 2; }

id "$compte" >/dev/null 2>&1 \
  || useradd --system --user-group --home-dir "$maison" --shell /usr/sbin/nologin "$compte"
# Un job a pu remplacer "runner" par un lien : "install", lance en root, donnerait
# alors le dossier vise a son compte. Le service est arrete et le dossier recree.
systemctl stop "ci-runner@$nom" 2>/dev/null || true
rm -rf -- "$maison/runner"
install -d -m 700 -o "$compte" -g "$compte" "$maison" "$maison/runner"
install -d -m 755 /opt/ci-runner/depots
echo "$depot" > "/opt/ci-runner/depots/$nom"
runuser -u "$compte" -- tar -xzf /opt/ci-runner/runner.tar.gz -C "$maison/runner"

cd "$maison/runner"
HOME="$maison" PATH=/usr/local/bin:/usr/bin:/bin ACTIONS_RUNNER_INPUT_TOKEN="$jeton" \
  /usr/sbin/runuser -u "$compte" -- ./config.sh --unattended --replace \
    --url "https://github.com/$depot" --name "$etiquette-$nom" --labels "$etiquette"
unset jeton

systemctl enable --now "ci-runner@$nom"
echo "$depot : runner enregistre et demarre."
