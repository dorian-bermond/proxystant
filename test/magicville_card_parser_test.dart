import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mtg_artwork_picker/services/magicville_card_parser.dart';

void main() {
  // Saved from the browser on 2026-10-22; MagicVille serves windows-1252.
  final html = latin1.decode(
    File('test/fixtures/magicville_card_page_eoc156.html').readAsBytesSync(),
  );
  final reading = MagicVilleCardParser().parse(html, ref: 'eoc156')!;

  group('MagicVilleCardParser', () {
    test('French reading', () {
      final fr = reading.fr!;
      expect(fr.name, 'Margouillis du Marennois');
      expect(fr.typeLine, 'Terrain');
      expect(
        fr.oracleText,
        'Ce terrain arrive engagé.\n'
        '{T} : Ajoutez {B}.\n'
        'Dragage 2 (Si vous deviez piocher une carte, vous pouvez mettre '
        'exactement deux carte(s) du dessus de votre bibliothèque dans votre '
        'cimetière à la place. Si vous faites ainsi, renvoyez cette carte dans '
        'votre main depuis votre cimetière. Sinon, piochez une carte.)',
      );
      expect(fr.power, isNull);
      expect(fr.loyalty, isNull);
    });

    test('English reading', () {
      final en = reading.en!;
      expect(en.name, 'Dakmor Salvage');
      expect(en.typeLine, 'Land');
      expect(
        en.oracleText,
        'This land enters tapped.\n'
        '{T}: Add {B}.\n'
        'Dredge 2 (If you would draw a card, instead you may put exactly two '
        'card(s) from the top of your library into your graveyard. If you do, '
        'return this card from your graveyard to your hand. Otherwise, draw a '
        'card.)',
      );
    });

    test('printing-level fields', () {
      expect(reading.manaCost, isNull, reason: 'a land has no cost');
      expect(reading.artist, 'John Avon');
      expect(reading.setCode, 'eoc');
      expect(reading.collectorNumber, '156');
      expect(reading.otherEditionRefs, [
        'm3c333',
        'ulm240',
        'mma222',
        'ivg079',
        'fut169',
      ]);
    });

    test('a creature page: mana cost, type line and power/toughness', () {
      const page = '''
<table><tr><td>
<div style="height:25px;" align=right><img src=/fr/graph/manas/big_png/2.png><img src=/fr/graph/manas/big_png/G.png><img src=/fr/graph/manas/big_png/WU.png></div>
<div class=S16>Troll &agrave; la trique </div>
<div class=G12>Cr&eacute;ature : troll</div>
<div align=center><div id=FraShort class=S12><img src=graph/manas_c/G.png alt="%G"> : R&eacute;g&eacute;n&eacute;rez cette cr&eacute;ature.</div></div>
<div align=right class=G14>4/3</div>
<div class=S16>Cudgel Troll</div>
<div class=G12>Creature &#8212; Troll</div>
<div align=center><div id=EngShort class=S12><img src=graph/manas_c/G.png alt="%G">: Regenerate this creature.</div></div>
<div align=right class=G14>4/3</div>
</td></tr></table>
Illus. <a href=/fr/rech_art_cards?art=494>Jesper Ejsing</a>
''';
      final r = MagicVilleCardParser().parse(page, ref: '10m174')!;
      expect(r.manaCost, '{2}{G}{W/U}');
      expect(r.fr!.name, 'Troll à la trique');
      expect(r.fr!.typeLine, 'Créature : troll');
      expect(r.fr!.oracleText, '{G} : Régénérez cette créature.');
      expect(r.fr!.power, '4');
      expect(r.fr!.toughness, '3');
      expect(r.en!.typeLine, 'Creature — Troll');
      expect(r.artist, 'Jesper Ejsing');
    });

    test('a planeswalker stat is loyalty, not power/toughness', () {
      const page = '''
<table><tr><td>
<div class=S16>Jace</div><div class=G12>Planeswalker : Jace</div>
<div><div id=FraShort>+1 : Piochez.</div></div><div class=G14>3</div>
<div class=S16>Jace</div><div class=G12>Planeswalker — Jace</div>
<div><div id=EngShort>+1: Draw.</div></div><div class=G14>3</div>
</td></tr></table>''';
      final r = MagicVilleCardParser().parse(page, ref: 'x')!;
      expect(r.en!.loyalty, '3');
      expect(r.en!.power, isNull);
    });

    test('a page without a card panel yields nothing', () {
      expect(MagicVilleCardParser().parse('<html><body>Just a moment...</body></html>', ref: 'x'), isNull);
    });
  });
}
