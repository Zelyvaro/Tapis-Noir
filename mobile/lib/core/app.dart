/// État global : réglages, profil, langue. Tout est enregistré automatiquement.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:chaos_engine/chaos_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'audio.dart';
import 'cloud.dart';
import 'native.dart';

/// Identité centralisée : changer le nom ou le slogan se fait ici.
abstract final class Brand {
  static const name = 'Tapis Noir';
  static String get slogan => tr('Les grands jeux de cartes, entre amis.', 'The great card games, with friends.');
  static const repo = 'Zelyvaro/Tapis-Noir';
  static const scheme = 'cardchaos';
}

String tr(String fr, String en) => app.settings.lang == 'en' ? en : fr;

enum Quality { low, medium, high, ultra, auto }

class Settings extends ChangeNotifier {
  Settings(this._m);
  final Map<String, dynamic> _m;

  T _g<T>(String k, T d) => _m[k] is T ? _m[k] as T : d;
  void set(String k, Object v) {
    if (_m[k] == v) return;
    _m[k] = v;
    app.saveSoon();
    notifyListeners();
  }

  String get lang => _g('lang', ui.PlatformDispatcher.instance.locale.languageCode == 'fr' ? 'fr' : 'en');
  Quality get quality => Quality.values[_g('quality', Quality.auto.index)];
  bool get particles => _g('particles', true);
  bool get shadows => _g('shadows', true);
  bool get reduceMotion => _g('reduceMotion', false);
  int get fps => _g('fps', 0);
  double get master => _g('master', 1.0);
  double get music => _g('music', 0.5);
  double get sfx => _g('sfx', 0.9);
  bool get vibration => _g('vibration', true);
  double get textScale => _g('textScale', 1.0);
  bool get colorBlind => _g('colorBlind', false);
  bool get assist => _g('assist', true);
  bool get iosTip => _g('iosTip', false);
  bool get confirmSwap => _g('confirmSwap', true);
  String get sort => _g('sort', 'value');
  int get orientation => _g('orientation', 0);
  bool get profilePublic => _g('profilePublic', true);
  bool get allowRequests => _g('allowRequests', true);
  bool get allowInvites => _g('allowInvites', true);
  bool get allowMessages => _g('allowMessages', true);
  bool get showOnline => _g('showOnline', true);
  bool get notifications => _g('notifications', true);
  bool get notifyPublic => _g('notifyPublic', true);
  bool get background => _g('background', true);
  String get pushKey => _g('pushKey', '');
  bool get introDone => _g('introDone', false);
  bool get tutorialDone => _g('tutorialDone', false);

  /// 0 = bas … 3 = ultra, après résolution du mode automatique.
  int get level => quality == Quality.auto ? app.autoLevel : quality.index;

  /// Densité de particules, nulle en mouvement réduit.
  double get fx => reduceMotion || !particles ? 0 : const [0.25, 0.55, 1.0, 1.6][level];
  bool get softShadows => shadows && level > 0;
}

final App app = App();

class App extends ChangeNotifier {
  late SharedPreferences _prefs;
  Settings settings = Settings({});
  Profile profile = Profile();
  final Cloud cloud = Cloud();
  String version = '1.0.0';
  int build = 1;
  int autoLevel = 2;
  Timer? _save;
  bool ready = false;

  /// Code de salon reçu par lien ou QR, à traiter dès que l'accueil est affiché.
  final ValueNotifier<String?> pendingJoin = ValueNotifier(null);

  Future<void> load() async {
    // Plusieurs sites partagent la même adresse : chacun garde ses données.
    if (kIsWeb) SharedPreferences.setPrefix('cardchaos.');
    _prefs = await SharedPreferences.getInstance();
    settings = Settings(read('settings') ?? {});
    final p = read('profile');
    if (p != null) profile = Profile.fromJson(p);
    profile.refreshPeriods(DateTime.now());
    final (v, b) = await Native.version();
    version = v;
    build = b;
    applyOrientation();
    settings.addListener(notifyListeners);
    SchedulerBinding.instance.addTimingsCallback(_measure);
    ready = true;
    await audio.init();
    unawaited(Native.setRefreshRate(settings.fps));
    cloud.start(read('session'), read('cloud') ?? {});
    notifyListeners();
  }

  Map<String, dynamic>? read(String k) {
    try {
      final s = _prefs.getString(k);
      return s == null ? null : jsonDecode(s) as Map<String, dynamic>;
    } on Object {
      return null; // donnée illisible : valeurs par défaut
    }
  }

  void store(String k, Object? v) => unawaited(v == null ? _prefs.remove(k) : _prefs.setString(k, jsonEncode(v)));

  void saveSoon() {
    _save?.cancel();
    _save = Timer(const Duration(milliseconds: 300), saveNow);
  }

  void saveNow() {
    _save?.cancel();
    if (!ready) return;
    store('settings', settings._m);
    store('profile', profile.toJson());
  }

  /// À appeler après toute modification du profil.
  void touchProfile() {
    saveSoon();
    cloud.pushProfileSoon();
    notifyListeners();
  }

  void refresh() => notifyListeners();

  /// Partie hors ligne interrompue, reprise possible depuis l'accueil.
  Map<String, dynamic>? get savedGame => read('saved');
  set savedGame(Map<String, dynamic>? v) => store('saved', v);

  Future<void> eraseAll() async {
    await _prefs.clear();
    settings
      .._m.clear()
      ..set('introDone', false);
    profile = Profile();
    notifyListeners();
  }

  void applyOrientation() {
    if (kIsWeb) return;
    unawaited(
      SystemChrome.setPreferredOrientations(switch (settings.orientation) {
        1 => [DeviceOrientation.portraitUp],
        2 => [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight],
        _ => [],
      }),
    );
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
  }

  final List<int> _frames = [];
  void _measure(List<ui.FrameTiming> l) {
    for (final f in l) {
      _frames.add(f.totalSpan.inMicroseconds);
    }
    if (_frames.length < 240) return;
    final s = List.of(_frames)..sort();
    _frames.clear();
    final slow = s[s.length * 9 ~/ 10];
    final want = slow > 34000
        ? autoLevel - 1
        : slow < 11000
        ? autoLevel + 1
        : autoLevel;
    // Montée jusqu'à « élevé » seulement : « ultra » reste un choix.
    final next = want.clamp(0, 2);
    if (next != autoLevel) {
      autoLevel = next;
      if (settings.quality == Quality.auto) notifyListeners();
    }
  }

  PlayerCard get card => PlayerCard(
    name: profile.name.isEmpty ? tr('Joueur', 'Player') : profile.name,
    avatar: profile.equipped['avatar']!,
    frame: profile.equipped['frame']!,
    title: profile.equipped['title']!,
    back: profile.equipped['back']!,
    level: profile.level,
    rating: profile.rating,
    games: profile.rankedGames,
  );
}
