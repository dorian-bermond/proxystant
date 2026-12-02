/// Styling rules for type lines, applied when print data is exported.
///
/// Scryfall hands back type lines the way the card prints them: English uses
/// an em dash and space-separated subtypes ("Legendary Creature — Human
/// Wizard"), French a colon and "et" ("Créature légendaire : humain et
/// sorcier"), German commas, Japanese "・". These rules let the user pick one
/// look for every exported card, whatever language it was fetched in.
library;

/// What separates the card types from the subtypes.
enum TypeSeparatorStyle {
  /// Keep whatever the source type line used.
  printed('printed'),

  /// A spaced em dash: `Creature — Elf`.
  dash('dash'),

  /// A spaced colon, French-style: `Créature : elfe`.
  colon('colon');

  const TypeSeparatorStyle(this.key);

  /// Value stored in app settings.
  final String key;

  static TypeSeparatorStyle fromKey(String? key) => values.firstWhere(
    (v) => v.key == key,
    orElse: () => TypeSeparatorStyle.printed,
  );
}

/// What separates the subtypes from each other.
enum SubtypeSeparatorStyle {
  /// Keep whatever the source type line used.
  printed('printed'),

  /// Just a space: `Human Wizard`.
  space('space'),

  /// The language's "and", with commas before it when there are three or
  /// more: `Human and Wizard`, `humain, sorcier et guerrier`.
  conjunction('conjunction');

  const SubtypeSeparatorStyle(this.key);

  /// Value stored in app settings.
  final String key;

  static SubtypeSeparatorStyle fromKey(String? key) => values.firstWhere(
    (v) => v.key == key,
    orElse: () => SubtypeSeparatorStyle.printed,
  );
}

class TypeLineStyle {
  final TypeSeparatorStyle typeSeparator;
  final SubtypeSeparatorStyle subtypeSeparator;

  const TypeLineStyle({
    this.typeSeparator = TypeSeparatorStyle.printed,
    this.subtypeSeparator = SubtypeSeparatorStyle.printed,
  });

  /// Leaves every type line exactly as fetched.
  static const asPrinted = TypeLineStyle();

  bool get isPrinted =>
      typeSeparator == TypeSeparatorStyle.printed &&
      subtypeSeparator == SubtypeSeparatorStyle.printed;

