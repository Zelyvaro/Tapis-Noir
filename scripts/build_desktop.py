# -*- coding: utf-8 -*-
"""Fabrique l'installeur Windows à partir de docs/ (lancer build_web.py avant).

Usage : python scripts/build_desktop.py

Range dans releases/ : CARD_CHAOS-Setup.exe, son .blockmap et latest.yml (lus par la mise à jour automatique)."""
import json
import re
import shutil
import sys

from build import OUT, ROOT, run

DESK, DOCS = ROOT / "desktop", ROOT / "docs"
FILES = ["CARD_CHAOS-Setup.exe", "CARD_CHAOS-Setup.exe.blockmap", "latest.yml"]


def main():
    version = re.search(r"(?m)^version: (\S+?)\+", (ROOT / "mobile/pubspec.yaml").read_text(encoding="utf-8"))[1]
    if json.loads((DOCS / "version.json").read_text(encoding="utf-8"))["version"] != version:
        sys.exit("docs/ n'est pas à jour : lance d'abord scripts/build_web.py")
    for name in ("package.json", "package-lock.json"):
        f = DESK / name
        s = f.read_text(encoding="utf-8")
        new = re.sub(r'("name": "cardchaos",\s+(?:"productName": "[^"]+",\s+)?"version": ")[^"]+', rf"\g<1>{version}", s)
        f.write_text(new, encoding="utf-8", newline="\n")

    web = DESK / "web"
    for d in (web, DESK / "dist"):
        if d.exists():
            shutil.rmtree(d)
    # auth.html reste en ligne : l'application l'ouvre dans le navigateur du joueur.
    shutil.copytree(DOCS, web, ignore=shutil.ignore_patterns("auth.*", "vendor", "firebase-messaging-sw.js", "*.mp3", ".nojekyll", "manifest.json"))
    page = web / "index.html"
    s = page.read_text(encoding="utf-8").replace('<base href="/Tapis-Noir/">', '<base href="/">')
    s = re.sub(r'  <script src="vendor/[^\n]+\n|  <link rel="manifest"[^\n]+\n', "", s)
    if '<base href="/">' not in s or "vendor/" in s:
        sys.exit("index.html inattendu")
    page.write_text(s, encoding="utf-8", newline="\n")

    if not (DESK / "node_modules").exists():
        run("npm.cmd", "ci", cwd=DESK)
    run("npm.cmd", "run", "dist", cwd=DESK)
    OUT.mkdir(exist_ok=True)
    for name in FILES:
        shutil.copy(DESK / "dist" / name, OUT / name)
        print(f"{name:32} {(OUT / name).stat().st_size / 1e6:6.1f} Mo")


if __name__ == "__main__":
    main()
