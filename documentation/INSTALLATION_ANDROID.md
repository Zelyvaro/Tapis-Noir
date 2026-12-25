# Installer sur Android

Android 8.0 ou plus récent, environ 150 Mo libres.

1. Télécharge `CARD_CHAOS-release.apk` depuis la [dernière version](https://github.com/Zelyvaro/Tapis-Noir/releases/latest).
2. Ouvre le fichier. Android demande d'autoriser l'installation depuis ton navigateur : accepte, puis **Installer**.
3. Play Protect peut signaler une application inconnue, car le jeu n'est pas sur le Play Store.

| Fichier | Pour |
|---|---|
| `CARD_CHAOS-release.apk` | Tous les téléphones |
| `CARD_CHAOS-arm64-v8a.apk` | Téléphones récents, plus léger |
| `CARD_CHAOS-armeabi-v7a.apk` | Anciens téléphones 32 bits |
| `CARD_CHAOS-debug.apk` | Développement ; s'installe à côté du vrai jeu |
| `CARD_CHAOS-release.aab` | Dépôt sur le Play Store uniquement |

Autorisations demandées au moment utile : appareil photo (QR code), notifications, installation de mises à jour.

Par câble USB, débogage USB activé :
```powershell
adb install -r CARD_CHAOS-release.apk
```
