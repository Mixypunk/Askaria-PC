import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/album.dart';
import '../models/song.dart';
import '../services/api_service.dart';

/// État d'un téléchargement hors ligne en cours (affiché dans l'UI).
class OfflineDownloadProgress {
  final String hash;
  final String title;
  int received = 0;

  /// Taille totale annoncée par le serveur, `-1` si inconnue.
  int total = -1;

  OfflineDownloadProgress({required this.hash, required this.title});

  /// Progression entre 0 et 1, ou `null` tant que la taille est inconnue.
  double? get fraction {
    if (total <= 0) return null;
    return (received / total).clamp(0.0, 1.0);
  }
}

/// Résultat d'un téléchargement de playlist (succès / échecs).
class DownloadBatchResult {
  final int ok;
  final int failed;
  const DownloadBatchResult({required this.ok, required this.failed});
}

class DownloadsProvider extends ChangeNotifier {
  final Set<String> _downloadedHashes = {};
  final Set<String> _offlinePlaylists = {};
  final Map<String, OfflineDownloadProgress> _activeDownloads = {};
  final Set<String> _cancelRequested = {};
  bool _isDownloadingPlaylist = false;
  bool _ready = false;
  int _offlineBytes = 0;
  DateTime _lastProgressNotify = DateTime.fromMillisecondsSinceEpoch(0);
  String? _lastError;

  List<Song> _downloadedSongs = [];
  List<Playlist> _downloadedPlaylists = [];

  Set<String> get downloadedHashes => _downloadedHashes;
  Set<String> get offlinePlaylists => _offlinePlaylists;
  bool get isDownloadingPlaylist => _isDownloadingPlaylist;

  List<Song> get downloadedSongs => _downloadedSongs;
  List<Playlist> get downloadedPlaylists => _downloadedPlaylists;

  /// `true` une fois la première lecture disque terminée.
  bool get isReady => _ready;

  /// Espace total occupé par les fichiers audio hors ligne (octets).
  int get offlineBytes => _offlineBytes;

  /// Dernière erreur lisible rencontrée par un téléchargement.
  String? get lastError => _lastError;

  /// Téléchargements en cours, indexés par hash.
  Map<String, OfflineDownloadProgress> get activeDownloads =>
      Map.unmodifiable(_activeDownloads);

  bool isDownloading(String hash) => _activeDownloads.containsKey(hash);
  bool isDownloaded(String hash) => _downloadedHashes.contains(hash);
  bool isPlaylistOffline(String playlistId) =>
      _offlinePlaylists.contains(playlistId);

  void _throttledNotify() {
    final now = DateTime.now();
    if (now.difference(_lastProgressNotify) <
        const Duration(milliseconds: 250)) {
      return;
    }
    _lastProgressNotify = now;
    notifyListeners();
  }

  DownloadsProvider() {
    refresh();
    _loadOfflinePlaylists();
  }

