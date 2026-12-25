/// Compte, synchronisation, amis, messages, classements. Facultatif : le jeu fonctionne sans.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:chaos_engine/chaos_engine.dart';
import 'package:flutter/foundation.dart';

import 'app.dart';
import 'native.dart';
import 'push.dart';

/// Identifiants publics du projet Firebase (ils ne donnent aucun droit : tout passe par les règles).
const FirebaseConfig _prod = FirebaseConfig(
  apiKey: String.fromEnvironment('FB_KEY', defaultValue: 'AIzaSyD39GIbGoaZepVfNB1Qj33VLus_x-hR5Jg'),
  databaseUrl: String.fromEnvironment('FB_URL', defaultValue: 'https://budget-master-pro-27c23-default-rtdb.europe-west1.firebasedatabase.app'),
);

/// `--dart-define=FB_EMULATOR=10.0.2.2` : essais contre les émulateurs locaux.
const String _emulator = String.fromEnvironment('FB_EMULATOR');
final FirebaseConfig firebaseConfig = _emulator.isEmpty ? _prod : FirebaseConfig.emulator('demo-cardchaos', host: _emulator);

/// Google interdit la connexion dans une fenêtre intégrée : cette page s'ouvre dans le navigateur,
/// puis rend le jeton Google au jeu par un lien `cardchaos://auth`.
const String _googlePage = 'https://zelyvaro.github.io/Tapis-Noir/auth.html';

/// État de la connexion au service en ligne.
enum CloudState { signedOut, connecting, ready, needName, offline, unavailable, banned }

class PublicProfile {
  PublicProfile(this.uid, Map<dynamic, dynamic> j)
    : name = '${j['n']}',
      avatar = '${j['av'] ?? 'fox'}',
      frame = '${j['fr'] ?? 'plain'}',
      title = '${j['ti'] ?? 'rookie'}',
      banner = '${j['bn'] ?? 'night'}',
      pid = '${j['pid'] ?? ''}',
      level = j['lv'] as int? ?? 1,
      rating = j['rt'] as int? ?? startRating,
      rankedGames = j['rg'] as int? ?? 0,
      flags = '${j['pv'] ?? ''}',
      stats = j['st'] is String ? (jsonDecode(j['st'] as String) as Map).cast<String, dynamic>() : null;
  final String uid, name, avatar, frame, title, banner, pid, flags;
  final int level, rating, rankedGames;

  /// `null` quand le joueur garde ses statistiques privées.
  final Map<String, dynamic>? stats;
}

class Friend {
  Friend(this.profile);
  final PublicProfile profile;
  String status = 'off';
  int unread = 0;
}

class Cloud extends ChangeNotifier {
  late final Firebase fb = Firebase(firebaseConfig)..onSession = (_) => _saveSession();
  late final Push push = Push(fb);
  CloudState state = CloudState.signedOut;
  String? lastError;
  Map<String, dynamic> config = {};
  Map<String, Friend> friends = {};
  Map<String, ({String name, int at})> requests = {};
  Map<String, ({String name, String code, int at})> invites = {};
  Map<String, String> blocked = {};
  String pid = '', cloudName = '', banReason = '';
  final Set<String> _notified = {};
  final List<RtdbWatch> _watches = [];
  Timer? _presence, _push, _retry;
  String _status = 'on';
  int _syncedAt = 0;
  bool _busy = false;

  bool get online => state == CloudState.ready;
  bool get signedIn => fb.session != null;
  bool get guest => fb.session?.guest ?? true;
  String? get email => fb.session?.email;
  int get alerts => requests.length + invites.length + friends.values.where((f) => f.unread > 0).length;

  void _saveSession() {
    final s = fb.session;
    app.store('session', s?.toJson());
    if (s == null && state != CloudState.signedOut) _reset(CloudState.signedOut);
  }

  void _set(CloudState s) {
    state = s;
    notifyListeners();
  }

  void start(Map<String, dynamic>? session, Map<String, dynamic> cache) {
    _syncedAt = cache['at'] as int? ?? 0;
    unawaited(loadConfig());
    unawaited(_resume(session));
  }

  Future<void> _resume(Map<String, dynamic>? session) async {
    if (session != null) await _run(() => fb.resume(session));
    _started = true;
    final u = _early;
    _early = null;
    if (u != null) await googleReturn(u);
  }

