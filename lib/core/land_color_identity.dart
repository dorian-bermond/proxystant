/// Default colour identity of a land, worked out the way Proxyshop colours
/// a land's frame, so a proxy keeps the border Proxyshop would give it.
///
/// Scryfall's colour identity follows the rules (mana symbols printed on the
/// card), so Mana Confluence, Prismatic Vista or Yavimaya come out
/// colourless. Proxyshop instead reads the English rules text:
///   - basic land types on the type line give their colour (Hallowed
///     Fountain, Dryad Arbor);
///   - "Add {W} or {U}" gives the colours of the mana added (costs of other
///     abilities are ignored: Axgard Armory stays white);
///   - "Search your library for a Plains or Island card" gives the colours of
///     the basic types named, one or two of them (a Panorama naming three
///     stays a plain land); one fetching "a basic land card" untapped is
///     gold (Prismatic Vista, Fabled Passage), tapped it stays plain
///     (Evolving Wilds);
///   - "Each land is a Forest" gives that colour (Yavimaya, Urborg);
///   - a mana ability adding mana "of any color", or a chosen basic land
///     type, is gold (Mana Confluence, Command Tower, Thran Portal), unless
///     the land also adds a specific colour (a Vivid land stays
///     mono-coloured).
/// Gold is the five colours. Field of the Dead, adding only {C}, stays
/// colourless. test/land_color_identity_test.dart checks this against
/// Proxyshop's own frame test cases.
library;

const _wubrg = ['W', 'U', 'B', 'R', 'G'];

const _basicTypes = {
  'Plains': 'W',
  'Island': 'U',
  'Swamp': 'B',
  'Mountain': 'R',
  'Forest': 'G',
};

final _land = RegExp(r'\bLand\b');
final _manaSymbol = RegExp(r'\{([^{}]+)\}');
final _addClause = RegExp(r'\badd\b([^.]*)', caseSensitive: false);
final _eachLandIs = RegExp(
  r'\b(?:is|are) (?:an? )?(Plains|Island|Swamp|Mountain|Forest)',
);
// Only a mana ability's "{T}: Add one mana of any color": a land adding it
// once as it enters (Crumbling Vestige) or only with a luck counter
// (Gemstone Caverns) keeps a plain frame.
final _anyColor = RegExp(
  r':\s*Add [^.]*\bany (?:one )?color\b|\bbasic land type\b',
);

List<String> _basicsIn(String text) => [
      for (final MapEntry(key: type, value: color) in _basicTypes.entries)
        if (RegExp('\\b${type}s?\\b').hasMatch(text)) color,
    ];

/// The colours Proxyshop would give a card with the English [typeLine] and
/// [oracleText], in WUBRG order, or null when it is not a land.
List<String>? landColorIdentity({
  required String? typeLine,
  required String? oracleText,
}) {
  if (typeLine == null || !_land.hasMatch(typeLine)) return null;
  final colors = <String>{};
  var gold = false;

  final dash = typeLine.indexOf('—');
  if (dash >= 0) colors.addAll(_basicsIn(typeLine.substring(dash + 1)));

  for (final line in (oracleText ?? '').split('\n')) {
    final lower = line.toLowerCase();

    // A fetch ability is "…: Search your library…" (not a "you may search"
    // rider, as on Demolition Field).
    if (line.contains('Search your library') && !lower.contains('cycling')) {
      final named = _basicsIn(line);
      if (named.isEmpty) {
        // Any basic land, put onto the battlefield untapped (or untapped
        // later, Fabled Passage): gold. Evolving Wilds stays plain.
        if (line.contains('a basic land card') &&
            (!lower.contains('tapped') || lower.contains('untap'))) {
          gold = true;
        }
      } else if (named.length <= 2) {
        colors.addAll(named);
      }
    }

    for (final m in _addClause.allMatches(line)) {
      for (final s in _manaSymbol.allMatches(m.group(1)!)) {
        for (final part in s.group(1)!.toUpperCase().split('/')) {
          if (_wubrg.contains(part)) colors.add(part);
        }
      }
    }

    for (final m in _eachLandIs.allMatches(line)) {
      colors.add(_basicTypes[m.group(1)]!);
    }

    if (_anyColor.hasMatch(line)) gold = true;
  }

  if (colors.isEmpty && gold) return List.of(_wubrg);
  return [
    for (final c in _wubrg)
      if (colors.contains(c)) c,
  ];
}
