import 'package:flutter_test/flutter_test.dart';
import 'package:mtg_artwork_picker/services/local_folder_import_service.dart';
import 'package:mtg_artwork_picker/services/version_selection_service.dart';

void main() {
  group('LocalFolderImportService.parseFileName', () {
    LocalArtFile parse(String name) =>
        LocalFolderImportService.parseFileName('/dir/$name')!;

    test('name, artist and set name', () {
      final f = parse('Lightning Bolt (Christopher Moeller) [Magic 2011].jpg');
      expect(f.cardName, 'Lightning Bolt');
      expect(f.artist, 'Christopher Moeller');
      expect(f.setHint, 'Magic 2011');
    });

    test('the set part is optional', () {
      final f = parse('Sol Ring (Mike Bierek).png');
      expect(f.cardName, 'Sol Ring');
      expect(f.artist, 'Mike Bierek');
      expect(f.setHint, isNull);
    });

    test('the artist is the last parenthesised group', () {
      final f = parse('Erase (Not the Urza\'s Legacy One) (Mark Zug).webp');
      expect(f.cardName, 'Erase (Not the Urza\'s Legacy One)');
      expect(f.artist, 'Mark Zug');
    });

    test("this app's export names are understood", () {
      final f = parse('Sol Ring (Mike Bierek) [C19] {221}_2.JPEG');
      expect(f.cardName, 'Sol Ring');
      expect(f.artist, 'Mike Bierek');
      expect(f.setHint, 'C19');
    });

    test('a name without artist gets an unknown artist', () {
      final f = parse('Counterspell [Alpha].jpg');
      expect(f.cardName, 'Counterspell');
      expect(f.artist, LocalFolderImportService.unknownArtist);
      expect(f.setHint, 'Alpha');
    });

    test('non-pictures are ignored', () {
      expect(LocalFolderImportService.parseFileName('/dir/notes.txt'), isNull);
      expect(
        LocalFolderImportService.parseFileName('/dir/print_data.json'),
        isNull,
      );
    });

    test('card names are deduplicated case-insensitively', () {
      final files = [
        parse('Sol Ring (A).jpg'),
        parse('sol ring (B).jpg'),
        parse('Island (C).jpg'),
      ];
      expect(LocalFolderImportService.cardNames(files), ['Sol Ring', 'Island']);
    });
  });

  group('VersionSelectionService set hint', () {
    Map<String, Object?> printing(
      String set,
      String setName, {
      String lang = 'fr',
      String artists = '',
    }) => {
      'set_code': set,
      'set_name': setName,
      'lang': lang,
      'artists': artists,
    };

    final printings = [
      printing('m10', 'Magic 2010', artists: 'Christopher Moeller'),
      printing('m11', 'Magic 2011', artists: 'Christopher Moeller'),
      printing(
        'clb',
        "Commander Legends: Battle for Baldur's Gate",
        artists: 'Someone',
      ),
    ];

    String pick(String? hint, {String artist = 'Christopher Moeller'}) =>
        VersionSelectionService.pickPrinting(
          printings,
          defaultLang: 'fr',
          artist: artist,
          preferNewest: false,
          avoidUniversesBeyond: false,
          setHint: hint,
        )['set_code'] as String;

    test('without a hint the usual ladder applies', () {
      expect(pick(null), 'm10');
    });

    test('a set name hint picks that set', () {
      expect(pick('Magic 2011'), 'm11');
    });

    test('a set code hint picks that set', () {
      expect(pick('M11'), 'm11');
    });

    test('set names match despite punctuation lost in file names', () {
      expect(pick("Commander Legends - Battle for Baldur's Gate"), 'clb');
    });

    test('an unknown set hint falls back to the usual ladder', () {
      expect(pick('Nope'), 'm10');
    });

    test('the hint beats the project set order', () {
      final got = VersionSelectionService.pickPrinting(
        printings,
        defaultLang: 'fr',
        artist: 'x',
        preferNewest: false,
        avoidUniversesBeyond: false,
        setOrder: const ['m10'],
        setHint: 'Magic 2011',
      );
      expect(got['set_code'], 'm11');
    });
  });
}
