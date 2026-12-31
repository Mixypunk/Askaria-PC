import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Un client HTTP robuste qui ajoute :
/// 1. Des timeouts automatiques pour chaque requête.
/// 2. Un retry automatique (avec exponential backoff) en cas d'erreur réseau
///    transitoire — uniquement pour les méthodes idempotentes.
class ResilientHttpClient extends http.BaseClient {
  final http.Client _inner = http.Client();
  final int maxRetries;
  final Duration timeout;

  ResilientHttpClient({
    this.maxRetries = 3,
    this.timeout = const Duration(seconds: 12),
  });

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final method = request.method.toUpperCase();
    final idempotent =
        method == 'GET' || method == 'HEAD' || method == 'OPTIONS';

    // Ne jamais rejouer une requête non idempotente : un POST qui a réussi
    // côté serveur mais dont la réponse a expiré créerait un doublon
    // (playlist, favori togglé deux fois, etc.).
    if (!idempotent) {
      return _inner.send(_copyRequest(request)).timeout(timeout);
    }

    int attempts = 0;

    while (true) {
      attempts++;
      try {
        final response =
            await _inner.send(_copyRequest(request)).timeout(timeout);
        return response;
      } on TimeoutException catch (e, stack) {
        if (attempts >= maxRetries) {
          debugPrint('HTTP timeout après $attempts essais: ${request.url} $e\n$stack');
          rethrow;
        }
        debugPrint('HTTP timeout, retry $attempts/$maxRetries: ${request.url}');
      } on SocketException catch (e, stack) {
        if (attempts >= maxRetries) {
          debugPrint('HTTP réseau indisponible après $attempts essais: ${request.url} $e\n$stack');
          rethrow;
        }
        debugPrint('HTTP SocketException, retry $attempts/$maxRetries: ${request.url}');
      } catch (e) {
        // Autres erreurs non transitoires, on ne retry pas par défaut.
        rethrow;
      }

      // Exponential backoff : 500 ms, 1 s, 2 s...
      await Future.delayed(Duration(milliseconds: 500 * (1 << (attempts - 1))));
    }
  }

  /// Copie la requête car le framework http empêche de renvoyer la même
  /// instance BaseRequest deux fois.
  http.BaseRequest _copyRequest(http.BaseRequest request) {
    if (request is http.Request) {
      final copy = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes
        ..encoding = request.encoding
        ..followRedirects = request.followRedirects
        ..maxRedirects = request.maxRedirects;
      return copy;
    }
    // Fallback pour MultipartRequest ou StreamedRequest (plus complexe à
    // cloner, on renvoie l'original).
    return request;
  }

  @override
  void close() {
    _inner.close();
    super.close();
  }
}
