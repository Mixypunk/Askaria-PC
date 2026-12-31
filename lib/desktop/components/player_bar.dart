import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../main.dart';
import '../../core/providers/player_provider.dart';
import '../../core/providers/connect_controller_provider.dart';
import '../../core/services/api_service.dart';

// â”€â”€ Inherited widget lÃ©ger pour passer le callback paroles sans rebuild â”€â”€â”€â”€â”€â”€
class _LyricsCallbackScope extends InheritedWidget {
  final VoidCallback? onLyricsPressed;
  const _LyricsCallbackScope({required this.onLyricsPressed, required super.child});

  static VoidCallback? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_LyricsCallbackScope>()?.onLyricsPressed;

  @override
  bool updateShouldNotify(_LyricsCallbackScope old) =>
      old.onLyricsPressed != onLyricsPressed;
}

/// Barre de lecture principale â€” 3 zones isolÃ©es par RepaintBoundary.
/// Le BackdropFilter ne se repaint plus lors des ticks de position.
class PlayerBar extends StatelessWidget {
  final VoidCallback? onLyricsPressed;
  const PlayerBar({super.key, this.onLyricsPressed});

  @override
  Widget build(BuildContext context) {
    return _LyricsCallbackScope(
      onLyricsPressed: onLyricsPressed,
      child: RepaintBoundary(
        child: ClipRRect(
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
            child: Container(
              height: 88,
              decoration: BoxDecoration(
                color: Sp.bg1.withValues(alpha: 0.97),
                border: Border(top: BorderSide(color: Sp.bd)),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: const Row(
                children: [
                  SizedBox(width: 260, child: _PlayerLeft()),
                  Expanded(child: _PlayerCenter()),
                  SizedBox(width: 260, child: _PlayerRight()),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
// Zone Gauche â€” Pochette + Titre + Artiste + Favoris
// Rebuild uniquement si currentSong ou isFavourite change
// â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
class _PlayerLeft extends StatelessWidget {
  const _PlayerLeft();

  @override
  Widget build(BuildContext context) {
    final song = context.select<PlayerProvider, dynamic>((p) => p.currentSong);
    if (song == null) return const SizedBox.shrink();

    final isFav = context.select<PlayerProvider, bool>(
      (p) => p.isFavourite(song.hash),
    );
    final isLocal = context.select<PlayerProvider, bool>(
      (p) => p.isPlayingLocal,
    );
    final api = SwingApiService();
    final onLyrics = _LyricsCallbackScope.of(context);

    return RepaintBoundary(
      child: Row(
        children: [
          // Pochette â€” cliquable pour les paroles
          GestureDetector(
            onTap: onLyrics,
            child: MouseRegion(
              cursor: onLyrics != null
                  ? SystemMouseCursors.click
                  : MouseCursor.defer,
              child: Container(
                width: 50,
                height: 50,
                decoration: BoxDecoration(
                  color: Sp.bg4,
                  borderRadius: BorderRadius.circular(7),
                ),
                clipBehavior: Clip.antiAlias,
                child: CachedNetworkImage(
                  imageUrl:
                      '${api.baseUrl}/img/thumbnail/${song.image ?? song.hash}',
                  httpHeaders: api.authHeaders,
                  memCacheWidth: 96,
                  memCacheHeight: 96,
                  fit: BoxFit.cover,
                  errorWidget: (_, __, ___) =>
                      Icon(Icons.music_note_rounded, color: Sp.t3),
                ),
              ),
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  song.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Sp.t1,
                    fontWeight: FontWeight.w500,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        song.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: Sp.t2, fontSize: 11),
                      ),
                    ),
                    if (isLocal) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 5, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: Sp.bg4,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.offline_pin_rounded,
                                size: 10, color: Sp.ac),
                            const SizedBox(width: 3),
                            Text('Lecture locale',
                                style: TextStyle(
                                    color: Sp.t2,
                                    fontSize: 8.5,
                                    fontWeight: FontWeight.w500)),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          // Favoris
          IconButton(
            splashRadius: 20,
            padding: const EdgeInsets.all(4),
            icon: Icon(
              isFav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              color: isFav ? Sp.ac : Sp.t3,
              size: 18,
            ),
            onPressed: () =>
                context.read<PlayerProvider>().toggleFavourite(song.hash),
          ),
        ],
      ),
    );
  }
}

// â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
// Zone Centrale â€” ContrÃ´les + Slider de position + Paroles
// Rebuild Ã  chaque tick de position (200ms throttlÃ©)
// mais isolÃ©e des zones gauche et droite.
// â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
class _PlayerCenter extends StatelessWidget {
  const _PlayerCenter();

  String _fmt(Duration d) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.inMinutes}:${two(d.inSeconds.remainder(60))}';
  }

  @override
  Widget build(BuildContext context) {
    final isPlaying =
        context.select<PlayerProvider, bool>((p) => p.isPlaying);
    final shuffle =
        context.select<PlayerProvider, bool>((p) => p.shuffle);
    final repeatMode =
        context.select<PlayerProvider, PlayerRepeatMode>((p) => p.repeatMode);
    final position =
        context.select<PlayerProvider, Duration>((p) => p.position);
    final duration =
        context.select<PlayerProvider, Duration>((p) => p.duration);
    final hasSong =
        context.select<PlayerProvider, bool>((p) => p.currentSong != null);

    final player = context.read<PlayerProvider>();
    final onLyrics = _LyricsCallbackScope.of(context);

    final posMs = duration.inMilliseconds > 0
        ? position.inMilliseconds
            .toDouble()
            .clamp(0.0, duration.inMilliseconds.toDouble())
        : 0.0;
    final durMs = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // â”€â”€ ContrÃ´les â”€â”€
          // ——— Contrôles ———
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Tooltip(
                message: 'Mode Aléatoire',
                child: IconButton(
                  splashRadius: 24,
                  iconSize: 20,
                  icon: const Icon(Icons.shuffle_rounded),
                  color: shuffle ? Sp.ac : Sp.t3,
                  onPressed: player.toggleShuffle,
                ),
              ),
              Tooltip(
                message: 'Précédent',
                child: IconButton(
                  splashRadius: 24,
                  iconSize: 24,
                  icon: const Icon(Icons.skip_previous_rounded),
                  color: Sp.t1,
                  onPressed: player.previous,
                ),
              ),
              const SizedBox(width: 10),
              // Bouton Play/Pause
              Tooltip(
                message: isPlaying ? 'Pause' : 'Lecture',
                child: Container(
                  width: 36,
                  height: 36,
                  decoration:
                      BoxDecoration(color: Sp.t1, shape: BoxShape.circle),
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    splashRadius: 18,
                    icon: Icon(
                      isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                      color: Sp.bg0,
                      size: 22,
                    ),
                    onPressed: player.playPause,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Tooltip(
                message: 'Suivant',
                child: IconButton(
                  splashRadius: 24,
                  iconSize: 24,
                  icon: const Icon(Icons.skip_next_rounded),
                  color: Sp.t1,
                  onPressed: player.next,
                ),
              ),
              Tooltip(
                message: 'Répéter',
                child: IconButton(
                  splashRadius: 24,
                  iconSize: 20,
                  icon: Icon(
                    repeatMode == PlayerRepeatMode.one
                        ? Icons.repeat_one_rounded
                        : Icons.repeat_rounded,
                  ),
                  color: repeatMode != PlayerRepeatMode.off ? Sp.ac : Sp.t3,
                  onPressed: player.toggleRepeat,
                ),
              ),
              // Paroles
              Tooltip(
                message: 'Paroles',
                child: IconButton(
                  splashRadius: 20,
                  padding: const EdgeInsets.all(4),
                  icon: Icon(
                    Icons.lyrics_outlined,
                    color: hasSong ? Sp.t3 : Sp.t4,
                    size: 18,
                  ),
                  onPressed: onLyrics,
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          // â”€â”€ Slider de progression â”€â”€
          Container(
            constraints: const BoxConstraints(maxWidth: 500),
            child: Row(
              children: [
                SizedBox(
                  width: 35,
                  child: Text(
                    _fmt(position),
                    style: TextStyle(color: Sp.t3, fontSize: 10.5),
                    textAlign: TextAlign.right,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: SliderTheme(
                    data: SliderThemeData(
                      trackHeight: 4,
                      thumbShape:
                          RoundSliderThumbShape(enabledThumbRadius: 5),
                      activeTrackColor: Sp.t2,
                      inactiveTrackColor: Sp.bg5,
                      thumbColor: Sp.t1,
                      trackShape: RectangularSliderTrackShape(),
                      overlayShape:
                          RoundSliderOverlayShape(overlayRadius: 10),
                    ),
                    child: Slider(
                      value: posMs,
                      min: 0.0,
                      max: durMs,
                      onChanged: (val) =>
                          player.seek(Duration(milliseconds: val.toInt())),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                SizedBox(
                  width: 35,
                  child: Text(
                    _fmt(duration),
                    style: TextStyle(color: Sp.t3, fontSize: 10.5),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
// Zone Droite â€” Volume
// Rebuild uniquement si volume change
// â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
class _PlayerRight extends StatelessWidget {
  const _PlayerRight();

  @override
  Widget build(BuildContext context) {
    final volume =
        context.select<PlayerProvider, double>((p) => p.volume);
    final isConnected =
        context.select<ConnectControllerProvider, bool>((c) => c.isConnected);
    final player = context.read<PlayerProvider>();

    return RepaintBoundary(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          // Cast button
          Tooltip(
            message: isConnected ? 'Connecté à un appareil' : 'Diffuser sur un appareil',
            child: IconButton(
              splashRadius: 20,
              iconSize: 18,
              icon: Icon(
                isConnected ? Icons.cast_connected_rounded : Icons.cast_rounded,
                color: isConnected ? Sp.ac : Sp.t3,
              ),
              onPressed: () => _showDeviceDialog(context),
            ),
          ),
          // Volume
          IconButton(
            splashRadius: 20,
            iconSize: 18,
            icon: Icon(
              volume == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
              color: Sp.t3,
            ),
            onPressed: () => player.setVolume(volume == 0 ? 1.0 : 0.0),
          ),
          SizedBox(
            width: 76,
            child: SliderTheme(
              data: SliderThemeData(
                trackHeight: 4,
                thumbShape: RoundSliderThumbShape(enabledThumbRadius: 5),
                activeTrackColor: Sp.t2,
                inactiveTrackColor: Sp.bg5,
                thumbColor: Sp.t1,
              ),
              child: Slider(
                value: volume,
                min: 0.0,
                max: 1.0,
                onChanged: player.setVolume,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showDeviceDialog(BuildContext context) {
    final connect = context.read<ConnectControllerProvider>();
    final player = context.read<PlayerProvider>();
    connect.startDiscovery();

    showDialog(
      context: context,
      builder: (_) => ChangeNotifierProvider.value(
        value: connect,
        child: _DevicePickerDialog(playerProvider: player),
      ),
    ).then((_) => connect.stopDiscovery());
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Dialog de sélection d'appareil Askaria Connect
// ─────────────────────────────────────────────────────────────────────────────
class _DevicePickerDialog extends StatelessWidget {
  final PlayerProvider playerProvider;
  const _DevicePickerDialog({required this.playerProvider});

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Sp.bg2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: SizedBox(
        width: 380,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.cast_rounded, color: Sp.ac, size: 20),
                  const SizedBox(width: 10),
                  Text(
                    'Askaria Connect',
                    style: TextStyle(
                      color: Sp.t1, fontSize: 15, fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: Icon(Icons.close, color: Sp.t3, size: 18),
                    onPressed: () => Navigator.pop(context),
                    splashRadius: 16,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Appareils disponibles sur votre réseau',
                style: TextStyle(color: Sp.t2, fontSize: 11.5),
              ),
              const SizedBox(height: 16),
              Consumer<ConnectControllerProvider>(
                builder: (_, connect, __) {
                  final devices = connect.devices;

                  if (connect.isScanning && devices.isEmpty) {
                    return Padding(
                      padding: EdgeInsets.symmetric(vertical: 24),
                      child: Center(
                        child: Column(children: [
                          SizedBox(
                            width: 22, height: 22,
                            child: CircularProgressIndicator(color: Sp.ac, strokeWidth: 2),
                          ),
                          SizedBox(height: 12),
                          Text('Recherche en cours...', style: TextStyle(color: Sp.t2, fontSize: 12)),
                        ]),
                      ),
                    );
                  }

                  if (devices.isEmpty) {
                    return Padding(
                      padding: EdgeInsets.symmetric(vertical: 20),
                      child: Center(
                        child: Text(
                          'Aucun appareil trouvé\nAssurez-vous que la TV est allumée et sur le même réseau.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Sp.t2, fontSize: 12, height: 1.5),
                        ),
                      ),
                    );
                  }

                  return Column(
                    children: [
                      if (connect.isConnected) ...[
                        Container(
                          decoration: BoxDecoration(
                            color: Sp.ac.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Sp.ac.withValues(alpha: 0.3)),
                          ),
                          child: ListTile(
                            dense: true,
                            leading: Icon(Icons.cast_connected_rounded, color: Sp.ac, size: 20),
                            title: Text(
                              connect.connectedDevice?.name ?? '',
                              style: TextStyle(color: Sp.ac, fontSize: 13, fontWeight: FontWeight.w500),
                            ),
                            subtitle: Text('Connecté', style: TextStyle(color: Sp.ac, fontSize: 11)),
                            trailing: TextButton(
                              onPressed: connect.disconnect,
                              child: Text('Déconnecter', style: TextStyle(color: Sp.t3, fontSize: 11)),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Divider(color: Sp.bg5, height: 1),
                        const SizedBox(height: 10),
                      ],
                      ...devices.map((device) {
                        final isThis = connect.connectedDevice == device;
                        return Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          decoration: BoxDecoration(
                            color: isThis ? Sp.ac.withValues(alpha: 0.08) : Sp.bg3,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: ListTile(
                            dense: true,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                            leading: Icon(Icons.tv_rounded, color: isThis ? Sp.ac : Sp.t3, size: 20),
                            title: Text(
                              device.name,
                              style: TextStyle(
                                color: isThis ? Sp.ac : Sp.t1,
                                fontSize: 13,
                                fontWeight: isThis ? FontWeight.w500 : FontWeight.normal,
                              ),
                            ),
                            subtitle: Text(
                              '${device.host}:${device.port}',
                              style: TextStyle(color: Sp.t3, fontSize: 10),
                            ),
                            trailing: isThis
                                ? Icon(Icons.check_circle_rounded, color: Sp.ac, size: 18)
                                : Icon(Icons.arrow_forward_ios_rounded, color: Sp.t3, size: 14),
                            onTap: () {
                              if (!isThis) {
                                connect.connectTo(device).then((_) {
                                  if (connect.isConnected && playerProvider.currentSong != null) {
                                    Future.delayed(
                                      const Duration(milliseconds: 400),
                                      () => connect.playSong(playerProvider.currentSong!),
                                    );
                                  }
                                });
                              } else {
                                connect.disconnect();
                              }
                            },
                          ),
                        );
                      }),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
