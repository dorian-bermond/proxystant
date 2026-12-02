import 'package:flutter_test/flutter_test.dart';
import 'package:mtg_artwork_picker/core/print_data_post_processing.dart';
import 'package:mtg_artwork_picker/core/type_line_style.dart';

void main() {
  group('PrintDataPostProcessing.apply', () {
    test('with no rule set, the entry is returned untouched', () {
      final entry = {'type_line': 'Creature — Human Wizard', 'name': 'X'};
      final out = PrintDataPostProcessing.none.apply(entry, lang: 'en');
      expect(out, same(entry));
      expect(out['type_line'], 'Creature — Human Wizard');
    });

    test('the type-line rule rewrites type_line only', () {
      const rules = PrintDataPostProcessing(
        typeLineStyle: TypeLineStyle(
          typeSeparator: TypeSeparatorStyle.colon,
          subtypeSeparator: SubtypeSeparatorStyle.conjunction,
        ),
      );
      final out = rules.apply(
        {'type_line': 'Creature — Human Wizard', 'name': 'X'},
        lang: 'en',
      );
      expect(out['type_line'], 'Creature : Human and Wizard');
      expect(out['name'], 'X');
    });

    test('an entry without a type line is left alone', () {
      const rules = PrintDataPostProcessing(
        typeLineStyle: TypeLineStyle(typeSeparator: TypeSeparatorStyle.colon),
      );
      expect(rules.apply({'name': 'X'}, lang: 'en'), {'name': 'X'});
    });
  });
}
