/// Liens d'invitation, communs à toutes les plateformes.
library;

const String site = 'https://zelyvaro.github.io/Tapis-Noir/';

/// S'ouvre partout : dans le navigateur d'un téléphone ou d'un PC.
String joinLink(String code) => '$site?code=$code';

/// Extrait un code de salon d'un lien, d'un QR code ou d'une saisie.
String? roomCodeOf(String s) {
  final m = RegExp(r'(?:join/|code=|^)([A-Z2-9]{6})$').firstMatch(s.trim().toUpperCase().replaceAll('JOIN/', 'join/').replaceAll('CODE=', 'code='));
  return m?.group(1);
}