  Future<void> loadConfig() async {
    try {
      final c = await fb.get('config');
      if (c is Map) config = c.cast<String, dynamic>();
      app.refresh();
    } on FirebaseFailure {
      // Hors ligne : réglages par défaut.
    }
  }

  bool modeDisabled(String mode) => '${config['modesOff'] ?? ''}'.split(',').contains(mode);
  bool cosmeticHidden(String key) => '${config['cosmeticsOff'] ?? ''}'.split(',').contains(key);
  String? get announcement {
    final a = config['announce'];
    final s = a is Map ? a[app.settings.lang] ?? a['fr'] : null;
    return s is String && s.trim().isNotEmpty ? s : null;
  }

  /// Événement en cours : nom, multiplicateur d'XP et de pièces, date de fin.
  ({String name, double boost, DateTime until})? get event {
    final e = config['event'];
    if (e is! Map || e['until'] is! num || e['boost'] is! num) return null;
    final until = DateTime.fromMillisecondsSinceEpoch((e['until'] as num).toInt());
    final name = '${e[app.settings.lang] ?? e['fr'] ?? ''}'.trim();
    return until.isBefore(DateTime.now()) || name.isEmpty ? null : (name: name, boost: (e['boost'] as num).toDouble().clamp(1, 3).toDouble(), until: until);
  }

  bool get maintenance => config['maintenance'] == true;

  // ------------------------------------------------------------ Connexion

  Future<bool> _run(Future<void> Function() auth) async {
    if (_busy) return false;
    _busy = true;
    lastError = null;
    _set(CloudState.connecting);
    try {
      await auth();
      await _connect();
      return true;
    } on FirebaseFailure catch (e) {
      lastError = e.code;
      if (e.code == 'network') {
        _set(CloudState.offline);
        _retry?.cancel();
        _retry = Timer(const Duration(seconds: 20), retry);
      } else if (fb.session == null) {
        _set(CloudState.signedOut);
      } else {
        _set(CloudState.unavailable);
      }
      return false;
    } finally {
      _busy = false;
    }
  }

  Future<void> retry() async {
    if (fb.session != null && state != CloudState.ready) await _run(() async => fb.idToken());
  }

  Future<bool> guestSignIn() => _run(fb.signInGuest);
  Future<bool> signIn(String email, String password) => _run(() => fb.signIn(email, password));
  Future<bool> signUp(String email, String password) => _run(() => signedIn && guest ? fb.linkEmail(email, password) : fb.signUp(email, password));

  // Google : `state` relie le retour du navigateur à la demande faite par ce téléphone.
  Completer<bool>? _google;
  Uri? _early;
  String? _googleToken;
  bool _started = false;

  /// Ouvre le navigateur. Répond quand le joueur revient, faux s'il recommence entre-temps.
  Future<bool> googleSignIn() async {
    if (kIsWeb) {
      final a = await Native.google(app.settings.lang);
      if (a.startsWith('+')) return _useGoogle(a.substring(1));
      lastError = a.substring(1);
      return false;
    }
    final r = Random.secure();
    final state = [for (var i = 0; i < 32; i++) r.nextInt(16).toRadixString(16)].join();
    lastError = 'cancelled';
    _google?.complete(false);
    final wait = _google = Completer<bool>();
    app.store('google', {'state': state});
    await Native.openUrl('$_googlePage?state=$state&lang=${app.settings.lang}');
    return wait.future;
  }

  Future<void> googleReturn(Uri u) async {
    if (!_started) {
      _early = u;
      return;
    }
    final state = u.queryParameters['state'], token = u.queryParameters['id'];
    if (state == null || token == null || state != app.read('google')?['state']) return;
    app.store('google', null);
    final ok = await _useGoogle(token);
    final wait = _google;
    _google = null;
    wait?.complete(ok);
  }

  Future<bool> _useGoogle(String token) async => signedIn && guest ? await _link(token) : signedIn || await _run(() => fb.signInGoogle(token));

  Future<bool> _link(String token) async {
    try {
      await fb.linkGoogle(token);
      notifyListeners();
      return true;
    } on FirebaseFailure catch (e) {
      final taken = e.code == 'FEDERATED_USER_ID_ALREADY_LINKED' || e.code == 'EMAIL_EXISTS';
      lastError = taken ? 'GOOGLE_TAKEN' : e.code;
      _googleToken = taken ? token : null;
      return false;
    }
  }

