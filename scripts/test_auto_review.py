#!/usr/bin/env python3
"""Tests de scripts/auto_review.py, sans acces reseau.

Usage : python3 scripts/test_auto_review.py
Sortie : une ligne par groupe, code de retour 0 si tout passe.
"""

from __future__ import annotations

import contextlib
import io
import json
import os
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import auto_review as a  # noqa: E402

FENCE = "`" * 3

DIFF = f"""diff --git a/docs/note.md b/docs/note.md
--- a/docs/note.md
+++ b/docs/note.md
@@ -1,3 +1,6 @@
+Ligne avec un tiret long {a.DASH} ici
+{FENCE}
+code {a.DASH} ignore
+{FENCE}
+Encore {a.DASH} deux {a.DASH} la
-ancienne {a.DASH} ligne supprimee
diff --git a/src/x.py b/src/x.py
--- a/src/x.py
+++ b/src/x.py
@@ -1 +1 @@
+py {a.DASH} pas markdown
"""

FILES = ["docs/note.md", "src/x.py"]
STATUSES = {"docs/note.md": "modified", "src/x.py": "added"}


def check(label: str, condition: bool, detail: object = "") -> None:
    if not condition:
        raise AssertionError(f"{label} : {detail}")


# --- Controles objectifs -----------------------------------------------------

def test_dashes() -> None:
    check("comptage", a.count_added_dashes(DIFF) == {"docs/note.md": 3},
          a.count_added_dashes(DIFF))

    d = f"+++ b/x.md\n@@ -1,3 +1,4 @@\n {FENCE}\n+code {a.DASH} ici\n {FENCE}\n+prose {a.DASH} la\n"
    check("bloc en contexte", a.count_added_dashes(d) == {"x.md": 1},
          a.count_added_dashes(d))

    d = f"+++ b/y.md\n@@ -1,2 +1,2 @@\n-{FENCE}\n+prose {a.DASH} un\n-{FENCE}\n+prose {a.DASH} deux\n"
    check("ligne supprimee", a.count_added_dashes(d) == {"y.md": 2},
          a.count_added_dashes(d))

    check("diff vide", a.count_added_dashes("") == {})
    print("controles objectifs OK")


def build_cfg(root: Path, data: dict) -> a.Config:
    (root / ".github").mkdir(exist_ok=True)
    (root / a.CONFIG_JSON).write_text(json.dumps(data), encoding="utf-8")
    with contextlib.redirect_stdout(io.StringIO()), \
            contextlib.redirect_stderr(io.StringIO()):
        return a.Config(root)


def test_globs_and_patterns() -> None:
    check("etoile traversante",
          a.path_matches("app/src/a/b.php", ["app/src/*"]))
    check("chemin exact", a.path_matches("a/b.csv", ["a/b.csv"]))
    check("hors motif", not a.path_matches("app/tests/x.php", ["app/src/*"]))

    statuses = {"m/0039.sql": "modified", "m/0040.sql": "added",
                "m/0041.sql": "removed"}
    check("modifie seul retenu",
          a.immutable_touched(statuses, ["m/*.sql"]) == ["m/0039.sql"],
          a.immutable_touched(statuses, ["m/*.sql"]))
    check("hors motif ignore", a.immutable_touched(statuses, ["autre/*"]) == [])

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)

        # Un motif cible un sous-ensemble de fichiers, l'autre tout le diff.
        cfg = build_cfg(root, {"forbid_patterns": [
            {"pattern": r"\bpy\b", "files": "src/*", "message": "Motif python",
             "blocking": True},
            {"pattern": "introuvable", "message": "Motif absent"},
        ]})
        check("deux motifs compiles", len(cfg.forbid_patterns) == 2,
              cfg.forbid_patterns)
        checks, blocking, for_model = a.build_checks(cfg, DIFF, STATUSES)
        check("occurrence signalee", "Motif python : **1**" in checks, checks)
        check("fichier cite", "src/x.py (1)" in checks, checks)
        check("motif propre resume",
              "Motifs interdits sans occurrence : **1** sur **2**" in checks,
              checks)
        check("motif bloquant", blocking is True)
        check("motifs caches au modele", "Motif python" not in for_model,
              for_model)

        # Sans cle files, le motif couvre tout le diff.
        cfg = build_cfg(root, {"forbid_patterns": [
            {"pattern": "markdown|Ligne", "message": "Mot temoin"}]})
        checks, blocking, _ = a.build_checks(cfg, DIFF, STATUSES)
        check("sans files, les deux fichiers",
              "docs/note.md (1)" in checks and "src/x.py (1)" in checks, checks)
        check("non bloquant par defaut", blocking is False)

        # Contrairement aux cadratins, un motif s'applique aussi dans les blocs
        # de code : c'est du code source qu'on cherche, pas de la prose.
        cfg = build_cfg(root, {"forbid_patterns": [
            {"pattern": "ignore", "message": "Dans un bloc"}]})
        checks, _, _ = a.build_checks(cfg, DIFF, STATUSES)
        check("bloc de code inclus", "Dans un bloc : **1**" in checks, checks)

        # Une regex invalide est ignoree, les autres controles continuent.
        cfg = build_cfg(root, {"forbid_patterns": [
            {"pattern": "(non ferme", "message": "Cassee"},
            {"pattern": "Ligne", "message": "Valide"},
        ], "forbid_em_dash": True})
        check("motif invalide ecarte", len(cfg.forbid_patterns) == 1,
              cfg.forbid_patterns)
        checks, _, _ = a.build_checks(cfg, DIFF, STATUSES)
        check("cadratins toujours comptes", "**3**" in checks, checks)

        # protected_files accepte un glob, immutable_files distingue le statut.
        cfg = build_cfg(root, {"protected_files": ["docs/*"],
                               "immutable_files": ["src/*"]})
        checks, blocking, for_model = a.build_checks(cfg, DIFF, STATUSES)
        check("glob protege", "`docs/note.md`" in checks, checks)
        check("ajout non immuable", "aucun modifie" in checks, checks)
        check("protege transmis au modele", "docs/note.md" in for_model,
              for_model)
        check("protege bloquant", blocking is True)

        cfg = build_cfg(root, {"immutable_files": ["docs/*"]})
        checks, blocking, _ = a.build_checks(cfg, DIFF, STATUSES)
        check("modification immuable signalee",
              "Fichiers immuables modifies" in checks, checks)
        check("immuable bloquant", blocking is True)
    print("globs, motifs et fichiers immuables OK")


