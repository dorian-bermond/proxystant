/// English → French type-line translation, used when Scryfall has no
/// `printed_type_line` for a French printing (every set since June 2025).
///
/// The tables come from Scryfall's own French data; regenerate them with
/// `dart run tool/gen_fr_type_lines.dart`.
library;

import 'fr_type_line_table.dart';
import 'type_line_style.dart' show englishCompoundSubtypes;

final _englishSeparator = RegExp(r'\s+[—–]\s+|\s+-\s+');

/// Translates an English type line to French, or returns null when the type
/// part is unknown (the line is then left in English rather than half done).
/// A subtype missing from the table stays in English inside an otherwise
/// French line, which is still closer to the card than "Land".
///
/// Each half of a split card is translated on its own.
String? translateTypeLineToFrench(String english) {
  final trimmed = english.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.contains(' // ')) {
    final halves = trimmed.split(' // ').map(translateTypeLineToFrench);
    if (halves.any((h) => h == null)) return null;
    return halves.join(' // ');
  }

  final match = _englishSeparator.firstMatch(trimmed);
  if (match == null) return frTypeParts[trimmed];

  final typePart = frTypeParts[trimmed.substring(0, match.start).trim()];
  if (typePart == null) return null;

  final subtypes = splitEnglishSubtypes(trimmed.substring(match.end));
  if (subtypes.isEmpty) return typePart;
  final french = subtypes.map((s) => frSubtypes[s] ?? s);
  return '$typePart$frTypeSeparator${french.join(frSubtypeJoin)}';
}

/// Splits an English subtype list on spaces, keeping compounds such as
/// "Time Lord" together.
List<String> splitEnglishSubtypes(String subtypes) {
  var work = subtypes.trim();
  for (final compound in englishCompoundSubtypes) {
    work = work.replaceAll(compound, compound.replaceAll(' ', '\u0000'));
  }
  return work
      .split(RegExp(r'\s+'))
      .map((s) => s.replaceAll('\u0000', ' '))
      .where((s) => s.isNotEmpty)
      .toList();
}
