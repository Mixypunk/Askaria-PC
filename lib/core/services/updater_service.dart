import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Nouvelle version publiée sur GitHub, avec son empreinte SHA-256.
class UpdateRelease {
  final String version;

  /// URL HTTPS de l'installeur `.exe`.
  final String url;

  /// Empreinte SHA-256 attendue de l'installeur (hexadécimal minuscule).
  final String? sha256;

  const UpdateRelease({
    required this.version,
    required this.url,
    this.sha256,
  });
}

class UpdaterService {
  static const String repoOwner = 'Mixypunk';
  static const String repoName = 'Askaria-PC';

  /// Taille minimale d'un installeur Windows valide (1 Mo).
  static const int minInstallerBytes = 1024 * 1024;

  /// Vérifie si une nouvelle version est disponible et retourne la release
  /// (URL de téléchargement + empreinte SHA-256).
  static Future<UpdateRelease?> checkForUpdate() async {
    try {
      final response = await http.get(
        Uri.parse(
            'https://api.github.com/repos/$repoOwner/$repoName/releases/latest'),
        headers: {
          'Accept': 'application/vnd.github+json',
          'X-GitHub-Api-Version': '2022-11-28',
        },
      ).timeout(const Duration(seconds: 10));

      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        if (data is! Map) return null;
        final latestTarget = data['tag_name']?.toString() ?? '';
        final cleanLatest = latestTarget.replaceFirst(RegExp(r'^[vV]'), '');
        if (cleanLatest.isEmpty) return null;

        final packageInfo = await PackageInfo.fromPlatform();
        final currentVersion = packageInfo.version;

        if (isNewerVersion(currentVersion, cleanLatest)) {
          final assets = data['assets'];
          if (assets is! List) return null;
          final exeAsset = _firstExeAsset(assets);
          if (exeAsset == null) return null;
          final url = exeAsset['browser_download_url']?.toString() ?? '';
          if (!isValidUpdateUrl(url)) return null;

          // GitHub fournit `digest: "sha256:..."` sur chaque asset récent.
          var sha = parseSha256(exeAsset['digest']?.toString());
          // Repli : fichier `<installeur>.sha256` publié à côté de l'exe.
          if (sha == null) {
            sha = await _fetchSidecarSha256(assets, exeAsset['name']?.toString());
          }
          return UpdateRelease(
            version: cleanLatest,
            url: url,
            sha256: sha,
          );
        }
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  static Map? _firstExeAsset(List assets) {
    for (final asset in assets) {
      if (asset is Map && asset['name'].toString().endsWith('.exe')) {
        return asset;
      }
    }
    return null;
  }

  static Future<String?> _fetchSidecarSha256(
      List assets, String? exeName) async {
    if (exeName == null || exeName.isEmpty) return null;
    final wanted = '$exeName.sha256';
    for (final asset in assets) {
      if (asset is! Map) continue;
      if (asset['name']?.toString() != wanted) continue;
      final url = asset['browser_download_url']?.toString() ?? '';
      if (!isValidUpdateUrl(url)) return null;
      try {
        final r = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 10));
        if (r.statusCode == 200) return parseSha256(r.body);
      } catch (_) {}
      return null;
    }
    return null;
  }

  /// Extrait une empreinte SHA-256 (64 caractères hexadécimaux) d'un texte
  /// `sha256:<hex>`, `<hex>  Askaria-Setup.exe` ou `<hex>`.
  static String? parseSha256(String? raw) {
    if (raw == null) return null;
    final match = RegExp(r'(?<![0-9a-fA-F])([0-9a-fA-F]{64})(?![0-9a-fA-F])')
        .firstMatch(raw.trim());
    return match?.group(1)?.toLowerCase();
  }