def comment(login: str, when: str, body: str = "Je confirme.") -> dict:
    return {"user": {"login": login}, "created_at": when, "body": body,
            "html_url": "https://github.com/o/r/pull/42#issuecomment-1"}


def test_confirmation() -> None:
    head = "2026-09-05T04:00:00Z"
    auteur = "brissonjo-sudo"

    check("aucun commentaire", a.find_confirmation([], auteur, head) is None)

    autres = [comment("quelqu-un-dautre", "2026-09-05T05:00:00Z"),
              comment(auteur, "2026-09-05T05:00:00Z", a.MARKER + " outil")]
    check("auteur seul, hors commentaire de l'outil",
          a.find_confirmation(autres, auteur, head) is None)

    apres = a.find_confirmation(
        [comment(auteur, "2026-09-05T05:30:00Z")], auteur, head)
    check("posterieur au push", apres and apres["valide"], apres)
    check("phrase de levee",
          "leve" in a.confirmation_line(apres), a.confirmation_line(apres))

    avant = a.find_confirmation(
        [comment(auteur, "2026-09-05T03:00:00Z")], auteur, head)
    check("anterieur au push", avant and not avant["valide"], avant)
    check("phrase de renouvellement",
          "renouvelee" in a.confirmation_line(avant), a.confirmation_line(avant))
    check("phrase d'attente",
          "attend" in a.confirmation_line(None), a.confirmation_line(None))

    # Le plus recent tranche, meme si un plus ancien le precede.
    deux = a.find_confirmation([comment(auteur, "2026-09-05T03:00:00Z"),
                                comment(auteur, "2026-09-05T05:00:00Z")],
                               auteur, head)
    check("le dernier commentaire tranche", deux and deux["valide"], deux)

    # Une date illisible ne doit pas faire tomber la relecture.
    check("date illisible ignoree",
          a.find_confirmation([comment(auteur, "hier")], auteur, head) is None)
    sans_head = a.find_confirmation(
        [comment(auteur, "2026-09-05T03:00:00Z")], auteur, "")
    check("sans date de commit, on fait confiance",
          sans_head and sans_head["valide"], sans_head)

    # Le verdict suit : bloquant leve ou non.
    pr = {"head": {"sha": "abcdef1"}, "additions": 1, "deletions": 0}
    def verdict(conf):
        return a.build_comment(pr, ["a.md"], "- checks", True,
                               {"resume": "R.", "points_forts": [],
                                "constats": [], "question": ""},
                               [], [], 0, "gemini/x", "", None, "rien", conf)
    check("bloque sans confirmation", "**BLOQUE**" in verdict(None),
          verdict(None))
    check("approuve avec confirmation", "**BLOQUE**" not in verdict(apres),
          verdict(apres))
    check("bloque si confirmation perimee", "**BLOQUE**" in verdict(avant),
          verdict(avant))
    print("confirmation de l'auteur OK")


# --- Lecture du JSON ---------------------------------------------------------

def test_extract_json() -> None:
    check("objet nu", a.extract_json('{"a": 1}') == {"a": 1})
    check("bloc de code",
          a.extract_json('```json\n{"a": 1}\n```') == {"a": 1})
    check("texte autour",
          a.extract_json('Voici :\n{"a": 1}\nvoila') == {"a": 1})
    check("tableau refuse", a.extract_json("[1, 2]") is None)
    check("vide refuse", a.extract_json("") is None)
    check("illisible refuse", a.extract_json("pas du json") is None)
    print("lecture du JSON OK")


# --- Constats ----------------------------------------------------------------

def test_findings() -> None:
    raw = [
        {"fichier": "docs/note.md", "ligne": 3, "gravite": "grave",
         "probleme": "fuite de secret", "preuve": "+token = 'abc'"},
        {"fichier": "./src/x.py", "gravite": "n'importe quoi",
         "probleme": "gravite inconnue"},
        {"fichier": "fichier/absent.py", "probleme": "hors PR"},
        {"fichier": "docs/note.md", "probleme": ""},
        "pas un objet",
    ]
    with contextlib.redirect_stdout(io.StringIO()):
        kept, dropped = a.clean_findings(raw, FILES)
    check("deux retenus", len(kept) == 2, kept)
    check("trois ecartes", dropped == 3, dropped)
    check("chemin normalise", kept[1]["fichier"] == "src/x.py", kept[1])
    check("gravite corrigee", kept[1]["gravite"] == "moyen", kept[1])
    check("ligne absente", kept[1]["ligne"] is None, kept[1])
    check("constats non liste", a.clean_findings(None, FILES) == ([], 0))

    # Un chemin qui commence par un point reste tel quel.
    dot_files = [".github/x.yml", "src/x.py"]
    raw = [{"fichier": ".github/x.yml", "probleme": "dotfile"},
           {"fichier": "./src/x.py", "probleme": "prefixe"},
           {"fichier": "github/x.yml", "probleme": "hors PR"}]
    with contextlib.redirect_stdout(io.StringIO()):
        kept, dropped = a.clean_findings(raw, dot_files)
    check("dotfile conserve",
          [f["fichier"] for f in kept] == [".github/x.yml", "src/x.py"], kept)
    check("hors PR toujours ecarte", dropped == 1, dropped)

    # Le verdict decoule des constats, il n'est pas demande au modele.
    check("approuve", a.compute_verdict([], False) == "APPROUVE")
    check("a corriger",
          a.compute_verdict([{"gravite": "moyen"}], False) == "A CORRIGER")
    check("bloque par gravite",
          a.compute_verdict([{"gravite": "grave"}], False) == "BLOQUE")
    check("bloque par fichier protege",
          a.compute_verdict([], True) == "BLOQUE")
    print("constats et verdict OK")


