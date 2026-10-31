import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:package_info_plus/package_info_plus.dart';

class UpdaterService {
  static const String repoOwner = 'Mixypunk';
  static const String repoName = 'Askaria-PC';

  /// Vérifie si une nouvelle version est disponible et retourne l'URL de téléchargement de l'exécutable
  static Future<String?> checkForUpdate() async {
    try {
      final response = await http.get(Uri.parse('https://api.github.com/repos/$repoOwner/$repoName/releases/latest'));
      
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final latestTarget = data['tag_name'] as String; // e.g. "v1.0.1"
        final cleanLatest = latestTarget.replaceAll('v', '');
        
        final packageInfo = await PackageInfo.fromPlatform();
        final currentVersion = packageInfo.version; // e.g. "1.0.0"

        if (_isNewerVersion(currentVersion, cleanLatest)) {
          final assets = data['assets'] as List;
          // Cherche l'asset se terminant par .exe
          final exeAsset = assets.firstWhere((asset) => asset['name'].toString().endsWith('.exe'), orElse: () => null);
          if (exeAsset != null) {
            return exeAsset['browser_download_url'] as String;
          }
        }
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// Démarre le téléchargement et exécute l'installateur à la fin avec vérifications d'intégrité
  static Future<void> downloadAndInstall(String url, Function(double) onProgress) async {
    // 1. Validation stricte de l'URL et du protocole HTTPS
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https') {
      throw Exception('URL de mise à jour non sécurisée (HTTPS requis).');
    }
    final host = uri.host.toLowerCase();
    final isAllowed = host == 'github.com' ||
        host == 'objects.githubusercontent.com' ||
        host.endsWith('.github.com');
    if (!isAllowed) {
      throw Exception('Domaine de mise à jour non autorisé : $host');
    }

    final tempDir = await getTemporaryDirectory();
    final tempPath = '${tempDir.path}\\Askaria-Update.exe';
    
    final client = http.Client();
    final request = http.Request('GET', uri);
    final response = await client.send(request);
    
    final total = response.contentLength ?? -1;
    int received = 0;
    
    final file = File(tempPath);
    if (await file.exists()) {
      try { await file.delete(); } catch (_) {}
    }
    final sink = file.openWrite();
    
    try {
      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total != -1 && total > 0) {
          onProgress((received / total).clamp(0.0, 1.0));
        }
      }
    } finally {
      await sink.flush();
      await sink.close();
      client.close();
    }

    // 2. Vérification d'intégrité de l'exécutable Windows PE (Magic bytes MZ = 0x4D, 0x5A)
    final fileLength = await file.length();
    if (fileLength < 1024 * 1024) { // Minimum 1 Mo pour un installateur Flutter Windows
      try { await file.delete(); } catch (_) {}
      throw Exception('Fichier de mise à jour incomplet ou corrompu (taille trop faible).');
    }

    final headerBytes = await file.openRead(0, 2).first;
    if (headerBytes.length < 2 || headerBytes[0] != 0x4D || headerBytes[1] != 0x5A) {
      try { await file.delete(); } catch (_) {}
      throw Exception('Le fichier téléchargé n\'est pas un exécutable Windows valide.');
    }

    // 3. Création sécurisée du script batch pour fermer l'app et exécuter l'installateur
    final cleanTempPath = tempPath.replaceAll('"', '');
    final batPath = '${tempDir.path}\\Askaria-Update.bat';
    final batContent = '''
@echo off
echo Mise a jour d'Askaria en cours... Veuillez patienter.
timeout /t 2 /nobreak > NUL
start "" "$cleanTempPath" /SILENT /FORCECLOSEAPPLICATIONS
del "%~f0"
''';
    await File(batPath).writeAsString(batContent);

    // Lancer le script en arrière-plan
    await Process.start('cmd.exe', ['/c', batPath], mode: ProcessStartMode.detached);
    
    // Ferme l'application courante pour déverrouiller l'exécutable
    exit(0);
  }

  /// Compare deux versions sémantiques basiques "x.y.z"
  static bool _isNewerVersion(String current, String latest) {
    List<int> currParts = current.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    List<int> latestParts = latest.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    
    for (int i = 0; i < 3; i++) {
      int curr = i < currParts.length ? currParts[i] : 0;
      int lat = i < latestParts.length ? latestParts[i] : 0;
      if (lat > curr) return true;
      if (lat < curr) return false;
    }
    return false;
  }
}
