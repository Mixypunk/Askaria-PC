import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../main.dart';
import '../../core/models/song.dart';
import '../../core/providers/downloads_provider.dart';
import '../../core/providers/player_provider.dart';
import '../components/toast_service.dart';

/// Écran « Hors-ligne » : playlists synchronisées, titres téléchargés,
/// téléchargements en cours (avec annulation) et espace occupé.
class OfflinePage extends StatelessWidget {
  const OfflinePage({super.key});

  @override
  Widget build(BuildContext context) {
    final downloads = context.watch<DownloadsProvider>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 26, 28, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Hors-ligne',
                        style: TextStyle(
                            fontFamily: 'Segoe UI',
                            fontSize: 24,
                            fontWeight: FontWeight.w800,
                            color: Sp.t1,
                            letterSpacing: -0.3)),
                    SizedBox(height: 3),
                    Text(
                        '${downloads.downloadedSongs.length} titre${downloads.downloadedSongs.length != 1 ? 's' : ''} · '
                        '${downloads.downloadedPlaylists.length} playlist${downloads.downloadedPlaylists.length != 1 ? 's' : ''} · '
                        '${_formatBytes(downloads.offlineBytes)}',
                        style: TextStyle(color: Sp.t2, fontSize: 12)),
                  ],
                ),
              ),
              OutlinedButton.icon(
                onPressed: () => downloads.refresh(),
                icon: Icon(Icons.refresh_rounded, size: 16, color: Sp.t2),
                label: Text('Actualiser',
                    style: TextStyle(color: Sp.t2, fontSize: 12.5)),
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: Sp.bd),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8)),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: !downloads.isReady
              ? Center(child: CircularProgressIndicator(color: Sp.ac))
              : RefreshIndicator(
                  onRefresh: () => downloads.refresh(),
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(28, 6, 28, 110),
                    children: [
                      if (downloads.activeDownloads.isNotEmpty) ...[
                        _SectionTitle('Téléchargements en cours'),
                        ...downloads.activeDownloads.values
                            .map((p) => _ProgressTile(progress: p)),
                        SizedBox(height: 18),
                      ],
                      if (downloads.downloadedPlaylists.isNotEmpty) ...[
                        _SectionTitle('Playlists hors-ligne'),
                        Wrap(
                          spacing: 13,
                          runSpacing: 13,
                          children: downloads.downloadedPlaylists
                              .map((pl) => _OfflinePlaylistCard(
                                    playlistId: pl.id,
                                    name: pl.name,
                                    trackCount: pl.trackCount,
                                  ))
                              .toList(),
                        ),
                        SizedBox(height: 22),
                      ],
                      _SectionTitle('Titres téléchargés'),
                      if (downloads.downloadedSongs.isEmpty &&
                          downloads.downloadedPlaylists.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 48),
                          child: Center(
                            child: Column(
                              children: [
                                Icon(Icons.download_for_offline_outlined,
                                    size: 52, color: Sp.t3),
                                SizedBox(height: 12),
                                Text('Aucun contenu hors-ligne',
                                    style: TextStyle(
                                        color: Sp.t2,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600)),
                                SizedBox(height: 4),
                                Text(
                                    'Cliquez droit sur un titre ou ouvrez une playlist pour la télécharger.',
                                    style: TextStyle(
                                        color: Sp.t3, fontSize: 12.5)),
                              ],
                            ),
                          ),
                        )
                      else if (downloads.downloadedSongs.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Text('Aucun titre isolé téléchargé.',
                              style: TextStyle(color: Sp.t3, fontSize: 12.5)),
                        )
                      else ...[
                        _PlayAllRow(songs: downloads.downloadedSongs),
                        ...downloads.downloadedSongs
                            .map((s) => _OfflineSongRow(song: s)),
                      ],
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes o';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} Ko';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} Mo';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} Go';
}

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 10, top: 2),
        child: Text(text,
            style: TextStyle(
                color: Sp.t1, fontSize: 15, fontWeight: FontWeight.w700)),
      );
}

class _ProgressTile extends StatelessWidget {
  final OfflineDownloadProgress progress;
  const _ProgressTile({required this.progress});

