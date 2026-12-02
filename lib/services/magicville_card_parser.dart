import 'package:html/dom.dart';
import 'package:html/parser.dart' as hp;

/// One language's reading of a card on a MagicVille card page.
class MagicVilleCardFace {
  final String name;
  final String? typeLine;
  final String? oracleText;
  final String? power;
  final String? toughness;
  final String? loyalty;

  const MagicVilleCardFace({
    required this.name,
    this.typeLine,
    this.oracleText,
    this.power,
    this.toughness,
    this.loyalty,
  });
}

/// What a MagicVille `carte?ref=` page says about a card: the French and
/// English readings side by side, plus the printing-level bits the page shows.
class MagicVilleCardReading {
  final String ref;
  final MagicVilleCardFace? fr;
  final MagicVilleCardFace? en;

  /// Scryfall-style mana cost, e.g. `{2}{G}{G}`; null for lands.
  final String? manaCost;
  final String? artist;
  final String? setCode;
  final String? collectorNumber;

  /// Refs of the other editions the page links to.
  final List<String> otherEditionRefs;

  const MagicVilleCardReading({
    required this.ref,
    this.fr,
    this.en,
    this.manaCost,
    this.artist,
    this.setCode,
    this.collectorNumber,
    this.otherEditionRefs = const [],
  });

  MagicVilleCardFace? face(String lang) => switch (lang) {
    'fr' => fr,
    'en' => en,
    _ => null,
  };
}

/// Parses MagicVille card pages (`/fr/carte?ref=…`).
///
/// The card panel is one table cell holding, in order: a mana-cost strip, the
/// French name (`div.S16`), type (`div.G12`), rules text (`#FraShort`) and
/// power/toughness (`div.G14`), then the same four for English with
/// `#EngShort`. Mana symbols are images whose file name is the symbol; in the
/// text they also carry an `alt` such as `%T`. Reminder text sits in a span
/// the page can hide, but it is printed on the card, so it is kept.
class MagicVilleCardParser {
  MagicVilleCardReading? parse(String html, {required String ref}) {
    final doc = hp.parse(html);
    final fraShort = doc.querySelector('#FraShort');
    final engShort = doc.querySelector('#EngShort');
    final anchor = fraShort ?? engShort;
    if (anchor == null) return null;
    final cell = _closest(anchor, 'td');
    if (cell == null) return null;

    final names = cell.querySelectorAll('div.S16');
    final types = cell.querySelectorAll('div.G12');
    final stats = cell.querySelectorAll('div.G14');

    // The French block comes first only when it exists; a card MagicVille has
    // not translated yet shows the English block alone.
    var index = 0;
    MagicVilleCardFace? fr;
    MagicVilleCardFace? en;
    if (fraShort != null) {
      fr = _face(names, types, stats, index, fraShort);
      index++;
    }
    if (engShort != null) {
      en = _face(names, types, stats, index, engShort);
    }
    if (fr == null && en == null) return null;

    return MagicVilleCardReading(
      ref: ref,
      fr: fr,
      en: en,
      manaCost: _manaCost(cell, names.isEmpty ? null : names.first),
      artist: _artist(doc),
      setCode: _setCode(doc),
      collectorNumber: doc
          .querySelector('input[name="num"]')
          ?.attributes['value']
          ?.trim(),
      otherEditionRefs: _otherEditions(doc),
    );
  }

  MagicVilleCardFace? _face(
    List<Element> names,
    List<Element> types,
    List<Element> stats,
    int index,
    Element textBlock,
  ) {
    if (index >= names.length) return null;
    final name = _clean(names[index].text);
    if (name.isEmpty) return null;
    final typeLine = index < types.length ? _clean(types[index].text) : '';
    final stat = index < stats.length ? _clean(stats[index].text) : '';

    String? power;
    String? toughness;
    String? loyalty;
    final pt = RegExp(r'^([^/]+)/(.+)$').firstMatch(stat);
    if (pt != null) {
      power = pt.group(1)!.trim();
      toughness = pt.group(2)!.trim();
    } else if (stat.isNotEmpty) {
      loyalty = stat;
    }

    final text = _textOf(textBlock);
    return MagicVilleCardFace(
      name: name,
      typeLine: typeLine.isEmpty ? null : typeLine,
      oracleText: text.isEmpty ? null : text,
      power: power,
      toughness: toughness,
      loyalty: loyalty,
    );
  }