def test_verdicts() -> None:
    findings = [{"fichier": "a", "probleme": "un"},
                {"fichier": "b", "probleme": "deux"},
                {"fichier": "c", "probleme": "trois"}]
    payload = {"verdicts": [
        {"index": 1, "confirme": True, "raison": "vu"},
        {"index": 2, "confirme": False, "raison": "preuve absente"},
    ]}
    confirmed, rejected = a.apply_verdicts(findings, payload)
    # Le troisieme n'a pas de verdict : il est conserve par prudence.
    check("deux confirmes", [f["probleme"] for f in confirmed] == ["un", "trois"],
          confirmed)
    check("un rejete", [f["probleme"] for f in rejected] == ["deux"], rejected)
    check("raison conservee", rejected[0]["raison"] == "preuve absente", rejected)

    confirmed, rejected = a.apply_verdicts(findings, {})
    check("sans verdicts, tout conserve", len(confirmed) == 3 and not rejected)
    print("verification des constats OK")


# --- Configuration -----------------------------------------------------------

def test_config() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        cfg = a.Config(root)
        check("ordre par defaut",
              cfg.provider_order == a.DEFAULT_PROVIDER_ORDER, cfg.provider_order)
        check("gemini seul par defaut", cfg.provider_order == ["gemini"],
              cfg.provider_order)
        check("aucun modele impose", cfg.model == "")
        checks, blocking, for_model = a.build_checks(cfg, DIFF, STATUSES)
        check("aucun controle", "Aucun controle objectif" in checks, checks)
        check("rien pour le modele", for_model == "- Aucun.", for_model)
        check("non bloquant", blocking is False)

        (root / ".github").mkdir()
        (root / a.CONFIG_JSON).write_text(json.dumps({
            "protected_files": ["data/ref.csv"],
            "forbid_em_dash": True,
            "max_diff_chars": 5000,
            "providers": ["mistral", "inconnu"],
            "model": "gemini-3.8-flash",
        }), encoding="utf-8")
        (root / a.CONFIG_RULES).write_text("Ne jamais toucher aux ancres.",
                                           encoding="utf-8")
        with contextlib.redirect_stdout(io.StringIO()):
            cfg = a.Config(root)
        check("fournisseur inconnu ecarte", cfg.provider_order == ["mistral"],
              cfg.provider_order)
        check("modele lu", cfg.model == "gemini-3.8-flash", cfg.model)
        check("taille lue", cfg.max_diff_chars == 5000, cfg.max_diff_chars)
        prompt = cfg.review_prompt()
        # La regle des cadratins n'est volontairement pas transmise au modele.
        check("cadratin absent du prompt", "cadratin" not in prompt.lower(), prompt)
        check("regles dans le prompt", "ancres" in prompt)

        checks, blocking, for_model = a.build_checks(
            cfg, DIFF, dict(STATUSES, **{"data/ref.csv": "modified"}))
        check("cadratins comptes", "**3**" in checks, checks)
        check("protege signale", "data/ref.csv" in checks, checks)
        check("bloquant", blocking is True)
        check("cadratins caches au modele", "adratin" not in for_model, for_model)

        (root / a.CONFIG_JSON).write_text("{ pas du json", encoding="utf-8")
        with contextlib.redirect_stdout(io.StringIO()), \
                contextlib.redirect_stderr(io.StringIO()):
            cfg = a.Config(root)
        check("json invalide tolere",
              cfg.provider_order == a.DEFAULT_PROVIDER_ORDER, cfg.provider_order)
        check("regles quand meme lues", "ancres" in cfg.rules)
    print("configuration OK")


# --- Fournisseurs ------------------------------------------------------------

def test_providers() -> None:
    os.environ.pop("GEMINI_API_KEY", None)
    os.environ["MISTRAL_API_KEY"] = "k-mistral"
    found = a.build_providers(["gemini", "mistral"])
    check("un seul fournisseur", [p.name for p in found] == ["mistral"], found)

    os.environ["GEMINI_API_KEY"] = "k-gemini"
    found = a.build_providers(["gemini", "mistral"])
    check("ordre respecte", [p.name for p in found] == ["gemini", "mistral"])
    check("url gemini",
          found[0].base.endswith("/v1beta/openai"), found[0].base)

    p = a.Provider("gemini", "k")
    p.available_models = lambda: ["gemini-2.5-flash", "models/autre"]
    with contextlib.redirect_stdout(io.StringIO()):
        cands = p.candidates("gemini-3.8-flash")
    check("demande en tete", cands[0] == "gemini-3.8-flash", cands)
    check("replis filtres", cands[1:] == ["gemini-2.5-flash"], cands)

    p.available_models = lambda: []
    with contextlib.redirect_stdout(io.StringIO()):
        cands = p.candidates()
    check("sans liste, tous les replis", cands == p.models, cands)

    # Raisonnement reduit pour Gemini seul, budget epuise rendu lisible.
    sent: list = []
    original_http = a.http

    def length(method, url, headers, data=None, timeout=0):
        sent.append(data)
        return 200, json.dumps({"choices": [{"finish_reason": "length",
                                             "message": {}}],
                                "usage": {"completion_tokens": 4000}}), {}
    a.http = length
    try:
        with contextlib.redirect_stderr(io.StringIO()):
            _, err = a.Provider("gemini", "k").ask_json("m", "s", "u")
            a.Provider("mistral", "k").ask_json("m", "s", "u")
    finally:
        a.http = original_http
    check("raisonnement bas pour gemini",
          sent[0].get("reasoning_effort") == "low", sent[0])
    check("rien de plus pour mistral", "reasoning_effort" not in sent[1], sent[1])
    check("usage dans l'erreur", '"completion_tokens": 4000' in err, err)
    print("fournisseurs OK")


