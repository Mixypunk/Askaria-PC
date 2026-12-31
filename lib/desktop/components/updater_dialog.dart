import 'package:flutter/material.dart';
import '../../core/services/updater_service.dart';
import '../../main.dart'; // Palette Sp

class UpdaterDialog extends StatefulWidget {
  final UpdateRelease update;

  const UpdaterDialog({super.key, required this.update});

  static void showIfUpdateAvailable(BuildContext context, UpdateRelease update) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => UpdaterDialog(update: update),
    );
  }

  @override
  State<UpdaterDialog> createState() => _UpdaterDialogState();
}

class _UpdaterDialogState extends State<UpdaterDialog> {
  bool _isDownloading = false;
  double _progress = 0;
  String _statusMessage = 'Une nouvelle version est disponible.';

  Future<void> _startDownload() async {
    setState(() {
      _isDownloading = true;
      _statusMessage = 'Téléchargement en cours...';
    });

    try {
      await UpdaterService.downloadAndInstall(
        widget.update.url,
        (progress) {
          if (mounted) {
            setState(() {
              _progress = progress;
              if (progress == 1.0) {
                _statusMessage = 'Vérification et lancement de l\'installation...';
              }
            });
          }
        },
        expectedSha256: widget.update.sha256,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _isDownloading = false;
          _statusMessage = 'Erreur lors du téléchargement.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: Sp.bg2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: Sp.bd),
      ),
      title: Row(
        children: [
          Icon(Icons.system_update_rounded, color: Sp.ac),
          SizedBox(width: 12),
          Text('Mise à jour disponible',
              style: TextStyle(
                  color: Sp.t1, fontSize: 18, fontWeight: FontWeight.bold)),
        ],
      ),
      content: SizedBox(
        width: 350,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Version ${widget.update.version}',
                style: TextStyle(
                    color: Sp.t2, fontSize: 12, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text(_statusMessage,
                style: TextStyle(color: Sp.t2, fontSize: 14)),
            const SizedBox(height: 24),
            if (_isDownloading) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: _progress,
                  backgroundColor: Sp.bg3,
                  valueColor: AlwaysStoppedAnimation<Color>(Sp.ac),
                  minHeight: 8,
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: Text('${(_progress * 100).toStringAsFixed(1)}%',
                    style: TextStyle(color: Sp.t2, fontSize: 12)),
              )
            ]
          ],
        ),
      ),
      actions: [
        if (!_isDownloading)
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text('Plus tard', style: TextStyle(color: Sp.t3)),
          ),
        if (!_isDownloading)
          ElevatedButton(
            onPressed: _startDownload,
            style: ElevatedButton.styleFrom(
              backgroundColor: Sp.ac,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Télécharger',
                style: TextStyle(
                    color: Colors.white, fontWeight: FontWeight.w600)),
          ),
      ],
    );
  }
}
