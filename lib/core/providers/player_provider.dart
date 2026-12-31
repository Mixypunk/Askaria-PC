import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import '../models/song.dart';
import '../services/api_service.dart';
import '../services/color_service.dart';
import '../services/widget_service.dart';
import '../services/eq_service.dart';
import '../services/network_quality_service.dart';
import '../services/websocket_service.dart';
import '../services/lyrics_service.dart';
import '../service_locator.dart';

enum PlayerRepeatMode { off, all, one }

class PlayerProvider extends ChangeNotifier {
  late final AudioPlayer _player;
  final SwingApiService _api = sl<SwingApiService>();
  late final LyricsService _lyricsService = sl<LyricsService>();

  // ConcatenatingAudioSource — Android voit une vraie playlist
  // → affiche les boutons Précédent/Suivant dans la notification
  ConcatenatingAudioSource _playlist =
      ConcatenatingAudioSource(children: []);

  List<Song> _queue = [];
  int _currentIndex = -1;
  bool _isPlaying = false;
  bool _isLoading = false;
  int _playRequestId = 0; // request counter to cancel concurrent/stale play loads
  bool _isRestoringQueue = false; // guard pour bloquer currentIndexStream pendant la restauration
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  PlayerRepeatMode _repeatMode = PlayerRepeatMode.off;
  bool _shuffle = false;
  String? _error;
  bool _disposed = false;
  bool _hasScrobbled = false;
  int _qualityGeneration = 0;

  // Lyrics
  String? _lyrics;
  bool _lyricsLoading = false;
  bool _lyricsSynced = false;
  List<Map<String, dynamic>>? _syncedLines;
  List<String>? _unsyncedLines;

  // Dynamic color
  DynamicColors _dynamicColors = DynamicColors.fallback();
  DynamicColors get dynamicColors => _dynamicColors;

  // Getters
  List<Song> get queue => _queue;
  int get currentIndex => _currentIndex;
  Song? get currentSong =>
      _currentIndex >= 0 && _currentIndex < _queue.length
          ? _queue[_currentIndex]
          : null;
  bool get isPlaying => _isPlaying;
  bool get isLoading => _isLoading;
  bool get mounted => !_disposed;

  /// Vrai si [path] pointe vers un fichier du dossier hors ligne.
  bool _looksOffline(String? path) {
    if (path == null) return false;
    return path.contains('/offline/') || path.contains('\\offline\\');
  }