# --- Parcours complet, reseau simule -----------------------------------------

REVIEW_OK = {
    "resume": "PR propre.",
    "points_forts": ["tests", "documentation"],
    "constats": [
        {"fichier": "src/x.py", "ligne": 1, "gravite": "moyen",
         "probleme": "constat reel", "preuve": "+py"},
        {"fichier": "src/x.py", "gravite": "mineur",
         "probleme": "constat invente", "preuve": "+rien"},
        {"fichier": "hors/pr.py", "probleme": "fichier absent"},
    ],
    "question": "Pourquoi ce choix ?",
}
VERIFY_OK = {"verdicts": [
    {"index": 1, "confirme": True, "raison": "ligne presente"},
    {"index": 2, "confirme": False, "raison": "preuve introuvable"},
]}


HEAD_DATE = "2026-09-05T04:00:00Z"


# Les memes fichiers vus par l'API des fichiers, plus un binaire sans patch.
FILE_ENTRIES = [
    {"filename": "docs/note.md", "status": "modified",
     "patch": DIFF.split("+++ b/docs/note.md\n")[1].split("diff --git")[0].rstrip("\n")},
    {"filename": "src/x.py", "status": "added",
     "patch": DIFF.split("+++ b/src/x.py\n")[1].rstrip("\n")},
    {"filename": "preuves/scan.pdf", "status": "added"},
]
TOO_LARGE = json.dumps({"message": "Sorry, the diff exceeded the maximum number "
                                   "of files (300).",
                        "errors": [{"resource": "PullRequest", "field": "diff",
                                    "code": "too_large"}]})


def test_files_fallback() -> None:
    big = "@@ -0,0 +1 @@\n+" + "x" * 5000
    entries = FILE_ENTRIES[:2] + [
        {"filename": "preuves/gros.json", "status": "added", "patch": big},
        {"filename": "src/petit.py", "status": "added", "patch": "@@ -0,0 +1 @@\n+ok"},
        FILE_ENTRIES[2],
    ]
    full, reviewed, omitted = a.diff_from_files(entries, 1000)
    check("controles sur tous les patchs",
          a.count_added_dashes(full) == {"docs/note.md": 3}, full)
    check("gros fichier dans le diff complet", "preuves/gros.json" in full)
    check("gros fichier hors relecture", "preuves/gros.json" not in reviewed)
    check("petit fichier suivant relu", "+ok" in reviewed, reviewed)
    check("budget respecte", len(reviewed) <= 1000, len(reviewed))
    check("omis et motifs", [n for n, _ in omitted]
          == ["preuves/gros.json", "preuves/scan.pdf"], omitted)
    check("motif patch absent", "patch absent" in omitted[1][1], omitted)

    many = [(f"f{i}.bin", "patch absent") for i in range(a.OMITTED_SHOWN + 5)]
    body = a.build_comment({}, ["x"], "- rien", False, None, [], [], 0, "", "",
                           "erreur", omitted=many)
    check("section annoncee", "### Fichiers non relus" in body, body)
    check("liste plafonnee", f"f{a.OMITTED_SHOWN}.bin" not in body
          and "et 5 autre(s)" in body, body)
    check("rien sans omission", "Fichiers non relus" not in a.build_comment(
        {}, ["x"], "- rien", False, None, [], [], 0, "", "", "erreur"))
    print("repli sur l'API des fichiers OK")


def test_truncation() -> None:
    blocks = a.split_diff(DIFF)
    check("decoupe par fichier", [n for n, _ in blocks] == FILES, blocks)
    check("decoupe exacte", "".join(b for _, b in blocks) == DIFF)
    check("diff vide sans omission", a.fit_budget(a.split_diff(""), 1000)
          == ("", []))
    check("diff entier lu", a.fit_budget(blocks, len(DIFF)) == (DIFF, []))

    second = DIFF.index("diff --git a/src/x.py")
    reviewed, omitted = a.fit_budget(blocks, second + 10)
    check("aucun fichier coupe", reviewed == DIFF[:second], reviewed)
    check("fichier hors budget omis", [n for n, _ in omitted] == ["src/x.py"]
          and "hors budget" in omitted[0][1], omitted)

    gros = "diff --git a/preuves/gros.json b/preuves/gros.json\n+" + "x" * 500 + "\n"
    reviewed, omitted = a.fit_budget(a.split_diff(gros + DIFF), len(DIFF) + 5)
    check("gros fichier en tete omis, suivants relus",
          reviewed == DIFF and [n for n, _ in omitted] == ["preuves/gros.json"],
          omitted)

    _, omitted = a.fit_budget(blocks, second + 10)
    body = a.build_comment({}, FILES, "- rien", False, {}, [], [], 0, "r", "",
                           None, omitted=omitted)
    check("verdict partiel sur diff tronque",
          "**APPROUVE (relecture partielle : 1 fichier(s) sur 2 lus)**" in body,
          body)
    check("cause annoncee", "depasse `max_diff_chars`" in body
          and "GitHub refuse" not in body, body)

    with tempfile.TemporaryDirectory() as tmp:
        msg = a.build_user_message(a.Config(Path(tmp)), {}, FILES, DIFF, "-")
    check("aucune absence sans omission", "absent" not in msg, msg)

    many = [(f"f{i}.bin", "patch absent") for i in range(a.OMITTED_SHOWN + 5)]
    block = a.absent_block(many, "consigne")
    check("liste des absents plafonnee", f"- f{a.OMITTED_SHOWN - 1}.bin" in block
          and f"f{a.OMITTED_SHOWN}.bin" not in block
          and f"({a.OMITTED_SHOWN + 5}), consigne" in block
          and "- et 5 autre(s) : tout fichier qui n'apparait pas" in block, block)
    print("troncature d'une PR ordinaire OK")


