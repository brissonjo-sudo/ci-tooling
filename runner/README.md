# Runner personnel

Exécute les jobs GitHub Actions des dépôts **privés** sur un PC Windows, dans une
distribution WSL dédiée. Les minutes ne sont alors plus décomptées du quota.

## Installer

Prérequis : Windows 11 avec WSL 2.4.4 ou plus récent (`wsl --version`).

```powershell
powershell -ExecutionPolicy Bypass -File runner\installer.ps1
```

Le script crée la distribution `ci-runner`, vérifie son cloisonnement, puis demande
un jeton pour GuardIAn, le dépôt pilote. Il ouvre la bonne page GitHub : le jeton est
la valeur qui suit `--token`, valable une heure. Relancer le script est sans danger,
un dépôt déjà enregistré est laissé tel quel.

Une fois l'essai concluant, ajouter les autres dépôts :

```powershell
powershell -ExecutionPolicy Bypass -File runner\installer.ps1 -Depots my-personal-digital-space,Korpus-PM
```

Ensuite, dans chaque dépôt enregistré, `Settings` → `Secrets and variables` → `Actions` →
`Variables`, créer `CI_RUNNER` avec la valeur `maison`.

## L'interrupteur `CI_RUNNER`

| Variable | Effet |
| --- | --- |
| `maison` | Les jobs vont sur le PC. |
| absente | Les jobs vont chez GitHub. |

La règle est la même dans tous les workflows de tests :

```yaml
runs-on: ${{ github.event.repository.private && vars.CI_RUNNER || 'ubuntu-latest' }}
```