  TypeLineStyle copyWith({
    TypeSeparatorStyle? typeSeparator,
    SubtypeSeparatorStyle? subtypeSeparator,
  }) {
    return TypeLineStyle(
      typeSeparator: typeSeparator ?? this.typeSeparator,
      subtypeSeparator: subtypeSeparator ?? this.subtypeSeparator,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TypeLineStyle &&
      other.typeSeparator == typeSeparator &&
      other.subtypeSeparator == subtypeSeparator;

  @override
  int get hashCode => Object.hash(typeSeparator, subtypeSeparator);
}

/// English subtypes that are more than one word, which a space split must
/// not break apart.
const englishCompoundSubtypes = ['Time Lord'];

/// How one language writes its subtypes.
class _SubtypeRules {
  /// The word between the last two subtypes, or null when the language has
  /// no usable one (then the conjunction style leaves the subtypes as printed).
  final String? conjunction;

  /// Whether a bare space separates subtypes in print. French and German do
  /// not: their subtypes can be several words long ("seigneur du temps"), so
  /// only commas and the conjunction split them.
  final bool spaceSeparated;

  /// Multi-word subtypes that a space split must not break apart.
  final List<String> compoundSubtypes;

  /// Whether the conjunction goes between every pair ("humain et sorcier et
  /// guerrier", as French cards print it) instead of commas then one
  /// conjunction ("Human, Wizard and Rogue").
  final bool repeatConjunction;

  const _SubtypeRules({
    required this.conjunction,
    required this.spaceSeparated,
    this.compoundSubtypes = const [],
    this.repeatConjunction = false,
  });
}

const _rulesByLang = <String, _SubtypeRules>{
  'en': _SubtypeRules(
    conjunction: 'and',
    spaceSeparated: true,
    compoundSubtypes: englishCompoundSubtypes,
  ),
  'fr': _SubtypeRules(
    conjunction: 'et',
    spaceSeparated: false,
    repeatConjunction: true,
  ),
  'de': _SubtypeRules(conjunction: 'und', spaceSeparated: false),
  'it': _SubtypeRules(conjunction: 'e', spaceSeparated: true),
  'es': _SubtypeRules(conjunction: 'y', spaceSeparated: true),
  'pt': _SubtypeRules(conjunction: 'e', spaceSeparated: true),
  'ru': _SubtypeRules(conjunction: 'и', spaceSeparated: true),
};

/// The type/subtype separator as printed: a spaced or unspaced dash (em, en)
/// or colon, or a hyphen with spaces on both sides. A bare hyphen is part of a
/// word ("Créature-artefact") and never splits.
final _typeSeparator = RegExp(r'\s*[—–]\s*|\s+-\s+|\s*:\s*');

/// Applies [style] to a type line fetched in language [lang].
///
/// Unknown shapes are left alone: a line with no type separator, or a
/// language without rules (Japanese, Chinese, Korean, Phyrexian), comes back
/// unchanged apart from a recognised type separator. Each half of a split
/// card (`Instant // Sorcery`) is styled on its own.
String formatTypeLine(
  String typeLine, {
  required TypeLineStyle style,
  required String lang,
}) {
  if (style.isPrinted) return typeLine;
  if (typeLine.contains(' // ')) {
    return typeLine
        .split(' // ')
        .map((half) => formatTypeLine(half, style: style, lang: lang))
        .join(' // ');
  }

  final match = _typeSeparator.firstMatch(typeLine);
  if (match == null) return typeLine;
  final types = typeLine.substring(0, match.start).trim();
  final subtypes = typeLine.substring(match.end).trim();
  if (types.isEmpty || subtypes.isEmpty) return typeLine;

  final separator = switch (style.typeSeparator) {
    TypeSeparatorStyle.printed => match.group(0)!,
    TypeSeparatorStyle.dash => ' — ',
    TypeSeparatorStyle.colon => ' : ',
  };

  final rules = _rulesByLang[lang.trim().toLowerCase()];
  final styledSubtypes = rules == null
      ? subtypes
      : switch (style.subtypeSeparator) {
          SubtypeSeparatorStyle.printed => subtypes,
          SubtypeSeparatorStyle.space => _splitSubtypes(
            subtypes,
            rules,
          ).join(' '),
          SubtypeSeparatorStyle.conjunction => _joinWithConjunction(
            _splitSubtypes(subtypes, rules),
            rules,
          ),
        };

  return '$types$separator$styledSubtypes';
}

/// Splits the printed subtypes on commas, the language's conjunction and,
/// where the language allows it, spaces.
List<String> _splitSubtypes(String subtypes, _SubtypeRules rules) {
  var work = subtypes;
  for (final compound in rules.compoundSubtypes) {
    work = work.replaceAll(compound, compound.replaceAll(' ', '\u0000'));
  }

  final conj = rules.conjunction;
  final pattern = StringBuffer(r'\s*,\s*');
  if (conj != null) pattern.write('|\\s+${RegExp.escape(conj)}\\s+');
  if (rules.spaceSeparated) pattern.write(r'|\s+');

  return work
      .split(RegExp(pattern.toString()))
      .map((s) => s.replaceAll('\u0000', ' ').trim())
      .where((s) => s.isNotEmpty)
      .toList();
}

String _joinWithConjunction(List<String> parts, _SubtypeRules rules) {
  final conj = rules.conjunction;
  if (conj == null || parts.length < 2) return parts.join(' ');
  if (rules.repeatConjunction) return parts.join(' $conj ');
  final head = parts.sublist(0, parts.length - 1).join(', ');
  return '$head $conj ${parts.last}';
}