def make_transport(calls: list, gemini, mistral, confirme_le: str = "",
                   too_large: bool = False, diff: str = DIFF,
                   statuses: dict = STATUSES):
    def transport(method, url, headers, data=None, timeout=60):
        model = (data or {}).get("model", "")
        calls.append((method, url, model))
        if url.endswith("/models"):
            if "googleapis" in url:
                return 200, json.dumps({"data": [{"id": "gemini-3.8-flash"}]}), {}
            return 200, json.dumps({"data": [{"id": "mistral-medium-latest"}]}), {}
        if "chat/completions" in url:
            check("format json demande",
                  data.get("response_format") == {"type": "json_object"}, data)
            sent = "\n".join(m["content"] for m in data["messages"])
            check("comptage des cadratins non transmis",
                  "Cadratins ajoutes" not in sent, sent[:200])
            handler = gemini if "googleapis" in url else mistral
            return handler(data, sent)
        if url.endswith("/pulls/42") and headers["Accept"].endswith("diff"):
            return (406, TOO_LARGE, {}) if too_large else (200, diff, {})
        if url.endswith("/pulls/42"):
            return 200, json.dumps({"title": "Test", "body": None, "additions": 5,
                                    "deletions": 1, "user": {"login": "auteur"},
                                    "head": {"sha": "abcdef1234"}}), {}
        if "/pulls/42/files" in url:
            return 200, json.dumps(FILE_ENTRIES if too_large else
                                   [{"filename": f, "status": s}
                                    for f, s in statuses.items()]), {}
        if url.endswith("/commits/abcdef1234"):
            return 200, json.dumps(
                {"commit": {"committer": {"date": HEAD_DATE}}}), {}
        if url.endswith("/issues/42/comments?per_page=100"):
            fil = [{"id": 2, "body": a.MARKER + " ancien"}]
            if confirme_le:
                fil.append({"id": 3, "user": {"login": "auteur"},
                            "created_at": confirme_le, "body": "Je confirme."})
            return 200, json.dumps(fil), {}
        if url.endswith("/issues/comments/2") and method == "PATCH":
            check("marqueur conserve", a.MARKER in data["body"])
            return 200, "{}", {}
        raise AssertionError(f"appel inattendu : {method} {url}")
    return transport


def run_main(tmp: str) -> tuple[int, str]:
    os.environ.update(GITHUB_TOKEN="t", GITHUB_REPOSITORY="o/r", PR_NUMBER="42",
                      CONFIG_DIR=tmp, REVIEW_MODEL="", MISTRAL_MODEL="")
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(io.StringIO()):
        rc = a.main()
    return rc, buf.getvalue()


def json_reply(payload):
    return lambda data, sent: (200, json.dumps({"choices": [{"message": {
        "content": json.dumps(payload)}}]}), {})


