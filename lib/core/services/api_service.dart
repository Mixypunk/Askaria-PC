import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/song.dart';
import '../models/album.dart';
import 'api_cache_service.dart';
import 'network_quality_service.dart';
import 'resilient_http_client.dart';
import 'server_status.dart';
import 'websocket_service.dart';

/// Paramètres de récupération exposés par `GET /auth/recover/status`.
class AccountRecoveryStatus {
  final bool enabled;
  final int codeTtlMinutes;
  final int minPasswordLength;
  final int requestCooldownSeconds;

  const AccountRecoveryStatus({
    required this.enabled,
    required this.codeTtlMinutes,
    required this.minPasswordLength,
    required this.requestCooldownSeconds,
  });

  factory AccountRecoveryStatus.fromJson(Map<String, dynamic> json) {
    return AccountRecoveryStatus(
      enabled: json['enabled'] == true,
      codeTtlMinutes: _recoveryAsInt(json['code_ttl_minutes'], 15),
      minPasswordLength: _recoveryAsInt(json['min_password_length'], 8),
      requestCooldownSeconds:
          _recoveryAsInt(json['request_cooldown_seconds'], 60),
    );
  }
}

int _recoveryAsInt(dynamic value, int fallback) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse('${value ?? ''}') ?? fallback;
}

class SwingApiService {
  static final SwingApiService _instance = SwingApiService._internal();
  factory SwingApiService() => _instance;
  SwingApiService._internal();

  String _baseUrl = 'https://askaria-music.duckdns.org';
  String? _accessToken;
  String? _refreshToken;
  String? _streamToken;
  DateTime? _streamTokenExpiry;
  Future<String>? _streamTokenInFlight;
  Future<bool>? _refreshInFlight;
  bool _sessionExpiryNotified = false;
  int _authGeneration = 0;
  bool _canDownload = false;

  /// Dossier racine des fichiers hors ligne (initialisé par [initOfflineDir]).
  String? offlineDirPath;

  final ResilientHttpClient _client = ResilientHttpClient();

  /// Dernière erreur rencontrée par [downloadTrack] (affichée par l'UI).
  String? lastDownloadError;

  /// Hashes dont le téléchargement hors ligne doit être interrompu.
  final Set<String> _cancelledDownloads = {};

  static const Duration _streamTokenMargin = Duration(minutes: 2);

  /// Incrémenté quand la session est définitivement rejetée (refresh
  /// impossible). `main.dart` écoute et renvoie vers l'écran de connexion.
  static final ValueNotifier<int> sessionExpired = ValueNotifier<int>(0);

  String get baseUrl => _baseUrl;
  void setCustomBaseUrl(String url) {
    if (url.isEmpty) return;
    _baseUrl = url.endsWith('/') ? url.substring(0, url.length - 1) : url;
    ServerStatus.instance.configure(_baseUrl);
  }

  bool get isLoggedIn => _accessToken != null;
  bool get canDownload => _canDownload;

  // Headers avec Bearer token (format utilisé par l'app officielle)
  Map<String, String> get _headers => {
    'Content-Type': 'application/json',
    if (_accessToken != null) 'Authorization': 'Bearer $_accessToken',
  };

  /// Retourne un token court (15 min) dédié au streaming audio.
  /// Évite d'exposer l'access token principal dans les URLs.
  /// Un seul appel réseau est effectué même si plusieurs titres demandent
  /// le token en parallèle.
  Future<String> _getStreamToken() {
    final existing = _streamTokenInFlight;
    if (existing != null) return existing;
    final future = _fetchStreamToken();
    _streamTokenInFlight = future;
    return future.whenComplete(() {
      if (identical(_streamTokenInFlight, future)) _streamTokenInFlight = null;
    });
  }

  bool get _hasValidStreamToken =>
      _streamToken != null &&
      _streamToken!.isNotEmpty &&
      _streamTokenExpiry != null &&
      _streamTokenExpiry!.isAfter(DateTime.now());

  void _invalidateStreamToken() {
    _streamToken = null;
    _streamTokenExpiry = null;
  }

  /// Nouvelle session (login, appairage) : purge les jetons média en cache
  /// et réarme la notification d'expiration.
  void _onNewSession() {
    _sessionExpiryNotified = false;
    _invalidateStreamToken();
    _streamTokenInFlight = null;
    _refreshInFlight = null;
    _authGeneration++;
  }

  Future<String> _fetchStreamToken() async {
    if (_accessToken == null) return '';
    if (_hasValidStreamToken) return _streamToken!;
    final generation = _authGeneration;
    final now = DateTime.now();
    try {
      // Pas de cache disque pour les jetons média : une réponse périmée ne
      // doit jamais être resservie hors ligne.
      final r = await _authedRequest(
        () => _client.get(
          Uri.parse('$_baseUrl/auth/stream-token'),
          headers: _headers,
        ),
      );
      if (r.statusCode == 200) ServerStatus.instance.markOnline();
      if (r.statusCode == 200 && generation == _authGeneration) {
        final data = json.decode(r.body);
        final token = data['stream_token']?.toString();
        if (token != null && token.isNotEmpty) {
          final rawExpires = data['expires_in'];
          final expiresIn = rawExpires is num
              ? rawExpires.toInt()
              : int.tryParse('${rawExpires ?? ''}') ?? 900;
          final lifetime = Duration(seconds: expiresIn > 0 ? expiresIn : 900);
          // Marge de sécurité pour ne jamais utiliser un jeton sur le point
          // d'expirer (réduite si le serveur renvoie une durée très courte).
          final margin = lifetime > _streamTokenMargin
              ? _streamTokenMargin
              : Duration(seconds: lifetime.inSeconds ~/ 2);
          _streamToken = token;
          _streamTokenExpiry = now.add(lifetime - margin);
          return token;
        }
      }
    } catch (e) {
      if (_isNetworkError(e)) ServerStatus.instance.markOffline();
    }
    // Aucun repli sur l'access token : il ne doit JAMAIS apparaître dans une
    // URL. Le cas échéant les lectures s'authentifient par l'en-tête
    // Authorization (`authHeaders`).
    if (generation == _authGeneration) {
      _invalidateStreamToken();
    }
    return '';
  }

  // ── SETTINGS ───────────────────────────────────────────────────────────
  static const _secureStorage = FlutterSecureStorage();

