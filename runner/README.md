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
[recette](#recette-sur-le-pc) n'a pas été jouée, ne pas compter sur ce refus comme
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

Un contrôle ou un ménage qui ne peut pas être vérifié vaut refus du job. À
l'installation, un cloisonnement non attesté laisse les runners arrêtés.
| Saturer le PC | 8 fils de calcul et 12 Go de mémoire au plus, pour tous les runners réunis. |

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

## Recette sur le PC

À jouer après une installation ou une mise à jour : les essais en conteneur
(`essai_conteneur.sh`) ne couvrent ni WSL ni le vrai programme runner. Exemple avec
Korpus-PM, sur une branche jetable `essai-runner` :

```yaml
# .github/workflows/essai-runner.yml
name: essai-runner
on:
  push:
    branches: [essai-runner]
jobs:
  essai:
    runs-on: maison
    steps:
      - run: echo "job execute"
      - if: always()
        run: echo "etape always executee"
```

1. Pousser la branche : les deux étapes passent, et « Set up runner » affiche
   « Processus et fichiers temporaires purges. »
2. Provoquer un refus, en retirant la référence du dépôt :
   `wsl -d ci-runner -u root mv /opt/ci-runner/depots/korpus-pm /root/reference`
3. Relancer le job dans GitHub. Attendu : échec, et **aucune** des deux lignes dans
   le journal. Si l'une apparaît, arrêter le runner :
   `wsl -d ci-runner -u root systemctl stop ci-runner@korpus-pm`
4. Remettre la référence, puis supprimer la branche :
   `wsl -d ci-runner -u root mv /root/reference /opt/ci-runner/depots/korpus-pm`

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

# Mettre à jour après un changement de runner/ : relancer le script, Entrée à la
# demande de jeton. La distribution redémarre : un job en cours est perdu.
powershell -ExecutionPolicy Bypass -File runner\installer.ps1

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