  /// Le compte Google existe déjà : il remplace le compte invité, qui est effacé. Comme à toute première connexion, la meilleure progression est gardée.
  Future<bool> switchToGoogle() => _run(() async {
    final s = await fb.googleSession(_googleToken!);
    _googleToken = null;
    await _wipe();
    await fb.deleteAuthAccount();
    fb.use(s);
  });

  Future<String?> resetPassword(String email) async {
    try {
      await fb.resetPassword(email, locale: app.settings.lang);
      return null;
    } on FirebaseFailure catch (e) {
      // Ne pas révéler si l'adresse existe.
      return e.code == 'EMAIL_NOT_FOUND' ? null : e.code;
    }
  }

  Future<void> _connect() async {
    final uid = fb.uid;
    await fb.syncClock('clock/$uid');
    final ban = await fb.get('bans/$uid');
    if (ban is Map && (ban['until'] as num? ?? 0) > fb.serverNow) {
      banReason = '${ban['why'] ?? ''}';
      _set(CloudState.banned);
      return;
    }
    final remote = await fb.get('private/$uid');
    if (remote is String) _merge(Profile.fromJson(jsonDecode(remote) as Map));
    final me = await fb.get('users/$uid');
    if (me is! Map) {
      _set(CloudState.needName);
      return;
    }
    cloudName = '${me['n']}';
    pid = '${me['pid']}';
    app.profile.name = cloudName;
    await _open();
  }

  /// Première synchronisation : le profil le plus avancé l'emporte, rien n'est additionné.
  void _merge(Profile r) {
    final l = app.profile;
    if (_syncedAt != 0 ? r.updatedAt > l.updatedAt : r.xp >= l.xp) {
      r.refreshPeriods(DateTime.now());
      app.profile = r;
      app.saveSoon();
      app.refresh();
    }
  }

  static final RegExp namePattern = RegExp(r'^[A-Za-z0-9_]{3,16}$');

  /// Réserve un pseudo unique. Renvoie une clé d'erreur ou `null`.
  Future<String?> claimName(String name) async {
    if (!namePattern.hasMatch(name)) return 'nameFormat';
    if (maskInsults(name) != name) return 'nameRefused';
    if (pid.isEmpty) {
      final r = Random.secure();
      pid = 'CC-${[for (var i = 0; i < 8; i++) '23456789ABCDEFGHJKLMNPQRSTUVWXYZ'[r.nextInt(32)]].join()}';
    }
    final old = cloudName.toLowerCase(), now = name.toLowerCase();
    try {
      await fb.update('', {if (old != now) 'names/$now': fb.uid, 'users/${fb.uid}': _public(name)});
      if (old.isNotEmpty && old != now) await fb.remove('names/$old');
    } on FirebaseFailure catch (e) {
      return e.code == 'denied' ? 'nameTaken' : e.code;
    }
    cloudName = app.profile.name = name;
    app.touchProfile();
    if (state != CloudState.ready) await _open();
    return null;
  }

  Map<String, dynamic> _public(String name) {
    final p = app.profile, s = app.settings;
    return {
      'n': name, 'nl': name.toLowerCase(), 'pid': pid, 'lv': p.level, 'rt': p.rating, 'rg': p.rankedGames, //
      'av': p.equipped['avatar'], 'fr': p.equipped['frame'], 'ti': p.equipped['title'],
      'bk': p.equipped['back'], 'bn': p.equipped['banner'], 'at': Firebase.timestamp,
      'pv': [if (!s.allowRequests) 'noreq', if (!s.allowInvites) 'noinv', if (!s.allowMessages) 'nomsg', if (!s.showOnline) 'hidden'].join(' '),
      if (s.profilePublic)
        'st': jsonEncode({
          for (final k in ['games', 'wins', 'bestStreak', 'combos', 'attacks', 'shields']) k: p.stat2(k),
          'fav': p.favoriteMode,
        }),
    };
  }

  // ------------------------------------------------------------ Suivi

