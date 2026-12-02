import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'cloudflare_session.dart';
import 'smfcorp_parser.dart';

/// Reads smfcorp.net through a hidden WebView.
///
/// SMF Corp sits behind the same Cloudflare bot check as MagicVille and
/// refuses plain `dart:io` requests outright, so every request goes through
/// [CloudflareSession] from the start. Each card page is one printing, found
/// by the site's own card search (a form post answered with an HTML fragment
/// of card links) and then by the editions table on any page of the card.
class SmfCorpClient {
  static const base = 'https://www.smfcorp.net/';

  final SmfCorpParser parser;
  final CloudflareSession session;

  final _pageCache = <String, SmfCorpCardText?>{};

  SmfCorpClient(this.parser, {required this.session});

  bool get isSupported => session.isSupported;

  /// What the last [search] did, for the fetch log: one entry per query
  /// tried, with the size of the answer and the number of card links in it.
  String lastSearchReport = '';

  /// Card pages whose French or English name matches [name], one per
  /// printing, in the site's own order. Empty when the WebView is unavailable
  /// or the search was challenged.
  ///
  /// The form is posted exactly as the site's own script posts it, including
  /// the empty set-group select. The site's default scope, "cardText", is a
  /// relevance-ranked full-text search in which a name match scores highest;
  /// the name-only scope is tried first because it returns fewer pages, and
  /// the default scope second. [alsoTry] adds further names, typically the
  /// French one, each run through both scopes. Apostrophes are also retried
  /// stripped, since full-text engines tokenise them unpredictably. The
  /// caller verifies the English name on the page anyway, so a looser query
  /// cannot land on the wrong card.
  Future<List<SmfCorpSearchHit>> search(
    String name, {
    List<String> alsoTry = const [],
  }) async {
    final names = <String>{name.trim(), ...alsoTry.map((n) => n.trim())}
      ..removeWhere((n) => n.isEmpty);
    // Every name through the name scope first (cheap, precise), then the
    // apostrophe-stripped spellings, then the full-text scope as a last
    // resort, since it answers with any card that mentions the name.
    final spellings = <String>{
      ...names,
      for (final n in names)
        if (n.contains(RegExp("['’`]")))
          n.replaceAll(RegExp("['’`]"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim(),
    };
    // The advanced search (a GET, the request the site's own advanced-search
    // page issues) goes first: it filters on the name column and answers
    // with every printing. The quick-search posts stay as fallbacks; their
    // combined name scope has been seen to match nothing even for the site's
    // own French name, so each column is also tried on its own.
    final queries = <(String, String)>[
      for (final s in spellings) (s, _scopeAdvanced),
      for (final s in spellings) (s, _scopeAdvancedFull),
      for (final s in spellings) (s, _scopeNames),
      for (final s in spellings) (s, _scopeFrench),
      for (final s in spellings) (s, _scopeEnglish),
      for (final s in spellings) (s, _scopeDefault),
    ];

    // Results accumulate across queries: a full-text query can answer with
    // other cards that merely mention this one, so an answer only ends the
    // search when one of its pages is slugged with this card's own name.
    final found = <int, SmfCorpSearchHit>{};
    final report = <String>[];
    for (final (query, scope) in queries) {
      final html = scope == _scopeAdvanced || scope == _scopeAdvancedFull
          ? await _advancedSearch(query, full: scope == _scopeAdvancedFull)
          : await session.postForm('${base}index.php', {
              'objet': 'carte',
              'page': '1',
              'action': 'refreshAll2',
              'nom': query,
              'searchScope': scope,
              'budget': 'noLimit',
              'splgroup_id': '',
              'sens': 'desc',
            });
      final hits = html == null ? const <SmfCorpSearchHit>[] : parser.parseSearchResults(html);
      // What the site said, tags stripped: in full when it is a short notice
      // ("Aucune carte trouvée"), and its opening lines when it is a result
      // list, so the fetch log shows the site's own result count and names.
      String note = '';
      if (html != null) {
        final text = html
            .replaceAll(RegExp(r'<script[^>]*>.*?</script>', dotAll: true), ' ')
            .replaceAll(RegExp(r'<[^>]*>'), ' ')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        if (hits.isEmpty && html.length < 600) {
          note = ' «$text»';
        } else if (hits.isNotEmpty) {
          note = ' «${text.length > 300 ? '${text.substring(0, 300)}…' : text}»';
        }
      }
      report.add(
        '"$query" [$scope] → '
        '${html == null ? 'no answer' : '${html.length} chars'}, '
        '${hits.length} link(s)$note',
      );
      debugPrint('SMF search ${report.last}');
      for (final h in hits) {
        found.putIfAbsent(h.id, () => h);
      }
      final ranked = prioritise(found.values.toList(), names);
      if (ranked.isNotEmpty && _isOwnPage(ranked.first, names)) {
        lastSearchReport = report.join('; ');
        return ranked;
      }
    }
    lastSearchReport = report.join('; ');
    return prioritise(found.values.toList(), names);
  }

  static bool _isOwnPage(SmfCorpSearchHit hit, Iterable<String> names) {
    return names
        .map(slugify)
        .where((s) => s.isNotEmpty)
        .any((s) => hit.slug == s || hit.slug.startsWith('$s-'));
  }

  static const _scopeAdvanced = 'advanced';
  static const _scopeAdvancedFull = 'advanced+empty filters';
  static const _scopeNames = 'car_nomfr, car_nomus';
  static const _scopeFrench = 'car_nomfr';
  static const _scopeEnglish = 'car_nomus';
  static const _scopeDefault = 'cardText';

  /// The advanced-search request, a GET on `index.php`, fetched from inside
  /// the WebView's same-origin context so it carries the session cookies and
  /// passes the bot check. Returns the HTML, or null.
  ///
  /// [full] sends every field the site's own advanced-search page sends,
  /// empty filters included; otherwise only the fields that carry meaning
  /// go. The short form is tried first and the full one right after it, so
  /// the log shows whether the server needs the empty fields.
  Future<String?> _advancedSearch(String name, {required bool full}) async {
    final params = <String, String>{
      'objet': 'carte',
      'action': 'refreshPage',
      'page': '1',
      'print': '1',
      'displayOtherEdition': '1',
      'nom': name,
      if (full) ..._advancedEmptyFilters,
      'view': 'cardsImageView',
      'order': 'car_nomfr',
      'sens': 'asc',
    };
    final uri = Uri.parse('${base}index.php').replace(queryParameters: params);
    final result = await session.fetchBytes(uri.toString());
    if (result == null) return null;
    return utf8.decode(result.bytes, allowMalformed: true);
  }

  static const _advancedEmptyFilters = <String, String>{
    'spl_libelle_fr': '',
    'spl_libelle_frSelection': 'partialSearch',
    'cre_libelle_fr': '',
    'cre_libelle_frSelection': 'partialSearch',
    'texte': '',
    'texte_ambiance': '',
    'creatureTypeSelection': 'atLeastOneChosenType',
    'couleursSelection': 'atLeastOne',
    'identityColorSelection': 'atLeastOne',
    'invocMode': '1',
    'invoc': '',
    'mincar_castcosttotal': '',
    'maxcar_castcosttotal': '',
    'egalcar_castcosttotal': '',
    'differentcar_castcosttotal': '',
    'minForce': '',
    'maxForce': '',
    'egalForce': '',
    'differentForce': '',
    'minEndurance': '',
    'maxEndurance': '',
    'egalEndurance': '',
    'differentEndurance': '',
    'minCote': '',
    'maxCote': '',
    'egalCote': '',
    'differentCote': '',
    'car_imagedescription': '',
    'car_idartist': '',
    'car_layout': '',
  };

  /// The site's URL slug for a name: every character outside ASCII letters
  /// and digits becomes a hyphen, runs collapse, ends are trimmed. Accents
  /// are not transliterated, so "Épopée d'Urza" is `pop-e-d-urza`. A page's
  /// slug may carry the edition after the name (`berceau-de-gaia-judge-gifts`).
  static String slugify(String name) {
    return name
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
  }

  /// [hits] with those whose slug is one of [names] slugified, or starts with
  /// it followed by an edition, moved to the front. Order is otherwise kept.
  static List<SmfCorpSearchHit> prioritise(
    List<SmfCorpSearchHit> hits,
    Iterable<String> names,
  ) {
    final slugs = names.map(slugify).where((s) => s.isNotEmpty).toSet();
    bool own(SmfCorpSearchHit h) =>
        slugs.any((s) => h.slug == s || h.slug.startsWith('$s-'));
    return [...hits.where(own), ...hits.where((h) => !own(h))];
  }

  /// Names compared with apostrophe variants and case folded, so "Urza’s
  /// Saga" on the site equals Scryfall's "Urza's Saga".
  static bool sameName(String a, String b) => _fold(a) == _fold(b);

  static String _fold(String s) => s
      .toLowerCase()
      .replaceAll(RegExp('[’`´]'), "'")
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// The card page at [path] (`mtg-carte-<id>-<slug>.html`), parsed. Null
  /// when it could not be loaded or holds no card text. Never throws.
  Future<SmfCorpCardText?> fetchCardPage(String path) async {
    if (_pageCache.containsKey(path)) return _pageCache[path];
    try {
      final html = await session.renderHtml('$base$path');
      final page = html == null ? null : parser.parseCardPage(html);
      final result = (page == null || page.isEmpty) ? null : page;
      _pageCache[path] = result;
      return result;
    } catch (e) {
      debugPrint('SMF page $path failed: $e');
      return null;
    }
  }

  /// Among a card's [editions], the one that is the printing identified by
  /// [collectorNumber] and [releasedAt] (Scryfall's `YYYY-MM-DD`): same
  /// collector number and same release year first, then same collector
  /// number alone. Null when nothing matches, in which case the caller keeps
  /// the page it already has.
  static SmfCorpEdition? pickEdition(
    List<SmfCorpEdition> editions, {
    required String? collectorNumber,
    required String? releasedAt,
  }) {
    final wanted = collectorNumber?.trim().toLowerCase();
    if (wanted == null || wanted.isEmpty) return null;
    final year = releasedAt != null && releasedAt.length >= 4
        ? releasedAt.substring(0, 4)
        : null;

    final sameNumber = editions
        .where((e) => e.collectorNumber?.toLowerCase() == wanted)
        .toList();
    if (sameNumber.isEmpty) return null;
    if (year != null) {
      for (final e in sameNumber) {
        if (e.releaseDate != null && e.releaseDate!.endsWith(year)) return e;
      }
    }
    return sameNumber.first;
  }
}