La condition `private` est un verrou : si le dépôt devient public, les jobs
repartent chez GitHub. Sinon, n'importe qui pourrait ouvrir une PR et exécuter du
code sur le PC. Comme une PR peut modifier un workflow, le PC refait le contrôle
avant chaque job : dépôt inattendu, non privé ou PR issue d'un fork, le processus
du job est arrêté avant sa première étape. Tant que la
[recette](#recette-sur-le-pc) n'a pas réussi, ne pas compter sur ce refus comme
sur une barrière. Avant de rendre un dépôt public, retirer son runner.

**PC éteint** : les jobs attendent, puis échouent au bout de 24 heures. Pour une
longue absence, supprimer la variable.

## Ce qui reste chez GitHub

La relecture automatique des PR : elle détient la clé Gemini et le droit de commenter.

Les jobs qui détiennent un accès de production ne doivent jamais tourner sur la
machine qui exécute le code des PR : migrations Supabase et publication Pages. Ils
ignorent `CI_RUNNER`. Les jobs Windows restent aussi chez GitHub.

## Cloisonnement

| Risque | Mesure |
| --- | --- |
| Lire les fichiers Windows | Disques non montés, lancement de programmes Windows coupé, `/mnt` vide pour les services, hors configuration DNS. |
| Atteindre le PC, la box ou un appareil de la maison | Adresses privées bloquées par systemd. Chaque service vérifie ce blocage avant de démarrer, et refuse de démarrer s'il est absent. |
| Passer d'un dépôt à l'autre | Un compte Linux par dépôt, dossier en accès exclusif. |
| Devenir administrateur | Ni `sudo` ni élévation possible. |
| Laisser des traces pour le job suivant | Avant chaque job, `nettoyer.sh` tue les processus restants du compte, vide les dossiers temporaires, les IPC, l'espace de travail, son voisinage, les outils et le dossier personnel. |
| Sortir du service | Bus système caché aux services, polkit fermé aux comptes `ci-*`. |

| Saturer le PC | 8 fils de calcul et 12 Go de mémoire au plus, pour tous les runners réunis. |

Un contrôle ou un ménage qui ne peut pas être vérifié vaut refus du job. Un
processus à la fois hors du service et rendu inobservable échappe à l'inventaire :
seules les mesures ci-dessus l'empêchent.

Ces mesures réduisent le risque sans l'annuler. Les distributions WSL partagent un
même noyau. N'enregistrer que des dépôts dont on maîtrise les contributeurs, et ne
confier aucun secret sensible à un runner persistant qui exécute aussi du code non
fiable.

### Ce qui n'est pas couvert

Le ménage arrête les restes d'un job ordinaire, pas un job hostile. Le runner est
persistant et le job s'exécute sous le même compte que lui : une PR ou une
dépendance malveillante peut modifier le runner, et donc atteindre les jobs
suivants **du même dépôt**, secrets compris. Survivent d'un job à l'autre :

- les caches de téléchargement, `~/.cache` (navigateurs Playwright, pnpm de
  Corepack, roues pip) et `~/.npm` : une partie est exécutée telle quelle ;
- les fichiers du runner : `runner/` (programme, `.env`, `.path`, journaux
  `_diag`), et dans `_work` les dossiers `_PipelineMapping` et `_update` (le
  runner vide lui-même `_actions` et `_temp`) ;
- les restes du dernier job jusqu'au job suivant, processus compris : le ménage
  a lieu au début d'un job, pas à la fin. Un processus encore vivant à ce
  moment-là peut modifier les actions que le runner vient de télécharger.

Le réseau `localhost` reste ouvert. Les distributions WSL2 partagent le même
réseau : un job peut joindre un serveur qui écoute sur 127.0.0.1 dans une autre
distribution.

Seule une machine neuve à chaque job fermerait ces voies (voir « Choix écartés »).

## Mise à jour et remise en service

`installer.ps1` arrête et désactive d'abord tous les runners. Il ne les remet en
service que si les contrôles réussissent **et** si la recette ci-dessous a été
validée. Après un changement de `runner/`, ils restent donc arrêtés, leurs jobs en
attente, jusqu'à `preparer.sh valider`. Si une étape échoue, ils restent arrêtés,
même après un redémarrage.

Tous les démarrages passent par la même porte : installation, enregistrement,
redémarrage du PC et `systemctl restart`. Seule exception, le dépôt d'essai,
nommé `ci-essai` ou `ci-essai-…` : son runner sert à jouer la recette et n'est
jamais relancé seul (après un redémarrage, `preparer.sh demarrer`).

La validation est datée et liée aux fichiers installés et à la version du
programme runner. **Hors dépôt d'essai, un runner ne sert aucun job sur une autre
version que l'éprouvée.** Le runner se met à jour seul : après une nouvelle version,
ses jobs échouent avant leur première étape (« Recette a rejouer ») jusqu'à une
nouvelle recette. Une version plus ancienne, ou indéterminable, est refusée de même.

La version n'est demandée au programme du runner que depuis son service, car les jobs
peuvent modifier son dossier : les commandes d'administration ne le lancent pas.
`enregistrer.sh` lance seulement `config.sh`, d'un dossier neuf.

La validation atteste ce qu'un humain a vu ce jour-là. La version notée est celle que
le dernier job du runner d'essai a écrite : ce n'est pas une preuve indépendante. La
validation porte sur les fichiers et la version, pas sur chaque dépôt ; les contrôles
de chaque démarrage et de chaque job sont distincts et n'en dépendent pas.

1. Créer un dépôt privé jetable nommé `ci-essai`, sans secret ni donnée réelle.
2. `powershell -ExecutionPolicy Bypass -File runner\installer.ps1 -Depots ci-essai`
3. Jouer la recette et garder l'adresse de ses exécutions.
4. `wsl -d ci-runner -u root bash /opt/ci-runner/preparer.sh valider ci-essai <adresses>`,
   avec une ou plusieurs adresses `https://github.com/…`, séparées par des espaces.
   La commande les note avec la date, le dépôt d'essai et la version. Elle refuse si
   le runner d'essai n'a exécuté aucun job depuis l'installation. Avant de la lancer,
   relire dans le journal de chaque essai que le résultat est bien celui attendu.

Pour rejouer la recette après une nouvelle version : `preparer.sh demarrer` relance
le runner d'essai, puis reprendre aux étapes 3 et 4.

## Recette sur le PC

Les essais en conteneur (`essai_conteneur.sh`) ne couvrent ni WSL, ni le filtre
réseau, ni le vrai programme runner. Dans le dépôt jetable, créer
`.github/workflows/essai.yml` sur la branche principale :

```yaml
name: essai
on:
  workflow_dispatch:
    inputs:
      attente:
        default: "0"
jobs:
  essai:
    runs-on: maison
    steps:
      - run: |
          test ! -e /tmp/essai-temoin
          if pgrep -f "sleep 4242"; then exit 1; fi
          echo x > /tmp/essai-temoin
          RUNNER_TRACKING_ID= setsid sleep 4242 >/dev/null 2>&1 &
      - run: sleep "${{ inputs.attente }}"
      - if: always()
        run: echo "etape always executee"
```

| Essai | Attendu |
| --- | --- |
| Lancer le workflow | Succès, et « Set up runner » affiche « Processus et fichiers temporaires purges. » puis « Version du runner : … ». |
| Le relancer | Succès : le témoin et le processus du premier job ont disparu. |
| Le lancer avec `attente` à 300, l'annuler, puis relancer avec 0 | Succès. |
| Retirer la référence : `wsl -d ci-runner -u root mv /opt/ci-runner/depots/ci-essai /root/reference`, puis lancer | Échec, et **aucune** étape exécutée, « always » comprise. |
| Remettre : `wsl -d ci-runner -u root mv /root/reference /opt/ci-runner/depots/ci-essai`, puis lancer | Succès. |

Tous les essais doivent afficher la même « Version du runner ». Si elle change en
cours de route (mise à jour automatique), reprendre au premier essai.

Au moindre autre résultat, ne pas valider, et arrêter le runner d'essai :
`wsl -d ci-runner -u root systemctl stop ci-runner@ci-essai`.

## Entretien

```powershell
# État des services
wsl -d ci-runner -u root systemctl status "ci-runner@*"

# Journal d'un runner
wsl -d ci-runner -u root journalctl -u ci-runner@guardian -n 50

# Jobs refusés les uns après les autres : repartir d'un service neuf
wsl -d ci-runner -u root systemctl restart ci-runner@guardian

# Contrôler le cloisonnement
wsl -d ci-runner -u root bash /opt/ci-runner/preparer.sh verifier

# Remettre en service après un échec des contrôles, une fois la cause corrigée
wsl -d ci-runner -u root bash /opt/ci-runner/preparer.sh demarrer

# Tout retirer du PC (retirer aussi le runner dans les réglages GitHub du dépôt)
powershell -ExecutionPolicy Bypass -File runner\installer.ps1 -Desinstaller
```

Le runner se met à jour seul, Ubuntu aussi pour ses correctifs de sécurité. Un
nouveau module système exigé par Playwright s'ajoute dans `PAQUETS`
(`preparer.sh`), puis on relance `installer.ps1`.

## Choix écartés

- **Un runner commun aux trois dépôts** : possible seulement dans une organisation
  GitHub, pas sur un compte personnel.
- **Rester chez GitHub en filtrant les jobs inutiles** : réduit la consommation
  sans la supprimer.
- **Une machine neuve à chaque job** : plus sûr, mais demande de conserver sur le PC
  un jeton GitHub avec droits d'administration sur les dépôts.
