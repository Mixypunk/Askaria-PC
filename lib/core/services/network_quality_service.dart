import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Qualité de streaming audio, partagée par toute l'application.
///
/// Deux modes :
///  - manuel : `low` (128 kbps), `medium` (192 kbps), `high` (320 kbps) ou
///    `lossless` (fichier original, `bitrate=0`) ;
///  - automatique : WiFi/Ethernet → `high`, données mobiles → `medium`,
///    aucun réseau → `low`.
///
/// La valeur effective ([currentQuality]) est utilisée par
/// `SwingApiService.buildStreamUrl()` pour construire l'URL de stream.
class NetworkQualityService extends ChangeNotifier {
  static NetworkQualityService? _instance;
  static NetworkQualityService get instance =>
      _instance ??= NetworkQualityService._();
  NetworkQualityService._();

  static const List<String> supportedQualities = [
    'low',
    'medium',
    'high',
    'lossless',
  ];

  bool _autoQuality = false;
  String _manualQuality = 'high'; // 'low', 'medium', 'high', 'lossless'
  String _effectiveQuality = 'high';
  StreamSubscription? _connSub;

  bool get autoQuality => _autoQuality;
  String get manualQuality => _manualQuality;
  String get currentQuality => _effectiveQuality;

  /// Libellé lisible d'une qualité (pour les Paramètres).
  static String labelFor(String quality) {
    switch (quality) {
      case 'low':
        return 'Économique (128 kbps)';
      case 'medium':
        return 'Standard (192 kbps)';
      case 'lossless':
        return 'Lossless (FLAC)';
      default:
        return 'Haute qualité (320 kbps)';
    }
  }

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _autoQuality = prefs.getBool('auto_quality') ?? false;
      final saved = prefs.getString('audio_quality') ?? 'high';
      _manualQuality = supportedQualities.contains(saved) ? saved : 'high';
    } catch (e) {
      debugPrint('NetworkQualityService load error: $e');
    }

    await _updateEffectiveQuality();

    _connSub?.cancel();
    try {
      _connSub = Connectivity().onConnectivityChanged.listen((_) {
        if (_autoQuality) {
          _updateEffectiveQuality();
        }
      });
    } catch (e) {
      // Plugin indisponible (tests, plateforme sans réseau) : le mode manuel
      // reste pleinement fonctionnel.
      debugPrint('NetworkQualityService connectivity error: $e');
    }
  }

  Future<void> _updateEffectiveQuality() async {
    if (!_autoQuality) {
      if (_effectiveQuality != _manualQuality) {
        _effectiveQuality = _manualQuality;
        notifyListeners();
      }
      return;
    }

    try {
      final result = await Connectivity().checkConnectivity();
      String calculated;
      if (result.contains(ConnectivityResult.wifi) ||
          result.contains(ConnectivityResult.ethernet)) {
        calculated = 'high'; // WiFi / Ethernet → 320 kbps
      } else if (result.contains(ConnectivityResult.mobile)) {
        calculated = 'medium'; // Données mobiles → 192 kbps
      } else {
        calculated = 'low'; // Pas de connexion → 128 kbps
      }
      if (_effectiveQuality != calculated) {
        _effectiveQuality = calculated;
        notifyListeners();
      }
    } catch (_) {
      if (_effectiveQuality != _manualQuality) {
        _effectiveQuality = _manualQuality;
        notifyListeners();
      }
    }
  }

  Future<void> setAutoQuality(bool v) async {
    if (_autoQuality == v) return;
    _autoQuality = v;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_quality', v);
    final before = _effectiveQuality;
    await _updateEffectiveQuality();
    // Le switch doit se mettre à jour même si la qualité effective ne change pas.
    if (before == _effectiveQuality) notifyListeners();
  }

  Future<void> setAudioQuality(String quality) async {
    if (!supportedQualities.contains(quality)) return;
    if (_manualQuality == quality) return;
    _manualQuality = quality;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('audio_quality', quality);
    await _updateEffectiveQuality();
    // En mode auto, choisir une qualité manuelle ne change pas tout de suite
    // la qualité effective : notifier quand même pour l'UI.
    notifyListeners();
  }

  /// Retourne la qualité adaptée au réseau actuel.
  Future<String> getQuality() async {
    await _updateEffectiveQuality();
    return _effectiveQuality;
  }

  @override
  void dispose() {
    _connSub?.cancel();
    super.dispose();
  }
}