  Future<void> _open() async {
    _close();
    final uid = fb.uid;
    _watch('friends/$uid', (v) => unawaited(_loadFriends(v)));
    _watch('requests/$uid', (v) {
      requests = {
        for (final e in _map(v).entries)
          if (e.value is Map) e.key: (name: '${(e.value as Map)['n']}', at: (e.value as Map)['at'] as int? ?? 0),
      };
      for (final r in requests.entries) {
        _notify('r${r.key}', tr('Demande d’ami', 'Friend request'), r.value.name);
      }
      notifyListeners();
    });
    _watch('invites/$uid', (v) {
      invites = {
        for (final e in _map(v).entries)
          if (e.value is Map && fb.serverNow - ((e.value as Map)['at'] as int? ?? 0) < 600000)
            e.key: (name: '${(e.value as Map)['n']}', code: '${(e.value as Map)['c']}', at: (e.value as Map)['at'] as int),
      };
      for (final i in invites.entries) {
        _notify('i${i.value.at}', tr('Invitation à jouer', 'Game invitation'), i.value.name);
      }
      notifyListeners();
    });
    _watch('blocks/$uid', (v) {
      blocked = {for (final e in _map(v).entries) e.key: '${e.value}'};
      notifyListeners();
    });
    _watch('unread/$uid', (v) {
      final m = _map(v);
      for (final f in friends.values) {
        f.unread = m[f.profile.uid] as int? ?? 0;
        if (f.unread > 0) _notify('m${f.unread}', tr('Nouveau message', 'New message'), f.profile.name);
      }
      notifyListeners();
    });
    _watch('bans/$uid', (v) {
      final b = _map(v);
      if ((b['until'] as num? ?? 0) > fb.serverNow) {
        banReason = '${b['why'] ?? ''}';
        _reset(CloudState.banned);
      }
    });
    _presence = Timer.periodic(const Duration(seconds: 50), (_) {
      unawaited(_beat());
      unawaited(_refreshPresence());
    });
    if (Native.desktop) {
      // Application Windows : tours et parties publiques, déposés par le serveur de notifications.
      _watch('inbox/$uid', (v) {
        for (final e in _map(v).entries) {
          final m = e.value is Map ? e.value as Map : const {};
          if (m['k'] == 'turn' || m['k'] == 'public') _notify('x${e.key}', '${m['ti'] ?? ''}', '${m['b'] ?? ''}');
          unawaited(fb.remove('inbox/$uid/${e.key}').catchError((Object _) => null));
        }
      });
    }
    _set(CloudState.ready);
    unawaited(_beat());
    unawaited(push.register());
    pushProfileSoon();
  }

  static Map<String, dynamic> _map(dynamic v) => v is Map ? v.cast<String, dynamic>() : {};

  void _watch(String path, void Function(dynamic) f) => _watches.add(fb.watch(path)..stream.listen(f));

  void _close() {
    for (final w in _watches) {
      unawaited(w.close());
    }
    _watches.clear();
    _presence?.cancel();
    _push?.cancel();
  }

  void _reset(CloudState s) {
    _close();
    friends = {};
    requests = {};
    invites = {};
    if (s == CloudState.signedOut) {
      cloudName = pid = '';
      _syncedAt = 0;
    }
    _set(s);
  }

  void _notify(String id, String title, String body) {
    if (!_notified.add(id) || !app.settings.notifications) return;
    unawaited(Native.notify(id.hashCode & 0xffff, title, body));
  }

  void setStatus(String s) {
    _status = s;
    if (online) unawaited(_beat());
  }

  Future<void> _beat() async {
    if (fb.session == null) return;
    final s = app.settings.showOnline ? _status : 'off';
    await fb.put('presence/${fb.uid}', {'st': s, 'at': Firebase.timestamp}).catchError((Object _) => null);
  }

  void pause() {
    _presence?.cancel();
    if (online) {
      unawaited(fb.put('presence/${fb.uid}', {'st': 'off', 'at': Firebase.timestamp}).catchError((Object _) => null));
    }
  }

  void resume() {
    if (!online) {
      unawaited(retry());
      return;
    }
    for (final w in _watches) {
      w.kick();
    }
    _presence?.cancel();
    _presence = Timer.periodic(const Duration(seconds: 50), (_) {
      unawaited(_beat());
      unawaited(_refreshPresence());
    });
    unawaited(_beat());
  }

  // ------------------------------------------------------------ Profil

  void pushProfileSoon() {
    if (!online) return;
    _push?.cancel();
    _push = Timer(const Duration(seconds: 2), () => unawaited(_pushNow()));
  }