  /// The mana-cost strip is the only image-bearing element before the first
  /// name in the panel.
  String? _manaCost(Element cell, Element? firstName) {
    final symbols = <String>[];
    for (final child in cell.children) {
      if (child == firstName) break;
      for (final img in child.querySelectorAll('img')) {
        final symbol = _symbolFromSrc(img.attributes['src']);
        if (symbol != null) symbols.add(symbol);
      }
    }
    if (symbols.isEmpty) return null;
    return symbols.map(_braced).join();
  }

  String? _artist(Document doc) {
    final a = doc.querySelector('a[href*="rech_art_cards?art="]');
    final name = a == null ? '' : _clean(a.text);
    return name.isEmpty ? null : name;
  }

  String? _setCode(Document doc) {
    final img = doc.querySelector('a[href*="set_cards?setcode="] img');
    final code = _symbolFromSrc(img?.attributes['src']);
    return code == null || code.isEmpty ? null : code.toLowerCase();
  }

  List<String> _otherEditions(Document doc) {
    final refs = <String>[];
    for (final option in doc.querySelectorAll('select[name="sel_ed"] option')) {
      final value = option.attributes['value'] ?? '';
      final m = RegExp(r'ref=([a-z0-9]+)', caseSensitive: false)
          .firstMatch(value);
      if (m != null) refs.add(m.group(1)!);
    }
    return refs;
  }

  /// Rules text as Scryfall writes it: symbols in braces, one paragraph per
  /// line. Paragraphs are separated by empty spacer divs on the page.
  String _textOf(Element block) {
    final buf = StringBuffer();

    void walk(Node node) {
      if (node is Text) {
        buf.write(node.text);
        return;
      }
      if (node is! Element) return;
      switch (node.localName) {
        case 'img':
          final alt = node.attributes['alt'];
          final symbol = (alt != null && alt.startsWith('%'))
              ? alt.substring(1)
              : _symbolFromSrc(node.attributes['src']);
          if (symbol != null && symbol.isNotEmpty) buf.write(_braced(symbol));
        case 'br':
          buf.write('\n');
        case 'div':
          buf.write('\n');
          node.nodes.forEach(walk);
          buf.write('\n');
        default:
          node.nodes.forEach(walk);
      }
    }

    block.nodes.forEach(walk);

    return buf
        .toString()
        .split('\n')
        .map((line) => line.replaceAll(RegExp(r'[ \t ]+'), ' ').trim())
        .where((line) => line.isNotEmpty)
        .join('\n');
  }

  /// `graph/manas/big_png/2.png` → `2`; the browser's "save page" rewrites
  /// sources to `2_ssoR.png`, so that suffix is stripped too.
  String? _symbolFromSrc(String? src) {
    if (src == null) return null;
    final file = Uri.decodeComponent(src.split('/').last);
    final dot = file.lastIndexOf('.');
    var stem = dot > 0 ? file.substring(0, dot) : file;
    stem = stem.replaceFirst(RegExp(r'_[A-Za-z0-9]{4}$'), '');
    return stem.isEmpty ? null : stem;
  }

  /// `T` → `{T}`, `12` → `{12}`, `WU` → `{W/U}`, `2W` → `{2/W}`.
  String _braced(String symbol) {
    final s = symbol.toUpperCase();
    if (s.length == 2 && !RegExp(r'^\d+$').hasMatch(s)) {
      return '{${s[0]}/${s[1]}}';
    }
    return '{$s}';
  }

  String _clean(String s) =>
      s.replaceAll(RegExp(r'[\s ]+'), ' ').trim();

  Element? _closest(Element from, String tag) {
    Element? e = from;
    while (e != null && e.localName != tag) {
      e = e.parent;
    }
    return e;
  }
}
