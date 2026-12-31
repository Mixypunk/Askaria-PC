import 'package:flutter_test/flutter_test.dart';
import 'package:askaria_pc/core/services/api_service.dart';
import 'package:askaria_pc/core/services/network_quality_service.dart';

void main() {
  group('SwingApiService.bitrateForQuality', () {
    test('mappe les qualités vers les débits du serveur', () {
      expect(SwingApiService.bitrateForQuality('low'), '128');
      expect(SwingApiService.bitrateForQuality('medium'), '192');
      expect(SwingApiService.bitrateForQuality('high'), '320');
      expect(SwingApiService.bitrateForQuality('lossless'), '0');
    });

    test('qualité inconnue → repli 320 kbps', () {
      expect(SwingApiService.bitrateForQuality(''), '320');
      expect(SwingApiService.bitrateForQuality('ultra'), '320');
    });
  });

  group('SwingApiService.sanitizeHash', () {
    test('conserve les caractères autorisés', () {
      expect(SwingApiService.sanitizeHash('abc_123-XYZ'), 'abc_123-XYZ');
    });

    test('neutralise le path traversal', () {
      expect(SwingApiService.sanitizeHash('../../etc/passwd'), 'etcpasswd');
      expect(SwingApiService.sanitizeHash(r'..\..\evil'), 'evil');
      expect(SwingApiService.sanitizeHash('/music/track.flac'), 'musictrackflac');
      expect(SwingApiService.sanitizeHash('..'), '');
    });

    test('supprime les séparateurs de chemin et caractères spéciaux', () {
      expect(SwingApiService.sanitizeHash('a/b\\c:d*e?f'), 'abcdef');
    });
  });

  group('AccountRecoveryStatus.fromJson', () {
    test('lit les valeurs numériques', () {
      final status = AccountRecoveryStatus.fromJson({
        'enabled': true,
        'code_ttl_minutes': 20,
        'min_password_length': 10,
        'request_cooldown_seconds': 90,
      });
      expect(status.enabled, isTrue);
      expect(status.codeTtlMinutes, 20);
      expect(status.minPasswordLength, 10);
      expect(status.requestCooldownSeconds, 90);
    });

    test('valeurs par défaut si champs absents', () {
      final status = AccountRecoveryStatus.fromJson(const {});
      expect(status.enabled, isFalse);
      expect(status.codeTtlMinutes, 15);
      expect(status.minPasswordLength, 8);
      expect(status.requestCooldownSeconds, 60);
    });

    test('tolère les nombres sous forme de chaîne', () {
      final status = AccountRecoveryStatus.fromJson({
        'enabled': true,
        'code_ttl_minutes': '30',
        'min_password_length': '12',
        'request_cooldown_seconds': '45',
      });
      expect(status.codeTtlMinutes, 30);
      expect(status.minPasswordLength, 12);
      expect(status.requestCooldownSeconds, 45);
    });

    test('enabled doit valoir strictement true', () {
      expect(AccountRecoveryStatus.fromJson({'enabled': 1}).enabled, isFalse);
      expect(AccountRecoveryStatus.fromJson({'enabled': 'true'}).enabled, isFalse);
    });
  });

  group('NetworkQualityService', () {
    test('qualités supportées', () {
      expect(NetworkQualityService.supportedQualities,
          ['low', 'medium', 'high', 'lossless']);
    });

    test('libellés lisibles', () {
      expect(NetworkQualityService.labelFor('low'), contains('128'));
      expect(NetworkQualityService.labelFor('medium'), contains('192'));
      expect(NetworkQualityService.labelFor('high'), contains('320'));
      expect(NetworkQualityService.labelFor('lossless'), contains('Lossless'));
      expect(NetworkQualityService.labelFor('inconnu'), contains('320'));
    });

    test('état par défaut : manuel, haute qualité', () {
      final q = NetworkQualityService.instance;
      expect(q.autoQuality, isFalse);
      expect(q.manualQuality, 'high');
      expect(q.currentQuality, 'high');
    });
  });
}
