import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mtg_artwork_picker/core/land_color_identity.dart';

/// Proxyshop's own frame test cases for lands (its
/// src/data/tests/frame_data.toml, pinline colour column), with each card's
/// English type line and Oracle text from Scryfall.
List<Map<String, dynamic>> _proxyshopCases() => [
      for (final e in jsonDecode(
        File('test/fixtures/proxyshop_land_frames.json').readAsStringSync(),
      ) as List)
        e as Map<String, dynamic>,
    ];

/// Proxyshop's pinline value for a list of colours: "Land" when there is
/// none, "Gold" from three colours on, else the letters.
String _asProxyshop(List<String> colors) => switch (colors.length) {
      0 => 'Land',
      >= 3 => 'Gold',
      _ => colors.join(),
    };

List<String>? id(String typeLine, String text) =>
    landColorIdentity(typeLine: typeLine, oracleText: text);

void main() {
  group('landColorIdentity matches Proxyshop', () {
    for (final c in _proxyshopCases()) {
      test(c['name'], () {
        final colors = id(c['type_line'], c['oracle_text'])!;
        final expected = c['proxyshop'] as String;
        // Proxyshop writes pairs in its own order ("GW"): compare as sets.
        expect(
          _asProxyshop(colors).split('')..sort(),
          expected.split('')..sort(),
          reason: '${c['oracle_text']}',
        );
      });
    }
  });

  test('gold is the five colours', () {
    expect(
      id('Land', '{T}, Pay 1 life: Add one mana of any color.'),
      ['W', 'U', 'B', 'R', 'G'],
    );
  });

  test('Field of the Dead stays colourless, Lake of the Dead black', () {
    expect(
      id(
        'Land',
        'This land enters tapped.\n{T}: Add {C}.\nWhenever this land or '
            'another land you control enters, if you control seven or more '
            'lands with different names, create a 2/2 black Zombie creature '
            'token.',
      ),
      isEmpty,
    );
    expect(
      id(
        'Land',
        'If this land would enter, sacrifice a Swamp instead. If you do, put '
            "this land onto the battlefield. If you don't, put it into its "
            "owner's graveyard.\n{T}: Add {B}.\n"
            '{T}, Sacrifice a Swamp: Add {B}{B}{B}{B}.',
      ),
      ['B'],
    );
  });

  test('anything but a land has no default', () {
    expect(id('Creature — Elf Druid', '{T}: Add {G}.'), isNull);
    expect(id('Basic Snow Land — Island', ''), ['U']);
  });
}
