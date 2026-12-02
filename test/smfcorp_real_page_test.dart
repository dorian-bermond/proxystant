import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mtg_artwork_picker/services/smfcorp_client.dart';
import 'package:mtg_artwork_picker/services/smfcorp_parser.dart';

void main() {
  // Saved from the browser on 2026-10-22: the Judge Gifts printing of
  // Gaea's Cradle, page 73766.
  final html = File('test/fixtures/smfcorp_card_page_73766.html')
      .readAsStringSync();
  final page = SmfCorpParser().parseCardPage(html);

  group('SmfCorpParser on a real page', () {
    test('French printed wording, Oracle wording and flavor', () {
      expect(page.frenchName, 'Berceau de Gaia');
      expect(page.frenchType, 'Terrain légendaire');
      expect(
        page.frenchPrintedRules,
        '{T}: Ajoutez {G} à votre réserve pour chaque créature que vous '
        'contrôlez.',
      );
      expect(
        page.frenchOracleRules,
        '{T} : Ajoutez {G} pour chaque créature que vous contrôlez.',
      );
      expect(
        page.frenchFlavor,
        '« Ici germa la première graine d\'Argoth. Ici tombera le dernier '
        'arbre. »\n—Gamelon, doyen de Citalune.',
      );
    });

    test('English original', () {
      expect(page.englishName, 'Gaea\'s Cradle');
      expect(page.englishType, 'Legendary Land');
      expect(page.englishRules, '{T}: Add {G} for each creature you control.');
      expect(page.englishFlavor, startsWith('"Here sprouted the first'));
    });

    test('printing-level fields', () {
      expect(page.path, 'mtg-carte-73766-berceau-de-gaia-judge-gifts.html');
      expect(page.setCode, 'jgp');
      expect(page.collectorNumber, '3');
      expect(page.artist, 'Mark Zug');
    });

    test('editions table, current printing first', () {
      expect(page.editions.length, 5);
      final current = page.editions.first;
      expect(current.isCurrent, isTrue);
      expect(current.setName, 'Judge Gifts');
      expect(current.collectorNumber, '3');
      expect(current.releaseDate, '01/01/1998');
      expect(current.path, page.path);

      final others = page.editions.skip(1).toList();
      expect(others.map((e) => e.path), [
        'mtg-carte-133615-berceau-de-gaia-legacy-championship.html',
        'mtg-carte-133633-berceau-de-gaia-legacy-championship.html',
        'mtg-carte-133735-berceau-de-gaia-world-championship-decks-1999.html',
        'mtg-carte-10422-berceau-de-gaia-epop-e-d-urza.html',
      ]);
      expect(others[1].collectorNumber, '2022A');
      expect(others.every((e) => !e.isCurrent), isTrue);
    });
  });

  group('SmfCorpClient name helpers', () {
    test('slugify matches the site: accents become hyphens, not letters', () {
      expect(SmfCorpClient.slugify("Épopée d'Urza"), 'pop-e-d-urza');
      expect(SmfCorpClient.slugify('Berceau de Gaia'), 'berceau-de-gaia');
      expect(SmfCorpClient.slugify("Gaea's Cradle"), 'gaea-s-cradle');
    });

    test('prioritise puts the card\'s own pages first, editions included', () {
      const hits = [
        SmfCorpSearchHit(id: 1, path: 'mtg-carte-1-mine-d-urza.html', slug: 'mine-d-urza'),
        SmfCorpSearchHit(id: 2, path: 'mtg-carte-2-pop-e-d-urza-promo.html', slug: 'pop-e-d-urza-promo'),
        SmfCorpSearchHit(id: 3, path: 'mtg-carte-3-pop-e-d-urza.html', slug: 'pop-e-d-urza'),
      ];
      final ordered = SmfCorpClient.prioritise(hits, ["Urza's Saga", "Épopée d'Urza"]);
      expect(ordered.map((h) => h.id), [2, 3, 1]);
    });

    test('sameName folds typographic apostrophes and case', () {
      expect(SmfCorpClient.sameName('Urza’s Saga', "urza's saga"), isTrue);
      expect(SmfCorpClient.sameName("Urza's Mine", "Urza's Saga"), isFalse);
    });
  });

  group('SmfCorpClient.pickEdition', () {
    test('matches collector number and release year', () {
      final e = SmfCorpClient.pickEdition(
        page.editions,
        collectorNumber: '2022A',
        releasedAt: '2011-01-01',
      );
      expect(e?.path, contains('133633'));
    });

    test('falls back to the collector number alone', () {
      final e = SmfCorpClient.pickEdition(
        page.editions,
        collectorNumber: '2014',
        releasedAt: null,
      );
      expect(e?.path, contains('133615'));
    });

    test('the current page is a match like any other', () {
      final e = SmfCorpClient.pickEdition(
        page.editions,
        collectorNumber: '3',
        releasedAt: '1998-01-01',
      );
      expect(e?.isCurrent, isTrue);
    });

    test('nothing matches, nothing is picked', () {
      expect(
        SmfCorpClient.pickEdition(
          page.editions,
          collectorNumber: '999',
          releasedAt: '2020-01-01',
        ),
        isNull,
      );
      expect(
        SmfCorpClient.pickEdition(
          page.editions,
          collectorNumber: null,
          releasedAt: null,
        ),
        isNull,
      );
    });
  });
}
