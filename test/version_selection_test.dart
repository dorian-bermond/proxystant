import 'package:flutter_test/flutter_test.dart';
import 'package:mtg_artwork_picker/services/version_selection_service.dart';

Map<String, Object?> printing(
  String set, {
  String lang = 'fr',
  String artists = '',
  int? ub,
}) => {
  'set_code': set,
  'lang': lang,
  'artists': artists,
  'is_universes_beyond': ub,
};

void main() {
  group('VersionSelectionService.pickPrinting', () {
    // Oldest first, as the DAO returns them.
    final printings = [
      printing('c19', artists: 'Mike Bierek'),
      printing('fin', artists: 'Yoshitaka Amano', ub: 1),
      printing('fic', artists: 'Yoshitaka Amano', lang: 'en', ub: 1),
    ];

    String pick({
      required bool avoid,
      String artist = 'Yoshitaka Amano',
      bool newest = true,
      List<Map<String, Object?>>? pool,
    }) {
      return VersionSelectionService.pickPrinting(
        pool ?? printings,
        defaultLang: 'fr',
        artist: artist,
        preferNewest: newest,
        avoidUniversesBeyond: avoid,
      )['set_code'] as String;
    }

    test('off: the artist match wins even when it is Universes Beyond', () {
      expect(pick(avoid: false), 'fin');
    });

    test('on: a regular printing beats a Universes Beyond artist match', () {
      expect(pick(avoid: true), 'c19');
    });

    test('on: Universes Beyond is still used when nothing else exists', () {
      expect(pick(avoid: true, pool: printings.sublist(1)), 'fin');
    });

    test('on: a regular printing in another language outranks UB in the '
        'default language', () {
      final pool = [
        printing('c19', lang: 'en', artists: 'Mike Bierek'),
        printing('fin', artists: 'Yoshitaka Amano', ub: 1),
      ];
      expect(pick(avoid: true, pool: pool), 'c19');
    });

    test('on: an allow-listed Universes Beyond set ranks like a regular one',
        () {
      final target = VersionSelectionService.pickPrinting(
        printings,
        defaultLang: 'fr',
        artist: 'Yoshitaka Amano',
        preferNewest: true,
        avoidUniversesBeyond: true,
        allowedUniversesBeyondSets: {'fin'},
      );
      expect(target['set_code'], 'fin');
    });

    test('on: the allow-list does not rescue other Universes Beyond sets', () {
      final target = VersionSelectionService.pickPrinting(
        printings,
        defaultLang: 'fr',
        artist: 'Yoshitaka Amano',
        preferNewest: true,
        avoidUniversesBeyond: true,
        allowedUniversesBeyondSets: {'ltr'},
      );
      expect(target['set_code'], 'c19');
    });

    test('set order: the first listed set the card has wins outright', () {
      final target = VersionSelectionService.pickPrinting(
        printings,
        defaultLang: 'fr',
        artist: 'Mike Bierek',
        preferNewest: true,
        avoidUniversesBeyond: true,
        setOrder: ['LTR', 'fin', 'c19'],
      );
      // LTR is not among the printings; FIN is listed, so it beats both the
      // artist match (C19) and the Universes Beyond avoidance.
      expect(target['set_code'], 'fin');
    });

    test('set order: inside the set, the default language is preferred', () {
      final pool = [
        printing('fin', lang: 'en', artists: 'Yoshitaka Amano', ub: 1),
        printing('fin', artists: 'Yoshitaka Amano', ub: 1),
      ];
      final target = VersionSelectionService.pickPrinting(
        pool,
        defaultLang: 'fr',
        artist: 'Nobody',
        preferNewest: false,
        avoidUniversesBeyond: false,
        setOrder: ['fin'],
      );
      expect(target['lang'], 'fr');
    });

    test('set order: no listed set matches, the usual ladder applies', () {
      expect(
        VersionSelectionService.pickPrinting(
          printings,
          defaultLang: 'fr',
          artist: 'Yoshitaka Amano',
          preferNewest: true,
          avoidUniversesBeyond: true,
          setOrder: ['ltr', 'who'],
        )['set_code'],
        'c19',
      );
    });

    test('rows from before the column existed count as regular', () {
      final pool = [
        printing('old', artists: 'Mike Bierek'),
        printing('fin', artists: 'Yoshitaka Amano', ub: 1),
      ];
      expect(VersionSelectionService.isUniversesBeyond(pool[0]), isFalse);
      expect(VersionSelectionService.isUniversesBeyond(pool[1]), isTrue);
    });

    test('newest/oldest preference still orders the ladder', () {
      final pool = [
        printing('c19', artists: 'Mike Bierek'),
        printing('c21', artists: 'Mike Bierek'),
      ];
      expect(pick(avoid: true, pool: pool, artist: 'Mike Bierek'), 'c21');
      expect(
        pick(avoid: true, pool: pool, artist: 'Mike Bierek', newest: false),
        'c19',
      );
    });
  });
}
