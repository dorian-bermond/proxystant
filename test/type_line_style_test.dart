import 'package:flutter_test/flutter_test.dart';
import 'package:mtg_artwork_picker/core/type_line_style.dart';

void main() {
  const dashSpace = TypeLineStyle(
    typeSeparator: TypeSeparatorStyle.dash,
    subtypeSeparator: SubtypeSeparatorStyle.space,
  );
  const colonAnd = TypeLineStyle(
    typeSeparator: TypeSeparatorStyle.colon,
    subtypeSeparator: SubtypeSeparatorStyle.conjunction,
  );

  group('formatTypeLine', () {
    test('as printed changes nothing', () {
      expect(
        formatTypeLine(
          'Legendary Creature — Human Wizard',
          style: TypeLineStyle.asPrinted,
          lang: 'en',
        ),
        'Legendary Creature — Human Wizard',
      );
    });

    test('English: colon and "and"', () {
      expect(
        formatTypeLine(
          'Legendary Creature — Human Wizard',
          style: colonAnd,
          lang: 'en',
        ),
        'Legendary Creature : Human and Wizard',
      );
    });

    test('three or more subtypes get commas before the conjunction', () {
      expect(
        formatTypeLine(
          'Creature — Human Wizard Rogue',
          style: colonAnd,
          lang: 'en',
        ),
        'Creature : Human, Wizard and Rogue',
      );
    });

    test('French: printed colon and "et" become dash and space', () {
      expect(
        formatTypeLine(
          'Créature légendaire : humain et sorcier',
          style: dashSpace,
          lang: 'fr',
        ),
        'Créature légendaire — humain sorcier',
      );
    });

    test('French repeats "et" between every subtype, no commas', () {
      expect(
        formatTypeLine(
          'Créature : humain et sorcier et gredin',
          style: colonAnd,
          lang: 'fr',
        ),
        'Créature : humain et sorcier et gredin',
      );
    });

    test('French multi-word subtypes are not split on spaces', () {
      expect(
        formatTypeLine(
          'Créature : seigneur du temps',
          style: colonAnd,
          lang: 'fr',
        ),
        'Créature : seigneur du temps',
      );
    });

    test('a hyphen inside a word is not a type separator', () {
      expect(
        formatTypeLine(
          'Créature-artefact : golem',
          style: dashSpace,
          lang: 'fr',
        ),
        'Créature-artefact — golem',
      );
    });

    test('German commas are rebuilt with "und"', () {
      expect(
        formatTypeLine(
          'Kreatur — Mensch, Zauberer, Schurke',
          style: colonAnd,
          lang: 'de',
        ),
        'Kreatur : Mensch, Zauberer und Schurke',
      );
    });

    test('English compound subtype "Time Lord" survives a space split', () {
      expect(
        formatTypeLine(
          'Legendary Creature — Time Lord Doctor',
          style: colonAnd,
          lang: 'en',
        ),
        'Legendary Creature : Time Lord and Doctor',
      );
    });

    test('only the rule that was changed takes effect', () {
      expect(
        formatTypeLine(
          'Creature — Human Wizard',
          style: const TypeLineStyle(typeSeparator: TypeSeparatorStyle.colon),
          lang: 'en',
        ),
        'Creature : Human Wizard',
      );
      expect(
        formatTypeLine(
          'Creature — Human Wizard',
          style: const TypeLineStyle(
            subtypeSeparator: SubtypeSeparatorStyle.conjunction,
          ),
          lang: 'en',
        ),
        'Creature — Human and Wizard',
      );
    });

    test('a single subtype never gets a conjunction', () {
      expect(
        formatTypeLine('Basic Land — Island', style: colonAnd, lang: 'en'),
        'Basic Land : Island',
      );
    });

    test('a line without subtypes is untouched', () {
      expect(formatTypeLine('Instant', style: colonAnd, lang: 'en'), 'Instant');
    });

    test('split cards are styled half by half', () {
      expect(
        formatTypeLine(
          'Creature — Elf // Sorcery — Adventure',
          style: colonAnd,
          lang: 'en',
        ),
        'Creature : Elf // Sorcery : Adventure',
      );
    });

    test('languages without rules only get the type separator', () {
      expect(
        formatTypeLine('伝説のクリーチャー — 人間・ウィザード', style: colonAnd, lang: 'ja'),
        '伝説のクリーチャー : 人間・ウィザード',
      );
    });
  });

  group('settings keys', () {
    test('unknown keys read back as printed', () {
      expect(TypeSeparatorStyle.fromKey(null), TypeSeparatorStyle.printed);
      expect(TypeSeparatorStyle.fromKey('bogus'), TypeSeparatorStyle.printed);
      expect(
        SubtypeSeparatorStyle.fromKey('conjunction'),
        SubtypeSeparatorStyle.conjunction,
      );
    });
  });
}
