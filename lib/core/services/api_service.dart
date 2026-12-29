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
import 'websocket_service.dart';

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

  static const Duration _streamTokenMargin = Duration(minutes: 2);

  /// Incrémenté quand la session est définitivement rejetée (refresh
  /// impossible). `main.dart` écoute et renvoie vers l'écran de connexion.
  static final ValueNotifier<int> sessionExpired = ValueNotifier<int>(0);

  String get baseUrl => _baseUrl;
  void setCustomBaseUrl(String url) {
    if (url.isEmpty) return;
    _baseUrl = url.endsWith('/') ? url.substring(0, url.length - 1) : url;
  }

  bool get isLoggedIn => _accessToken != null;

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
      final r = await _authedGet(Uri.parse('$_baseUrl/auth/stream-token'));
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
    } catch (_) {}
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

  // Requête GET avec retry automatique si 401
  Future<http.Response> _authedGet(Uri uri) => _authedRequest(
        () => http.get(uri, headers: _headers).timeout(const Duration(seconds: 10)),
      );

  // Requête POST avec retry automatique si 401
  Future<http.Response> _authedPost(Uri uri, {Object? body}) => _authedRequest(
        () => http.post(uri, headers: _headers, body: body)
            .timeout(const Duration(seconds: 10)),
      );

  Future<http.Response> _authedPatch(Uri uri, {Object? body}) => _authedRequest(
        () => http.patch(uri, headers: _headers, body: body)
            .timeout(const Duration(seconds: 10)),
      );

  Future<bool> checkAuth() async {
    // Pas de token du tout → login obligatoire
    if (_accessToken == null) return false;
    try {
      final response = await _authedGet(Uri.parse('$_baseUrl/auth/user'))
          .timeout(const Duration(seconds: 6));
      if (response.statusCode == 200) {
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
    try {
      final response = await _authedPost(Uri.parse('$_baseUrl/folder'),
        body: json.encode({
          'folder': '/music/',
          'start': start,
          'limit': limit,
        }),
      );
      if (response.statusCode != 200) return [];
      final data = json.decode(response.body);
      final items = data['tracks'] ?? [];
      return (items as List).map((e) => Song.fromJson(e)).toList();
    } catch (e) {
      debugPrint('getSongs error: $e');
      return [];
    }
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
  // Format officiel: {baseUrl}file/{trackhash}/legacy
  // Utilise le stream token (courte durée) plutôt que l'access token
  Future<String> buildStreamUrl(String trackHash,
      {String? filepath, String quality = 'high'}) async {
    final bitrate = quality == 'low' ? '96'
                  : quality == 'medium' ? '192'
                  : '0';
    final token = await _getStreamToken();
    final path = (filepath != null && filepath.isNotEmpty)
        ? 'filepath=${Uri.encodeComponent(filepath)}&'
        : '';
    final auth = token.isEmpty ? '' : '&token=$token';
    return '$_baseUrl/file/$trackHash/legacy?${path}bitrate=$bitrate$auth';
  }

  // Compatibilité sync (utilisé dans les endroits qui ne peuvent pas await)
  String getStreamUrl(String trackHash,
      {String? filepath, String quality = 'high'}) {
    // Renouvelle proactivement le jeton média en arrière-plan s'il a expiré.
    if (_accessToken != null && !_hasValidStreamToken) {
      unawaited(_getStreamToken());
    }
    final bitrate = quality == 'low' ? '96'
                  : quality == 'medium' ? '192'
                  : '0';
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
  static const _allowedAudioExts = {'mp3', 'flac', 'm4a', 'aac', 'ogg', 'wav', 'opus'};

  /// Assainit le hash pour interdire le path traversal (n'autorise que [a-zA-Z0-9_-])
  String _sanitizeHash(String hash) {
    final clean = hash.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    if (clean.isEmpty) {
      throw ArgumentError('Hash audio invalide');
    }
    return clean;
  }

  /// Assainit l'extension audio
  String _sanitizeExt(String? filepath) {
    if (filepath == null || filepath.isEmpty) return 'mp3';
    final raw = filepath.split('.').last.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    return _allowedAudioExts.contains(raw) ? raw : 'mp3';
  }

  String getDownloadUrl(String hash) => '$_baseUrl/download/$hash';

  /// Envoie une requête de téléchargement authentifiée par le jeton média
  /// (en-tête Authorization, jamais en query) avec un retry unique si le
  /// serveur répond 401 (jeton média expiré/révoqué).
  Future<http.StreamedResponse> _sendDownloadRequest(
      http.Client client, Uri uri) async {
    Future<http.StreamedResponse> attempt() async {
      final streamToken = await _getStreamToken();
      final req = http.Request('GET', uri);
      if (streamToken.isNotEmpty) {
        req.headers['Authorization'] = 'Bearer $streamToken';
      }
      return client.send(req);
    }

    var response = await attempt();
    if (response.statusCode == 401) {
      try { await response.stream.drain<void>(); } catch (_) {}
      _invalidateStreamToken();
      _streamTokenInFlight = null;
      response = await attempt();
    }
    return response;
  }

  Future<String?> downloadTrack(Song song, {
    void Function(int received, int total)? onProgress,
  }) async {
    http.Client? client;
    IOSink? sink;
    try {
      final dir = await getApplicationDocumentsDirectory();
      final offlineDir = Directory('${dir.path}/offline');
      await offlineDir.create(recursive: true);

      final safeHash = _sanitizeHash(song.hash);
      final safeExt = _sanitizeExt(song.filepath);
      final safe = '$safeHash.$safeExt';
      final file = File('${offlineDir.path}/$safe');

      if (await file.exists()) return file.path;

      final uri = Uri.parse(getDownloadUrl(safeHash));
      client = http.Client();
      final streamed = await _sendDownloadRequest(client, uri);

      if (streamed.statusCode != 200) return null;

      final total  = streamed.contentLength ?? -1;
      int received = 0;
      sink = file.openWrite();
      await for (final chunk in streamed.stream) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.close();
      sink = null;

      // Sauvegarder les métadonnées pour affichage dans Downloads screen
      await _saveOfflineMeta(song, file.path);

      return file.path;
    } catch (e) {
      debugPrint('downloadTrack error: $e');
      return null;
    } finally {
      try { await sink?.close(); } catch (_) {}
      client?.close();
    }
  }

  Future<void> _saveOfflineMeta(Song song, String filePath) async {
    try {
      final dir     = await getApplicationDocumentsDirectory();
      final safeHash = _sanitizeHash(song.hash);
      final metaFile = File('${dir.path}/offline/$safeHash.meta.json');
      final meta = {
        'hash':       safeHash,
        'title':      song.title,
        'artist':     song.artist,
        'album':      song.album,
        'duration':   song.duration,
        'image':      song.image ?? '',
        'filepath':   filePath,
        'downloaded': DateTime.now().toIso8601String(),
      };
      await metaFile.writeAsString(json.encode(meta));
    } catch (_) {}
  }

  Future<Map<String, dynamic>?> getOfflineMeta(String hash) async {
    try {
      final safeHash = _sanitizeHash(hash);
      final dir      = await getApplicationDocumentsDirectory();
      final metaFile = File('${dir.path}/offline/$safeHash.meta.json');
      if (!metaFile.existsSync()) return null;
      return json.decode(metaFile.readAsStringSync()) as Map<String, dynamic>;
    } catch (_) { return null; }
  }

  Future<bool> isDownloaded(String hash, String filepath) async {
    try {
      final safeHash = _sanitizeHash(hash);
      final safeExt = _sanitizeExt(filepath);
      final dir  = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/offline/$safeHash.$safeExt');
      return file.existsSync();
    } catch (_) { return false; }
  }

  Future<String?> getOfflinePath(String hash, String filepath) async {
    try {
      final safeHash = _sanitizeHash(hash);
      final safeExt = _sanitizeExt(filepath);
      final dir  = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/offline/$safeHash.$safeExt');
      return file.existsSync() ? file.path : null;
    } catch (_) { return null; }
  }

  Future<List<Map<String, dynamic>>> getDownloadedTracks() async {
    try {
      final dir      = await getApplicationDocumentsDirectory();
      final offlineDir = Directory('${dir.path}/offline');
      if (!offlineDir.existsSync()) return [];
      return offlineDir
          .listSync()
          .whereType<File>()
          .where((f) => !f.path.endsWith('.meta.json'))
          .map((f) => {'path': f.path, 'hash': f.path.split(Platform.pathSeparator).last.split('.').first})
          .toList();
    } catch (_) { return []; }
  }

  Future<void> deleteOfflineTrack(String hash, String filepath) async {
    try {
      final safeHash = _sanitizeHash(hash);
      final safeExt = _sanitizeExt(filepath);
      final dir  = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/offline/$safeHash.$safeExt');
      if (file.existsSync()) await file.delete();
      final metaFile = File('${dir.path}/offline/$safeHash.meta.json');
      if (metaFile.existsSync()) await metaFile.delete();
    } catch (_) {}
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