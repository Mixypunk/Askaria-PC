import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:askaria_pc/core/services/updater_service.dart';

void main() {
  group('UpdaterService.isNewerVersion', () {
    test('détecte une version plus récente', () {
      expect(UpdaterService.isNewerVersion('1.0.0', '1.0.1'), isTrue);
      expect(UpdaterService.isNewerVersion('1.0.0', '1.1.0'), isTrue);
      expect(UpdaterService.isNewerVersion('1.0.0', '2.0.0'), isTrue);
      expect(UpdaterService.isNewerVersion('1.9.9', '1.10.0'), isTrue);
    });

    test('refuse les versions identiques ou plus anciennes', () {
      expect(UpdaterService.isNewerVersion('1.0.1', '1.0.1'), isFalse);
      expect(UpdaterService.isNewerVersion('1.0.2', '1.0.1'), isFalse);
      expect(UpdaterService.isNewerVersion('2.0.0', '1.9.9'), isFalse);
      expect(UpdaterService.isNewerVersion('1.0.0', '1.0.0'), isFalse);
    });

    test('gère les versions partielles et le suffixe +build', () {
      expect(UpdaterService.isNewerVersion('1.0', '1.0.1'), isTrue);
      expect(UpdaterService.isNewerVersion('1.0.0+5', '1.0.1'), isTrue);
      expect(UpdaterService.isNewerVersion('1.0.1+9', '1.0.1+12'), isFalse);
      expect(UpdaterService.isNewerVersion('1.0.0', '1.0'), isFalse);
    });

    test('tolère une version non numérique sans planter', () {
      expect(UpdaterService.isNewerVersion('1.0.0', '1.0.x'), isFalse);
    });
  });

  group('UpdaterService.isValidUpdateUrl', () {
    test('accepte HTTPS sur les domaines GitHub', () {
      expect(
        UpdaterService.isValidUpdateUrl(
            'https://github.com/Mixypunk/Askaria-PC/releases/download/v1.0.1/Askaria-Setup.exe'),
        isTrue,
      );
      expect(
        UpdaterService.isValidUpdateUrl(
            'https://objects.githubusercontent.com/asset.exe'),
        isTrue,
      );
      expect(
        UpdaterService.isValidUpdateUrl(
            'https://release-assets.githubusercontent.com/asset.exe'),
        isTrue,
      );
      expect(
        UpdaterService.isValidUpdateUrl('https://sub.github.com/asset.exe'),
        isTrue,
      );
    });

    test('refuse HTTP, autres domaines et URLs invalides', () {
      expect(
        UpdaterService.isValidUpdateUrl(
            'http://github.com/Mixypunk/Askaria-PC/releases/download/v1/a.exe'),
        isFalse,
      );
      expect(UpdaterService.isValidUpdateUrl('https://example.com/a.exe'),
          isFalse);
      expect(
          UpdaterService.isValidUpdateUrl('https://github.com.evil.com/a.exe'),
          isFalse);
      expect(UpdaterService.isValidUpdateUrl('https://evilgithub.com/a.exe'),
          isFalse);
      expect(UpdaterService.isValidUpdateUrl('ftp://github.com/a.exe'), isFalse);
      expect(UpdaterService.isValidUpdateUrl('pas une url'), isFalse);
      expect(UpdaterService.isValidUpdateUrl(''), isFalse);
    });
  });

  group('UpdaterService.parseSha256', () {
    const hex =
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

    test('extrait une empreinte hexadécimale', () {
      expect(UpdaterService.parseSha256(hex), hex);
      expect(UpdaterService.parseSha256('sha256:$hex'), hex);
      expect(UpdaterService.parseSha256('$hex  Askaria-Setup.exe'), hex);
      expect(UpdaterService.parseSha256(hex.toUpperCase()), hex);
    });

    test('refuse les valeurs invalides', () {
      expect(UpdaterService.parseSha256(null), isNull);
      expect(UpdaterService.parseSha256(''), isNull);
      expect(UpdaterService.parseSha256('sha256:1234'), isNull);
      expect(UpdaterService.parseSha256(List.filled(63, 'a').join()), isNull);
      expect(UpdaterService.parseSha256(List.filled(64, 'g').join()), isNull);
      expect(UpdaterService.parseSha256(List.filled(65, 'a').join()), isNull);
    });
  });

  group('UpdaterService.sha256OfBytes', () {
    test('calcule le SHA-256 attendu', () {
      expect(
        UpdaterService.sha256OfBytes(utf8.encode('abc')),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
    });

    test('chaîne vide', () {
      expect(
        UpdaterService.sha256OfBytes(const []),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
    });
  });

  test('UpdateRelease conserve version, URL et empreinte', () {
    const release = UpdateRelease(
      version: '1.0.2',
      url: 'https://github.com/x/y/releases/download/v1.0.2/a.exe',
      sha256: 'abc',
    );
    expect(release.version, '1.0.2');
    expect(release.url, contains('releases/download'));
    expect(release.sha256, 'abc');
  });
}
