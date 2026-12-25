# -*- coding: utf-8 -*-
"""Compile la version navigateur de Tapis Noir.

Usage : python scripts/build_web.py [--local]
  sans option : docs/ (servi par GitHub Pages) ;
  --local : mobile/build/web seulement, relié à la base Firebase de test de ce PC.

Le même résultat sert à l'application Windows (desktop/)."""
import pathlib
import shutil
import subprocess
import sys

from build import APP, FLUTTER, ROOT, run

DOCS, WEB = ROOT / "docs", APP / "build/web"
DART = FLUTTER.with_name("dart.bat")


def compile_web(*args):
    if WEB.exists():
        shutil.rmtree(WEB)
    run(FLUTTER, "build", "web", "--release", "--no-web-resources-cdn", "--no-wasm-dry-run", *args)
    # L'arbitre tourne dans son propre fil, comme sur Android.
    run(DART, "compile", "js", "web/host.dart", "-O2", "--no-source-maps", "-o", WEB / "host.js", cwd=ROOT / "engine")
    (WEB / "host.js.deps").unlink(missing_ok=True)
    # Certains navigateurs ne lisent pas l'Ogg.
    for f in (WEB / "assets/assets/sounds").glob("*.ogg"):
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(f), "-b:a", "96k", str(f.with_suffix(".mp3"))], check=True)
    # Moteurs de rendu jamais demandés par cette compilation.
    for f in WEB.glob("canvaskit/**/*"):
        if f.is_file() and (f.suffix == ".symbols" or "wasm" in f.stem or "wimp" in f.stem or f.parent.name == "webparagraph"):
            f.unlink()
    (WEB / ".last_build_id").unlink(missing_ok=True)
    (WEB / ".nojekyll").touch()


def main():
    if "--local" in sys.argv:
        compile_web("--base-href", "/", "--dart-define=FB_EMULATOR=127.0.0.1")
        return
    compile_web("--base-href", "/Tapis-Noir/")
    if DOCS.exists():
        shutil.rmtree(DOCS)
    shutil.copytree(WEB, DOCS)
    size = sum(f.stat().st_size for f in DOCS.rglob("*") if f.is_file())
    print(f"docs/ : {size / 1e6:.1f} Mo")


if __name__ == "__main__":
    main()
