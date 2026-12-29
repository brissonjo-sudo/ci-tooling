# Outillage GitHub Actions partagé

Relecture automatique des pull requests, mutualisée pour tous les dépôts de
`brissonjo-sudo`.

À chaque ouverture ou mise à jour d'une PR, un commentaire unique est publié
puis mis à jour à chaque push. Il contient les contrôles objectifs configurés
pour le dépôt et une relecture du diff.

La relecture se fait à deux voix : **un modèle Gemini relit, un autre modèle
Gemini vérifie**. Chaque constat doit citer une ligne ajoutée par le diff,
et le vérificateur n'a qu'une question à trancher, celle de savoir si le diff
démontre ce constat. Ce qu'il rejette est replié dans un bloc dépliable plutôt
que publié comme un problème.

## Équiper un dépôt

Deux gestes, une seule fois par dépôt.

**1. Ajouter la clé.** Dans le dépôt à équiper, `Settings` → `Secrets and
variables` → `Actions` → `New repository secret`, secret `GEMINI_API_KEY`
(clé Google AI Studio, offre gratuite suffisante).

Mistral n'est plus utilisé par défaut. Un secret `MISTRAL_API_KEY` resté dans
un dépôt est ignoré, sauf si `providers` nomme `mistral` (voir [Mistral](#mistral)).

Un dépôt sans clé n'échoue pas : le job sort en succès sans rien
publier, et la relecture démarre d'elle-même le jour où une clé est ajoutée.
L'ordre des deux gestes est donc libre.

Le pied de chaque commentaire dit précisément ce qui s'est passé :

| Mention | Signification |
| --- | --- |
| `vérifié par ...` | Le second modèle a tranché chaque constat. |
| `aucun constat à vérifier` | La relecture n'a rien trouvé ; il n'y avait rien à soumettre au vérificateur. |
| `aucun second modèle disponible` | Le fournisseur n'a pas de second modèle à proposer ; les constats sont publiés sans vérification. |
| `vérification croisée indisponible` | Le vérificateur n'a pas répondu ; les constats sont publiés tels quels. |

**2. Créer `.github/workflows/auto-review.yml`** avec exactement ceci :

```yaml
name: Auto Review

on:
  pull_request:
    types: [opened, synchronize, reopened, ready_for_review]

jobs:
  review:
    uses: brissonjo-sudo/ci-tooling/.github/workflows/auto-review.yml@main
    permissions:
      contents: read
      pull-requests: write
    secrets: inherit
```

Le bloc `permissions` n'est pas facultatif : un workflow appelé ne peut que
réduire les droits de l'appelant, jamais les élargir. Sans lui, le run échoue
en `startup_failure` sans message.

C'est tout. Le script vit ici, une correction profite immédiatement à tous les
dépôts équipés.

## Régler le comportement pour un dépôt

Les deux fichiers sont facultatifs et se placent dans le dépôt équipé.

### `.github/auto-review.md`

Les règles propres au projet, en texte libre, ajoutées telles quelles au prompt
de relecture. C'est le fichier qui change le plus la qualité du résultat.

```markdown
- Les références juridiques ne doivent jamais être altérées ni inventées.
- Les liens internes Markdown et les ancres doivent rester cohérents.
```

### `.github/auto-review.json`

| Clé | Défaut | Rôle |
| --- | --- | --- |
| `protected_files` | `[]` | Motifs de chemins, relatifs à la racine du dépôt, dont toute modification bloque la fusion tant que l'auteur ne confirme pas par un commentaire (voir ci-dessous). |
| `immutable_files` | `[]` | Motifs de chemins qu'on ajoute mais qu'on ne modifie jamais. Un fichier **modifié** qui correspond bloque la fusion ; un fichier ajouté ne déclenche rien. |
| `forbid_patterns` | `[]` | Expressions régulières interdites dans les lignes ajoutées. Voir ci-dessous. |
| `forbid_em_dash` | `false` | Compte les tirets cadratins ajoutés hors blocs de code dans les `.md`. Contrôle purement déterministe : le modèle n'en est pas informé. |
| `max_diff_chars` | `80000` | Plafond du diff envoyé au modèle. Au-delà, seuls les fichiers entiers qui tiennent sont relus et le verdict signale une relecture partielle, voir [Grosses pull requests](#grosses-pull-requests). |
| `providers` | `["gemini"]` | Ordre des fournisseurs. Le premier qui répond relit. Avec un seul, un autre de ses modèles vérifie ; avec plusieurs, le suivant vérifie. |
| `model` | `""` | Modèle demandé en premier au relecteur. |
| `rules` | `""` | Règles en ligne, alternative à `auto-review.md`. |
| `rules_file` | `.github/auto-review.md` | Autre emplacement pour les règles. |

Un JSON invalide est signalé dans les logs et ignoré, la relecture continue
avec les valeurs par défaut.

#### Lever un contrôle bloquant

Un contrôle bloquant demande à l'auteur de confirmer que la modification est
intentionnelle. **Cette confirmation est lue.** Le script relève le dernier
commentaire de l'auteur de la pull request, hors commentaire de l'outil, et
lève le blocage si sa date est postérieure à celle du commit relu.

| État | Verdict |
| --- | --- |
| Aucun commentaire de l'auteur | `BLOQUE`, la confirmation est demandée. |
| Commentaire antérieur au dernier push | `BLOQUE`, la confirmation porte sur un état qui n'est plus celui de la PR et doit être renouvelée. |
| Commentaire postérieur au dernier push | Le blocage est levé, le commentaire publié dit par qui et quand. |

Le contenu du commentaire n'est pas analysé : exiger une formule imposerait de
la deviner. C'est la date qui fait foi, et tout nouveau push redemande une
confirmation, ce qui est le comportement voulu quand un fichier protégé change
encore.

Sans cette lecture, le blocage n'avait aucun moyen d'être levé : le verdict
restait `BLOQUE` jusqu'à la fusion, même après une réponse détaillée de
l'auteur. C'est arrivé en conditions réelles.

#### Motifs de chemins

`protected_files` et `immutable_files` suivent `fnmatch`, où l'étoile
**traverse les séparateurs** : `src/*` couvre donc aussi `src/a/b.php`. Un
chemin exact reste un motif valide. C'est volontairement plus permissif que
`.gitignore` : un seul motif suffit à couvrir une arborescence.

`immutable_files` répond à un incident réel : une migration déjà poussée est
suivie par son numéro, pas par son contenu. La modifier après coup passe
inaperçu jusqu'à ce qu'une autre branche fusionne la version d'origine, et
les deux bases divergent en silence.

#### `forbid_patterns`

Chaque entrée compte les occurrences d'une expression régulière Python dans
les **lignes ajoutées** du diff.

```json
"forbid_patterns": [
  {"pattern": "Doctrine\\\\ORM", "files": "app/src/*",
   "message": "ORM interdit, DBAL seulement", "blocking": true},
  {"pattern": "localStorage|sessionStorage", "files": "frontend/src/*",
   "message": "Stockage navigateur"}
]
```

| Clé | Défaut | Rôle |
| --- | --- | --- |
| `pattern` | obligatoire | Expression régulière. Une regex invalide est signalée dans les logs et ignorée, les autres contrôles continuent. |
| `files` | `*` | Motif de chemin limitant le contrôle. |
| `message` | le motif | Texte publié dans le commentaire. |
| `blocking` | `false` | Si vrai, une occurrence bloque la fusion. |

Contrairement au comptage des cadratins, un motif s'applique **aussi dans les
blocs de code** : ce qu'on cherche est du code source, pas de la prose. Les
motifs sans aucune occurrence sont résumés en une ligne, pour que le
commentaire reste lisible quand le dépôt en déclare beaucoup.

Comme les cadratins, rien de tout cela n'est transmis au modèle. Seule la
liste des fichiers protégés touchés lui est communiquée.

## Exécuter les jobs sur son propre PC

Les minutes GitHub Actions des dépôts privés sont décomptées d'un quota. La
variable de dépôt `CI_RUNNER` permet d'envoyer leurs tests sur un runner personnel.
La relecture, elle, reste toujours chez GitHub : elle détient une clé d'API et le
droit de commenter, qui ne doivent pas côtoyer le code des PR. Installation, sécurité
et retour en arrière : [runner/README.md](runner/README.md).

## Entrées du workflow réutilisable

Toutes facultatives, à passer sous `with:` dans le dépôt appelant.

| Entrée | Défaut | Rôle |
| --- | --- | --- |
| `model` | `""` | Prioritaire sur la clé `model` de la configuration. |
| `dry-run` | `false` | Analyse sans publier de commentaire. |
| `python-version` | `"3.12"` | Version de Python du job. |
| `tooling-ref` | `"main"` | Référence de ce dépôt : branche, étiquette ou SHA de commit. |

## Figer la version utilisée

Par défaut un dépôt appelle `@main` : toute correction apportée ici lui profite
immédiatement. C'est le comportement voulu dans la plupart des cas.

Pour figer, remplacez la référence par un SHA de commit, qui est l'épinglage le
plus strict :

```yaml
jobs:
  review:
    uses: brissonjo-sudo/ci-tooling/.github/workflows/auto-review.yml@main
    permissions:
      contents: read
      pull-requests: write
    secrets: inherit
    with:
      tooling-ref: 8f3c1d2e4b5a6978c0d1e2f3a4b5c6d7e8f90123
```

La référence du `uses:` sélectionne le workflow, celle de `tooling-ref`
sélectionne le script. Épingler les deux au même SHA fige l'ensemble.

## Choix du modèle

Le modèle demandé est toujours essayé en premier, puis les replis du
fournisseur, du plus capable au plus modeste. Un `403`, un `404` ou une
absence de réponse en 120 s passe au suivant sans attente, un `429` déclenche deux nouvelles tentatives en
respectant l'en-tête `Retry-After`. Si un fournisseur échoue entièrement, le
suivant prend la relecture.

L'ensemble des appels dispose de 11 minutes. Passé ce délai, le script publie ce
qu'il a : un verdict « INDISPONIBLE » s'il n'a pas de relecture, ou les constats
signalés comme non vérifiés. Il garde ainsi 3 minutes de marge avant la coupure du
job par GitHub, qui ne laisserait aucun commentaire. Ce délai couvre les attentes et
les nouvelles tentatives, pas une panne de GitHub ni de la machine. Une PR sans commentaire n'est donc pas une PR validée.

Relevé en conditions réelles sur les paliers gratuits :

| Fournisseur | Constat |
| --- | --- |
| Gemini | 250 000 tokens par minute, largement au-dessus d'un diff de PR |
| Mistral | 20 000 tokens par minute sur `medium` et `small`, d'où des `429` fréquents ; `mistral-large` répond `403`, absent de l'offre gratuite |

Les fournisseurs exposent la même interface `/chat/completions`, ce qui
permet de les traiter avec le même code.

### Gemini seul

Depuis le 1er décembre 2026, Gemini est le seul fournisseur appelé par défaut.
Le relecteur est le premier modèle de la liste qui répond, le vérificateur le
premier **autre** modèle de la liste (`gemini-3.5-flash-lite` quand
`gemini-3.8-flash` a relu). Deux modèles d'une même famille se trompent plus
souvent au même endroit que deux fournisseurs, d'où deux garde-fous qui
restent : le filtre déterministe sur les fichiers absents du diff, et
l'obligation de citer une ligne ajoutée. Le pied du commentaire nomme les deux
modèles, pour que la vérification ne soit jamais présentée comme plus
indépendante qu'elle ne l'est.

### Mistral

Mistral a retiré l'usage Vibe en outil tiers de l'allocation Vibe : à partir du
1er décembre 2026, il se décompte de l'allocation d'API gratuite mensuelle, et
l'offre gratuite n'en comprend plus. Sur un compte gratuit, la relecture par
Mistral ne tient donc plus, et le projet ne l'appelle plus par défaut.

Pour le réactiver sur un compte payant : ajouter le secret `MISTRAL_API_KEY` et
déclarer `"providers": ["gemini", "mistral"]` dans `.github/auto-review.json`.
Mistral vérifie alors, et directement avec `ministral-14b-latest` quand la
relecture est partielle : le message de vérification dépasse le plafond par
minute de `mistral-medium-latest`, qui ne répond que `429`
(collectivite-territoriale#17).

Les requêtes Gemini fixent `reasoning_effort` à `low`. Le plafond de 4000
jetons de sortie inclut le raisonnement, et `gemini-3.8-flash` raisonne par
défaut en `medium`. Sur un gros diff, il s'arrêtait avant d'écrire le JSON
(`finish_reason=length`) et le repli prenait la relecture ; le raisonnement
qui épuise le plafond en est la cause probable. Une réponse inexploitable
affiche désormais l'objet `usage` renvoyé par l'API, pour le vérifier.

## Grosses pull requests

Au-delà de 300 fichiers, ou pour un diff trop volumineux, GitHub refuse l'endpoint
diff (`406`, code `too_large`). La relecture bascule alors sur l'API « List pull
request files » (100 fichiers par page, 3000 au plus), qui rend un patch par
fichier. Les PR ordinaires passent toujours par l'endpoint diff, voir
[Diff tronqué](#diff-tronqué) pour celles qui dépassent `max_diff_chars`.

- **Contrôles objectifs** : ils portent sur tous les patchs disponibles.
- **Relecture par le modèle** : les patchs sont pris dans l'ordre jusqu'à
  `max_diff_chars` caractères, sans jamais couper un fichier. Un patch qui ne
  tient plus est omis et les suivants, plus petits, peuvent encore entrer : un
  gros fichier de preuves ne prive pas le code de relecture.
- **Patch absent** : GitHub n'en fournit pas pour un binaire, un renommage seul
  ou un fichier trop volumineux. Ces fichiers échappent au modèle et aux
  contrôles sur les lignes ajoutées ; les contrôles par chemin (fichiers
  protégés, immuables) les couvrent toujours.

Le commentaire publié ajoute alors une section « Fichiers non relus » : le
nombre de fichiers omis et de fichiers lus, puis les 30 premiers omis avec leur
motif.

Le verdict le dit aussi : `APPROUVE (relecture partielle : 19 fichier(s) sur 345
lus)`, de même pour `A CORRIGER` et `BLOQUE`. Sans cette mention, une PR dont le
modèle n'a lu qu'une fraction affichait un `APPROUVE` sans réserve. Une PR
lue en entier garde un verdict nu.

Le modèle le sait aussi : le relecteur reçoit la liste des fichiers absents de
son diff, avec leur motif et la consigne de ne formuler aucun constat à leur
sujet. Sans elle, il pouvait prendre un fichier qu'il n'a pas vu pour un
fichier sans problème. Le vérificateur reçoit la même liste, avec la consigne
de rejeter tout constat qui porte sur l'un de ces fichiers. Comme dans le
commentaire, la liste s'arrête aux 30 premiers fichiers : au-delà, elle donne
le nombre restant et précise que tout fichier qui n'apparaît pas dans le diff
en est absent.

### Diff tronqué

Une PR ordinaire dont le diff dépasse `max_diff_chars` n'est pas refusée par
GitHub. Son diff est alors découpé par fichier et mis en budget comme dans le
repli : les fichiers sont pris dans l'ordre jusqu'à `max_diff_chars`, aucun
n'est coupé, et un fichier qui ne tient plus laisse entrer les suivants, plus
petits. Les contrôles objectifs portent toujours sur tout le diff. Le
commentaire publié ajoute la même section « Fichiers non relus » et le verdict
porte la même mention de relecture partielle.

## Ce que la relecture ne fait pas

Le modèle se trompe. Il a déjà rendu deux fois un verdict « À CORRIGER » pour un
caractère absent d'un fichier entièrement ASCII, alors que le contrôle
déterministe affiché deux lignes plus haut dans le même commentaire annonçait
zéro occurrence. Lui interdire dans le prompt de contredire les contrôles n'a
rien changé.

Trois garde-fous en découlent, du plus fiable au moins fiable.

1. **Ce qu'un contrôle déterministe sait faire n'est pas demandé au modèle, ni
   même porté à sa connaissance.** Le comptage des cadratins n'apparaît que
   dans le commentaire publié.
2. **Un constat visant un fichier absent de la PR est écarté sans discussion.**
   Filtre déterministe, aucun modèle n'intervient.
3. **Un second modèle vérifie chaque constat restant.** Vérifier est plus
   simple que relire, et deux modèles ne se trompent pas toujours au même
   endroit. Avec deux fournisseurs, l'indépendance est meilleure.

Le verdict lui-même n'est plus demandé au modèle : il est calculé à partir des
constats qui survivent. Un modèle avait rendu « À CORRIGER » alors qu'il
n'énonçait qu'une question.

Ces garde-fous fonctionnent. Sur la première pull request relue par le duo
Gemini et Mistral, Gemini a signalé une incohérence dans un fichier que la PR ne modifiait pas ;
Mistral l'a rejetée en constatant que la preuve citée était introuvable dans les
lignes ajoutées. Le commentaire publié annonçait « Aucun problème », le constat
écarté restant consultable dans le bloc dépliable.

Cela reste une aide à la relecture, pas une validation. Les contrôles objectifs,
eux, sont déterministes et fiables.

## Développement

```bash
python3 scripts/test_auto_review.py
```

Les tests simulent tous les appels réseau : aucune clé ni accès Internet n'est
nécessaire. Ils couvrent les contrôles objectifs, la lecture du JSON, le tri des
constats, le calcul du verdict, la configuration, le choix des fournisseurs, la
lecture de la confirmation de l'auteur, le repli des grosses PR, et neuf
parcours complets : relecture puis vérification, grosse PR refusée en `406`,
vérificateur permissif, fournisseur unique, bascule d'un
fournisseur à l'autre sur `429`, réponse illisible, mode `DRY_RUN`, absence
totale de clé, et contrôle bloquant dans ses trois états. Deux parcours lents
vérifient que le commentaire part avant la coupure du job.