def test_end_to_end() -> None:
    original_http, original_sleep = a.http, a.time.sleep
    slept: list = []
    a.time.sleep = slept.append
    os.environ["GEMINI_API_KEY"] = "k-gemini"
    os.environ["MISTRAL_API_KEY"] = "k-mistral"
    try:
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / ".github").mkdir()
            (Path(tmp) / a.CONFIG_JSON).write_text(
                json.dumps({"forbid_em_dash": True, "providers": ["gemini", "mistral"]}), encoding="utf-8")

            # 1. Gemini relit, Mistral verifie et rejette un constat invente.
            calls: list = []
            verify_sent: list = []

            def verify_recorded(data, sent):
                verify_sent.append(sent)
                return json_reply(VERIFY_OK)(data, sent)

            a.http = make_transport(calls, json_reply(REVIEW_OK),
                                    verify_recorded)
            os.environ.pop("DRY_RUN", None)
            rc, out = run_main(tmp)
            check("code retour", rc == 0, rc)
            check("relecteur gemini", "gemini/gemini-3.8-flash" in out, out[:400])
            check("verificateur mistral", "mistral/mistral-medium" in out, out[:400])
            check("constat reel publie", "constat reel" in out)
            check("constat invente ecarte",
                  "constat invente" in out and "preuve introuvable" in out)
            check("verdict calcule", "**A CORRIGER**" in out, out[:600])
            check("trois ecartes annonces",
                  "Constats ecartes avant publication : 2" in out, out)
            check("commentaire mis a jour",
                  any(m == "PATCH" for m, _, _ in calls))
            check("PR normale sans section d'omission",
                  "Fichiers non relus" not in out)
            check("PR normale sans verdict partiel",
                  "relecture partielle" not in out, out[:900])
            check("verificateur sans liste d'absents", len(verify_sent) == 1
                  and "Fichiers absents" not in verify_sent[0], verify_sent)
            print("relecture puis verification OK")

            # 1 bis. Diff refuse en 406 too_large : repli sur l'API des
            #        fichiers, memes controles, omission annoncee.
            a.http = make_transport([], json_reply(REVIEW_OK),
                                    json_reply(VERIFY_OK), too_large=True)
            rc, out = run_main(tmp)
            check("code retour sur grosse PR", rc == 0, rc)
            check("controles sur les patchs",
                  "Cadratins ajoutes hors code : **3**" in out, out[:900])
            check("relecture menee", "constat reel" in out, out[:900])
            check("binaire annonce", "`preuves/scan.pdf` : patch absent" in out,
                  out[:1500])
            check("verdict partiel annonce",
                  "**A CORRIGER (relecture partielle : 2 fichier(s) sur 3 lus)**"
                  in out, out[:1500])
            check("fichiers lus comptes", "qui en a lu 2" in out, out[:1500])
            check("verification directe par ministral-14b",
                  "verifie par `mistral/ministral-14b-latest`" in out, out[-600:])
            print("grosse PR en 406 OK")

            # 1 ter. PR ordinaire au-dela de max_diff_chars : le gros fichier
            #        en tete est omis sans etre coupe, les suivants sont relus,
            #        les controles portent sur tout le diff.
            (Path(tmp) / a.CONFIG_JSON).write_text(json.dumps(
                {"forbid_em_dash": True, "max_diff_chars": 1000, "providers": ["gemini", "mistral"]}),
                encoding="utf-8")
            gros = ("diff --git a/preuves/gros.md b/preuves/gros.md\n"
                    "--- a/preuves/gros.md\n+++ b/preuves/gros.md\n"
                    f"@@ -0,0 +1,2 @@\n+cadratin {a.DASH} hors relecture\n+"
                    + "x" * 2000 + "\n")
            sent_to_model: list = []

            def recorded(payload):
                def handler(data, sent):
                    sent_to_model.append(sent)
                    return json_reply(payload)(data, sent)
                return handler

            a.http = make_transport([], recorded(REVIEW_OK), recorded(VERIFY_OK),
                                    diff=gros + DIFF,
                                    statuses={"preuves/gros.md": "added",
                                              **STATUSES})
            rc, out = run_main(tmp)
            (Path(tmp) / a.CONFIG_JSON).write_text(
                json.dumps({"forbid_em_dash": True, "providers": ["gemini", "mistral"]}), encoding="utf-8")
            check("code retour sur diff tronque", rc == 0, rc)
            check("controles sur tout le diff",
                  "Cadratins ajoutes hors code : **4**" in out, out[:900])
            check("gros fichier jamais envoye", len(sent_to_model) == 2
                  and not any("hors relecture" in m or "xxxx" in m
                              for m in sent_to_model), sent_to_model)
            check("fichiers suivants envoyes entiers",
                  all(DIFF in m for m in sent_to_model), sent_to_model)
            check("absence signalee au relecteur",
                  "Fichiers absents du diff ci-dessous (1), ne formule aucun "
                  "constat a leur sujet :\n- preuves/gros.md : hors budget"
                  in sent_to_model[0] and "- src/x.py :" not in sent_to_model[0],
                  sent_to_model[0][-2600:-2000])
            check("absence signalee au verificateur",
                  "tout constat a leur sujet est a rejeter :\n"
                  "- preuves/gros.md : hors budget" in sent_to_model[1]
                  and "- src/x.py :" not in sent_to_model[1],
                  sent_to_model[1][-2600:-2000])
            check("relecture menee sur diff tronque", "constat reel" in out)
            check("gros fichier annonce",
                  "`preuves/gros.md` : hors budget de relecture" in out,
                  out[:1500])
            check("cause du diff tronque", "depasse `max_diff_chars`" in out
                  and "GitHub refuse" not in out, out[:1500])
            check("verdict partiel sur diff tronque",
                  "**A CORRIGER (relecture partielle : 2 fichier(s) sur 3 lus)**"
                  in out, out[:1500])
            print("PR ordinaire tronquee OK")

            # 2. Le verificateur confirme tout : le verdict suit les constats.
            a.http = make_transport([], json_reply(REVIEW_OK), json_reply(
                {"verdicts": [{"index": 1, "confirme": True},
                              {"index": 2, "confirme": True}]}))
            rc, out = run_main(tmp)
            check("deux constats publies",
                  "constat reel" in out and "constat invente" in out)
            print("verificateur permissif OK")

            # 3. Gemini seul (defaut) : un autre modele Gemini verifie.
            solo_cfg = json.dumps({"forbid_em_dash": True})
            (Path(tmp) / a.CONFIG_JSON).write_text(solo_cfg, encoding="utf-8")
            os.environ.pop("MISTRAL_API_KEY")
            solo_calls: list = []

            def gemini_solo(data, sent):
                if "Constats a verifier" in sent:
                    return json_reply(VERIFY_OK)(data, sent)
                return json_reply(REVIEW_OK)(data, sent)

            a.http = make_transport(solo_calls, gemini_solo, None)
            rc, out = run_main(tmp)
            check("code retour", rc == 0, rc)
            check("relecteur gemini seul", "Relu par `gemini/gemini-3.8-flash`" in out,
                  out[-500:])
            check("autre modele gemini verifie",
                  "verifie par `gemini/gemini-3.5-flash-lite`" in out, out[-500:])
            check("constat invente ecarte en solo", "preuve introuvable" in out,
                  out[-900:])
            check("aucun appel mistral", not any(
                "mistral" in u for _, u, _ in solo_calls), solo_calls)
            print("gemini seul OK")

            # 3 solo. Une cle Mistral oubliee dans les secrets n'est jamais appelee.
            os.environ["MISTRAL_API_KEY"] = "k-mistral"
            solo_calls = []
            a.http = make_transport(solo_calls, gemini_solo, None)
            rc, out = run_main(tmp)
            check("cle mistral ignoree par defaut", rc == 0 and not any(
                "mistral" in u for _, u, _ in solo_calls), solo_calls)
            print("cle mistral ignoree OK")
            (Path(tmp) / a.CONFIG_JSON).write_text(
                json.dumps({"forbid_em_dash": True,
                            "providers": ["gemini", "mistral"]}),
                encoding="utf-8")

            # 3 bis. Deux fournisseurs mais aucun constat : le pied de page ne
            #        doit pas laisser croire que la verification a manque.
            no_findings = dict(REVIEW_OK, constats=[])
            a.http = make_transport([], json_reply(no_findings),
                                    json_reply(VERIFY_OK))
            rc, out = run_main(tmp)
            check("code retour", rc == 0, rc)
            check("rien a verifier annonce",
                  "aucun constat a verifier" in out, out[-500:])
            check("pas de fausse alerte",
                  "un seul fournisseur" not in out, out[-500:])
            print("aucun constat a verifier OK")

            # 3 ter. Le verificateur ne repond pas : dit explicitement.
            a.http = make_transport([], json_reply(REVIEW_OK),
                                    lambda d, s: (500, "boom", {}))
            rc, out = run_main(tmp)
            check("echec de verification annonce",
                  "verification croisee indisponible" in out, out[-500:])
            print("verificateur muet OK")

            # 4. Gemini tombe en 429, Mistral prend la relecture.
            def busy(data, sent):
                return 429, '{"message":"quota"}', {"retry-after": "2"}
            slept.clear()
            a.http = make_transport([], busy, json_reply(REVIEW_OK))
            rc, out = run_main(tmp)
            check("code retour", rc == 0, rc)
            check("bascule sur mistral", "mistral/mistral-medium" in out, out[:400])
            check("retry-after respecte", slept and set(slept) == {2}, slept)
            print("bascule de fournisseur OK")

            # 5. Reponse illisible partout : commentaire d'indisponibilite.
            def garbage(data, sent):
                return 200, json.dumps({"choices": [{"message": {
                    "content": "desole, pas de JSON"}}]}), {}
            a.http = make_transport([], garbage, garbage)
            rc, out = run_main(tmp)
            check("code retour echec", rc == 1, rc)
            check("indisponible annonce", "INDISPONIBLE" in out)
            check("controles publies malgre l'echec", "**3**" in out)
            print("relecture illisible OK")

            # 6. Reponse 200 sans cle "content" : le cas qui faisait planter le
            #    job. Un modele de raisonnement a bout de jetons repond ainsi.
            def no_content(data, sent):
                return 200, json.dumps({"choices": [{
                    "finish_reason": "length", "message": {"role": "assistant"}}]}), {}
            a.http = make_transport([], no_content, json_reply(REVIEW_OK))
            rc, out = run_main(tmp)
            check("pas de plantage", rc == 0, rc)
            check("bascule sur le suivant", "mistral/" in out, out[:400])
            print("reponse sans contenu OK")

            # 6 bis. Corps illisible ou structure inattendue : meme exigence.
            for body in ("pas du json", '{"choices": []}', '{"autre": 1}'):
                a.http = make_transport(
                    [], lambda d, s, b=body: (200, b, {}), json_reply(REVIEW_OK))
                rc, out = run_main(tmp)
                check(f"corps {body[:15]} tolere", rc == 0, (body, rc))
            print("corps de reponse inattendus OK")

            # 6 ter. Un fournisseur qui leve une exception n'emporte pas le job.
            def boom(data, sent):
                raise RuntimeError("panne fournisseur")
            a.http = make_transport([], boom, json_reply(REVIEW_OK))
            rc, out = run_main(tmp)
            check("exception absorbee", rc == 0, rc)
            check("relais pris", "mistral/" in out, out[:400])
            print("exception fournisseur OK")

            # 6 quater. Delai depasse : le repli du meme fournisseur relit.
            def slow_first(data, sent):
                if data["model"] == "gemini-3.8-flash":
                    raise TimeoutError("The read operation timed out")
                return json_reply(REVIEW_OK)(data, sent)
            base = make_transport([], slow_first, json_reply(VERIFY_OK))

            def all_visible(method, url, headers, data=None, timeout=60):
                # Tous les replis Gemini visibles, sinon aucun n'est tente.
                if "googleapis" in url and url.endswith("/models"):
                    return 200, json.dumps({"data": [
                        {"id": m} for m in a.PROVIDERS["gemini"]["models"]]}), {}
                return base(method, url, headers, data, timeout)
            a.http = all_visible
            rc, out = run_main(tmp)
            check("timeout absorbe", rc == 0, rc)
            check("repli gemini apres timeout",
                  "gemini/gemini-3.5-flash-lite" in out, out[-600:])
            print("delai depasse OK")

            # 7. DRY_RUN : rien n'est publie.
            calls = []
            a.http = make_transport(calls, json_reply(REVIEW_OK),
                                    json_reply(VERIFY_OK))
            os.environ["DRY_RUN"] = "1"
            rc, out = run_main(tmp)
            os.environ.pop("DRY_RUN")
            check("code retour", rc == 0, rc)
            check("rien publie",
                  not any(m in ("POST", "PATCH") and "comments" in u
                          for m, u, _ in calls), calls)
            print("mode DRY_RUN OK")

            # 8. Aucune cle : succes silencieux, aucun appel, rien publie.
            os.environ.pop("GEMINI_API_KEY")
            os.environ.pop("MISTRAL_API_KEY")
            calls = []
            a.http = make_transport(calls, None, None)
            rc, out = run_main(tmp)
            check("succes silencieux", rc == 0, rc)
            check("aucun appel", calls == [], calls)
            check("message explicite", "relecture ignoree" in out, out)
            print("aucune cle OK")

            # 11. Controle bloquant : le verdict suit la confirmation reelle.
            os.environ["GEMINI_API_KEY"] = "k-gemini"
            os.environ["MISTRAL_API_KEY"] = "k-mistral"
            (Path(tmp) / a.CONFIG_JSON).write_text(
                json.dumps({"protected_files": ["docs/*"]}), encoding="utf-8")

            a.http = make_transport([], json_reply(REVIEW_OK),
                                    json_reply(VERIFY_OK))
            _, sans = run_main(tmp)
            check("bloque sans confirmation", "**BLOQUE**" in sans, sans[-900:])
            check("motif du blocage annonce", "attend une confirmation" in sans,
                  sans[-900:])

            a.http = make_transport([], json_reply(REVIEW_OK),
                                    json_reply(VERIFY_OK),
                                    confirme_le="2026-09-05T03:00:00Z")
            _, vieille = run_main(tmp)
            check("bloque si confirmation anterieure au push",
                  "**BLOQUE**" in vieille and "renouvelee" in vieille,
                  vieille[-900:])

            a.http = make_transport([], json_reply(REVIEW_OK),
                                    json_reply(VERIFY_OK),
                                    confirme_le="2026-09-05T05:00:00Z")
            _, avec = run_main(tmp)
            check("leve apres confirmation posterieure au push",
                  "**BLOQUE**" not in avec and "Controle bloquant leve" in avec,
                  avec[-900:])
            print("confirmation bout en bout OK")
    finally:
        a.http, a.time.sleep = original_http, original_sleep
        os.environ["GEMINI_API_KEY"] = "k-gemini"
        os.environ["MISTRAL_API_KEY"] = "k-mistral"