  /// N'autorise que HTTPS et les domaines de publication GitHub.
  static bool isValidUpdateUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return false;
    final host = uri.host.toLowerCase();
    return host == 'github.com' ||
        host == 'objects.githubusercontent.com' ||
        host == 'release-assets.githubusercontent.com' ||
        host.endsWith('.github.com');
  }

  /// Calcule l'empreinte SHA-256 d'un contenu (utile aux tests).
  static String sha256OfBytes(List<int> bytes) =>
      crypto.sha256.convert(bytes).toString();

  /// Démarre le téléchargement et exécute l'installateur à la fin avec
  /// vérifications d'intégrité (HTTPS/domaine, taille, en-tête MZ, SHA-256).
  static Future<void> downloadAndInstall(
      String url, void Function(double) onProgress,
      {String? expectedSha256}) async {
    // 1. Validation stricte de l'URL et du protocole HTTPS
    if (!isValidUpdateUrl(url)) {
      final uri = Uri.tryParse(url);
      if (uri == null || uri.scheme != 'https') {
        throw Exception('URL de mise à jour non sécurisée (HTTPS requis).');
      }
      throw Exception(
          'Domaine de mise à jour non autorisé : ${uri.host.toLowerCase()}');
    }
    final expected = parseSha256(expectedSha256);
    if (expected == null) {
      throw Exception('Empreinte SHA-256 de la mise à jour manquante ou invalide.');
    }

    final tempDir = await getTemporaryDirectory();
    final tempPath = '${tempDir.path}${Platform.pathSeparator}Askaria-Update.exe';

    final client = http.Client();
    final request = http.Request('GET', Uri.parse(url));
    http.StreamedResponse response;
    try {
      response = await client.send(request).timeout(const Duration(seconds: 30));
    } catch (_) {
      client.close();
      throw Exception('Téléchargement de la mise à jour impossible.');
    }
    if (response.statusCode != 200) {
      try {
        await response.stream.drain();
      } catch (_) {}
      client.close();
      throw Exception('Erreur serveur lors du téléchargement (${response.statusCode}).');
    }

    final total = response.contentLength ?? -1;
    int received = 0;

    final file = File(tempPath);
    if (await file.exists()) {
      try {
        await file.delete();
      } catch (_) {}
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

    // 2. Taille minimale
    final fileLength = await file.length();
    if (fileLength < minInstallerBytes) {
      try {
        await file.delete();
      } catch (_) {}
      throw Exception('Fichier de mise à jour incomplet ou corrompu (taille trop faible).');
    }

    // 3. Empreinte SHA-256 (avant toute exécution)
    final digest = await crypto.sha256.bind(file.openRead()).first;
    if (digest.toString().toLowerCase() != expected) {
      try {
        await file.delete();
      } catch (_) {}
      throw Exception('Empreinte SHA-256 invalide : mise à jour refusée.');
    }

    // 4. En-tête exécutable Windows PE (Magic bytes MZ = 0x4D, 0x5A)
    final headerBytes = await file.openRead(0, 2).first;
    if (headerBytes.length < 2 || headerBytes[0] != 0x4D || headerBytes[1] != 0x5A) {
      try {
        await file.delete();
      } catch (_) {}
      throw Exception('Le fichier téléchargé n\'est pas un exécutable Windows valide.');
    }

    // 5. Script batch : l'installateur est dans le même dossier que le script
    // (`%~dp0`), donc aucun chemin utilisateur n'est interpolé (pas
    // d'échappement de `%`, `&`, guillemets…).
    final batPath = '${tempDir.path}${Platform.pathSeparator}Askaria-Update.bat';
    const batContent = '@echo off\r\n'
        'echo Mise a jour d\'Askaria en cours... Veuillez patienter.\r\n'
        'timeout /t 2 /nobreak > NUL\r\n'
        'start "" "%~dp0Askaria-Update.exe" /SILENT /FORCECLOSEAPPLICATIONS\r\n'
        'del "%~f0"\r\n';
    await File(batPath).writeAsString(batContent, flush: true);

    // Lancer le script en arrière-plan
    await Process.start('cmd.exe', ['/c', batPath],
        mode: ProcessStartMode.detached);

    // Ferme l'application courante pour déverrouiller l'exécutable
    exit(0);
  }

  /// Compare deux versions sémantiques basiques "x.y.z" (le suffixe `+build`
  /// est ignoré). Retourne `true` si [latest] est strictement plus récente.
  static bool isNewerVersion(String current, String latest) {
    final currParts = current
        .split('+')
        .first
        .split('.')
        .map((e) => int.tryParse(e) ?? 0)
        .toList();
    final latestParts = latest
        .split('+')
        .first
        .split('.')
        .map((e) => int.tryParse(e) ?? 0)
        .toList();

    for (int i = 0; i < 3; i++) {
      final curr = i < currParts.length ? currParts[i] : 0;
      final lat = i < latestParts.length ? latestParts[i] : 0;
      if (lat > curr) return true;
      if (lat < curr) return false;
    }
    return false;
  }
}