  /// Vrai si [path] désigne un fichier local lisible directement (hors
  /// serveur `/music`).
  bool _isDirectLocalPath(String? path) {
    if (path == null || path.isEmpty) return false;
    if (_looksOffline(path)) return true;
    if (path.startsWith('file://')) return true;
    if (path.startsWith('/') && !path.startsWith('/music')) return true;
    if (RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path) && File(path).existsSync()) {
      return true;
    }
    return false;
  }

  /// `true` quand le titre en cours est lu depuis le stockage hors ligne.
  ///
  /// Le [Song] courant peut être un objet « réseau » alors que le lecteur a
  /// résolu un fichier local dans le dossier `offline` : on vérifie donc aussi
  /// la présence du fichier téléchargé.
  bool get isPlayingLocal {
    final song = currentSong;
    if (song == null) return false;
    final fp = song.filepath;
    if (_looksOffline(fp)) return true;
    final dir = _api.offlineDirPath;
    if (dir == null) return false;
    final extRaw = (fp ?? '').split('.').last.toLowerCase();
    final ext = (extRaw.isNotEmpty && extRaw.length <= 4 && extRaw != fp)
        ? extRaw
        : 'mp3';
    try {
      final safeHash = song.hash.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
      final sep = Platform.pathSeparator;
      return File('$dir$sep$safeHash.$ext').existsSync();
    } catch (_) {
      return false;
    }
  }
  Duration get position => _position;
  Duration get duration => _duration;
  PlayerRepeatMode get repeatMode => _repeatMode;
  bool get shuffle => _shuffle;
  String? get lyrics => _lyrics;
  bool get lyricsLoading => _lyricsLoading;
  bool get lyricsSynced => _lyricsSynced;
  List<Map<String, dynamic>>? get syncedLines => _syncedLines;
  List<String>? get unsyncedLines => _unsyncedLines;
  bool get hasLyrics =>
      !_lyricsLoading &&
      ((_syncedLines != null && _syncedLines!.isNotEmpty) ||
          (_unsyncedLines != null && _unsyncedLines!.isNotEmpty));
  String? get error => _error;
  double get progress => _duration.inMilliseconds > 0
      ? _position.inMilliseconds / _duration.inMilliseconds
      : 0.0;

  // Volume
  double _volume = 1.0;
  double get volume => _volume;

  // ── Throttle / debounce helpers ────────────────────────────────────────────
  /// Throttle: max 1 notification de position toutes les [_positionThrottleMs] ms.
  static const int _positionThrottleMs = 200;
  DateTime _lastPositionNotify = DateTime.fromMillisecondsSinceEpoch(0);

  /// Debounce: la persistance de la queue attend [_persistDebounceMs] ms
  /// d'inactivité avant d'écrire sur disque (évite les I/O lors du scrub).
  static const int _persistDebounceMs = 1000;
  Timer? _persistDebounceTimer;

  /// Notifie les listeners de la position uniquement si le throttle l'autorise.
  void _notifyPosition() {
    if (!mounted) return;
    final now = DateTime.now();
    if (now.difference(_lastPositionNotify).inMilliseconds >= _positionThrottleMs) {
      _lastPositionNotify = now;
      notifyListeners();
    }
  }

  /// Persistance debouncée : annule le timer précédent et relance.
  void _schedulePersist() {
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = Timer(
      const Duration(milliseconds: _persistDebounceMs),
      () => _persistQueue(onlyState: true),
    );
  }

  // ── Crossfade ──────────────────────────────────────────────────────────────
  int _crossfadeSeconds = 0;   // 0 = désactivé
  Timer? _crossfadeTimer;
  bool _crossfading = false;

  int get crossfadeSeconds => _crossfadeSeconds;

  Future<void> setCrossfade(int seconds) async {
    _crossfadeSeconds = seconds.clamp(0, 12);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('crossfade_seconds', _crossfadeSeconds);
    notifyListeners();
  }

  Future<void> _loadCrossfade() async {
    final prefs = await SharedPreferences.getInstance();
    _crossfadeSeconds = prefs.getInt('crossfade_seconds') ?? 0;
  }

  Future<void> _loadSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      
      // Restore repeat mode
      final repeatIndex = prefs.getInt('repeat_mode') ?? PlayerRepeatMode.off.index;
      _repeatMode = PlayerRepeatMode.values[repeatIndex];
      switch (_repeatMode) {
        case PlayerRepeatMode.off:
          await _player.setLoopMode(LoopMode.off);
          break;
        case PlayerRepeatMode.all:
          await _player.setLoopMode(LoopMode.all);
          break;
        case PlayerRepeatMode.one:
          await _player.setLoopMode(LoopMode.one);
          break;
      }

      // Restore shuffle mode
      _shuffle = prefs.getBool('shuffle') ?? false;
      await _player.setShuffleModeEnabled(_shuffle);

      if (mounted) notifyListeners();
    } catch (e) {
      debugPrint('Error loading settings: $e');
    }
  }

  /// Démarre le fondu sortant et enchaîne sur le titre suivant.
  /// Appelé [_crossfadeSeconds] secondes avant la fin du titre.
  Future<void> _startCrossfade() async {
    if (_crossfading || _crossfadeSeconds <= 0) return;
    if (_repeatMode == PlayerRepeatMode.one) return; // Pas de crossfade si on boucle le même titre
    if (!_player.hasNext && _repeatMode != PlayerRepeatMode.all) return;
    _crossfading = true;

    final steps    = _crossfadeSeconds * 20;  // 20 ticks/s
    const interval = Duration(milliseconds: 50);
    final startVol = _volume;
    int tick = 0;

    _crossfadeTimer?.cancel();
    _crossfadeTimer = Timer.periodic(interval, (t) {
      if (!mounted) { t.cancel(); _crossfading = false; return; }
      tick++;
      final ratio = tick / steps;
      if (ratio >= 1.0) {
        t.cancel();
        _crossfading = false;
        // Passer au titre suivant (fire-and-forget, sans bloquer le timer)
        _player.setVolume(0).then((_) async {
          if (!mounted) return;
          await next(fromCrossfade: true);
          _fadeIn(startVol);
        });
        return;
      }
      // Fade out progressif — non-bloquant
      _player.setVolume(startVol * (1.0 - ratio));
    });
  }

  /// Fade in non-bloquant via Timer.periodic (évite d'awaiter en boucle sur le thread UI).
  void _fadeIn(double targetVolume) {
    if (!mounted) return;
    const steps    = 30;
    const interval = Duration(milliseconds: 50);
    int i = 0;
    Timer.periodic(interval, (t) {
      if (!mounted) { t.cancel(); return; }
      i++;
      _player.setVolume(targetVolume * (i / steps));
      if (i >= steps) {
        t.cancel();
        _player.setVolume(targetVolume);
      }
    });
  }

  PlayerProvider() {
    WebSocketService.instance.connect();
    _initPlayer();
    _loadFavourites();
    _loadCrossfade();
    _loadSettings();
    _restoreQueue();
    NetworkQualityService.instance.addListener(_onQualityChanged);
  }

  /// La qualité de streaming a changé : on reconstruit la file avec la
  /// nouvelle qualité en conservant le titre et la position.
  void _onQualityChanged() {
    final song = currentSong;
    if (song != null && mounted) {
      final isLocal = _isDirectLocalPath(song.filepath) || isPlayingLocal;
      if (!isLocal && !song.hash.startsWith('dz_')) {
        _reloadPlaylistForQuality(song);
      }
    }
  }

  Future<void> _reloadPlaylistForQuality(Song song) async {
    final generation = ++_qualityGeneration;
    final playing = _isPlaying;
    final position = _player.position;
    final index = _player.currentIndex ?? _currentIndex;
    final queue = List<Song>.from(_queue);
    if (queue.isEmpty || index < 0 || index >= queue.length) return;
    try {
      final sources = await Future.wait(queue.map(_buildSourceAsync));
      final queueUnchanged = _queue.length == queue.length &&
          Iterable<int>.generate(queue.length)
              .every((i) => _queue[i].hash == queue[i].hash);
      if (!mounted || generation != _qualityGeneration ||
          !queueUnchanged || currentSong?.hash != song.hash) return;
      _playlist = ConcatenatingAudioSource(children: sources);
      await _player.setAudioSource(
        _playlist,
        initialIndex: index,
        initialPosition: position,
      );
      if (playing && mounted) await _player.play();
    } catch (_) {
      // Conserver la lecture en cours si le serveur ne peut pas changer le flux.
    }
  }

  void _initPlayer() {
    // Créer le player avec l'EQ dans le pipeline (Android uniquement)
    // L'EQ DOIT être dans le constructeur — impossible à ajouter après
    if (defaultTargetPlatform == TargetPlatform.android) {
      _player = AudioPlayer(
        audioPipeline: AudioPipeline(
          androidAudioEffects: [EqService.instance.equalizer],
        ),
      );
    } else {
      _player = AudioPlayer();
    }
    // Charger les réglages EQ — deux déclencheurs pour fiabilité :
    // 1. Dès la première source audio
    _player.playbackEventStream.first.then((_) {
      EqService.instance.loadSettings();
    }).catchError((_) {});
    // 2. Fallback après 2s si aucun event (player idle au démarrage)
    Future.delayed(const Duration(seconds: 2), () {
      if (EqService.instance.gains.isEmpty) {
        EqService.instance.loadSettings();
      }
    });

    // Écouter l'index courant — just_audio gère le passage automatique entre titres
    // Guard: ignorer les événements pendant la restauration initiale de la queue
    _player.currentIndexStream.listen((idx) {
      if (_isRestoringQueue) return;
      if (idx != null && idx != _currentIndex && idx < _queue.length) {
        _currentIndex = idx;
        _hasScrobbled = false;
        final current = currentSong;
        if (current != null) {
          WebSocketService.instance.broadcastNowPlaying(current.hash, current.title);
        }
        _fetchLyrics();
        _fetchColors();
        _updateWidget();
        _persistQueue();
        notifyListeners();
      }
    });

    _player.playerStateStream.listen((state) {
      _isPlaying = state.playing;
      _isLoading = state.processingState == ProcessingState.loading ||
          state.processingState == ProcessingState.buffering;
      if (state.processingState == ProcessingState.completed) {
        // Fin de la playlist complète — on délègue à next() qui gère
        // le rebouclage (index 0 si repeat-all, rien si repeat-off).
        if (_repeatMode == PlayerRepeatMode.all) {
          // next() gère le wrap-around vers index 0 quand on est en fin de liste
          next();
        } else if (_repeatMode == PlayerRepeatMode.one) {
          _player.seek(Duration.zero).then((_) => _player.play());
        }
      }
      _updateWidget();
      if (mounted) notifyListeners();
    });

    _player.positionStream.listen((pos) {
      _position = pos;
      
      // Scrobbling à 80%
      if (!_hasScrobbled && _duration.inSeconds > 0) {
        if (pos.inSeconds / _duration.inSeconds >= 0.8) {
          _hasScrobbled = true;
          final current = currentSong;
          if (current != null) {
            WebSocketService.instance.scrobble(current.hash, pos.inSeconds, _duration.inSeconds);
          }
        }
      }

      // Déclencher le crossfade N secondes avant la fin
      if (_crossfadeSeconds > 0 &&
          !_crossfading &&
          _duration.inSeconds > _crossfadeSeconds + 2 &&
          pos.inSeconds >= _duration.inSeconds - _crossfadeSeconds &&
          _isPlaying) {
        _startCrossfade();
      }
      // Throttlé: max 1 rebuild/200ms pour éviter les freezes
      _notifyPosition();
    });

    _player.durationStream.listen((dur) {
      _duration = dur ?? Duration.zero;
      if (mounted) notifyListeners();
    });

    // Configurer la répétition dans just_audio
    _player.setLoopMode(LoopMode.off);
  }

  // ── Construction de la playlist ────────────────────────────────────────
  /// Construit la source audio en obtenant un stream token frais via await.
  ///
  /// Si le titre est présent dans le dossier `offline` (téléchargé ou
  /// filepath déjà local), on lit le fichier local ; sinon on utilise
  /// `buildStreamUrl` (jeton média frais, qualité courante).
  Future<AudioSource> _buildSourceAsync(Song song) async {
    String? localPath = song.filepath;

    if (!_isDirectLocalPath(localPath) && !song.hash.startsWith('dz_')) {
      final offlineDir = _api.offlineDirPath;
      if (offlineDir != null) {
        final extRaw = (song.filepath ?? '')
            .split('.')
            .last
            .toLowerCase();
        final ext = (extRaw.isNotEmpty &&
                extRaw.length <= 4 &&
                extRaw != song.filepath)
            ? extRaw
            : 'mp3';
        final safeHash = song.hash.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
        final candidate = '$offlineDir${Platform.pathSeparator}$safeHash.$ext';
        if (File(candidate).existsSync()) {
          localPath = candidate;
        }
      }
    }

    final isLocal = _isDirectLocalPath(localPath);
    final isDeezerPreview = song.hash.startsWith('dz_');

    Uri uri;
    if (isLocal && localPath != null) {
      // Un chemin `file://` déjà formé ne doit pas être encapsulé une 2e fois.
      uri = localPath.startsWith('file://')
          ? Uri.parse(localPath)
          : Uri.file(localPath);
    } else if (isDeezerPreview && song.filepath != null) {
      uri = Uri.parse(song.filepath!);
    } else {
      // Ne jamais envoyer un chemin local (offline/Windows) au serveur.
      final fp = song.filepath;
      final serverFilepath = fp != null &&
              !_looksOffline(fp) &&
              !RegExp(r'^[A-Za-z]:[\\/]').hasMatch(fp)
          ? fp
          : null;
      final streamUrl = await _api.buildStreamUrl(
        song.hash,
        filepath: serverFilepath,
      );
      uri = Uri.parse(streamUrl);
    }

    final headers = (isLocal || isDeezerPreview) ? <String, String>{} : _api.authHeaders;

    return AudioSource.uri(
      uri,
      headers: headers,
      tag: song.hash,
    );
  }

  // Reconstruit toute la ConcatenatingAudioSource depuis _queue
  Future<void> _rebuildPlaylist({
    int startIndex = 0,
    Duration? position,
  }) async {
    try {
      final sources = await Future.wait(_queue.map(_buildSourceAsync));
      _playlist = ConcatenatingAudioSource(children: sources);

      await _player.setAudioSource(
        _playlist,
        initialIndex: startIndex,
        initialPosition: position ?? Duration.zero,
      );
    } catch (e) {
      debugPrint('_rebuildPlaylist error: $e');
    }
  }

  // La fonction _updateArtUri a été supprimée car inutilisée.

  // ── Play ───────────────────────────────────────────────────────────────
  Future<void> playSong(Song song, {List<Song>? queue, int? index}) async {
    final requestId = ++_playRequestId;
    _error = null;
    try {
      if (queue != null) {
        _queue = List.from(queue);
        _currentIndex = index ?? queue.indexOf(song);
        if (_currentIndex < 0) _currentIndex = 0;
        await _rebuildPlaylist(startIndex: _currentIndex);
      } else if (!_queue.contains(song)) {
        _queue.add(song);
        _currentIndex = _queue.length - 1;
        await _playlist.add(await _buildSourceAsync(song));
        await _player.seek(Duration.zero, index: _currentIndex);
      } else {
        _currentIndex = _queue.indexOf(song);
        await _player.seek(Duration.zero, index: _currentIndex);
      }
      if (requestId != _playRequestId) return;
      _addToHistory(song);
      
      await _player.play();
      _fetchLyrics();
      _fetchColors();
      _persistQueue();
      if (mounted) notifyListeners();

      // Deezer background downloading and hot-swapping
      if (song.hash.startsWith('dz_')) {
        final deezerId = song.hash.substring(3);
        _api.downloadDeezerTrack(deezerId).then((newHash) async {
          if (newHash != null && currentSong?.hash == song.hash && _disposed == false) {
            final currentPos = _player.position;
            final updatedSong = Song(
              hash: newHash,
              title: song.title,
              artist: song.artist,
              album: song.album,
              albumHash: song.albumHash,
              artistHash: song.artistHash,
              duration: song.duration,
              image: song.image,
            );
            _queue[_currentIndex] = updatedSong;
            await _playlist.insert(_currentIndex + 1, await _buildSourceAsync(updatedSong));
            await _player.seek(currentPos, index: _currentIndex + 1);
            await _playlist.removeAt(_currentIndex);
            if (mounted) notifyListeners();
          }
        });
      }
    } catch (e) {
      debugPrint('playSong error: $e');
    }
  }

  // ── Controls ───────────────────────────────────────────────────────────
  Future<void> playPause() async {
    // Lit l'état RÉEL du player, pas la variable locale qui peut être désynchronisée
    final actuallyPlaying = _player.playing;
    try {
      if (actuallyPlaying) {
        _crossfadeTimer?.cancel();
        _crossfading = false;
        await _player.pause();
      } else {
        await _player.play();
      }
    } catch (e) {
      debugPrint('playPause error: $e');
    }
  }

  Future<void> next({bool fromCrossfade = false}) async {
    final requestId = ++_playRequestId;
    _crossfadeTimer?.cancel();
    _crossfading = false;
    try {
      // Restaurer le volume avant de passer au titre suivant
      if (!fromCrossfade && _player.volume < _volume) await _player.setVolume(_volume);
      
      int? nextIdx = _player.nextIndex;

      if (nextIdx != null) {
        await _player.seek(Duration.zero, index: nextIdx);
        if (requestId != _playRequestId) return;
        await _player.play();
      } else {
        // Fin de la queue sans repeat
        return;
      }
    } catch (e) {
      debugPrint('next error: $e');
    }
  }

  Future<void> previous() async {
    final requestId = ++_playRequestId;
    _crossfadeTimer?.cancel();
    _crossfading = false;
    try {
      if (_player.volume < _volume) await _player.setVolume(_volume);
      if (_position.inSeconds > 3) {
        // Revenir au début du titre courant si on est passé 3s
        await _player.seek(Duration.zero);
      } else {
        int? prevIdx = _player.previousIndex;

        if (prevIdx != null) {
          await _player.seek(Duration.zero, index: prevIdx);
        } else {
          // Revenir au début du titre courant si pas de précédent
          await _player.seek(Duration.zero);
        }
      }
      if (requestId != _playRequestId) return;
      await _player.play();
    } catch (e) {
      debugPrint('previous error: $e');
    }
  }

  Future<void> seek(Duration position) async {
    await _player.seek(position);
    // Debounced: évite les écritures disque en rafale lors du scrub
    _schedulePersist();
  }

  Future<void> setVolume(double v) async {
    _volume = v.clamp(0.0, 1.0);
    await _player.setVolume(_volume);
    notifyListeners();
  }

  void toggleRepeat() {
    _repeatMode =
        PlayerRepeatMode.values[(_repeatMode.index + 1) % PlayerRepeatMode.values.length];
    switch (_repeatMode) {
      case PlayerRepeatMode.off:
        _player.setLoopMode(LoopMode.off);
        break;
      case PlayerRepeatMode.all:
        _player.setLoopMode(LoopMode.all);
        break;
      case PlayerRepeatMode.one:
        _player.setLoopMode(LoopMode.one);
        break;
    }
    SharedPreferences.getInstance().then((prefs) {
      prefs.setInt('repeat_mode', _repeatMode.index);
    }).catchError((_) {});
    notifyListeners();
  }

  void toggleShuffle() {
    _shuffle = !_shuffle;
    _player.setShuffleModeEnabled(_shuffle);
    SharedPreferences.getInstance().then((prefs) {
      prefs.setBool('shuffle', _shuffle);
    }).catchError((_) {});
    notifyListeners();
  }

  // ── Queue management ───────────────────────────────────────────────────
  Future<void> addToQueue(Song song) async {
    if (!_queue.contains(song)) {
      _queue.add(song);
      await _playlist.add(await _buildSourceAsync(song));
      notifyListeners();
    }
  }

  Future<void> addNextInQueue(Song song) async {
    final oldIdx = _queue.indexOf(song);
    if (oldIdx == _currentIndex) return; // Déjà en cours de lecture
    if (oldIdx != -1) {
      _queue.removeAt(oldIdx);
      await _playlist.removeRange(oldIdx, oldIdx + 1);
      if (oldIdx < _currentIndex) {
        _currentIndex--;
      }
    }
    final insertAt = (_currentIndex + 1).clamp(0, _queue.length);
    _queue.insert(insertAt, song);
    await _playlist.insert(insertAt, await _buildSourceAsync(song));
    if (insertAt <= _currentIndex) _currentIndex++;
    _persistQueue();
    notifyListeners();
  }

  void removeFromQueue(int index) {
    if (index == _currentIndex) return;
    if (index < _currentIndex) _currentIndex--;
    _queue.removeAt(index);
    _playlist.removeRange(index, index + 1);
    notifyListeners();
  }

  void reorderQueue(int oldIndex, int newIndex) {
    if (oldIndex < newIndex) newIndex--;
    final song = _queue.removeAt(oldIndex);
    _queue.insert(newIndex, song);
    // Reconstruire la playlist pour la réorganisation
    _rebuildPlaylist(startIndex: _currentIndex);
    if (oldIndex == _currentIndex) {
      _currentIndex = newIndex;
    } else if (oldIndex < _currentIndex && newIndex >= _currentIndex) {
      _currentIndex--;
    } else if (oldIndex > _currentIndex && newIndex <= _currentIndex) {
      _currentIndex++;
    }
    notifyListeners();
  }

  // ── Widget & notification ─────────────────────────────────────────────
  void _updateWidget() {
    if (currentSong == null) return;
    final song = currentSong!;
    final songImg = song.image ?? song.hash;
    final artUrl = songImg.startsWith('http')
        ? songImg
        : '${_api.baseUrl}/img/thumbnail/$songImg';
    WidgetService.instance.update(
      title:     song.title,
      artist:    song.artist,
      artUrl:    artUrl,
      isPlaying: _isPlaying,
    );
  }


  // ── Dynamic colors ─────────────────────────────────────────────────────
  String? _colorFetchingFor;

  Future<void> _fetchColors() async {
    if (currentSong == null || !mounted) return;
    final song = currentSong!;
    final cacheKey = song.image ?? song.hash;
    _colorFetchingFor = cacheKey;
    try {
      final url = '${_api.baseUrl}/img/thumbnail/$cacheKey';
      final r = await http
          .get(Uri.parse(url), headers: _api.authHeaders)
          .timeout(const Duration(seconds: 6));
          
      if (!mounted || _colorFetchingFor != cacheKey) return;
      
      if (r.statusCode == 200 && r.bodyBytes.isNotEmpty && mounted) {
        _dynamicColors = await ColorService.fromBytes(cacheKey, r.bodyBytes);
        if (mounted) notifyListeners();
      }
    } catch (_) {}
  }

  // ── Lyrics ─────────────────────────────────────────────────────────────
  /// Hash de la chanson pour laquelle les paroles ont été demandées.
  /// Permet de détecter une race condition si la chanson change pendant le fetch.
  String? _lyricsFetchingFor;

  Future<void> _fetchLyrics() async {
    if (currentSong == null) return;
    final targetHash = currentSong!.hash;
    _lyricsFetchingFor = targetHash;

    _lyrics = null;
    _syncedLines = null;
    _unsyncedLines = null;
    _lyricsSynced = false;
    _lyricsLoading = true;
    if (mounted) notifyListeners();

    final result = await _lyricsService.fetchLyrics(currentSong!);

    // RACE CONDITION GUARD : si la chanson a changé pendant le fetch, on ignore
    if (!mounted || _lyricsFetchingFor != targetHash) return;

    if (result != null) {
      _lyricsSynced = result.isSynced;
      _syncedLines = result.syncedLines;
      _unsyncedLines = result.unsyncedLines;
      _lyrics = result.rawText;
    }

    _lyricsLoading = false;
    if (mounted) notifyListeners();
  }

  // ── Favourites ─────────────────────────────────────────────────────────
  final Set<String> _favourites = {};

  bool isFavourite(String hash) => _favourites.contains(hash);

  Future<void> toggleFavourite(String hash) async {
    final wasLiked = _favourites.contains(hash);
    if (wasLiked) { _favourites.remove(hash); } else { _favourites.add(hash); }
    notifyListeners();
    final ok = await _api.toggleFavourite(hash);
    if (!ok) {
      if (wasLiked) { _favourites.add(hash); } else { _favourites.remove(hash); }
      notifyListeners();
    }
  }

  Future<void> _loadFavourites() async {
    try {
      final songs = await _api.getFavourites();
      _favourites.addAll(songs.map((s) => s.hash));
      if (mounted) notifyListeners();
    } catch (_) {}
  }

  // ── Cache playlists ────────────────────────────────────────────────────
  List<dynamic> _cachedPlaylists = [];
  DateTime? _playlistsCachedAt;

  Future<List<dynamic>> getCachedPlaylists() async {
    final now = DateTime.now();
    if (_cachedPlaylists.isEmpty ||
        _playlistsCachedAt == null ||
        now.difference(_playlistsCachedAt!) > const Duration(seconds: 60)) {
      try {
        _cachedPlaylists = await _api.getPlaylists();
        _playlistsCachedAt = now;
      } catch (_) {}
    }
    return _cachedPlaylists;
  }

  void invalidatePlaylistsCache() {
    _cachedPlaylists = [];
    _playlistsCachedAt = null;
  }

  // ── Sleep timer ────────────────────────────────────────────────────────
  Timer? _sleepTimer;
  Timer? _periodicTimer;
  DateTime? _sleepAt;
  Duration? get sleepRemaining {
    if (_sleepAt == null) return null;
    final rem = _sleepAt!.difference(DateTime.now());
    return rem.isNegative ? null : rem;
  }
  bool get hasSleepTimer => _sleepAt != null;

  void setSleepTimer(int minutes) {
    _sleepTimer?.cancel();
    if (minutes <= 0) { _sleepAt = null; notifyListeners(); return; }
    _sleepAt = DateTime.now().add(Duration(minutes: minutes));
    _sleepTimer = Timer(Duration(minutes: minutes), () async {
      await _player.pause();
      _sleepAt = null;
      notifyListeners();
    });
    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(const Duration(minutes: 1), (t) {
      if (_sleepAt == null) { t.cancel(); _periodicTimer = null; return; }
      notifyListeners();
    });
    notifyListeners();
  }

  void cancelSleepTimer() {
    _sleepTimer?.cancel();
    _periodicTimer?.cancel();
    _periodicTimer = null;
    _sleepAt = null;
    notifyListeners();
  }

  // ── Historique ─────────────────────────────────────────────────────────
  final List<Song> _history = [];
  List<Song> get history => List.unmodifiable(_history);

  void _addToHistory(Song song) {
    _history.removeWhere((s) => s.hash == song.hash);
    _history.insert(0, song);
    if (_history.length > 50) _history.removeLast();
    notifyListeners();
  }

  // ── Persistance queue ──────────────────────────────────────────────────
  Future<void> _restoreQueue() async {
    // Bloquer currentIndexStream pendant la restauration pour éviter la race condition
    _isRestoringQueue = true;
    try {
      final prefs       = await SharedPreferences.getInstance();
      final queueJson   = prefs.getString('queue_json');
      final savedIndex  = prefs.getInt('queue_index') ?? 0;
      final savedPos    = prefs.getInt('queue_position') ?? 0;
      if (queueJson == null || queueJson.isEmpty) return;

      final decoded = json.decode(queueJson) as List<dynamic>;
      final restored = decoded
          .map((e) => Song.fromJson(e as Map<String, dynamic>))
          .toList();
      if (restored.isEmpty) return;

      _queue = restored;
      _currentIndex = savedIndex.clamp(0, restored.length - 1);

      // Reconstruire la playlist complète (jeton média frais à chaque source)
      final sources = await Future.wait(_queue.map(_buildSourceAsync));
      _playlist = ConcatenatingAudioSource(children: sources);
      await _player.setAudioSource(
        _playlist,
        initialIndex:    _currentIndex,
        initialPosition: Duration(seconds: savedPos),
      );

      _fetchLyrics();
      _fetchColors();
      _updateWidget();

      if (mounted) notifyListeners();
      debugPrint('Queue restaurée : ${restored.length} titres, index $_currentIndex');
    } catch (e) {
      debugPrint('Erreur restauration queue: $e');
    } finally {
      _isRestoringQueue = false;
    }
  }

  Future<void> _persistQueue({bool onlyState = false}) async {
    if (_queue.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!onlyState) {
        final queueJson = json.encode(_queue.map((s) => {
          'trackhash': s.hash, 'hash': s.hash, 'title': s.title,
          'artist': s.artist, 'album': s.album, 'albumhash': s.albumHash,
          'artisthash': s.artistHash, 'duration': s.duration,
          'filepath': s.filepath, 'image': s.image,
        }).toList());
        await prefs.setString('queue_json', queueJson);
      }
      await prefs.setInt('queue_index', _currentIndex);
      await prefs.setInt('queue_position', _position.inSeconds);
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    NetworkQualityService.instance.removeListener(_onQualityChanged);
    _sleepTimer?.cancel();
    _periodicTimer?.cancel();
    _crossfadeTimer?.cancel();
    _persistDebounceTimer?.cancel();
    _player.dispose();
    super.dispose();
  }
}
