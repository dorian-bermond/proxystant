/// Post-processing applied to print data on its way out of the app.
///
/// The stored print data stays exactly as fetched (or as edited by hand);
/// these rules are applied when `print_data.json` is written, so changing a
/// rule in Settings re-styles the next export of every project with nothing
/// to re-download. Each rule is one field here plus one step in [apply];
/// Settings › Print Data Post-processing holds their controls.
library;

import 'type_line_style.dart';

class PrintDataPostProcessing {
  /// Separators between types and subtypes, and between subtypes.
  final TypeLineStyle typeLineStyle;

  const PrintDataPostProcessing({
    this.typeLineStyle = TypeLineStyle.asPrinted,
  });

  /// Every rule off: the export is the stored data verbatim.
  static const none = PrintDataPostProcessing();

  bool get isNoOp => typeLineStyle.isPrinted;

  PrintDataPostProcessing copyWith({TypeLineStyle? typeLineStyle}) {
    return PrintDataPostProcessing(
      typeLineStyle: typeLineStyle ?? this.typeLineStyle,
    );
  }

  /// Returns [entry] with every rule applied, in place. [lang] is the
  /// language of the print data, which language-aware rules need.
  Map<String, dynamic> apply(Map<String, dynamic> entry, {required String lang}) {
    if (isNoOp) return entry;

    final typeLine = entry['type_line'];
    if (typeLine is String && typeLine.isNotEmpty) {
      entry['type_line'] = formatTypeLine(
        typeLine,
        style: typeLineStyle,
        lang: lang,
      );
    }
    return entry;
  }
}
