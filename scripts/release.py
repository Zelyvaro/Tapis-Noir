# -*- coding: utf-8 -*-
"""Publie une version de Tapis Noir.

Usage : python scripts/release.py X.Y.Z [--sans-tests]
  1. vérifie release-notes/vX.Y.Z.md et le dépôt GitHub ;
  2. met à jour la version, lance les tests, compile le site (docs/), l'installeur Windows et les APK sur ce PC ;
  3. commit, tag, push, puis release GitHub avec tous les fichiers.

La clé de signature ne quitte jamais ce PC : aucun secret n'est nécessaire sur GitHub.
L'accès GitHub vient du gestionnaire d'identifiants Git, rien n'est écrit sur le disque."""
import json
import os
import pathlib
import re
import subprocess
import sys
import urllib.error
import urllib.request

REPO = "Zelyvaro/Tapis-Noir"
ROOT = pathlib.Path(__file__).resolve().parent.parent
PUBSPEC = ROOT / "mobile/pubspec.yaml"
TOOLS = pathlib.Path(os.environ.get("DEV_TOOLS", pathlib.Path.home() / "dev-tools"))
FLUTTER, DART = TOOLS / "flutter/bin/flutter.bat", TOOLS / "flutter/bin/dart.bat"
ME = ["-c", "user.name=Zelyvaro", "-c", "user.email=205991371+Zelyvaro@users.noreply.github.com"]
ASSETS = ["CARD_CHAOS-release.apk", "CARD_CHAOS-arm64-v8a.apk", "CARD_CHAOS-armeabi-v7a.apk",
          "CARD_CHAOS-debug.apk", "CARD_CHAOS-release.aab", "SHA256SUMS.txt",
          "CARD_CHAOS-Setup.exe", "CARD_CHAOS-Setup.exe.blockmap", "latest.yml"]


def run(*cmd, cwd=ROOT):
    print(">", " ".join(str(c) for c in cmd))
    subprocess.run([str(c) for c in cmd], cwd=cwd, check=True)


def out(*cmd):
    return subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, encoding="utf-8").stdout.strip()


def github_token():
    cred = subprocess.run(["git", "credential", "fill"], input="protocol=https\nhost=github.com\n\n",
                          capture_output=True, text=True).stdout
    t = next((l.split("=", 1)[1] for l in cred.splitlines() if l.startswith("password=")), None)
    return t or sys.exit("Aucun accès GitHub dans le gestionnaire d'identifiants Git.")


def api(token, method, url, body=None, kind="application/json"):
    data = body if isinstance(body, (bytes, type(None))) else json.dumps(body).encode()
    req = urllib.request.Request(url, method=method, data=data, headers={
        "Authorization": "Bearer " + token, "Accept": "application/vnd.github+json",
        "User-Agent": "release-script", "Content-Type": kind})
    with urllib.request.urlopen(req, timeout=600) as r:
        return json.loads(r.read() or b"null")


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    if len(args) != 1 or not re.fullmatch(r"\d+\.\d+\.\d+", args[0]):
        sys.exit("Usage : python scripts/release.py X.Y.Z [--sans-tests]")
    v, tag = args[0], "v" + args[0]
    notes = ROOT / f"release-notes/{tag}.md"
    if not notes.exists():
        sys.exit(f"Écris d'abord {notes} (en français).")
    token, base = github_token(), f"https://api.github.com/repos/{REPO}"
    try:
        api(token, "GET", base)
    except urllib.error.HTTPError as e:
        sys.exit(f"Dépôt {REPO} inaccessible ({e.code}) : crée-le d'abord sur GitHub, vide.")
    if out("git", "tag", "-l", tag):
        sys.exit(f"{tag} existe déjà.")

    s = PUBSPEC.read_text(encoding="utf-8")
    old, code = re.search(r"(?m)^version: (\S+?)\+(\d+)", s).groups()
    if old != v:  # Le numéro interne Android doit toujours augmenter.
        s = re.sub(r"(?m)^version: .*$", f"version: {v}+{int(code) + 1}", s)
        PUBSPEC.write_text(s, encoding="utf-8", newline="\n")

    if "--sans-tests" not in sys.argv:
        run(DART, "analyze", cwd=ROOT / "engine")
        run(DART, "test", cwd=ROOT / "engine")
        run(FLUTTER, "analyze", cwd=ROOT / "mobile")
        run(FLUTTER, "test", "--timeout", "120s", cwd=ROOT / "mobile")
    for name in ("build_web.py", "build_desktop.py", "build.py"):
        run(sys.executable, ROOT / "scripts" / name)

    run("git", "add", "-A")
    if out("git", "status", "--porcelain"):
        run("git", *ME, "commit", "-m", f"Tapis Noir {tag}\n\nCo-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>")
    run("git", "tag", tag)
    if not out("git", "remote"):
        run("git", "remote", "add", "origin", f"https://github.com/{REPO}.git")
    run("git", "push", "-u", "origin", "main")
    run("git", "push", "origin", tag)

    # Brouillon d'abord : les téléphones ne voient la version qu'une fois tous les fichiers en place.
    rel = api(token, "POST", base + "/releases", {"tag_name": tag, "name": f"Tapis Noir {v}", "draft": True,
                                                  "body": notes.read_text(encoding="utf-8")})
    for name in ASSETS:
        print("envoi", name)
        api(token, "POST", f"https://uploads.github.com/repos/{REPO}/releases/{rel['id']}/assets?name={name}",
            (ROOT / "releases" / name).read_bytes(), "application/octet-stream")
    rel = api(token, "PATCH", f"{base}/releases/{rel['id']}", {"draft": False, "make_latest": "true"})
    print("\nPubliée :", rel["html_url"])


if __name__ == "__main__":
    main()