  @override
  Widget build(BuildContext context) {
    final fraction = progress.fraction;
    final downloads = context.read<DownloadsProvider>();
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: Sp.bg2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Sp.bd),
      ),
      child: Row(
        children: [
          Icon(Icons.downloading_rounded, color: Sp.ac, size: 17),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(progress.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Sp.t1, fontSize: 12.5)),
                const SizedBox(height: 5),
                ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: fraction,
                    minHeight: 3,
                    backgroundColor: Sp.bg4,
                    valueColor: AlwaysStoppedAnimation(
                        Theme.of(context).colorScheme.primary),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Text(
              fraction == null
                  ? _formatBytes(progress.received)
                  : '${(fraction * 100).round()} %',
              style: TextStyle(color: Sp.t2, fontSize: 11)),
          IconButton(
            tooltip: 'Annuler',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            icon: Icon(Icons.close_rounded, color: Sp.t3, size: 16),
            onPressed: () => downloads.cancelDownload(progress.hash),
          ),
        ],
      ),
    );
  }
}

class _OfflinePlaylistCard extends StatelessWidget {
  final String playlistId;
  final String name;
  final int trackCount;
  const _OfflinePlaylistCard({
    required this.playlistId,
    required this.name,
    required this.trackCount,
  });

  @override
  Widget build(BuildContext context) {
    final downloads = context.read<DownloadsProvider>();
    return Container(
      width: 200,
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: Sp.bg2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Sp.bd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            height: 84,
            decoration: BoxDecoration(
              color: Sp.bg4,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Center(
                child:
                    Icon(Icons.queue_music_rounded, color: Sp.t3, size: 34)),
          ),
          const SizedBox(height: 10),
          Text(name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  color: Sp.t1, fontSize: 13, fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          Text('$trackCount titre${trackCount != 1 ? 's' : ''}',
              style: TextStyle(color: Sp.t2, fontSize: 11)),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: GestureDetector(
                  onTap: () async {
                    final tracks =
                        await downloads.getOfflinePlaylistTracks(playlistId);
                    if (!context.mounted) return;
                    if (tracks.isEmpty) {
                      ToastService.show(
                          context, 'Aucun titre disponible pour cette playlist');
                      return;
                    }
                    context
                        .read<PlayerProvider>()
                        .playSong(tracks.first, queue: tracks);
                  },
                  child: Container(
                    height: 28,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: Sp.ac,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.play_arrow_rounded,
                            color: Colors.white, size: 15),
                        const SizedBox(width: 3),
                        Text('Lire',
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Tooltip(
                message: 'Retirer des playlists hors-ligne',
                child: GestureDetector(
                  onTap: () async {
                    await downloads.unsyncPlaylist(playlistId);
                    if (context.mounted) {
                      ToastService.show(
                          context, 'Playlist retirée du hors-ligne');
                    }
                  },
                  child: Container(
                    width: 28,
                    height: 28,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: Sp.bg4,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Icon(Icons.delete_outline_rounded,
                        color: Sp.t3, size: 15),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PlayAllRow extends StatelessWidget {
  final List<Song> songs;
  const _PlayAllRow({required this.songs});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => context
                .read<PlayerProvider>()
                .playSong(songs.first, queue: songs),
            icon: Icon(Icons.play_arrow_rounded, color: Sp.ac, size: 18),
            label: Text('Tout lire (${songs.length})',
                style: TextStyle(
                    color: Sp.t1, fontSize: 12.5, fontWeight: FontWeight.w600)),
          ),
        ),
      );
}

class _OfflineSongRow extends StatelessWidget {
  final Song song;
  const _OfflineSongRow({required this.song});

  @override
  Widget build(BuildContext context) {
    final downloads = context.read<DownloadsProvider>();
    final songs = downloads.downloadedSongs;
    return Container(
      margin: const EdgeInsets.only(bottom: 3),
      decoration: BoxDecoration(
        color: Sp.bg2,
        borderRadius: BorderRadius.circular(7),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        onTap: () => context
            .read<PlayerProvider>()
            .playSong(song, queue: songs, index: songs.indexOf(song)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                    color: Sp.bg4, borderRadius: BorderRadius.circular(4)),
                child:
                    Icon(Icons.music_note_rounded, color: Sp.t3, size: 16),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(song.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: Sp.t1, fontSize: 12.5)),
                    Text('${song.artist} · ${song.album}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: Sp.t2, fontSize: 11)),
                  ],
                ),
              ),
              Text(song.formattedDuration,
                  style: TextStyle(color: Sp.t2, fontSize: 11.5)),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Supprimer du hors-ligne',
                padding: EdgeInsets.zero,
                constraints:
                    const BoxConstraints(minWidth: 28, minHeight: 28),
                icon: Icon(Icons.delete_outline_rounded,
                    color: Sp.t3, size: 16),
                onPressed: () async {
                  await downloads.deleteSong(song.hash, song.filepath);
                  if (context.mounted) {
                    ToastService.show(context, 'Titre retiré du hors-ligne');
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
