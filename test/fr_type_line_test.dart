import 'package:flutter_test/flutter_test.dart';
import 'package:mtg_artwork_picker/core/fr_type_line.dart';
import 'package:mtg_artwork_picker/core/fr_type_line_table.dart';

void main() {
  group('translateTypeLineToFrench', () {
    test('a bare type', () {
      expect(translateTypeLineToFrench('Land'), 'Terrain');
      expect(translateTypeLineToFrench('Instant'), 'Éphémère');
    });

    test('type part is translated as a whole, French order', () {
      expect(
        translateTypeLineToFrench('Legendary Artifact Creature — Human'),
        'Créature-artefact légendaire : humain',
      );
    });

    test('subtypes are joined with "et" between every pair', () {
      expect(
        translateTypeLineToFrench('Legendary Creature — Elf Warrior'),
        'Créature légendaire : elfe et guerrier',
      );
      expect(
        translateTypeLineToFrench('Creature — Human Wizard Rogue'),
        'Créature : humain et sorcier et gredin',
      );
    });

    test('basic lands', () {
      expect(
        translateTypeLineToFrench('Basic Land — Island'),
        'Terrain de base : île',
      );
    });

    test('planeswalker names stay as they are', () {
      expect(
        translateTypeLineToFrench('Legendary Planeswalker — Jace'),
        'Planeswalker légendaire : Jace',
      );
    });

    test('an unknown subtype is kept in English inside the French line', () {
      expect(
        translateTypeLineToFrench('Creature — Human Zorblax'),
        'Créature : humain et Zorblax',
      );
    });

    test('an unknown type part gives up rather than half-translate', () {
      expect(translateTypeLineToFrench('Conspiracy'), isNull);
      expect(translateTypeLineToFrench('Zorblax — Human'), isNull);
    });

    test('split cards are translated half by half', () {
      expect(
        translateTypeLineToFrench('Creature — Elf // Sorcery — Adventure'),
        'Créature : elfe // Rituel : aventure',
      );
    });

    test('generated table starts every type part with a capital', () {
      for (final v in frTypeParts.values) {
        expect(v[0], v[0].toUpperCase(), reason: v);
      }
      expect(frTypeSeparator, ' : ');
      expect(frSubtypeJoin, ' et ');
    });
  });
}
