import 'package:flutter_test/flutter_test.dart';
import 'package:askaria_pc/core/services/lyrics_service.dart';

void main() {
  group('LyricsService.parseLyrics', () {
    test('retourne null pour une réponse absente', () {
      expect(LyricsService.parseLyrics(null), isNull);
    });

    test('paroles synchronisées', () {
      final result = LyricsService.parseLyrics({
        'synced': true,
        'lyrics': [
          {'time': 1000, 'text': 'Première ligne'},
          {'time': 2500.0, 'text': 'Deuxième ligne'},
          {'time': 'invalide', 'text': 'ignorée'},
        ],
      });
      expect(result, isNotNull);
      expect(result!.isSynced, isTrue);
      expect(result.rawText, 'synced');
      expect(result.syncedLines, hasLength(2));
      expect(result.syncedLines![0], {'time': 1000, 'text': 'Première ligne'});
      expect(result.syncedLines![1], {'time': 2500, 'text': 'Deuxième ligne'});
      expect(result.unsyncedLines, isNull);
    });

    test('paroles non synchronisées (liste)', () {
      final result = LyricsService.parseLyrics({
        'synced': false,
        'lyrics': ['Ligne 1', 'Ligne 2'],
      });
      expect(result, isNotNull);
      expect(result!.isSynced, isFalse);
      expect(result.unsyncedLines, ['Ligne 1', 'Ligne 2']);
      expect(result.rawText, 'Ligne 1\nLigne 2');
      expect(result.syncedLines, isNull);
    });

    test('paroles brutes (texte)', () {
      final result = LyricsService.parseLyrics({
        'synced': false,
        'lyrics': 'Paroles brutes',
      });
      expect(result, isNotNull);
      expect(result!.isSynced, isFalse);
      expect(result.rawText, 'Paroles brutes');
      expect(result.unsyncedLines, isNull);
    });

    test('texte avec synced=true reste un texte brut', () {
      final result = LyricsService.parseLyrics({
        'synced': true,
        'lyrics': 'Texte',
      });
      expect(result!.isSynced, isTrue);
      expect(result.rawText, 'Texte');
      expect(result.syncedLines, isNull);
    });

    test('réponse vide', () {
      final result = LyricsService.parseLyrics(const {});
      expect(result, isNotNull);
      expect(result!.isSynced, isFalse);
      expect(result.rawText, isNull);
      expect(result.syncedLines, isNull);
      expect(result.unsyncedLines, isNull);
    });
  });
}