  Future<void> _pushNow() async {
    if (!online) return;
    final p = app.profile;
    if (p.updatedAt == 0) p.updatedAt = DateTime.now().millisecondsSinceEpoch;
    try {
      await fb.put('private/${fb.uid}', jsonEncode(p.toJson()));
      await fb.put('users/${fb.uid}', _public(cloudName));
      _syncedAt = p.updatedAt;
      app.store('cloud', {'at': _syncedAt});
    } on FirebaseFailure {
      _push = Timer(const Duration(seconds: 30), () => unawaited(_pushNow()));
    }
  }

  Future<PublicProfile?> profileOf(String uid) async {
    final j = await fb.get('users/$uid');
    return j is Map ? PublicProfile(uid, j) : null;
  }

  /// Export lisible de toutes les données du joueur.
  String exportData() => const JsonEncoder.withIndent('  ').convert({
    'app': Brand.name,
    'playerId': pid,
    'email': email,
    'friends': [for (final f in friends.values) f.profile.name],
    'blocked': blocked.values.toList(),
    'profile': app.profile.toJson(),
  });

  Future<void> _wipe() async {
    final uid = fb.uid, now = DateTime.now();
    await fb.update('', {
      for (final f in friends.keys) ...{'friends/$uid/$f': null, 'friends/$f/$uid': null},
      for (final r in requests.keys) 'requests/$uid/$r': null,
      for (final b in ['all', 'rating', weekKey(now), monthKey(now), seasonKey(now)]) 'boards/$b/$uid': null,
      'blocks/$uid': null, 'push/$uid': null, 'inbox/$uid': null, 'private/$uid': null, 'presence/$uid': null, 'clock/$uid': null, 'users/$uid': null, //
      if (cloudName.isNotEmpty) 'names/${cloudName.toLowerCase()}': null,
    });
  }

  /// Efface tout ce que le jeu sait du joueur. L'identité Google ou e-mail sert aussi à d'autres
  /// applications du même projet Firebase : seule celle d'un invité est supprimée.
  Future<String?> deleteAccount() async {
    if (fb.session == null) return null;
    try {
      await _wipe();
      guest ? await fb.deleteAuthAccount() : fb.signOut();
      return null;
    } on FirebaseFailure catch (e) {
      return e.code;
    }
  }

  Future<void> signOut() async {
    await push.unregister();
    fb.signOut();
  }

  // ------------------------------------------------------------ Amis

  Future<void> _loadFriends(dynamic v) async {
    final ids = _map(v).keys.toList();
    final next = <String, Friend>{};
    await Future.wait([
      for (final id in ids.take(100))
        profileOf(id).then((p) {
          if (p != null) next[id] = Friend(p)..unread = friends[id]?.unread ?? 0;
        }, onError: (Object _) {}),
    ]);
    friends = next;
    notifyListeners();
    await _refreshPresence();
  }

  Future<void> _refreshPresence() async {
    await Future.wait([
      for (final f in friends.values)
        fb.get('presence/${f.profile.uid}').then((p) {
          final fresh = p is Map && fb.serverNow - (p['at'] as int? ?? 0) < 120000;
          f.status = fresh ? '${p['st']}' : 'off';
        }, onError: (Object _) {}),
    ]);
    notifyListeners();
  }

  Future<List<PublicProfile>> search(String text) async {
    final q = text.trim().toLowerCase();
    if (q.length < 2) return [];
    final v = await fb.get(
      'names',
      query: {
        'orderBy': r'"$key"', 'startAt': '"$q"', 'endAt': '"$q"', 'limitToFirst': '12', //
      },
    );
    final ids = _map(v).values.where((u) => u != fb.uid).toList();
    final l = await Future.wait([for (final u in ids) profileOf('$u')]);
    return l.nonNulls.toList();
  }

  Future<String?> _try(Future<void> Function() f) async {
    try {
      await f();
      return null;
    } on FirebaseFailure catch (e) {
      return e.code;
    }
  }

