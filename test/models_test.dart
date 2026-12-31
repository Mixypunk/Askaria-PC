import 'package:flutter_test/flutter_test.dart';
import 'package:askaria_pc/core/models/song.dart';
import 'package:askaria_pc/core/models/album.dart';

void main() {
  group('Song.fromJson', () {
    test('lit le format serveur officiel (artists / albumartists)', () {
      final song = Song.fromJson({
        'trackhash': 'abc123',
        'title': 'Titre',
        'album': 'Album',
        'albumhash': 'alb1',
        'duration': 245,
        'track': 3,
        'filepath': '/music/artiste/album/03 - Titre.flac',
        'image': 'img',
        'artists': [
          {'name': 'Artiste', 'artisthash': 'art1'},
        ],
      });

      expect(song.hash, 'abc123');
      expect(song.title, 'Titre');
      expect(song.artist, 'Artiste');
      expect(song.artistHash, 'art1');
      expect(song.albumHash, 'alb1');
      expect(song.trackNumber, 3);
      expect(song.formattedDuration, '4:05');
      expect(song.isLossless, isTrue);
      expect(song.audioFormat, 'FLAC');
    });

    test('valeurs par défaut', () {
      final song = Song.fromJson(const {});
      expect(song.hash, '');
      expect(song.title, 'Unknown');
      expect(song.artist, 'Unknown Artist');
      expect(song.album, 'Unknown Album');
      expect(song.duration, 0);
      expect(song.formattedDuration, '0:00');
      expect(song.isLossless, isFalse);
      expect(song.audioFormat, '');
    });

    test('album_hash, path et trackno', () {
      final song = Song.fromJson({
        'hash': 'h2',
        'album_hash': 'alb3',
        'path': '/music/x/02.flac',
        'trackno': 2,
        'duration': 61,
      });
      expect(song.hash, 'h2');
      expect(song.albumHash, 'alb3');
      expect(song.filepath, '/music/x/02.flac');
      expect(song.trackNumber, 2);
      expect(song.formattedDuration, '1:01');
      expect(song.audioFormat, 'FLAC');
    });

    test('égalité par hash', () {
      const a = Song(
        hash: 'same',
        title: 'A',
        artist: 'X',
        album: 'Y',
        albumHash: '',
        artistHash: '',
        duration: 1,
      );
      const b = Song(
        hash: 'same',
        title: 'B',
        artist: 'X',
        album: 'Y',
        albumHash: '',
        artistHash: '',
        duration: 2,
      );
      const c = Song(
        hash: 'other',
        title: 'A',
        artist: 'X',
        album: 'Y',
        albumHash: '',
        artistHash: '',
        duration: 1,
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(c));
    });

    test('fromDeezer', () {
      final song = Song.fromDeezer({
        'id': 42,
        'title': 'Preview',
        'artist': {'name': 'Deezer Artist'},
        'album': {
          'title': 'Deezer Album',
          'cover_xl': 'https://example.com/cover.jpg',
        },
        'duration': 30,
        'preview': 'https://example.com/preview.mp3',
      });
      expect(song.hash, 'dz_42');
      expect(song.artist, 'Deezer Artist');
      expect(song.album, 'Deezer Album');
      expect(song.filepath, 'https://example.com/preview.mp3');
      expect(song.image, 'https://example.com/cover.jpg');
    });
  });

  group('Album', () {
    test('fromJson avec albumartists et date', () {
      final album = Album.fromJson({
        'albumhash': 'alb1',
        'title': 'Album',
        'date': '2021-05-01',
        'count': 12,
        'image': 'alb1.webp',
        'albumartists': [
          {'name': 'Artiste', 'artisthash': 'art1'},
        ],
      });
      expect(album.hash, 'alb1');
      expect(album.title, 'Album');
      expect(album.artist, 'Artiste');
      expect(album.artistHash, 'art1');
      expect(album.year, 2021);
      expect(album.trackCount, 12);
      expect(album.image, 'alb1.webp');
    });

    test('valeurs par défaut', () {
      final album = Album.fromJson(const {});
      expect(album.hash, '');
      expect(album.title, 'Unknown Album');
      expect(album.artist, 'Unknown Artist');
      expect(album.year, isNull);
    });
  });

  group('Artist', () {
    test('fromJson', () {
      final artist = Artist.fromJson({
        'artisthash': 'art1',
        'name': 'Artiste',
        'albumcount': 3,
        'trackcount': 24,
        'image': 'art1.webp',
        'help_text': '24 titres',
      });
      expect(artist.hash, 'art1');
      expect(artist.name, 'Artiste');
      expect(artist.albumCount, 3);
      expect(artist.trackCount, 24);
      expect(artist.image, 'art1.webp');
      expect(artist.helpText, '24 titres');
    });

    test('image par défaut basée sur le hash', () {
      final artist = Artist.fromJson({'hash': 'h9'});
      expect(artist.image, 'h9.webp');
    });
  });

  group('Playlist', () {
    test('fromJson avec extra.description et is_public', () {
      final pl = Playlist.fromJson({
        'id': 7,
        'name': 'Ma playlist',
        'extra': {'description': 'Desc'},
        'count': 5,
        'is_public': 1,
      });
      expect(pl.id, '7');
      expect(pl.name, 'Ma playlist');
      expect(pl.description, 'Desc');
      expect(pl.trackCount, 5);
      expect(pl.imageHash, '7');
      expect(pl.isPublic, isTrue);
    });

    test('valeurs par défaut', () {
      final pl = Playlist.fromJson(const {});
      expect(pl.id, '');
      expect(pl.name, 'Unnamed Playlist');
      expect(pl.isPublic, isFalse);
    });
  });
}