  Future<void> _loadOfflinePlaylists() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList('offline_playlists') ?? [];
      _offlinePlaylists.addAll(list);
      notifyListeners();
    } catch (_) {}
  }

  // ── Helpers playlist hors ligne ────────────────────────────────────────────
  static String _safePlaylistId(String id) =>
      id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');

  Future<void> _registerOfflinePlaylist(String playlistId) async {
    if (playlistId.isEmpty) return;
    if (!_offlinePlaylists.add(playlistId)) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('offline_playlists', _offlinePlaylists.toList());
  }

  Future<void> _unregisterOfflinePlaylist(String playlistId) async {
    if (!_offlinePlaylists.remove(playlistId)) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('offline_playlists', _offlinePlaylists.toList());
  }

  Future<Directory?> _offlineDir({bool create = false}) async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final sep = Platform.pathSeparator;
      final offlineDir = Directory('${dir.path}${sep}offline');
      if (create && !offlineDir.existsSync()) {
        await offlineDir.create(recursive: true);
      }
      SwingApiService().offlineDirPath = offlineDir.path;
      return offlineDir;
    } catch (_) {
      return null;
    }
  }

  Future<void> loadOfflineData() async {
    try {
      final offlineDir = await _offlineDir();
      if (offlineDir == null || !offlineDir.existsSync()) {
        _downloadedSongs = [];
        _downloadedPlaylists = [];
        _offlineBytes = 0;
        _ready = true;
        notifyListeners();
        return;
      }

      final files = offlineDir.listSync().whereType<File>().toList();
      String fileName(File f) => f.uri.pathSegments.last;

      // 0. Taille réellement occupée + index des hash locaux.
      final audioHashes = <String>{};
      int total = 0;
      for (final f in files) {
        final name = fileName(f);
        if (name.endsWith('.meta.json')) continue;
        // Un `.part` est conservé pour la reprise mais purgé après 7 jours.
        if (name.endsWith('.part')) {
          try {
            final age = DateTime.now().difference(f.statSync().modified);
            if (age > const Duration(days: 7)) await f.delete();
          } catch (_) {}
          continue;
        }
        if (name.endsWith('.tmp')) continue;
        audioHashes.add(name.split('.').first);
        try {
          total += f.lengthSync();
        } catch (_) {}
      }
      _offlineBytes = total;

      // 1. Charger les chansons téléchargées
      final songsList = <Song>[];
      final songMetaFiles = files.where((f) =>
          fileName(f).endsWith('.meta.json') &&
          !fileName(f).startsWith('playlist_'));
      for (final f in songMetaFiles) {
        try {
          final content = await f.readAsString();
          final meta = json.decode(content) as Map<String, dynamic>;
          songsList.add(Song(
            hash: meta['hash'] ?? '',
            title: meta['title'] ?? 'Unknown',
            artist: meta['artist'] ?? 'Unknown Artist',
            album: meta['album'] ?? 'Unknown Album',
            albumHash: '',
            artistHash: '',
            duration: meta['duration'] is int ? meta['duration'] as int : 0,
            filepath: meta['filepath'],
            image: meta['image'],
          ));
        } catch (_) {}
      }
      _downloadedSongs = songsList;

      // 2. Charger les playlists téléchargées
      final playlistsList = <Playlist>[];
      var playlistsChanged = false;
      final playlistMetaFiles = files.where((f) =>
          fileName(f).endsWith('.meta.json') &&
          fileName(f).startsWith('playlist_'));
      for (final f in playlistMetaFiles) {
        try {
          final content = await f.readAsString();
          final meta = json.decode(content) as Map<String, dynamic>;
          final id = meta['id']?.toString() ?? '';
          if (id.isEmpty) continue;

          final rawTracks = meta['tracks'];
          int available =
              meta['trackCount'] is int ? meta['trackCount'] as int : 0;
          if (rawTracks is List) {
            available = rawTracks.where((t) {
              if (t is! Map) return false;
              final h = (t['trackhash'] ?? t['hash'])?.toString() ?? '';
              return audioHashes.contains(h);
            }).length;
          }

          playlistsList.add(Playlist(
            id: id,
            name: meta['name'] ?? 'Unnamed Playlist',
            description: meta['description']?.toString(),
            trackCount: available,
            imageHash: meta['imageHash']?.toString(),
            isPublic: meta['isPublic'] == true,
          ));
          // Auto-réparation : si la méta existe, la playlist est hors ligne.
          if (_offlinePlaylists.add(id)) playlistsChanged = true;
        } catch (_) {}
      }
      _downloadedPlaylists = playlistsList;

      if (playlistsChanged) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList(
            'offline_playlists', _offlinePlaylists.toList());
      }

      _ready = true;
      notifyListeners();
    } catch (e) {
      _ready = true;
      notifyListeners();
      debugPrint('loadOfflineData error: $e');
    }
  }

  Future<void> refresh() async {
    try {
      final tracks = await SwingApiService().getDownloadedTracks();
      _downloadedHashes.clear();
      for (final t in tracks) {
        if (t['hash'] != null) {
          final path = t['path'].toString();
          if (!path.endsWith('.meta.json') && !path.endsWith('.part')) {
            _downloadedHashes.add(t['hash']);
          }
        }
      }
      await loadOfflineData();
      notifyListeners();
    } catch (e) {
      _ready = true;
      notifyListeners();
      debugPrint('refresh downloads error: $e');
    }
  }

  Future<bool> downloadSong(Song song, {bool showErrors = true}) async {
    final api = SwingApiService();
    _lastError = null;
    if (!api.canDownload) {
      _lastError = 'Téléchargement non autorisé pour ce compte';
      return false;
    }
    if (isDownloaded(song.hash)) return true;
    if (_activeDownloads.containsKey(song.hash)) return false;

    final progress =
        OfflineDownloadProgress(hash: song.hash, title: song.title);
    _activeDownloads[song.hash] = progress;
    _cancelRequested.remove(song.hash);
    notifyListeners();

    String? path;
    try {
      path = await api.downloadTrack(
        song,
        onProgress: (received, total) {
          final task = _activeDownloads[song.hash];
          if (task == null) return;
          task.received = received;
          if (total > 0) task.total = total;
          _throttledNotify();
        },
      );
    } finally {
      _activeDownloads.remove(song.hash);
      _lastProgressNotify = DateTime.fromMillisecondsSinceEpoch(0);
      notifyListeners();
    }

    final wasCancelled = _cancelRequested.remove(song.hash);

    if (path != null) {
      _downloadedHashes.add(song.hash);
      await loadOfflineData();
      notifyListeners();
      return true;
    }
    _lastError = wasCancelled
        ? 'Téléchargement annulé'
        : (api.lastDownloadError ?? 'Échec du téléchargement');
    if (!showErrors) debugPrint('downloadSong ${song.hash}: $_lastError');
    return false;
  }

  /// Annule un téléchargement en cours (sans supprimer un titre déjà terminé).
  void cancelDownload(String hash) {
    if (!_activeDownloads.containsKey(hash)) return;
    _cancelRequested.add(hash);
    SwingApiService().cancelDownload(hash);
    notifyListeners();
  }

  Future<DownloadBatchResult> downloadPlaylist(
      Playlist playlist, List<Song> songs) async {
    if (_isDownloadingPlaylist) {
      return const DownloadBatchResult(ok: 0, failed: 0);
    }
    _isDownloadingPlaylist = true;
    notifyListeners();

    // Enregistre la playlist hors ligne AVANT les titres : elle apparaît
    // immédiatement dans « Hors-ligne », même si tout était déjà téléchargé.
    await saveOfflinePlaylistMeta(playlist, songs);
    await loadOfflineData();

    final toDownload = songs.where((s) => !isDownloaded(s.hash)).toList();
    if (toDownload.isEmpty) {
      _isDownloadingPlaylist = false;
      notifyListeners();
      return const DownloadBatchResult(ok: 0, failed: 0);
    }

    int count = 0;
    int failed = 0;
    for (final song in toDownload) {
      final ok = await downloadSong(song, showErrors: false);
      if (ok) {
        count++;
      } else {
        failed++;
      }
    }

    _isDownloadingPlaylist = false;
    await loadOfflineData();
    notifyListeners();
    return DownloadBatchResult(ok: count, failed: failed);
  }

  Future<void> deleteSong(String hash, String? filepath) async {
    cancelDownload(hash);
    SwingApiService().cancelDownload(hash);
    await SwingApiService().deleteOfflineTrack(hash, filepath ?? '');
    _downloadedHashes.remove(hash);
    await loadOfflineData();
    notifyListeners();
  }

  Future<void> saveOfflinePlaylistMeta(
      Playlist playlist, List<Song> tracks) async {
    try {
      final offlineDir = await _offlineDir(create: true);
      if (offlineDir == null) return;
      final sep = Platform.pathSeparator;
      final file = File(
          '${offlineDir.path}${sep}playlist_${_safePlaylistId(playlist.id)}.meta.json');
      final data = {
        'id': playlist.id,
        'name': playlist.name,
        'description': playlist.description,
        'trackCount': tracks.length,
        'imageHash': playlist.imageHash,
        'isPublic': playlist.isPublic,
        'tracks': tracks
            .map((t) => {
                  'trackhash': t.hash,
                  'title': t.title,
                  'artist': t.artist,
                  'album': t.album,
                  'albumhash': t.albumHash,
                  'artisthash': t.artistHash,
                  'duration': t.duration,
                  'track': t.trackNumber,
                  'filepath': t.filepath,
                  'image': t.image,
                })
            .toList(),
      };
      await file.writeAsString(json.encode(data));
      await _registerOfflinePlaylist(playlist.id);
    } catch (e) {
      debugPrint('Error saving playlist offline meta: $e');
    }
  }

  Future<void> deleteOfflinePlaylistMeta(String playlistId) async {
    try {
      final offlineDir = await _offlineDir();
      if (offlineDir == null) return;
      final sep = Platform.pathSeparator;
      final file = File(
          '${offlineDir.path}${sep}playlist_${_safePlaylistId(playlistId)}.meta.json');
      if (file.existsSync()) await file.delete();
    } catch (_) {}
  }

  /// Titres d'une playlist réellement disponibles sur le disque.
  Future<List<Song>> getOfflinePlaylistTracks(String playlistId) async {
    try {
      final offlineDir = await _offlineDir();
      if (offlineDir == null) return [];
      final sep = Platform.pathSeparator;
      final file = File(
          '${offlineDir.path}${sep}playlist_${_safePlaylistId(playlistId)}.meta.json');
      if (!await file.exists()) return [];

      final content = await file.readAsString();
      final data = json.decode(content) as Map<String, dynamic>;
      final tracks = data['tracks'] as List?;
      if (tracks == null) return [];

      final localByHash = <String, String>{};
      if (await offlineDir.exists()) {
        await for (final entity in offlineDir.list()) {
          if (entity is! File) continue;
          final name = entity.uri.pathSegments.last;
          if (name.endsWith('.meta.json')) continue;
          if (name.endsWith('.part')) continue;
          if (name.endsWith('.tmp')) continue;
          localByHash[name.split('.').first] = entity.path;
        }
      }

      final result = <Song>[];
      for (final t in tracks) {
        if (t is! Map) continue;
        final hash = (t['trackhash'] ?? t['hash'])?.toString() ?? '';
        final localPath = localByHash[hash];
        if (localPath == null) continue;
        result.add(Song(
          hash: hash,
          title: t['title'] ?? 'Unknown',
          artist: t['artist'] ?? 'Unknown Artist',
          album: t['album'] ?? 'Unknown Album',
          albumHash: t['albumhash'] ?? '',
          artistHash: t['artisthash'] ?? '',
          duration: t['duration'] is int ? t['duration'] : 0,
          filepath: localPath,
          image: t['image']?.toString() ?? hash,
        ));
      }
      return result;
    } catch (_) {
      return [];
    }
  }

  Future<void> syncPlaylist(Playlist playlist, List<Song> tracks) async {
    await saveOfflinePlaylistMeta(playlist, tracks);
    await loadOfflineData();

    final toDownload = tracks.where((s) => !isDownloaded(s.hash)).toList();
    if (toDownload.isEmpty) return;

    if (!_isDownloadingPlaylist) {
      _isDownloadingPlaylist = true;
      notifyListeners();
    }
    for (final song in toDownload) {
      await downloadSong(song, showErrors: false);
    }
    _isDownloadingPlaylist = false;
    await loadOfflineData();
    notifyListeners();
  }

  Future<void> unsyncPlaylist(String playlistId) async {
    await _unregisterOfflinePlaylist(playlistId);
    await deleteOfflinePlaylistMeta(playlistId);
    await loadOfflineData();
    notifyListeners();
  }
}