  Future<String?> request(String uid) => _try(() async {
    await fb.put('requests/$uid/${fb.uid}', {'n': cloudName, 'at': Firebase.timestamp});
    unawaited(push.send('friend', to: uid));
  });
  Future<String?> accept(String uid) => _try(() async {
    final now = fb.serverNow;
    await fb.update('', {'friends/${fb.uid}/$uid': now, 'friends/$uid/${fb.uid}': now, 'requests/${fb.uid}/$uid': null});
  });
  Future<String?> refuse(String uid) => _try(() => fb.remove('requests/${fb.uid}/$uid'));
  Future<String?> unfriend(String uid) => _try(() => fb.update('', {'friends/${fb.uid}/$uid': null, 'friends/$uid/${fb.uid}': null}));
  Future<String?> block(String uid, String name) => _try(() async {
    await fb.update('', {'blocks/${fb.uid}/$uid': name.substring(0, min(16, name.length)), 'friends/${fb.uid}/$uid': null, 'friends/$uid/${fb.uid}': null, 'requests/${fb.uid}/$uid': null});
  });
  Future<String?> unblock(String uid) => _try(() => fb.remove('blocks/${fb.uid}/$uid'));
  Future<String?> report(String uid, String name, String why) => _try(
    () => fb.push('reports', {
      'by': fb.uid, 'who': uid, 'n': name.substring(0, min(16, name.length)), //
      'why': why.substring(0, min(300, why.length)), 'at': Firebase.timestamp,
    }),
  );
  Future<String?> invite(String uid, String code, [Game? game]) => _try(() async {
    await fb.put('invites/$uid/${fb.uid}', {'c': code, 'n': cloudName, 'at': Firebase.timestamp});
    unawaited(push.send('invite', to: uid, code: code, game: game));
  });
  Future<void> dropInvite(String from) async => _try(() => fb.remove('invites/${fb.uid}/$from'));

  String pairWith(String uid) => ([fb.uid, uid]..sort()).join('_');
  RtdbWatch thread(String uid) => fb.watch('dm/${pairWith(uid)}');
  Future<String?> sendMessage(String uid, String text) => _try(() async {
    await fb.push('dm/${pairWith(uid)}', {
      'f': fb.uid, 'g': uid, 'm': maskInsults(text.substring(0, min(300, text.length))), 'at': Firebase.timestamp, //
    });
    await fb.put('unread/$uid/${fb.uid}', Firebase.timestamp);
  });

  void readThread(String uid, List<String> oldIds) {
    friends[uid]?.unread = 0;
    unawaited(_try(() => fb.remove('unread/${fb.uid}/$uid')));
    if (oldIds.isNotEmpty) {
      unawaited(_try(() => fb.update('dm/${pairWith(uid)}', {for (final i in oldIds) i: null})));
    }
    notifyListeners();
  }

  // ------------------------------------------------------------ Classements

  Future<void> afterGame(GameReport r, {required bool hosted}) async {
    if (!online || !r.online) return;
    final now = DateTime.now(), p = app.profile;
    if (!r.abandoned && r.opponents.isNotEmpty) {
      final gain = (r.players - r.rank) * 4 + (r.won ? 12 : 4);
      for (final b in ['all', seasonKey(now), monthKey(now), weekKey(now)]) {
        await _try(() async {
          final old = await fb.get('boards/$b/${fb.uid}/s');
          await _score(b, (old as int? ?? 0) + gain);
        });
      }
    }
    if (r.ranked) await _try(() => _score('rating', p.rating));
    if (hosted) {
      await _try(() => fb.push('games', {'mode': r.mode, 'n': r.players, 'sec': r.seconds, 'at': Firebase.timestamp}));
    }
  }

  Future<void> _score(String board, int s) => fb.put('boards/$board/${fb.uid}', {
    'n': cloudName, 'av': app.profile.equipped['avatar'], 'lv': app.profile.level, 's': s, 'at': Firebase.timestamp, //
  });

  Future<List<({String uid, String name, String avatar, int level, int score})>> board(String id) async {
    final v = _map(await fb.get('boards/$id', query: {'orderBy': '"s"', 'limitToLast': '100'}));
    return [
      for (final e in v.entries)
        if (e.value is Map) (uid: e.key, name: '${(e.value as Map)['n']}', avatar: '${(e.value as Map)['av']}', level: (e.value as Map)['lv'] as int? ?? 1, score: (e.value as Map)['s'] as int? ?? 0),
    ]..sort((a, b) => b.score.compareTo(a.score));
  }

  int _errors = 0;
  void logError(Object e, StackTrace? s) {
    if (!online || ++_errors > 5) return;
    final m = '$e\n$s';
    unawaited(
      _try(
        () => fb.push('errors', {
          'm': m.substring(0, min(1400, m.length)), 'v': app.version, 'at': Firebase.timestamp, //
        }),
      ),
    );
  }
}