def test_echeance() -> None:
    """Fournisseur lent : le commentaire part avant la coupure du job."""
    original_http, original_sleep = a.http, a.time.sleep
    original_clock = a.time.monotonic
    horloge = [1000.0]
    a.time.monotonic = lambda: horloge[0]

    def dormir(secondes):
        horloge[0] += secondes
    a.time.sleep = dormir
    os.environ["GEMINI_API_KEY"] = "k-gemini"
    os.environ.pop("MISTRAL_API_KEY", None)
    os.environ.pop("DRY_RUN", None)
    # GitHub coupe le job a 14 min ; la preparation en prend une.
    coupure = 13 * 60

    def lancer(gemini):
        horloge[0] = 1000.0
        delais: list = []
        publie: list = []
        base = make_transport([], gemini, None)

        def transport(method, url, headers, data=None, timeout=60):
            if url.endswith("/models"):
                reste = a.MODEL_BUDGET - (horloge[0] - 1000.0)
                check("liste des modeles bornee", timeout <= max(1, reste),
                      (timeout, reste))
                horloge[0] += timeout
                raise TimeoutError("liste")
            if "chat/completions" in url:
                delais.append(timeout)
                if timeout < 119:
                    horloge[0] += timeout
                    raise TimeoutError("delai ecoule")
            if method == "PATCH":
                publie.append((horloge[0] - 1000.0, data["body"]))
            return base(method, url, headers, data, timeout)
        a.http = transport
        rc, _ = run_main(tmp)
        return rc, delais, publie

    try:
        with tempfile.TemporaryDirectory() as tmp:
            # Pire cas : 429 avec Retry-After de 90 s, apres 119 s d'attente.
            def sature(data, sent):
                horloge[0] += 119
                return 429, "sature", {"retry-after": "90"}
            rc, delais, publie = lancer(sature)
            check("commentaire publie malgre la saturation", len(publie) == 1)
            check("publie avant la coupure", publie[0][0] < coupure, publie[0][0])
            check("absence de relecture annoncee",
                  "INDISPONIBLE" in publie[0][1], publie[0][1])
            check("cause annoncee", "temps imparti" in publie[0][1], publie[0][1])
            check("job en echec", rc == 1, rc)

            # Relecture tardive : la verification n'a plus le temps, les
            # constats partent quand meme, signales comme non verifies.
            appels: list = []

            def tardif(data, sent):
                appels.append(1)
                horloge[0] += 119
                if len(appels) < 4:
                    return 503, "occupe", {"retry-after": "30"}
                if len(appels) == 4:
                    return json_reply(REVIEW_OK)(data, sent)
                raise TimeoutError("verification")
            rc, delais, publie = lancer(tardif)
            check("relecture tardive publiee", len(publie) == 1
                  and "constat reel" in publie[0][1], publie)
            check("constats signales comme non verifies",
                  a.VERIFY_STATES["echec"] in publie[0][1], publie[0][1][-400:])
            check("publiee avant la coupure", publie[0][0] < coupure, publie[0][0])
            check("delai reseau borne par le temps restant",
                  all(0 < d <= 120 for d in delais), delais)
    finally:
        a.http, a.time.sleep = original_http, original_sleep
        a.time.monotonic = original_clock
        os.environ["MISTRAL_API_KEY"] = "k-mistral"
    print("echeance OK")


def main() -> int:
    test_dashes()
    test_globs_and_patterns()
    test_confirmation()
    test_extract_json()
    test_findings()
    test_verdicts()
    test_config()
    test_providers()
    test_files_fallback()
    test_truncation()
    test_end_to_end()
    test_echeance()
    print("\nTous les tests passent.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