  Future<void> loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    _baseUrl = prefs.getString('server_url') ?? 'https://askaria-music.duckdns.org';
    if (_baseUrl.endsWith('/')) _baseUrl = _baseUrl.substring(0, _baseUrl.length - 1);
    ServerStatus.instance.configure(_baseUrl);
    _accessToken  = await _secureStorage.read(key: 'access_token');
    _refreshToken = await _secureStorage.read(key: 'refresh_token');
    // Migration depuis SharedPreferences (ancienne version)
    if (_accessToken == null) {
      final legacyAccess = prefs.getString('access_token');
      if (legacyAccess != null) {
        _accessToken = legacyAccess;
        _refreshToken = _refreshToken ?? prefs.getString('refresh_token');
        await _storeTokens(_accessToken!, _refreshToken);
        await prefs.remove('access_token');
        await prefs.remove('refresh_token');
      }
    }
    if (_refreshToken == null) {
      final legacyRefresh = prefs.getString('refresh_token');
      if (legacyRefresh != null) {
        _refreshToken = legacyRefresh;
        await _secureStorage.write(key: 'refresh_token', value: legacyRefresh);
        await prefs.remove('refresh_token');
      }
    }
    _sessionExpiryNotified = false;
    _invalidateStreamToken();
  }

  Future<bool> saveUrl(String url) async {
    final trimmed = url.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(trimmed);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
      return false;
    }
    _baseUrl = trimmed;
    ServerStatus.instance.configure(_baseUrl);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('server_url', _baseUrl);
    return true;
  }

  Future<void> _storeTokens(String access, String? refresh) async {
    _accessToken = access;
    _refreshToken = refresh;
    await _secureStorage.write(key: 'access_token', value: access);
    if (refresh != null) {
      await _secureStorage.write(key: 'refresh_token', value: refresh);
    } else {
      await _secureStorage.delete(key: 'refresh_token');
    }
  }

  // ── AUTH ───────────────────────────────────────────────────────────────
  Future<bool> login(String username, String password) async {
    try {
      final response = await http.post(
        Uri.parse('$_baseUrl/auth/login'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({'username': username, 'password': password}),
      ).timeout(const Duration(seconds: 10));

      if (response.statusCode == 429) {
        final retryAfter = response.headers['retry-after'] ?? '60';
        throw Exception('Trop de tentatives. Réessayez dans $retryAfter secondes.');
      }

      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        // L'app officielle utilise "accesstoken" (sans underscore)
        final token = data['accesstoken'] ?? data['access_token'] ?? data['token'];
        if (token != null) {
          final user = data['user'];
          _canDownload =
              user is Map && user['can_download'] == true;
          await _storeTokens(token.toString(), 
            (data['refreshtoken'] ?? data['refresh_token'])?.toString());
          _onNewSession();
          unawaited(_getStreamToken());
          return true;
        }
      }
      return false;
    } on TimeoutException {
      debugPrint('Login timeout — serveur inaccessible');
      return false;
    } catch (e) {
      debugPrint('Login error: $e');
      if (e is Exception && e.toString().contains('Trop de tentatives')) {
        rethrow;
      }
      return false;
    }
  }

  // ── CONNEXION RAPIDE (code 6 chiffres, même flux que la TV) ────────────
  /// Demande un code à 6 chiffres (`POST /auth/tv/code`), comme la
  /// connexion rapide TV. Le code est ensuite validé depuis l'app mobile
  /// (`POST /auth/tv/confirm`) puis récupéré par [pollTvPair].
  Future<String> createTvPairCode() async {
    http.Response response;
    try {
      response = await http.post(
        Uri.parse('$_baseUrl/auth/tv/code'),
        headers: {'Content-Type': 'application/json'},
      ).timeout(const Duration(seconds: 10));
    } on TimeoutException {
      ServerStatus.instance.markOffline();
      throw Exception('Serveur injoignable. Vérifiez votre connexion.');
    } on SocketException {
      ServerStatus.instance.markOffline();
      throw Exception('Serveur injoignable. Vérifiez votre connexion.');
    } on http.ClientException {
      ServerStatus.instance.markOffline();
      throw Exception('Serveur injoignable. Vérifiez votre connexion.');
    }

    final data = _recoveryJson(response);
    if (response.statusCode == 200) {
      ServerStatus.instance.markOnline();
      final code = data['code']?.toString();
      if (code != null && code.isNotEmpty) return code;
      throw Exception('Réponse du serveur invalide.');
    }
    if (response.statusCode == 429) {
      throw Exception(data['detail']?.toString() ??
          'Trop de demandes. Attendez 60 secondes.');
    }
    if (response.statusCode == 404) {
      throw Exception(
          'Connexion rapide indisponible sur ce serveur. Utilisez le mot de passe.');
    }
    throw Exception(data['detail']?.toString() ??
        'Erreur serveur (HTTP ${response.statusCode}).');
  }

  /// Interroge l'état d'un code de connexion rapide (`GET /auth/tv/poll`).
  ///
  /// Retourne `null` tant que le code est en attente (ou en cas d'erreur
  /// réseau transitoire, pour laisser le polling réessayer). Dès que l'app
  /// mobile a validé le code, les jetons sont enregistrés et la session est
  /// prête : la méthode retourne la réponse du serveur.
  /// Lève une [Exception] si le code est expiré ou invalide (HTTP 410).
  Future<Map<String, dynamic>?> pollTvPair(String code) async {
    http.Response response;
    try {
      final uri = Uri.parse('$_baseUrl/auth/tv/poll')
          .replace(queryParameters: {'code': code});
      response = await http
          .get(uri, headers: {'Content-Type': 'application/json'})
          .timeout(const Duration(seconds: 8));
    } catch (e) {
      if (_isNetworkError(e)) ServerStatus.instance.markOffline();
      return null;
    }

    if (response.statusCode == 200) {
      ServerStatus.instance.markOnline();
      final data = _recoveryJson(response);
      if (data['status'] == 'approved') {
        final token =
            data['accesstoken'] ?? data['access_token'] ?? data['token'];
        if (token == null) {
          throw Exception('Réponse du serveur invalide.');
        }
        final user = data['user'];
        _canDownload = user is Map && user['can_download'] == true;
        await _storeTokens(
          token.toString(),
          (data['refreshtoken'] ?? data['refresh_token'])?.toString(),
        );
        _onNewSession();
        unawaited(_getStreamToken());
        return data;
      }
      return null; // pending
    }
    if (response.statusCode == 410 || response.statusCode == 404) {
      final data = _recoveryJson(response);
      throw Exception(data['detail']?.toString() ??
          'Code expiré. Générez-en un nouveau.');
    }
    return null;
  }

  // QR Code: GET /auth/pair?code={code}
  Future<bool> pairWithCode(String serverUrl, String code) async {
    final trimmed = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(trimmed);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
      return false;
    }
    await saveUrl(trimmed);
    try {
      final pairUri = uri.replace(
        path: '${uri.path}/auth/pair'.replaceAll('//', '/'),
        queryParameters: {'code': code},
      );
      final response = await http.get(pairUri).timeout(const Duration(seconds: 10));
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final token = data['accesstoken'] ?? data['access_token'] ?? data['token'];
        if (token != null) {
          final user = data['user'];
          _canDownload = user is Map && user['can_download'] == true;
          await _storeTokens(token.toString(),
            (data['refreshtoken'] ?? data['refresh_token'])?.toString());
          _onNewSession();
          unawaited(_getStreamToken());
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  // ── RÉCUPÉRATION DE COMPTE ─────────────────────────────────────────────
  Map<String, dynamic> _recoveryJson(http.Response r) {
    try {
      final decoded = json.decode(r.body);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    return {};
  }

  /// Récupère la configuration de récupération du serveur.
  /// Retourne `null` si le serveur est injoignable (état inconnu).
  Future<AccountRecoveryStatus?> fetchAccountRecoveryStatus() async {
    try {
      final r = await _client
          .get(Uri.parse('$_baseUrl/auth/recover/status'))
          .timeout(const Duration(seconds: 8));
      if (r.statusCode == 200) {
        return AccountRecoveryStatus.fromJson(_recoveryJson(r));
      }
    } catch (_) {}
    return null;
  }

  /// Indique si le serveur a configuré l'envoi d'emails.
  /// Retourne `null` si le serveur est injoignable (état inconnu).
  Future<bool?> isAccountRecoveryEnabled() async {
    final status = await fetchAccountRecoveryStatus();
    return status?.enabled;
  }

  /// Demande l'envoi du nom d'utilisateur + code de réinitialisation.
  ///
  /// Retourne le message générique du serveur. Lève une [Exception] avec un
  /// message lisible en cas d'erreur (email invalide, trop de demandes, etc.).
  Future<String> requestAccountRecovery(String email) async {
    http.Response r;
    try {
      r = await _client.post(
        Uri.parse('$_baseUrl/auth/recover'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({'email': email.trim()}),
      ).timeout(const Duration(seconds: 20));
    } on TimeoutException {
      throw Exception('Serveur injoignable. Vérifiez votre connexion.');
    } on SocketException {
      throw Exception('Serveur injoignable. Vérifiez votre connexion.');
    } on http.ClientException {
      throw Exception('Serveur injoignable. Vérifiez votre connexion.');
    }

    final data = _recoveryJson(r);
    if (r.statusCode == 200) {
      return data['message']?.toString() ??
          'Si un compte est associé à cette adresse, un email vient d\'être envoyé.';
    }
    if (r.statusCode == 503) {
      throw Exception(data['detail']?.toString() ??
          'La récupération par email n\'est pas configurée sur ce serveur.');
    }
    if (r.statusCode == 429) {
      throw Exception(data['detail']?.toString() ??
          'Trop de demandes. Réessayez dans quelques minutes.');
    }
    throw Exception(data['detail']?.toString() ??
        'Impossible d\'envoyer la demande (HTTP ${r.statusCode}).');
  }

  /// Vérifie le code reçu par email et définit le nouveau mot de passe.
  ///
  /// En cas de succès, les nouveaux jetons sont enregistrés : l'utilisateur
  /// est directement connecté.
  Future<bool> resetPasswordWithCode({
    required String email,
    required String code,
    required String newPassword,
  }) async {
    http.Response r;
    try {
      r = await _client.post(
        Uri.parse('$_baseUrl/auth/reset-password'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({
          'email': email.trim(),
          'code': code.trim().replaceAll(' ', ''),
          'new_password': newPassword,
        }),
      ).timeout(const Duration(seconds: 25));
    } on TimeoutException {
      throw Exception('Serveur injoignable. Vérifiez votre connexion.');
    } on SocketException {
      throw Exception('Serveur injoignable. Vérifiez votre connexion.');
    } on http.ClientException {
      throw Exception('Serveur injoignable. Vérifiez votre connexion.');
    }

    final data = _recoveryJson(r);
    if (r.statusCode == 200) {
      final token =
          data['accesstoken'] ?? data['access_token'] ?? data['token'];
      if (token == null) {
        throw Exception('Réponse du serveur invalide.');
      }
      final u = data['user'];
      _canDownload = u is Map && u['can_download'] == true;
      await _storeTokens(
        token.toString(),
        (data['refreshtoken'] ?? data['refresh_token'])?.toString(),
      );
      _onNewSession();
      unawaited(_getStreamToken());
      return true;
    }
    if (r.statusCode == 429) {
      throw Exception(data['detail']?.toString() ??
          'Trop de tentatives. Réessayez dans quelques minutes.');
    }
    throw Exception(data['detail']?.toString() ??
        'Code invalide ou expiré. Demandez un nouveau code.');
  }

  Future<void> logout() async {
    try {
      // 1. Invalider la session côté serveur
      if (_accessToken != null) {
        await http.post(
          Uri.parse('$_baseUrl/auth/logout'),
          headers: _headers,
        ).timeout(const Duration(seconds: 4));
      }
    } catch (_) {}

    // 2. Déconnecter la session temps réel WebSocket
    try {
      WebSocketService.instance.disconnect();
    } catch (_) {}

    // 3. Purger les tokens et états locaux
    _accessToken = null;
    _refreshToken = null;
    _invalidateStreamToken();
    _streamTokenInFlight = null;
    _refreshInFlight = null;
    _authGeneration++;
    _sessionExpiryNotified = false;
    _canDownload = false;
    await _secureStorage.delete(key: 'access_token');
    await _secureStorage.delete(key: 'refresh_token');
  }

  // GET /auth/pair/code
  Future<Map<String, dynamic>?> getPairCode() async {
    try {
      final r = await _authedGet(Uri.parse('$_baseUrl/auth/pair/code'));
      if (r.statusCode == 200) {
        return json.decode(r.body) as Map<String, dynamic>;
      }
    } catch (_) {}
    return null;
  }

  // ── Refresh token automatique ────────────────────────────────────────
  /// Un seul refresh à la fois : plusieurs requêtes qui reçoivent 401 en
  /// parallèle ne doivent pas déclencher plusieurs rotations du refresh token.
  Future<bool> _refreshAccessToken({String? staleToken}) {
    // Une autre requête a déjà renouvelé l'access token pendant que celle-ci
    // était en vol : inutile de refaire une rotation du refresh token.
    if (staleToken != null && _accessToken != null && _accessToken != staleToken) {
      return Future.value(true);
    }
    final existing = _refreshInFlight;
    if (existing != null) return existing;
    final future = _doRefreshAccessToken();
    _refreshInFlight = future;
    return future.whenComplete(() {
      if (identical(_refreshInFlight, future)) _refreshInFlight = null;
    });
  }

  Future<bool> _doRefreshAccessToken() async {
    final refreshToken = _refreshToken;
    if (refreshToken == null) return false;
    try {
      final r = await http.post(
        Uri.parse('$_baseUrl/auth/refresh'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({'token': refreshToken}),
      ).timeout(const Duration(seconds: 8));
      if (r.statusCode == 200) {
        final data = json.decode(r.body);
        final token = data['accesstoken'] ?? data['access_token'] ?? data['token'];
        if (token != null) {
          // Le serveur fait tourner le refresh token : conserver le nouveau.
          final newRefresh =
              (data['refreshtoken'] ?? data['refresh_token'])?.toString();
          await _storeTokens(token.toString(), newRefresh ?? refreshToken);
          return true;
        }
      }
    } catch (e) {
      debugPrint('Error refreshing token: $e');
    }
    return false;
  }

  /// La session est définitivement invalide (refresh impossible) : purge les
  /// jetons en mémoire et prévient l'UI pour revenir à l'écran de connexion.
  void _notifySessionExpired() {
    if (_sessionExpiryNotified || _accessToken == null) return;
    _sessionExpiryNotified = true;
    _accessToken = null;
    _refreshToken = null;
    _canDownload = false;
    _invalidateStreamToken();
    _streamTokenInFlight = null;
    _authGeneration++;
    sessionExpired.value++;
  }

  /// Exécute une requête authentifiée avec un retry unique après refresh sur
  /// 401. `staleToken` fige le token utilisé pour la première tentative afin
  /// qu'une requête concurrente ne relance pas /auth/refresh inutilement.
  Future<http.Response> _authedRequest(
      Future<http.Response> Function() send) async {
    final usedToken = _accessToken;
    var r = await send();
    if (r.statusCode == 401) {
      final refreshed = await _refreshAccessToken(staleToken: usedToken);
      if (refreshed) {
        r = await send();
      }
      if (r.statusCode == 401) _notifySessionExpired();
    }
    return r;
  }

  /// Vrai si l'exception traduit une panne réseau (serveur injoignable).
  static bool _isNetworkError(Object e) =>
      e is SocketException ||
      e is TimeoutException ||
      e is http.ClientException;

  // Requête GET avec retry automatique si 401, cache hors-ligne et suivi de
  // l'état du serveur.
  Future<http.Response> _authedGet(Uri uri) async {
    final url = uri.toString();
    try {
      final r = await _authedRequest(
        () => _client.get(uri, headers: _headers),
      );
      if (r.statusCode == 200) {
        ServerStatus.instance.markOnline();
        unawaited(ApiCacheService.instance.saveResponse(url, r.body));
      }
      return r;
    } catch (e) {
      if (_isNetworkError(e)) {
        ServerStatus.instance.markOffline();
        // Mode hors-ligne : resservir la dernière réponse connue si possible.
        final cached = await ApiCacheService.instance.getCachedResponse(url);
        if (cached != null) {
          return http.Response(cached, 200,
              headers: {'content-type': 'application/json; charset=utf-8'});
        }
      }
      rethrow;
    }
  }

  // Requête POST avec retry automatique si 401
  Future<http.Response> _authedPost(Uri uri, {Object? body}) async {
    try {
      final r = await _authedRequest(
        () => _client.post(uri, headers: _headers, body: body),
      );
      ServerStatus.instance.markOnline();
      return r;
    } catch (e) {
      if (_isNetworkError(e)) ServerStatus.instance.markOffline();
      rethrow;
    }
  }

  Future<http.Response> _authedPatch(Uri uri, {Object? body}) async {
    try {
      final r = await _authedRequest(
        () => _client.patch(uri, headers: _headers, body: body),
      );
      ServerStatus.instance.markOnline();
      return r;
    } catch (e) {
      if (_isNetworkError(e)) ServerStatus.instance.markOffline();
      rethrow;
    }
  }

  Future<bool> checkAuth() async {
    // Pas de token du tout → login obligatoire
    if (_accessToken == null) return false;
    try {
      final response = await _authedGet(Uri.parse('$_baseUrl/auth/user'))
          .timeout(const Duration(seconds: 6));
      if (response.statusCode == 200) {
        try {
          final data = json.decode(response.body);
          if (data is Map && data['can_download'] != null) {
            _canDownload = data['can_download'] == true;
          }
        } catch (_) {}
        if (!_hasValidStreamToken) unawaited(_getStreamToken());
        return true;
      }
      return false;
    } on TimeoutException catch (_) {
      // Timeout = serveur inaccessible mais token présent → mode offline
      debugPrint('checkAuth timeout — mode offline');
      return true;
    } catch (_) {
      // Toute autre erreur réseau (SocketException, etc.) → mode offline si token présent
      debugPrint('checkAuth network error — mode offline');
      return true;
    }
  }

  // Récupère les utilisateurs disponibles sur le serveur (avant login)
  Future<List<String>> getUsers(String serverUrl) async {
    try {
      final url = serverUrl.endsWith('/') ? serverUrl.substring(0, serverUrl.length - 1) : serverUrl;
      final response = await http.get(
        Uri.parse('$url/auth/users'),
      ).timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final users = data['users'] ?? data['items'] ?? (data is List ? data : []);
        return (users as List).map((u) => (u['username'] ?? u['name'] ?? '').toString()).toList();
      }
    } catch (_) {}
    return [];
  }

  // ── SONGS (POST /folder) ───────────────────────────────────────────────
  Future<List<Song>> getSongs({int start = 0, int limit = 500}) async {
    final uri = Uri.parse('$_baseUrl/folder');
    final body = json.encode({
      'folder': '/music/',
      'start': start,
      'limit': limit,
    });
    // POST de lecture : réponse mise en cache pour rester consultable hors
    // ligne (contrairement aux POST de mutation).
    final cacheKey = '$uri?start=$start&limit=$limit';
    List<Song> parse(String raw) {
      final data = json.decode(raw);
      final items = data['tracks'] ?? [];
      return (items as List).map((e) => Song.fromJson(e)).toList();
    }

    try {
      final response = await _authedPost(uri, body: body);
      if (response.statusCode != 200) return [];
      unawaited(ApiCacheService.instance.saveResponse(cacheKey, response.body));
      return parse(response.body);
    } catch (e) {
      if (_isNetworkError(e)) {
        final cached =
            await ApiCacheService.instance.getCachedResponse(cacheKey);
        if (cached != null) {
          try {
            return parse(cached);
          } catch (_) {}
        }
      }
      debugPrint('getSongs error: $e');
      return [];
    }
  }

  /// Récupère **toute** la bibliothèque en enchaînant les pages.
  ///
  /// Les endpoints plafonnent à `limit` (souvent 500) : sans pagination, une
  /// bibliothèque plus grande était silencieusement tronquée. La boucle
  /// s'arrête dès qu'une page est incomplète, qu'un hash est déjà connu
  /// (serveur ignorant `start`) ou après [maxPages] (garde-fou).
  Future<List<Song>> getAllSongs({int pageSize = 500, int maxPages = 40}) async {
    final all = <Song>[];
    final seen = <String>{};
    for (var page = 0; page < maxPages; page++) {
      final batch = await getSongs(start: all.length, limit: pageSize);
      var added = 0;
      for (final s in batch) {
        if (seen.add(s.hash)) {
          all.add(s);
          added++;
        }
      }
      if (batch.length < pageSize || added == 0) break;
    }
    return all;
  }

  Future<List<Album>> getAllAlbums({int pageSize = 200, int maxPages = 40}) async {
    final all = <Album>[];
    final seen = <String>{};
    for (var page = 0; page < maxPages; page++) {
      final batch = await getAlbums(start: all.length, limit: pageSize);
      var added = 0;
      for (final a in batch) {
        if (seen.add(a.hash)) {
          all.add(a);
          added++;
        }
      }
      if (batch.length < pageSize || added == 0) break;
    }
    return all;
  }

  Future<List<Artist>> getAllArtists({int pageSize = 500, int maxPages = 40}) async {
    final all = <Artist>[];
    final seen = <String>{};
    for (var page = 0; page < maxPages; page++) {
      final batch = await getArtists(start: all.length, limit: pageSize);
      var added = 0;
      for (final a in batch) {
        if (seen.add(a.hash)) {
          all.add(a);
          added++;
        }
      }
      if (batch.length < pageSize || added == 0) break;
    }
    return all;
  }

  // ── SEARCH ─────────────────────────────────────────────────────────────
  Future<List<Song>> searchSongs(String query) async {
    try {
      final uri = Uri.parse('$_baseUrl/search/').replace(
        queryParameters: {'q': query, 'limit': '-1', 'itemtype': 'tracks'},
      );
      final response = await _authedGet(uri);
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final tracks = data['tracks'] ?? data['results'] ?? (data is List ? data : []);
        return (tracks as List).map((e) => Song.fromJson(e)).toList();
      }
    } catch (_) {}
    return [];
  }

  Future<Map<String, dynamic>> searchTop(String query) async {
    try {
      final uri = Uri.parse('$_baseUrl/search/top').replace(
        queryParameters: {'q': query, 'limit': '5'},
      );
      final response = await _authedGet(uri);
      if (response.statusCode == 200) {
        return json.decode(response.body) as Map<String, dynamic>;
      }
    } catch (_) {}
    return {};
  }

  Future<List<Song>> searchDeezer(String query) async {
    try {
      final uri = Uri.parse('$_baseUrl/downloader/deezer/search').replace(
        queryParameters: {'q': query, 'limit': '20'},
      );
      final response = await _authedGet(uri);
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        if (data['data'] != null) {
          return (data['data'] as List).map((e) => Song.fromDeezer(e)).toList();
        }
      }
    } catch (_) {}
    return [];
  }

  Future<String?> downloadDeezerTrack(String deezerId) async {
    try {
      final response = await _authedPost(Uri.parse('$_baseUrl/downloader/deezer/$deezerId'));
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        return data['hash'];
      }
    } catch (_) {}
    return null;
  }

  // ── ALBUMS ─────────────────────────────────────────────────────────────
  Future<List<Album>> getAlbums({int start = 0, int limit = 500}) async {
    try {
      final uri = Uri.parse('$_baseUrl/getall/albums').replace(
        queryParameters: {
          'start': '$start',
          'limit': '$limit',
          'sortby': 'created_date',
          'reverse': '1',
        },
      );
      final response = await _authedGet(uri);
      if (response.statusCode != 200) return [];
      final data = json.decode(response.body);
      final items = data['items'] ?? data['albums'] ?? (data is List ? data : []);
      return (items as List).map((e) => Album.fromJson(e)).toList();
    } catch (e) {
      debugPrint('getAlbums error: $e');
      return [];
    }
  }

  // POST /album avec {albumhash: hash}
  Future<List<Song>> getAlbumTracks(String albumHash) async {
    try {
      final response = await _authedGet(Uri.parse('$_baseUrl/album/$albumHash/tracks'));
      if (response.statusCode != 200) return [];
      final data = json.decode(response.body);
      final tracks = data is List ? data : (data['tracks'] ?? []);
      return (tracks as List).map((e) => Song.fromJson(e)).toList();
    } catch (e) {
      debugPrint('getAlbumTracks error: $e');
      return [];
    }
  }

  // ── ARTISTS ────────────────────────────────────────────────────────────
  Future<List<Artist>> getArtists({int start = 0, int limit = 500}) async {
    try {
      final uri = Uri.parse('$_baseUrl/getall/artists').replace(
        queryParameters: {
          'start': '$start',
          'limit': '$limit',
          'sortby': 'name',
          'reverse': '0',
        },
      );
      final response = await _authedGet(uri);
      if (response.statusCode != 200) return [];
      final data = json.decode(response.body);
      final items = data['items'] ?? data['artists'] ?? (data is List ? data : []);
      return (items as List).map((e) => Artist.fromJson(e)).toList();
    } catch (e) {
      debugPrint('getArtists error: $e');
      return [];
    }
  }

  Future<List<Song>> getArtistTracks(String artistHash) async {
    try {
      final response = await _authedGet(Uri.parse('$_baseUrl/artist/$artistHash/tracks'));
      if (response.statusCode != 200) return [];
      final data = json.decode(response.body);
      final tracks = data is List ? data : (data['tracks'] ?? []);
      return (tracks as List).map((e) => Song.fromJson(e)).toList();
    } catch (e) {
      debugPrint('getArtistTracks error: $e');
      return [];
    }
  }

  /// Cherche un artiste par nom — utile quand artistHash est vide
  Future<Artist?> searchArtistByName(String name) async {
    try {
      final data = await searchTop(name);
      final artists = data['artists'] ?? data['top_result']?['artists'] ?? [];
      if (artists is List && artists.isNotEmpty) {
        return Artist.fromJson(artists.first as Map<String, dynamic>);
      }
      // Fallback : chercher dans getArtists
      final all = await getArtists(limit: 500);
      final match = all.where((a) =>
        a.name.toLowerCase() == name.toLowerCase()).toList();
      if (match.isNotEmpty) return match.first;
    } catch (_) {}
    return null;
  }

  Future<List<Album>> getArtistAlbums(String artistHash) async {
    try {
      final response = await _authedGet(
          Uri.parse('$_baseUrl/artist/$artistHash/albums'));
      if (response.statusCode != 200) return [];
      final data = json.decode(response.body);
      final items = data is List ? data : (data['albums'] ?? data['items'] ?? []);
      return (items as List).map((e) => Album.fromJson(e)).toList();
    } catch (_) { return []; }
  }

  // ── PLAYLISTS ──────────────────────────────────────────────────────────
  Future<List<Playlist>> getPlaylists() async {
    try {
      final uri = Uri.parse('$_baseUrl/playlists');
      final response = await _authedGet(uri);
      if (response.statusCode != 200) return [];
      final data = json.decode(response.body);
      // Server returns {"data": [...]}
      final items = data['data'] ?? data['playlists'] ?? data['items'] ?? (data is List ? data : []);
      return (items as List).map((e) => Playlist.fromJson(e)).toList();
    } catch (e) {
      debugPrint('getPlaylists error: $e');
      return [];
    }
  }

  Future<List<Song>> getPlaylistTracks(String playlistId) async {
    try {
      final uri = Uri.parse('$_baseUrl/playlists/$playlistId');
      final response = await _authedGet(uri);
      if (response.statusCode != 200) return [];
      final data = json.decode(response.body);
      // Server returns {info: ..., tracks: [...]}
      final tracks = data['tracks'] ?? (data is List ? data : []);
      return (tracks as List).map((e) => Song.fromJson(e)).toList();
    } catch (e) {
      debugPrint('getPlaylistTracks error: $e');
      return [];
    }
  }

  // ── PLAYLIST CRUD ─────────────────────────────────────────────────────
  /// Créer une nouvelle playlist
  Future<Playlist?> createPlaylist(String name, {String description = '', bool isPublic = false}) async {
    try {
      final r = await _authedPost(
        Uri.parse('$_baseUrl/playlists/new'),
        body: json.encode({'name': name, 'description': description, 'is_public': isPublic}),
      );
      if (r.statusCode == 200 || r.statusCode == 201) {
        final data = json.decode(r.body);
        final pl = data['playlist'] ?? data['data'] ?? data;
        if (pl is Map) return Playlist.fromJson(pl as Map<String, dynamic>);
      }
    } catch (_) {}
    return null;
  }

  /// Renommer / modifier la description d'une playlist
  Future<bool> updatePlaylist(String playlistId,
      {String? name, String? description, bool? isPublic}) async {
    try {
      final body = <String, dynamic>{};
      if (name != null)        body['name']        = name;
      if (description != null) body['description'] = description;
      if (isPublic != null)    body['is_public']   = isPublic;
      final r = await _authedPost(
        Uri.parse('$_baseUrl/playlists/$playlistId/update'),
        body: json.encode(body),
      );
      return r.statusCode == 200;
    } catch (_) { return false; }
  }

  /// Supprimer une playlist
  Future<bool> deletePlaylist(String playlistId) async {
    try {
      final r = await _authedPost(
        Uri.parse('$_baseUrl/playlists/$playlistId/delete'),
        body: json.encode({}),
      );
      return r.statusCode == 200;
    } catch (_) { return false; }
  }

  /// Ajouter des titres à une playlist
  Future<bool> addTracksToPlaylist(
      String playlistId, List<String> trackHashes) async {
    try {
      final r = await _authedPost(
        Uri.parse('$_baseUrl/playlists/$playlistId/add'),
        body: json.encode({'trackhashes': trackHashes}),
      );
      return r.statusCode == 200;
    } catch (_) { return false; }
  }

  /// Retirer un titre d'une playlist (par index dans la liste)
  Future<bool> removeTrackFromPlaylist(
      String playlistId, String trackHash, int index) async {
    try {
      final r = await _authedPost(
        Uri.parse('$_baseUrl/playlists/$playlistId/remove'),
        body: json.encode({'trackhash': trackHash, 'index': index}),
      );
      return r.statusCode == 200;
    } catch (_) { return false; }
  }

  /// Réordonner les titres d'une playlist
  Future<bool> reorderPlaylist(
      String playlistId, int oldIndex, int newIndex) async {
    try {
      final r = await _authedPost(
        Uri.parse('$_baseUrl/playlists/$playlistId/reorder'),
        body: json.encode({'old_index': oldIndex, 'new_index': newIndex}),
      );
      return r.statusCode == 200;
    } catch (_) { return false; }
  }

  // ── LYRICS ─────────────────────────────────────────────────────────────
  Future<Map<String, dynamic>?> getLyrics(String trackHash, {String? filepath}) async {
    try {
      final response = await _authedPost(
        Uri.parse('$_baseUrl/lyrics'),
        body: json.encode({
          'trackhash': trackHash,
        }),
      );
      if (response.statusCode != 200) return null;
      final data = json.decode(response.body);
      if (data['error'] != null) return null;
      return data; // {lyrics: str, synced: bool, copyright: str}
    } catch (_) {
      return null;
    }
  }

  // ── STREAM / IMAGES ────────────────────────────────────────────────────
  /// Convertit la qualité choisie en paramètre `bitrate` du endpoint legacy.
  /// `0` = fichier original sans transcodage (FLAC/WAV/AIFF conservés tels
  /// quels).
  static String bitrateForQuality(String quality) {
    switch (quality) {
      case 'low':
        return '128';
      case 'medium':
        return '192';
      case 'lossless':
        return '0';
      default:
        return '320';
    }
  }

  // Format officiel: {baseUrl}file/{trackhash}/legacy
  // Utilise le stream token (courte durée) plutôt que l'access token
  Future<String> buildStreamUrl(String trackHash,
      {String? filepath, String? quality}) async {
    final effectiveQuality =
        quality ?? NetworkQualityService.instance.currentQuality;
    final bitrate = bitrateForQuality(effectiveQuality);
    final token = await _getStreamToken();
    final path = (filepath != null && filepath.isNotEmpty)
        ? 'filepath=${Uri.encodeComponent(filepath)}&'
        : '';
    final auth = token.isEmpty ? '' : '&token=$token';
    return '$_baseUrl/file/$trackHash/legacy?${path}bitrate=$bitrate$auth';
  }

  // Compatibilité sync (utilisé dans les endroits qui ne peuvent pas await)
  String getStreamUrl(String trackHash,
      {String? filepath, String? quality}) {
    // Renouvelle proactivement le jeton média en arrière-plan s'il a expiré.
    if (_accessToken != null && !_hasValidStreamToken) {
      unawaited(_getStreamToken());
    }
    final effectiveQuality =
        quality ?? NetworkQualityService.instance.currentQuality;
    final bitrate = bitrateForQuality(effectiveQuality);
    // Jamais de repli sur l'access token en query : s'il n'y a pas de stream
    // token valide, l'URL part sans `token` et l'en-tête Authorization prend
    // le relais.
    final token = _hasValidStreamToken ? _streamToken! : '';
    final path = (filepath != null && filepath.isNotEmpty)
        ? 'filepath=${Uri.encodeComponent(filepath)}&'
        : '';
    final auth = token.isEmpty ? '' : '&token=$token';
    return '$_baseUrl/file/$trackHash/legacy?${path}bitrate=$bitrate$auth';
  }

  // Format officiel: {baseUrl}img/thumbnail/{track.image}
  String getArtworkUrl(String imageHash, {String type = 'track'}) {
    if (imageHash.startsWith('http')) return imageHash;
    return '$_baseUrl/img/artwork/$imageHash';
  }

  String getThumbnailUrl(String imageHash, {String type = 'track'}) {
    if (imageHash.startsWith('http')) return imageHash;
    return '$_baseUrl/img/thumbnail/$imageHash';
  }

  // Headers pour les requêtes image/stream (just_audio, cached_network_image)
  Map<String, String> get authHeaders => {
    if (_accessToken != null) 'Authorization': 'Bearer $_accessToken',
  };

  String? get accessToken => _accessToken;

  // ── FAVOURITES ────────────────────────────────────────────────────────
  Future<bool> toggleFavourite(String trackHash) async {
    try {
      final r = await _authedPost(
        Uri.parse('$_baseUrl/track/favourite'),
        body: json.encode({'trackhash': trackHash}),
      );
      return r.statusCode == 200;
    } catch (_) { return false; }
  }

  Future<List<Song>> getFavourites() async {
    try {
      final r = await _authedGet(Uri.parse('$_baseUrl/favourites'));
      if (r.statusCode != 200) return [];
      final data = json.decode(r.body);
      final list = data['tracks'] ?? data['items'] ?? [];
      return (list as List).map((e) => Song.fromJson(e)).toList();
    } catch (_) { return []; }
  }

  // ── STATISTIQUES ──────────────────────────────────────────────────────────
  Future<Map<String, dynamic>> getStatsOverview() async {
    try {
      final r = await _authedGet(Uri.parse('$_baseUrl/stats/overview'));
      if (r.statusCode == 200) return json.decode(r.body) as Map<String, dynamic>;
    } catch (_) {}
    return {};
  }

  Future<Map<String, dynamic>> getTopTracks({int limit = 10, String period = 'all'}) async {
    try {
      final uri = Uri.parse('$_baseUrl/stats/top-tracks')
          .replace(queryParameters: {'limit': '$limit', 'period': period});
      final r = await _authedGet(uri);
      if (r.statusCode == 200) return json.decode(r.body) as Map<String, dynamic>;
    } catch (_) {}
    return {};
  }

  Future<Map<String, dynamic>> getTopArtists({int limit = 10, String period = 'all'}) async {
    try {
      final uri = Uri.parse('$_baseUrl/stats/top-artists')
          .replace(queryParameters: {'limit': '$limit', 'period': period});
      final r = await _authedGet(uri);
      if (r.statusCode == 200) return json.decode(r.body) as Map<String, dynamic>;
    } catch (_) {}
    return {};
  }

  Future<Map<String, dynamic>> getHistory({int limit = 30}) async {
    try {
      final uri = Uri.parse('$_baseUrl/stats/history')
          .replace(queryParameters: {'limit': '$limit'});
      final r = await _authedGet(uri);
      if (r.statusCode == 200) return json.decode(r.body) as Map<String, dynamic>;
    } catch (_) {}
    return {};
  }

  Future<List<Map<String, dynamic>>> getHeatmap() async {
    try {
      final r = await _authedGet(Uri.parse('$_baseUrl/stats/heatmap'));
      if (r.statusCode == 200) {
        final data = json.decode(r.body) as Map<String, dynamic>;
        return List<Map<String, dynamic>>.from(data['hours'] ?? []);
      }
    } catch (_) {}
    return [];
  }

  Future<List<Map<String, dynamic>>> getDailyStats({int days = 7}) async {
    try {
      final uri = Uri.parse('$_baseUrl/stats/daily')
          .replace(queryParameters: {'days': '$days'});
      final r = await _authedGet(uri);
      if (r.statusCode == 200) {
        final data = json.decode(r.body) as Map<String, dynamic>;
        return List<Map<String, dynamic>>.from(data['items'] ?? []);
      }
    } catch (_) {}
    return [];
  }

  Future<List<Map<String, dynamic>>> getTopGenres() async {
    try {
      final r = await _authedGet(Uri.parse('$_baseUrl/stats/genres'));
      if (r.statusCode == 200) {
        final data = json.decode(r.body) as Map<String, dynamic>;
        return List<Map<String, dynamic>>.from(data['items'] ?? []);
      }
    } catch (_) {}
    return [];
  }

  // ── PROFIL ────────────────────────────────────────────────────────────────
  Future<Map<String, dynamic>> getMyProfile() async {
    try {
      final r = await _authedGet(Uri.parse('$_baseUrl/users/me'));
      if (r.statusCode == 200) return json.decode(r.body) as Map<String, dynamic>;
    } catch (_) {}
    return {};
  }

  Future<Map<String, dynamic>?> updateProfile({
    String? username, String? email, String? birthDate, String? bio,
  }) async {
    try {
      final body = <String, dynamic>{};
      if (username  != null) body['username']   = username;
      if (email     != null) body['email']      = email;
      if (birthDate != null) body['birth_date'] = birthDate;
      if (bio       != null) body['bio']        = bio;
      final r = await _authedPatch(
        Uri.parse('$_baseUrl/users/me'),
        body: json.encode(body),
      );
      if (r.statusCode == 200) return json.decode(r.body) as Map<String, dynamic>;
      final err = json.decode(r.body);
      throw Exception(err['detail'] ?? 'Erreur serveur');
    } catch (e) {
      rethrow;
    }
  }

  Future<void> changePassword(String current, String newPwd) async {
    try {
      final r = await _authedPost(
        Uri.parse('$_baseUrl/users/me/password'),
        body: json.encode({'current_password': current, 'new_password': newPwd}),
      );
      if (r.statusCode != 200) {
        final err = json.decode(r.body);
        throw Exception(err['detail'] ?? 'Erreur changement mot de passe');
      }
    } catch (e) {
      rethrow;
    }
  }

  Future<String?> uploadAvatar(List<int> imageBytes) async {
    try {
      // Avatar upload needs binary content-type, use raw authed request
      final uri = Uri.parse('$_baseUrl/users/me/avatar');
      final r = await _authedRequest(
        () => http.post(
          uri,
          headers: {..._headers, 'Content-Type': 'application/octet-stream'},
          body: imageBytes,
        ).timeout(const Duration(seconds: 30)),
      );
      if (r.statusCode == 200) {
        final data = json.decode(r.body);
        return data['avatar'] as String?;
      }
    } catch (_) {}
    return null;
  }

  String getAvatarUrl(int userId) => '$_baseUrl/users/me/avatar/$userId';



  // ── RADIO ─────────────────────────────────────────────────────────────────
  Future<List<Song>> getRadio(String seedHash, {int limit = 30}) async {
    try {
      final uri = Uri.parse('$_baseUrl/radio/$seedHash')
          .replace(queryParameters: {'limit': '$limit'});
      final r = await _authedGet(uri);
      if (r.statusCode == 200) {
        final data  = json.decode(r.body) as Map<String, dynamic>;
        final items = (data['tracks'] as List?) ?? [];
        return items
            .map((e) => Song.fromJson(e as Map<String, dynamic>))
            .toList();
      }
    } catch (e) {
      debugPrint('getRadio error: $e');
    }
    return [];
  }
  Future<List<double>?> getWaveform(String hash) async {
    try {
      final r = await _authedGet(Uri.parse('$_baseUrl/waveform/$hash'));
      if (r.statusCode == 200) {
        final data = json.decode(r.body) as Map<String, dynamic>;
        final peaks = data['peaks'] as List?;
        return peaks?.map((v) => (v as num).toDouble()).toList();
      }
    } catch (_) {}
    return null;
  }
  // ── TÉLÉCHARGEMENT OFFLINE ───────────────────────────────────────────────────
  /// Marge de sécurité conservée libre sur le disque avant un téléchargement.
  static const int _downloadStorageMargin = 20 * 1024 * 1024;

  String getDownloadUrl(String hash) => '$_baseUrl/download/$hash';

  /// Assainit le hash pour interdire le path traversal (n'autorise que
  /// `[a-zA-Z0-9_-]`). Utilisé pour tous les noms de fichiers hors ligne.
  static String sanitizeHash(String hash) =>
      hash.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');

  String? _cachedAvailableBytes;
  DateTime _availableBytesAt = DateTime.fromMillisecondsSinceEpoch(0);

  bool _legacyOfflineDirChecked = false;

  /// Prépare le dossier hors ligne et mémorise son chemin dans [offlineDirPath].
  ///
  /// Stocké dans `%APPDATA%` (`getApplicationSupportDirectory`) et non dans
  /// `Documents` : Windows Defender « Contrôle des dossiers protégés » bloque
  /// l'écriture dans Documents pour les applications non signées, et OneDrive
  /// n'a pas à synchroniser les fichiers audio hors ligne.
  Future<Directory> ensureOfflineDir() async {
    Directory base;
    try {
      base = await getApplicationSupportDirectory();
    } catch (_) {
      base = await getApplicationDocumentsDirectory();
    }
    final offlineDir =
        Directory('${base.path}${Platform.pathSeparator}offline');
    if (!await offlineDir.exists()) {
      await offlineDir.create(recursive: true);
    }
    if (!_legacyOfflineDirChecked) {
      _legacyOfflineDirChecked = true;
      await _migrateLegacyOfflineDir(offlineDir);
    }
    offlineDirPath = offlineDir.path;
    return offlineDir;
  }

  /// Copie une seule fois les fichiers de l'ancien dossier `Documents/offline`
  /// vers le dossier applicatif. Silencieux en cas d'échec (droits, disque).
  Future<void> _migrateLegacyOfflineDir(Directory target) async {
    try {
      final documents = await getApplicationDocumentsDirectory();
      final legacy =
          Directory('${documents.path}${Platform.pathSeparator}offline');
      if (legacy.path == target.path || !await legacy.exists()) return;
      final existing = <String>{};
      await for (final entity in target.list()) {
        if (entity is File) existing.add(entity.uri.pathSegments.last);
      }
      await for (final entity in legacy.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last;
        if (name.endsWith('.part') || name.endsWith('.tmp')) continue;
        if (existing.contains(name)) continue;
        final destPath = '${target.path}${Platform.pathSeparator}$name';
        try {
          await entity.copy(destPath);
        } catch (_) {
          continue;
        }
        if (name.endsWith('.meta.json')) {
          try {
            final data =
                json.decode(await entity.readAsString()) as Map<String, dynamic>;
            final hash = (data['hash'] ?? '').toString();
            final ext = (data['ext'] ?? '').toString();
            if (hash.isNotEmpty && ext.isNotEmpty) {
              data['filepath'] =
                  '${target.path}${Platform.pathSeparator}$hash.$ext';
              await File(destPath).writeAsString(json.encode(data));
            }
          } catch (_) {}
        }
      }
    } catch (e) {
      debugPrint('offline migration error: $e');
    }
  }

  /// Télécharge via le jeton média dédié (en-tête Authorization, jamais en
  /// query) avec un retry unique si le jeton a expiré (401). Ne retombe
  /// jamais sur l'access token.
  Future<http.StreamedResponse> _sendDownloadRequest(
      Uri uri, int existing) async {
    Future<http.StreamedResponse> attempt() async {
      final streamToken = await _getStreamToken();
      final req = http.Request('GET', uri);
      if (streamToken.isNotEmpty) {
        req.headers['Authorization'] = 'Bearer $streamToken';
      }
      if (existing > 0) req.headers['Range'] = 'bytes=$existing-';
      return _client.send(req);
    }

    var streamed = await attempt();
    if (streamed.statusCode == 401) {
      try { await streamed.stream.drain<void>(); } catch (_) {}
      _invalidateStreamToken();
      _streamTokenInFlight = null;
      streamed = await attempt();
    }
    return streamed;
  }

  Future<String?> downloadTrack(Song song, {
    void Function(int received, int total)? onProgress,
  }) async {
    lastDownloadError = null;
    File? partFile;
    IOSink? sink;
    bool cancelled = false;
    final cleanHash = sanitizeHash(song.hash);
    try {
      if (cleanHash.isEmpty) {
        lastDownloadError = 'Titre invalide';
        return null;
      }
      // Un nouveau téléchargement annule une demande d'annulation précédente.
      _cancelledDownloads.remove(cleanHash);

      final offlineDir = await ensureOfflineDir();

      // Utilise l'extension du filepath ; fallback sur 'mp3' si absent
      final rawExt = (song.filepath ?? '')
          .split('.')
          .last
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
      final ext = (rawExt.isNotEmpty &&
              rawExt.length <= 4 &&
              rawExt != song.filepath)
          ? rawExt
          : 'mp3';
      final safe = '$cleanHash.$ext';
      final file = File('${offlineDir.path}${Platform.pathSeparator}$safe');

      if (await file.exists()) {
        // Un fichier vide est le résidu d'un ancien téléchargement interrompu :
        // on le supprime au lieu de le considérer comme téléchargé.
        if (await file.length() > 0) {
          await _saveOfflineMeta(song, file.path, ext: ext);
          return file.path;
        }
        await file.delete();
      }

      // Reprise : un `.part` existant est complété via une requête `Range`.
      partFile = File('${offlineDir.path}${Platform.pathSeparator}$safe.part');
      int existing = 0;
      try {
        if (await partFile.exists()) existing = await partFile.length();
      } catch (_) { existing = 0; }

      final uri = Uri.parse(getDownloadUrl(cleanHash));
      final streamed = await _sendDownloadRequest(uri, existing);

      int total;
      bool resuming = false;
      if (existing > 0 && streamed.statusCode == 206) {
        resuming = true;
        final remaining = streamed.contentLength;
        total = _totalFromContentRange(
          streamed.headers['content-range'],
          remaining == null ? -1 : existing + remaining,
        );
      } else if (streamed.statusCode == 200) {
        // Serveur sans support Range (ou fichier inconnu) : on repart de zéro.
        existing = 0;
        resuming = false;
        total = streamed.contentLength ?? -1;
      } else if (streamed.statusCode == 416 && existing > 0) {
        // Le `.part` couvre déjà tout le fichier (crash entre la fin du flux
        // et le rename) : on le finalise sans rien retélécharger.
        final full = _totalFromContentRange(
          streamed.headers['content-range'],
          -1,
        );
        if (full > 0 && existing >= full) {
          if (await file.exists()) await file.delete();
          await partFile.rename(file.path);
          await _saveOfflineMeta(song, file.path, ext: ext);
          return file.path;
        }
        lastDownloadError = 'Erreur serveur (416)';
        return null;
      } else if (streamed.statusCode == 401 || streamed.statusCode == 403) {
        lastDownloadError = 'Téléchargement non autorisé';
        return null;
      } else {
        lastDownloadError = 'Erreur serveur (${streamed.statusCode})';
        return null;
      }

      // Contrôle d'espace disque : on garde une marge de sécurité.
      final available = await getAvailableStorageBytes();
      if (available != null && total > 0) {
        final needed = total - existing;
        if (needed > 0 && needed + _downloadStorageMargin > available) {
          lastDownloadError =
              'Espace insuffisant : ${_formatMegabytes(needed)} requis';
          return null;
        }
      }

      int received = existing;
      sink = resuming
          ? partFile.openWrite(mode: FileMode.append)
          : partFile.openWrite();

      await for (final chunk in streamed.stream) {
        if (_cancelledDownloads.contains(cleanHash)) {
          cancelled = true;
          break;
        }
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.flush();
      await sink.close();
      sink = null;

      if (cancelled) {
        // Annulation explicite : le `.part` ne sert plus à rien.
        lastDownloadError = 'Téléchargement annulé';
        try { await partFile.delete(); } catch (_) {}
        return null;
      }

      // Vérification d'intégrité minimale : taille annoncée vs reçue.
      // En cas d'échec on CONSERVE le `.part` : le prochain essai reprendra
      // là où le flux s'est arrêté au lieu de tout retélécharger.
      if (received == 0 || (total > 0 && received != total)) {
        lastDownloadError = received == 0
            ? 'Aucune donnée reçue'
            : 'Téléchargement incomplet — relancez pour reprendre';
        return null;
      }

      if (await file.exists()) await file.delete();
      await partFile.rename(file.path);

      // Sauvegarder les métadonnées pour affichage dans Downloads screen
      await _saveOfflineMeta(song, file.path, ext: ext);

      return file.path;
    } on FileSystemException catch (e) {
      lastDownloadError =
          'Écriture hors-ligne impossible : ${e.osError?.message ?? e.message}';
      debugPrint('downloadTrack fs error: $e');
      return null;
    } catch (e) {
      lastDownloadError = 'Réseau interrompu — relancez pour reprendre';
      debugPrint('downloadTrack error: $e');
      return null;
    } finally {
      try { await sink?.close(); } catch (_) {}
      // Ne jamais supprimer un `.part` non annulé : il permet la reprise.
      if (cancelled && partFile != null) {
        try { if (await partFile.exists()) await partFile.delete(); } catch (_) {}
      }
      _cancelledDownloads.remove(cleanHash);
    }
  }

  String _formatMegabytes(int bytes) =>
      '${(bytes / (1024 * 1024)).toStringAsFixed(1)} Mo';

  int _totalFromContentRange(String? header, int fallback) {
    if (header != null) {
      final slash = header.lastIndexOf('/');
      if (slash >= 0) {
        final parsed = int.tryParse(header.substring(slash + 1).trim());
        if (parsed != null && parsed > 0) return parsed;
      }
    }
    return fallback;
  }

  /// Espace libre (octets) sur le volume qui héberge les téléchargements.
  ///
  /// Sous Windows, interroge PowerShell (`Get-PSDrive`) ; retourne `null` si
  /// l'information est indisponible (le contrôle est alors ignoré). Le
  /// résultat est mis en cache 30 secondes pour ne pas relancer un processus
  /// à chaque titre.
  Future<int?> getAvailableStorageBytes() async {
    final now = DateTime.now();
    if (_cachedAvailableBytes != null &&
        now.difference(_availableBytesAt) < const Duration(seconds: 30)) {
      return int.tryParse(_cachedAvailableBytes!);
    }
    try {
      if (!Platform.isWindows) return null;
      final dir = await ensureOfflineDir();
      final drive = dir.path.isNotEmpty ? dir.path[0].toUpperCase() : 'C';
      if (!RegExp(r'^[A-Z]$').hasMatch(drive)) return null;
      final res = await Process.run(
        'powershell',
        ['-NoProfile', '-NonInteractive', '-Command',
          "(Get-PSDrive -Name '$drive').Free"],
      ).timeout(const Duration(seconds: 4));
      final value = int.tryParse('${res.stdout}'.trim());
      if (value != null && value >= 0) {
        _cachedAvailableBytes = '$value';
        _availableBytesAt = now;
        return value;
      }
    } catch (_) {}
    return null;
  }

  /// Demande l'interruption d'un téléchargement en cours. Le fichier `.part`
  /// est supprimé (un téléchargement annulé volontairement ne doit pas être
  /// repris). Les coupures réseau, elles, conservent le `.part` pour la reprise.
  void cancelDownload(String hash) {
    final safe = sanitizeHash(hash);
    if (safe.isNotEmpty) _cancelledDownloads.add(safe);
  }

  Future<void> _saveOfflineMeta(Song song, String filePath,
      {String ext = 'mp3'}) async {
    try {
      final safeHash = sanitizeHash(song.hash);
      final offlineDir = await ensureOfflineDir();
      final metaFile = File(
          '${offlineDir.path}${Platform.pathSeparator}$safeHash.meta.json');
      final meta = {
        'hash': safeHash,
        'title': song.title,
        'artist': song.artist,
        'album': song.album,
        'duration': song.duration,
        'image': song.image ?? safeHash,
        'filepath': filePath,
        'ext': ext,
        'downloaded': DateTime.now().toIso8601String(),
      };
      // Écriture atomique : un arrêt brutal ne laisse pas un meta tronqué.
      final tmp = File('${metaFile.path}.tmp');
      await tmp.writeAsString(json.encode(meta), flush: true);
      await tmp.rename(metaFile.path);
    } catch (e) {
      debugPrint('meta error: $e');
    }
  }

  Future<Map<String, dynamic>?> getOfflineMeta(String hash) async {
    try {
      final safeHash = sanitizeHash(hash);
      final offlineDir = await ensureOfflineDir();
      final metaFile = File(
          '${offlineDir.path}${Platform.pathSeparator}$safeHash.meta.json');
      if (!metaFile.existsSync()) return null;
      return json.decode(metaFile.readAsStringSync()) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Retourne l'extension stockée dans le meta, ou déduit depuis filepath, ou 'mp3'.
  String _resolveExt(String filepath, [Map<String, dynamic>? meta]) {
    final fromMeta = meta?['ext'] as String?;
    if (fromMeta != null && fromMeta.isNotEmpty) return fromMeta;
    final raw = filepath
        .split('.')
        .last
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
    return (raw.isNotEmpty && raw.length <= 4 && raw != filepath) ? raw : 'mp3';
  }

  Future<bool> isDownloaded(String hash, String filepath) async {
    try {
      final safeHash = sanitizeHash(hash);
      final offlineDir = await ensureOfflineDir();
      final meta = await getOfflineMeta(safeHash);
      final ext = _resolveExt(filepath, meta);
      final file =
          File('${offlineDir.path}${Platform.pathSeparator}$safeHash.$ext');
      return file.existsSync();
    } catch (_) {
      return false;
    }
  }

  Future<String?> getOfflinePath(String hash, String filepath) async {
    try {
      final safeHash = sanitizeHash(hash);
      final offlineDir = await ensureOfflineDir();
      final meta = await getOfflineMeta(safeHash);
      // Utiliser le filepath sauvegardé dans le meta (le plus fiable)
      final savedPath = meta?['filepath'] as String?;
      if (savedPath != null && File(savedPath).existsSync()) return savedPath;
      // Fallback : reconstruire depuis le hash + extension
      final ext = _resolveExt(filepath, meta);
      final file =
          File('${offlineDir.path}${Platform.pathSeparator}$safeHash.$ext');
      return file.existsSync() ? file.path : null;
    } catch (_) {
      return null;
    }
  }

  Future<List<Map<String, dynamic>>> getDownloadedTracks() async {
    try {
      final offlineDir = await ensureOfflineDir();
      final tracks = <Map<String, dynamic>>[];
      await for (final entity in offlineDir.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last;
        // Ni métadonnées, ni fichiers partiels/temporaires : uniquement l'audio final.
        if (name.endsWith('.meta.json')) continue;
        if (name.endsWith('.part')) continue;
        if (name.endsWith('.tmp')) continue;
        final hash = name.split('.').first;
        if (hash.isEmpty) continue;
        tracks.add({'path': entity.path, 'hash': hash});
      }
      return tracks;
    } catch (_) {
      return [];
    }
  }

  Future<void> deleteOfflineTrack(String hash, String filepath) async {
    try {
      final safeHash = sanitizeHash(hash);
      final offlineDir = await ensureOfflineDir();
      final meta = await getOfflineMeta(safeHash);
      final ext = _resolveExt(filepath, meta);
      final file =
          File('${offlineDir.path}${Platform.pathSeparator}$safeHash.$ext');
      if (file.existsSync()) await file.delete();
      // Supprimer aussi le fichier meta
      final metaFile = File(
          '${offlineDir.path}${Platform.pathSeparator}$safeHash.meta.json');
      if (metaFile.existsSync()) await metaFile.delete();
    } catch (e) {
      debugPrint('delete offline error: $e');
    }
  }

  // ── GENRES ─────────────────────────────────────────────────────────────
  Future<List<Map<String, dynamic>>> getGenres() async {
    try {
      final r = await _authedGet(Uri.parse('$_baseUrl/genres'));
      if (r.statusCode == 200) {
        final data = json.decode(r.body) as Map<String, dynamic>;
        final genres = data['genres'] ?? data['items'] ?? [];
        return List<Map<String, dynamic>>.from(genres);
      }
    } catch (_) {}
    return [];
  }

  Future<List<Song>> getGenreTracks(String genre, {int limit = 200}) async {
    try {
      final uri = Uri.parse('$_baseUrl/genres/${Uri.encodeComponent(genre)}/tracks')
          .replace(queryParameters: {'limit': '$limit'});
      final r = await _authedGet(uri);
      if (r.statusCode == 200) {
        final data = json.decode(r.body) as Map<String, dynamic>;
        final tracks = data['tracks'] ?? data['items'] ?? [];
        return (tracks as List).map((e) => Song.fromJson(e as Map<String, dynamic>)).toList();
      }
    } catch (_) {}
    return [];
  }

  // ── DECADES ────────────────────────────────────────────────────────────
  Future<List<Map<String, dynamic>>> getDecades() async {
    try {
      final r = await _authedGet(Uri.parse('$_baseUrl/decades'));
      if (r.statusCode == 200) {
        final data = json.decode(r.body) as Map<String, dynamic>;
        final decades = data['decades'] ?? data['items'] ?? [];
        return List<Map<String, dynamic>>.from(decades);
      }
    } catch (_) {}
    return [];
  }

  Future<List<Song>> getDecadeTracks(String year, {int limit = 200}) async {
    try {
      final uri = Uri.parse('$_baseUrl/decades/$year/tracks')
          .replace(queryParameters: {'limit': '$limit'});
      final r = await _authedGet(uri);
      if (r.statusCode == 200) {
        final data = json.decode(r.body) as Map<String, dynamic>;
        final tracks = data['tracks'] ?? data['items'] ?? [];
        return (tracks as List).map((e) => Song.fromJson(e as Map<String, dynamic>)).toList();
      }
    } catch (_) {}
    return [];
  }

  // ── PUBLIC PLAYLISTS ───────────────────────────────────────────────────
  Future<List<Playlist>> getPublicPlaylists() async {
    try {
      final uri = Uri.parse('$_baseUrl/playlists/public');
      final r = await _authedGet(uri);
      if (r.statusCode != 200) return [];
      final data = json.decode(r.body);
      final items = data['data'] ?? data['playlists'] ?? data['items'] ?? (data is List ? data : []);
      return (items as List).map((e) => Playlist.fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) { return []; }
  }

}