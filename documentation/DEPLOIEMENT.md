# Publier une version

1. Écrire `release-notes/vX.Y.Z.md` et compléter `CHANGELOG.md`.
2. Lancer :
```powershell
python scripts/release.py X.Y.Z
```

Le script met à jour la version, lance les tests, compile le site, l'installeur Windows et les APK signés sur ce PC, envoie le code et le tag, puis publie la release. Elle reste en brouillon tant que tous les fichiers ne sont pas envoyés : aucun téléphone ne voit une version incomplète.

- Le dépôt `Zelyvaro/Tapis-Noir` doit exister, vide, avant la première publication.
- L'accès vient du gestionnaire d'identifiants Git. Aucun secret n'est à créer sur GitHub.
- `--sans-tests` saute les tests s'ils viennent de passer.
- Le site (`docs/`) est servi par GitHub Pages : il change quelques minutes après l'envoi.
- GitHub Actions relance l'analyse et les tests à chaque envoi (`.github/workflows/check.yml`).
