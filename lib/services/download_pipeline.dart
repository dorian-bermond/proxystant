import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import '../core/fr_type_line.dart';
import '../core/land_color_identity.dart';
import '../core/normalize.dart';

import '../data/db/app_database.dart' as db;
import '../data/db/daos.dart' show GlobalSettingsDao, PrintDataDao;
import '../data/models/provider_id.dart';
import '../data/repositories/artwork_repository.dart';
import '../services/artwork_source.dart';
import '../services/image_store.dart';
import '../services/magicville_card_parser.dart';
import '../services/magicville_client.dart';
import '../services/scryfall_client.dart';
import '../services/smfcorp_client.dart';
import '../services/smfcorp_parser.dart';
import '../services/scryfall_artwork_source.dart';
import '../services/set_icon_service.dart';
import '../services/version_selection_service.dart';

class DownloadProgress {
  final int totalCards;
  final int processedCards;
  final int artworksDiscovered;
  final int artworksDownloaded;
  final String? currentCardName;
  final String? message;

  const DownloadProgress({
    required this.totalCards,
    required this.processedCards,
    required this.artworksDiscovered,
    required this.artworksDownloaded,
    this.currentCardName,
    this.message,
  });

  DownloadProgress copyWith({
    int? totalCards,
    int? processedCards,
    int? artworksDiscovered,
    int? artworksDownloaded,
    String? currentCardName,
    String? message,
  }) {
    return DownloadProgress(
      totalCards: totalCards ?? this.totalCards,
      processedCards: processedCards ?? this.processedCards,
      artworksDiscovered: artworksDiscovered ?? this.artworksDiscovered,
      artworksDownloaded: artworksDownloaded ?? this.artworksDownloaded,
      currentCardName: currentCardName ?? this.currentCardName,
      message: message ?? this.message,
    );
  }
}

class _CardRunEvent {
  final String? message;
  final int discoveredDelta;
  final int downloadedDelta;

  const _CardRunEvent({
    this.message,
    this.discoveredDelta = 0,
    this.downloadedDelta = 0,
  });
}

class DownloadRunLog {
  final List<String> _lines = [];
  File? _logFile;

  /// Call before starting a run to persist logs to [file] (overwrites existing).
  void setFile(File file) {
    _logFile = file;
    try {
      file.writeAsStringSync('', flush: true);
    } catch (_) {}
  }

  void add(String line) {
    final ts = DateTime.now().toIso8601String().substring(11, 19);
    final entry = '[$ts] $line';
    _lines.add(entry);
    final f = _logFile;
    if (f != null) {
      f.writeAsString('$entry\n', mode: FileMode.append, flush: true).ignore();
    }
  }

  List<String> get lines => List.unmodifiable(_lines);

  void clear() {
    _lines.clear();
    _logFile = null;
  }
}

class _PrintingMeta {
  final String setName;
  final String releasedAt;
  final Set<String> artists = {};
  String? collectorNumber;
  String? rarity;
  bool universesBeyond = false;       // any printing in this set+lang is UB
  Map<String, dynamic>? lastPrinting; // most recently seen printing for this set+lang
  int? printDataId;                   // FK to card_print_data, filled after upsert
  _PrintingMeta(this.setName, this.releasedAt);
}

class DownloadPipeline {
  final db.AppDatabase database;
  final ScryfallClient scryfall;
  final MagicVilleClient magicville;
  final SmfCorpClient smfcorp;
  final ImageStore imageStore;
  final ArtworkRepository artworkRepo;
  final SetIconService setIconService;
  final VersionSelectionService versionSelection;

  DownloadPipeline({
    required this.database,
    required this.scryfall,
    required this.magicville,
    required this.smfcorp,
    required this.imageStore,
    required this.artworkRepo,
    required this.setIconService,
    required this.versionSelection,
  });

  static final _dfcSeparator = RegExp(r'\s*(?://|\|\||\\\\)\s*');

  List<String> _splitFaceNames(String name) {
    final parts = name
        .split(_dfcSeparator)
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    return parts.length > 1 ? parts : [name];
  }

  String _buildMagicVilleRef({
    required String set,
    required String collectorNumber,
  }) {
    final s = set.toLowerCase().trim();
    final cn = collectorNumber.trim();

    final digitsOnly = RegExp(r'^\d+$').hasMatch(cn);
    final padded = digitsOnly ? cn.padLeft(3, '0') : cn;
    return '$s$padded';
  }

  /// Candidate MagicVille refs for [printings], in Scryfall order, deduped.
  ///
  /// A built ref is only a guess — a MagicVille ref does not reliably match a
  /// Scryfall collector number — so callers probe each one and keep it only
  /// when MagicVille actually serves a page for it. `plst` and `sld` never line
  /// up and are skipped entirely.
  List<String> _builtRefsFromPrintings(List<Map<String, dynamic>> printings) {
    final refs = <String>[];
    final seen = <String>{};
    for (final p in printings) {
      final set = (p['set'] as String?)?.trim().toLowerCase();
      final collector = (p['collector_number'] as String?)?.trim();
      if (set == null || set.isEmpty || collector == null || collector.isEmpty) {
        continue;
      }
      if (set == 'plst' || set == 'sld') continue;
      final ref = _buildMagicVilleRef(set: set, collectorNumber: collector);
      if (seen.add(ref)) refs.add(ref);
    }
    return refs;
  }

  /// Finds [faceName] on SMF Corp, lands on the page of the card's selected
  /// printing when the editions table knows it, and stores the French
  /// (printed wording and flavor) and English readings as print-data rows.
  Stream<_CardRunEvent> _readSmfCorp(
    db.Card card,
    String faceName,
    List<Map<String, dynamic>> printings,
  ) async* {
    yield _CardRunEvent(message: 'Searching SMF Corp for "$faceName"…');
    // SMF Corp is a French site: its pages are slugged and indexed by the
    // French name, so that is queried first when Scryfall gave one, and the
    // English name is the fallback.
    final frenchNames = (await database.printDataDao.getForCard(card.id))
        .where((pd) => pd.lang == 'fr' && pd.name != faceName)
        .map((pd) => pd.name)
        .toSet()
        .toList();
    final hits = frenchNames.isEmpty
        ? await smfcorp.search(faceName)
        : await smfcorp.search(
            frenchNames.first,
            alsoTry: [...frenchNames.skip(1), faceName],
          );
    if (hits.isEmpty) {
      yield _CardRunEvent(
        message: 'SMF Corp: no result (${smfcorp.lastSearchReport})',
      );
      return;
    }

    // The result list is relevance-ranked across every card, so pages whose
    // slug is this card's name go first; each opened page is then checked by
    // its English title, since the search also matches on rules text.
    final ordered = SmfCorpClient.prioritise(hits, [faceName, ...frenchNames]);
    SmfCorpCardText? page;
    final tried = <String>[];
    for (final hit in ordered.take(6)) {
      final candidate = await smfcorp.fetchCardPage(hit.path);
      final english = candidate?.englishName;
      tried.add('${hit.path} → ${english == null ? '(no page)' : '"$english"'}');
      if (candidate != null &&
          english != null &&
          SmfCorpClient.sameName(english, faceName)) {
        page = candidate;
        break;
      }
    }
    if (page == null) {
      yield _CardRunEvent(
        message: 'SMF Corp: no page names this card among ${hits.length} '
            'result(s); tried ${tried.join('; ')}. '
            'Queries: ${smfcorp.lastSearchReport}',
      );
      return;
    }

    // Steer to the selected printing's own page when there is one.
    final selectedNumber = card.selectedCollectorNumber;
    final selectedSet = card.selectedSetCode;
    if (selectedNumber != null && page.collectorNumber != selectedNumber) {
      String? releasedAt;
      for (final p in printings) {
        if ((p['set'] as String?)?.toLowerCase() == selectedSet &&
            (p['collector_number'] as String?) == selectedNumber) {
          releasedAt = p['released_at'] as String?;
          break;
        }
      }
      final edition = SmfCorpClient.pickEdition(
        page.editions,
        collectorNumber: selectedNumber,
        releasedAt: releasedAt,
      );
      if (edition != null && !edition.isCurrent) {
        final other = await smfcorp.fetchCardPage(edition.path);
        if (other != null) {
          page = other;
          yield _CardRunEvent(message: 'SMF Corp: using ${edition.setName} #${edition.collectorNumber}');
        }
      }
    }

    await database.printDataDao.deleteReadingsFrom(
      card.id,
      PrintDataDao.sourceSmfCorp,
    );
    var saved = 0;
    Future<void> store({
      required String lang,
      required String? name,
      required String? typeLine,
      required String? text,
      required String? flavor,
    }) async {
      if (name == null || name.isEmpty) return;
      final hash = PrintDataDao.computeHash(
        lang: lang,
        name: name,
        flavorName: null,
        manaCost: null,
        typeLine: typeLine,
        oracleText: text,
        flavorText: flavor,
        power: null,
        toughness: null,
        loyalty: null,
        colors: null,
        colorIdentity: null,
        keywords: null,
        layout: card.layout,
      );
      await database.printDataDao.upsertGetId(
        db.CardPrintDataCompanion.insert(
          cardId: card.id,
          contentHash: hash,
          lang: lang,
          name: name,
          typeLine: Value(typeLine),
          oracleText: Value(text),
          flavorText: Value(flavor),
          layout: Value(card.layout),
          source: const Value(PrintDataDao.sourceSmfCorp),
        ),
      );
      saved++;
    }

    await store(
      lang: 'fr',
      name: page.frenchName,
      typeLine: page.frenchType,
      text: page.frenchPrintedRules ?? page.frenchOracleRules,
      flavor: page.frenchFlavor,
    );
    await store(
      lang: 'en',
      name: page.englishName,
      typeLine: page.englishType,
      text: page.englishRules,
      flavor: page.englishFlavor,
    );
    yield _CardRunEvent(
      message: 'Card text saved from SMF Corp ($saved language(s), ${page.path})',
    );
  }

  /// Stores the French and English readings of a MagicVille card page as
  /// print-data rows tagged with their source, replacing earlier ones. The
  /// English name must match the face being fetched: the ref came from an
  /// artwork page that named it, and a double-faced card's page names only
  /// its front face, so the check keeps back faces honest. Returns how many
  /// languages were saved.
  Future<int> _storeMagicVilleReading(
    db.Card card,
    String faceName,
    MagicVilleCardReading reading,
  ) async {
    final en = reading.en;
    if (en == null ||
        normalizeCardName(en.name) != normalizeCardName(faceName)) {
      return 0;
    }
    await database.printDataDao.deleteReadingsFrom(
      card.id,
      PrintDataDao.sourceMagicVille,
    );

    var saved = 0;
    for (final lang in const ['fr', 'en']) {
      final face = reading.face(lang);
      if (face == null) continue;
      final hash = PrintDataDao.computeHash(
        lang: lang,
        name: face.name,
        flavorName: null,
        manaCost: reading.manaCost,
        typeLine: face.typeLine,
        oracleText: face.oracleText,
        flavorText: null,
        power: face.power,
        toughness: face.toughness,
        loyalty: face.loyalty,
        colors: null,
        colorIdentity: null,
        keywords: null,
        layout: card.layout,
      );
      await database.printDataDao.upsertGetId(
        db.CardPrintDataCompanion.insert(
          cardId: card.id,
          contentHash: hash,
          lang: lang,
          name: face.name,
          manaCost: Value(reading.manaCost),
          typeLine: Value(face.typeLine),
          oracleText: Value(face.oracleText),
          power: Value(face.power),
          toughness: Value(face.toughness),
          loyalty: Value(face.loyalty),
          layout: Value(card.layout),
          source: const Value(PrintDataDao.sourceMagicVille),
        ),
      );
      saved++;
    }
    return saved;
  }

  String _addLangFilterToPrintsUri(String printsUri) {
    // Your requested injection:
    // replace "&unique=prints" with "+(lang:en+OR+lang:fr)&unique=prints"
    // IMPORTANT: assign result; strings are immutable.
    return printsUri.replaceAll(
      "&unique=prints",
      "+(lang:en+OR+lang:fr)&unique=prints",
    );
  }

  /// Extracts functional print data from a Scryfall card object, applies
  /// printed_X overrides, and upserts into card_print_data. Returns the row ID.
  /// [faceIndex] selects the DFC face (0 = front / single-face).
  Future<int> _upsertPrintDataForCard(
    int cardId,
    Map<String, dynamic> p, {
    int faceIndex = 0,
    _LocalizedTypeLines? localizedTypeLines,
  }) async {
    final lang = (p['lang'] as String?)?.trim() ?? 'en';

    // For DFC cards, use the face-specific fields when available.
    final faces = p['card_faces'] as List<dynamic>?;
    final face = (faces != null && faceIndex < faces.length)
        ? faces[faceIndex] as Map<String, dynamic>
        : null;

    // Name: face-specific for DFCs (avoids "Front // Back" combined name).
    final rawName = (face?['name'] as String?)?.trim()
        ?? (p['name'] as String?)?.trim() ?? '';
    final printedName = (face?['printed_name'] as String?)?.trim()
        ?? (p['printed_name'] as String?)?.trim();
    final name = (printedName != null && printedName.isNotEmpty)
        ? printedName
        : rawName;

    // Type line: face-specific, with printed override.
    final rawTypeLine = (face?['type_line'] as String?)?.trim()
        ?? (p['type_line'] as String?)?.trim();
    final printedTypeLine = (face?['printed_type_line'] as String?)?.trim()
        ?? (p['printed_type_line'] as String?)?.trim();
    // Scryfall stopped shipping printed_type_line for non-English printings
    // around June 2025. Rather than fall back to English, borrow the line
    // from another printing of this card in the same language that still has
    // one, and failing that translate it (French only).
    String? typeLine = (printedTypeLine != null && printedTypeLine.isNotEmpty)
        ? printedTypeLine
        : null;
    if (typeLine == null && rawTypeLine != null && lang != 'en') {
      typeLine = localizedTypeLines?.lookup(lang, rawTypeLine);
      if (typeLine == null && lang == 'fr') {
        typeLine = translateTypeLineToFrench(rawTypeLine);
      }
    }
    typeLine ??= rawTypeLine;

    // Oracle text: face-specific, with printed override.
    final rawOracleText = (face?['oracle_text'] as String?)?.trim()
        ?? (p['oracle_text'] as String?)?.trim();
    final printedText = (face?['printed_text'] as String?)?.trim()
        ?? (p['printed_text'] as String?)?.trim();
    final oracleText = (printedText != null && printedText.isNotEmpty)
        ? printedText
        : rawOracleText;

    final flavorText = (face?['flavor_text'] as String?)?.trim()
        ?? (p['flavor_text'] as String?)?.trim();

    // Mana cost and combat stats are face-specific for DFCs.
    final manaCost = (face?['mana_cost'] as String?)?.trim()
        ?? (p['mana_cost'] as String?)?.trim();
    final power = (face?['power'] as String?)?.trim()
        ?? (p['power'] as String?)?.trim();
    final toughness = (face?['toughness'] as String?)?.trim()
        ?? (p['toughness'] as String?)?.trim();
    final loyalty = (face?['loyalty'] as String?)?.trim()
        ?? (p['loyalty'] as String?)?.trim();

    // flavor_name and layout are top-level only.
    final flavorName = (p['flavor_name'] as String?)?.trim();
    final layout = (p['layout'] as String?)?.trim();

    // Colors are face-specific; color_identity and keywords are top-level.
    final colorsRaw = (face?['colors'] as List<dynamic>?)
        ?? (p['colors'] as List<dynamic>?);
    final colorIdentityRaw = p['color_identity'] as List<dynamic>?;
    final keywordsRaw = p['keywords'] as List<dynamic>?;
    final colors =
        colorsRaw != null ? jsonEncode(colorsRaw.cast<String>()) : null;
    final colorIdentity = colorIdentityRaw != null
        ? jsonEncode(colorIdentityRaw.cast<String>())
        : null;
    // Read off the English (Oracle) text whatever the language fetched,
    // since that is what the rules below are written for.
    final landIdentity = landColorIdentity(
      typeLine: rawTypeLine,
      oracleText: rawOracleText,
    );
    final landColorIdentityJson =
        landIdentity != null ? jsonEncode(landIdentity) : null;
    final keywords = keywordsRaw != null
        ? jsonEncode(keywordsRaw.cast<String>())
        : null;

    final hash = PrintDataDao.computeHash(
      lang: lang,
      name: name,
      flavorName: flavorName,
      manaCost: manaCost,
      typeLine: typeLine,
      oracleText: oracleText,
      flavorText: flavorText,
      power: power,
      toughness: toughness,
      loyalty: loyalty,
      colors: colors,
      colorIdentity: colorIdentity,
      keywords: keywords,
      layout: layout,
    );

    return database.printDataDao.upsertGetId(
      db.CardPrintDataCompanion.insert(
        cardId: cardId,
        contentHash: hash,
        lang: lang,
        name: name,
        flavorName: Value(flavorName),
        manaCost: Value(manaCost),
        typeLine: Value(typeLine),
        oracleText: Value(oracleText),
        flavorText: Value(flavorText?.isEmpty == true ? null : flavorText),
        power: Value(power),
        toughness: Value(toughness),
        loyalty: Value(loyalty),
        colors: Value(colors),
        colorIdentity: Value(colorIdentity),
        landColorIdentity: Value(landColorIdentityJson),
        keywords: Value(keywords),
        layout: Value(layout),
      ),
    );
  }

  /// MagicVille seed-finding + artwork download for one face card.
  /// [faceName] is the resolved single-face name used for name-search and file naming.
  /// [fallbacks] are tried in order when MagicVille yields zero downloads.
  Stream<_CardRunEvent> _downloadMagicVilleArtworks({
    required int projectId,
    required db.Card card,
    required String faceName,
    required String providerId,
    required List<Map<String, dynamic>> printings,
    required bool seedFromNameOnly,
    bool isToken = false,
    int faceIndex = 0,
    List<ArtworkSource> fallbacks = const [],
    bool skipMagicVille = false,
    // false for cards whose artwork came from a local folder: MagicVille is
    // still visited, but only until a page of this card gives its text; no
    // image is downloaded and the Scryfall art fallback is skipped.
    bool downloadArtworks = true,
  }) async* {
    if (!downloadArtworks) {
      yield const _CardRunEvent(
        message: 'Artwork imported from a local folder — no artwork downloaded',
      );
    }
    String? seedRef;
    List<String> seedPageRefs = [];
    // Name-search hits that were not used as the seed. They are real results
    // for this name, so they join the queue after the seed page's editions.
    List<String> searchRefs = [];
    // Refs the seed step already fetched and rejected (another card's page);
    // the download loop must not spend a second request on them.
    final rejectedRefs = <String>{};
    // For tokens we get all illustrations at once — user sorts them out.
    Set<String>? tokenRefQueue;

    if (skipMagicVille) {
      // Nothing is seeded or queued: the loop below has no refs to visit and
      // the run drops straight through to the Scryfall art fallback.
      yield const _CardRunEvent(
        message: 'MagicVille: not queried (unticked for this refresh)',
      );
    } else if (isToken) {
      final searchName = faceName
          .replaceFirst(RegExp(r'\s+Token$', caseSensitive: false), '')
          .trim();

      yield _CardRunEvent(message: 'Searching MagicVille for token "$searchName"…');
      var seedRefs = await magicville.findAllTokenRefsForName(searchName);
      yield _CardRunEvent(
        message: '${seedRefs.length} ref(s) found${seedRefs.isNotEmpty ? ": ${seedRefs.join(", ")}" : ""}',
      );

      if (seedRefs.isEmpty) {
        final fallback = await magicville.tryFindCardRefByName(searchName);
        if (fallback != null) {
          yield _CardRunEvent(message: 'Name search fallback ref=$fallback');
          seedRefs = [fallback];
        }
      }

      tokenRefQueue = seedRefs.toSet();
      if (tokenRefQueue.isEmpty) {
        yield _CardRunEvent(
          message: 'No MagicVille refs found for token "$searchName" — will try Scryfall fallback',
        );
        // Don't return: fall through so the Scryfall fallback section runs below.
      }
    } else {
      // Name-only seeding searches by name first; both modes then fall back to
      // probing refs built from the Scryfall printings.
      if (seedFromNameOnly) {
        yield const _CardRunEvent(message: 'Searching MagicVille by name…');
        final search = await magicville.searchRefsByName(faceName);
        yield _CardRunEvent(message: 'Name search: ${search.describe}');
        searchRefs = search.refs;

        // MagicVille's title search is a substring match, so "Mind Stone"
        // also returns "The Mind Stone". Seeding from such a page would queue
        // only that card's editions and lose every genuine hit, so a ref is
        // accepted as seed only when its page names the face we want (pages
        // without artwork carry no name and are accepted as before).
        for (final ref in search.refs) {
          final result = await magicville.tryFetchArtworkInfo(ref: ref);
          if (result == null) continue;
          final (artworks, pageRefs) = result;
          final pageCardName = artworks.isEmpty
              ? null
              : artworks.first.pageCardName;
          if (pageCardName != null &&
              pageCardName.isNotEmpty &&
              normalizeCardName(pageCardName) != normalizeCardName(faceName)) {
            rejectedRefs.add(ref);
            yield _CardRunEvent(
              message: '$ref: page is "$pageCardName", expected "$faceName" — not a seed',
            );
            continue;
          }
          seedRef = ref;
          seedPageRefs = pageRefs;
          yield _CardRunEvent(
            message: 'Seed $ref: ${artworks.length} artwork(s), ${pageRefs.length} edition(s) listed',
          );
          break;
        }
        if (seedRef == null && search.refs.isNotEmpty) {
          yield _CardRunEvent(
            message: rejectedRefs.length == search.refs.length
                ? 'Every searched ref belongs to another card'
                : 'None of the searched refs had a usable artwork page',
          );
        }
      }

      // Refs built from the printings are only guesses, so the name search
      // gets first refusal — but a guess MagicVille confirms with a real page
      // beats dropping the card, and it is the one route left when the search
      // itself is unavailable (Cloudflare) or matches nothing.
      //
      // A guess that lands on some other card cannot save its artwork: the
      // download loop below re-checks every page's own card name against
      // [faceName] and skips mismatches. The cost of a bad guess is wasted
      // requests, not wrong art.
      if (seedRef == null) {
        final candidates = _builtRefsFromPrintings(printings);
        yield _CardRunEvent(
          message: seedFromNameOnly
              ? 'Trying ${candidates.length} ref(s) built from the Scryfall printings'
              : 'Finding MagicVille seed…',
        );

        for (final ref in candidates) {
          yield _CardRunEvent(message: 'Trying $ref...');
          final result = await magicville.tryFetchArtworkInfo(ref: ref);
          if (result != null) {
            yield _CardRunEvent(message: 'Matched $ref...');
            final (_, pageRefs) = result;
            seedRef = ref;
            seedPageRefs = pageRefs;
            break;
          }
        }
      }

      if (seedRef == null) {
        yield const _CardRunEvent(message: 'No MagicVille seed page found.');
        // Name-only runs carry on so the Scryfall fallback below still gets a
        // chance; the collector-number path has nothing else to try.
        if (!seedFromNameOnly) return;
      }
    }

    // Build the initial pending ref list.
    // • Token: explicit refs from the token search — expanded dynamically below.
    // • Name-only / collector-number: seed page's edition links + Scryfall refs.
    final seenRefs = <String>{...rejectedRefs};
    final pending = <String>[];

    void enqueue(String r) { if (seenRefs.add(r)) pending.add(r); }

    if (skipMagicVille) {
      // Leave the queue empty.
    } else if (tokenRefQueue != null) {
      tokenRefQueue.forEach(enqueue);
    } else if (seedFromNameOnly) {
      if (seedRef != null) enqueue(seedRef);
      seedPageRefs.forEach(enqueue);
      // Remaining search hits: editions the seed page may not link, plus any
      // look-alike the seed step never reached — the name check in the loop
      // below drops those.
      searchRefs.forEach(enqueue);
    } else {
      if (seedRef != null) enqueue(seedRef);
      seedPageRefs.forEach(enqueue);
      for (final p in printings) {
        final pSet = (p['set'] as String?)?.trim().toLowerCase();
        final pCol = (p['collector_number'] as String?)?.trim();
        if (pSet == null || pSet.isEmpty || pCol == null || pCol.isEmpty) continue;
        if (pSet == 'plst' || pSet == 'sld') continue;
        enqueue(_buildMagicVilleRef(set: pSet, collectorNumber: pCol));
      }
    }

    yield _CardRunEvent(message: 'Ref queue: ${pending.length} ref(s) to check');

    // Seed mvArtists with artists already saved from MagicVille (previous runs).
    // Scryfall fallback skips any artist already present here.
    final existingArts = await database.artworksDao.getNonDiscardedArtworksForCard(card.id);
    final mvArtists = <String>{};
    for (final art in existingArts) {
      if (art.sourceProviderId == providerId) {
        mvArtists.add(art.artist.toLowerCase().trim());
      }
    }

    final seenImids = <String>{};
    int tokenRefsMatched = 0;
    int tokenRefsMissed = 0;
    // First MagicVille ref whose page names this very face: its card page
    // carries the French and English card text.
    String? textRef;

    // Index-based loop so newly discovered refs can be appended to [pending].
    for (int pi = 0; pi < pending.length; pi++) {
      final ref = pending[pi];
      try {
        final result = await magicville.tryFetchArtworkInfo(ref: ref);
        if (result == null) {
          if (isToken) tokenRefsMissed++;
          yield _CardRunEvent(message: '$ref: not found on MagicVille');
          continue;
        }

        final (mvList, pageRefs) = result;

        // Expand queue with edition links discovered on this page.
        // Handles pages that have no artwork but link to other editions.
        for (final r in pageRefs) {
          enqueue(r);
        }

        if (mvList.isEmpty) {
          yield _CardRunEvent(message: '$ref: page found, no artwork image — ${pageRefs.length} edition(s) queued');
          continue;
        }

        if (isToken) tokenRefsMatched++;

        // For DFC cards, reject pages whose parsed card name doesn't match
        // the face we're downloading for (e.g. skip Insectile Aberration
        // pages when downloading Delver of Secrets artworks).
        final pageCardName = mvList.first.pageCardName;
        if (pageCardName != null && pageCardName.isNotEmpty) {
          final pageNorm = normalizeCardName(pageCardName);
          final faceNorm = normalizeCardName(faceName);
          if (pageNorm != faceNorm) {
            yield _CardRunEvent(
              message: '$ref: page is "$pageCardName", expected "$faceName" — skipped',
            );
            continue;
          }
        }

        textRef ??= ref;
        // Without artwork downloads, this page was only needed for the text.
        if (!downloadArtworks) break;
        yield _CardRunEvent(message: '$ref: ${mvList.length} artwork(s) found');

        for (final mv in mvList) {
          final remoteId = mv.imid;
          if (!seenImids.add(remoteId)) {
            yield _CardRunEvent(message: '$ref: imid=$remoteId duplicate, skipping');
            continue;
          }

          final exists = await database.artworksDao.artworkExistsByRemoteId(
            cardId: card.id,
            providerId: providerId,
            remoteId: remoteId,
          );
          if (exists) {
            mvArtists.add(mv.artist.trim().toLowerCase());
            yield _CardRunEvent(message: '$ref: imid=$remoteId already saved');
            continue;
          }

          yield _CardRunEvent(
            message: 'Downloading imid=$remoteId from $ref…',
            discoveredDelta: 1,
          );

          final referer = 'https://www.magic-ville.com/fr/carte_art?ref=$ref';
          final (bytes, contentType) = await magicville.downloadImage(
            mv.imageUrl,
            referer: referer,
          );

          final artist =
              mv.artist.trim().isEmpty ? 'Unknown Artist' : mv.artist.trim();

          final occurrence = await artworkRepo.countArtistOccurrencesForCard(
            card.id,
            artist,
          );

          final stored = await imageStore.saveArtwork(
            projectId: projectId,
            cardName: faceName,
            artistName: artist,
            bytes: Uint8List.fromList(bytes),
            contentType: contentType,
            occurrenceIndexForSameArtist: occurrence,
          );

          await database.artworksDao.insertArtwork(
            db.ArtworksCompanion.insert(
              cardId: card.id,
              sourceProviderId: providerId,
              remoteId: Value(remoteId),
              magicVilleRef: Value(ref),
              artist: artist,
              width: stored.width,
              height: stored.height,
              sourceUrl: mv.imageUrl,
              localPath: stored.originalFile.path,
              downloadedAt: DateTime.now(),
              isDiscarded: const Value(false),
            ),
          );

          mvArtists.add(artist.toLowerCase());
          yield const _CardRunEvent(message: 'Saved.', downloadedDelta: 1);
        }
      } catch (e) {
        yield _CardRunEvent(message: 'Skipped $ref: $e');
      }
    }

    if (isToken && (tokenRefsMatched > 0 || tokenRefsMissed > 0)) {
      yield _CardRunEvent(
        message: 'Token probe complete: $tokenRefsMatched ref(s) with artwork, $tokenRefsMissed ref(s) not on MagicVille',
      );
    }

    // MagicVille's card page is one more request per card and gives the
    // French and English card text as a second reading next to Scryfall's.
    if (textRef != null && !isToken) {
      yield _CardRunEvent(message: 'Reading card text from $textRef…');
      final reading = await magicville.tryFetchCard(ref: textRef);
      final saved = reading == null
          ? 0
          : await _storeMagicVilleReading(card, faceName, reading);
      yield _CardRunEvent(
        message: saved == 0
            ? 'No usable card text on $textRef'
            : 'Card text saved from MagicVille ($saved language(s))',
      );
    }

    // Scryfall fallback — runs after MagicVille regardless of download count.
    // Only artworks whose artist is not already covered by a MagicVille artwork
    // are downloaded, so each distinct artistic variant is fetched at most once.
    if (fallbacks.isNotEmpty && downloadArtworks) {
      for (final source in fallbacks) {
        final artworks = await source.tryFetch(
          faceName: faceName,
          printings: printings,
          faceIndex: faceIndex,
        );
        if (artworks == null || artworks.isEmpty) {
          yield _CardRunEvent(message: '${source.providerId}: nothing found');
          continue;
        }
        for (final artwork in artworks) {
          final artistNorm = artwork.artist.toLowerCase().trim();
          if (mvArtists.contains(artistNorm)) continue;

          if (!seenImids.add(artwork.remoteId)) continue;
          final exists = await database.artworksDao.artworkExistsByRemoteId(
            cardId: card.id,
            providerId: source.providerId,
            remoteId: artwork.remoteId,
          );
          if (exists) {
            mvArtists.add(artistNorm);
            yield _CardRunEvent(message: '${source.providerId}: ${artwork.remoteId} already saved');
            continue;
          }
          yield _CardRunEvent(
            message: '${source.providerId}: downloading ${artwork.remoteId} (${artwork.artist})…',
            discoveredDelta: 1,
          );
          try {
            final (bytes, contentType) = await source.downloadImage(artwork);
            final artist = artwork.artist;
            final occurrence = await artworkRepo.countArtistOccurrencesForCard(card.id, artist);
            final stored = await imageStore.saveArtwork(
              projectId: projectId,
              cardName: faceName,
              artistName: artist,
              bytes: Uint8List.fromList(bytes),
              contentType: contentType,
              occurrenceIndexForSameArtist: occurrence,
            );
            await database.artworksDao.insertArtwork(
              db.ArtworksCompanion.insert(
                cardId: card.id,
                sourceProviderId: source.providerId,
                remoteId: Value(artwork.remoteId),
                artist: artist,
                width: stored.width,
                height: stored.height,
                sourceUrl: artwork.imageUrl,
                localPath: stored.originalFile.path,
                downloadedAt: DateTime.now(),
                isDiscarded: const Value(false),
              ),
            );
            mvArtists.add(artistNorm);
            yield const _CardRunEvent(message: 'Saved.', downloadedDelta: 1);
          } catch (e) {
            yield _CardRunEvent(message: '${source.providerId}: error $e');
          }
        }
      }
    }
  }

  /// Returns the raw scryfall_id stored for [cardId], or null.
  Future<String?> _readScryfallId(int cardId) async {
    try {
      final rows = await database.customSelect(
        'SELECT scryfall_id FROM cards WHERE id = ?',
        variables: [Variable(cardId)],
      ).get();
      return rows.isNotEmpty ? rows.first.data['scryfall_id'] as String? : null;
    } catch (_) {
      return null;
    }
  }

  /// Return an existing token card for this project (by scryfall_id or
  /// normalized name), inserting a new row only when none is found.
  Future<db.Card?> _insertOrGetTokenCard(
    int projectId,
    String name,
    String scryfallId,
  ) async {
    final normalized = normalizeCardName(name);

    // Check by scryfall_id first (most precise), then by normalized name.
    var rows = await database.customSelect(
      'SELECT * FROM cards WHERE project_id = ? AND scryfall_id = ?',
      variables: [Variable(projectId), Variable(scryfallId)],
    ).get();

    if (rows.isEmpty) {
      rows = await database.customSelect(
        'SELECT * FROM cards WHERE project_id = ? AND normalized_name = ?',
        variables: [Variable(projectId), Variable(normalized)],
      ).get();
    }

    if (rows.isNotEmpty) return database.cards.map(rows.first.data);

    // Not found — insert and return the new row.
    await database.customStatement(
      'INSERT INTO cards'
      ' (project_id, name, normalized_name, no_flavor_text, selected_extension_is_void, scryfall_id)'
      ' VALUES (?, ?, ?, 0, 0, ?)',
      [projectId, name, normalized, scryfallId],
    );
    rows = await database.customSelect(
      'SELECT * FROM cards WHERE project_id = ? AND scryfall_id = ?',
      variables: [Variable(projectId), Variable(scryfallId)],
    ).get();
    if (rows.isEmpty) return null;
    return database.cards.map(rows.first.data);
  }

  Stream<_CardRunEvent> _runForCard({
    required int projectId,
    required db.Card card,
    required String providerId,
    String? overrideScryfallId,
    bool seedFromNameOnly = false,
    bool importTokens = false,
    bool useScryfallFallback = false,
    bool skipBasicLands = false,
    bool queryMagicVille = true,
    bool? querySmfCorp,
  }) async* {
    // --------------------------------------------------
    // 1) Scryfall lookup — by ID for tokens, fuzzy for regular cards
    // --------------------------------------------------
    Map<String, dynamic> named;
    try {
      final scryfallId = overrideScryfallId ?? await _readScryfallId(card.id);
      if (scryfallId != null) {
        yield const _CardRunEvent(message: 'Scryfall fetch by ID…');
        named = await scryfall.fetchById(scryfallId);
      } else {
        yield const _CardRunEvent(message: 'Scryfall named (fuzzy)…');
        named = await scryfall.namedFuzzy(card.name);
      }
    } catch (e) {
      yield _CardRunEvent(message: 'Scryfall lookup failed: $e');
      return;
    }

    // Detect tokens via Scryfall layout — all Scryfall cards use object:"card";
    // tokens are distinguished by layout:"token" (or "emblem" for planeswalkers).
    final bool isToken =
        overrideScryfallId != null ||
        (named['layout'] as String?) == 'token' ||
        (named['layout'] as String?) == 'emblem';

    final typeLine = (named['type_line'] as String?)?.toLowerCase() ?? '';
    final isBasicLand = typeLine.startsWith('basic land');

    if (skipBasicLands && isBasicLand) {
      yield const _CardRunEvent(message: 'Basic land — skipped.');
      return;
    }

    final printsUri = named['prints_search_uri'] as String?;
    if (printsUri == null) {
      yield const _CardRunEvent(message: 'No prints_search_uri; skipping.');
      return;
    }

    final filteredPrintsUri = _addLangFilterToPrintsUri(printsUri);

    // Build the fallback source list now that the unfiltered prints URI is
    // known. ScryfallArtworkSource uses it (without the lang filter) so that
    // language-exclusive artworks (e.g. Japanese promos) are included.
    // Basic lands are skipped: MagicVille has exhaustive coverage and Scryfall
    // would flood the library with hundreds of basic-land printings.
    final fallbacks = (useScryfallFallback && !isBasicLand)
        ? <ArtworkSource>[
            ScryfallArtworkSource(
              scryfall: scryfall,
              printsSearchUri: printsUri,
            ),
          ]
        : const <ArtworkSource>[];

    final printings = <Map<String, dynamic>>[];
    final discoveredSets = <String>{};
    final printingData = <String, _PrintingMeta>{};
    // Deferred flavor entries: (set, collector, lang, perFaceFlavors).
    // perFaceFlavors[0] = front face / single card, [1] = back face.
    final flavorEntries = <(String, String, String?, List<String?>, bool)>[];
    String? actualCardName;
    final scryfallLayout = (named['layout'] as String?)?.trim();
    final scryfallCardType = _extractCardType((named['type_line'] as String?)?.trim());

    yield const _CardRunEvent(message: 'Fetching all printings (en/fr)…');

    try {
      await for (final p in scryfall.fetchAllPrintings(filteredPrintsUri)) {
        printings.add(p);

        actualCardName ??= (p['name'] as String?)?.trim();

        final set = (p['set'] as String?)?.trim().toLowerCase();
        final collector = (p['collector_number'] as String?)?.trim();
        final lang = (p['lang'] as String?)?.trim().toLowerCase();
        final setName = (p['set_name'] as String?)?.trim() ?? '';
        final releasedAt = (p['released_at'] as String?)?.trim() ?? '';

        if (set != null && set.isNotEmpty) {
          discoveredSets.add(set);

          if (lang != null && lang.isNotEmpty) {
            final key = '$set|$lang';
            final meta = printingData.putIfAbsent(
              key,
              () => _PrintingMeta(setName, releasedAt),
            );
            // Collect artist(s): top-level field + per-face for DFCs.
            final topArtist = (p['artist'] as String?)?.trim();
            if (topArtist != null && topArtist.isNotEmpty) {
              meta.artists.add(topArtist);
            }
            final faces = p['card_faces'] as List<dynamic>?;
            if (faces != null) {
              for (final f in faces) {
                final fa =
                    ((f as Map<String, dynamic>)['artist'] as String?)?.trim();
                if (fa != null && fa.isNotEmpty) meta.artists.add(fa);
              }
            }
            if (_isUniversesBeyond(p)) meta.universesBeyond = true;
            // Track collector number, rarity, and the raw printing object for
            // print_data extraction (last-seen per set+lang wins).
            if (collector != null && collector.isNotEmpty) {
              meta.collectorNumber = collector;
            }
            final rawRarity = (p['rarity'] as String?)?.trim();
            if (rawRarity != null && rawRarity.isNotEmpty) {
              meta.rarity = rawRarity;
            }
            meta.lastPrinting = p;
          }

          if (collector != null && collector.isNotEmpty) {
            // Prefer per-face flavor text (DFCs); fall back to top-level.
            final faces = p['card_faces'] as List<dynamic>?;
            final List<String?> faceFlavors;
            if (faces != null && faces.isNotEmpty) {
              faceFlavors = [
                for (final f in faces)
                  ((f as Map<String, dynamic>)['flavor_text'] as String?)
                      ?.trim(),
              ];
            } else {
              faceFlavors = [(p['flavor_text'] as String?)?.trim()];
            }
            if (faceFlavors.any((f) => f != null && f.isNotEmpty)) {
              // Localization: en is always localized; for other langs, check
              // whether Scryfall has a printed_type_line that differs from the
              // English type_line for this specific print.
              final bool hasLoc;
              if (lang == null || lang == 'en') {
                hasLoc = true;
              } else {
                final typeLine = (p['type_line'] as String?)?.trim() ?? '';
                final printedTypeLine =
                    (p['printed_type_line'] as String?)?.trim();
                hasLoc = printedTypeLine != null &&
                    printedTypeLine.isNotEmpty &&
                    printedTypeLine != typeLine;
              }
              flavorEntries.add((set, collector, lang, faceFlavors, hasLoc));
            }
          }
        }
      }
    } catch (e) {
      yield _CardRunEvent(message: 'Printings fetch partially failed: $e');
    }

    if (printings.isEmpty) {
      yield const _CardRunEvent(
        message: 'No printings found (en/fr filter may be too strict).',
      );
      return;
    }

    // Printed type lines seen in any printing, so printings that lack one
    // (newer sets) can borrow it from an older printing of the same card.
    final localizedTypeLines = _LocalizedTypeLines.collect(printings);

    // Upsert print data entries for each (set, lang) combination.
    for (final entry in printingData.entries) {
      final meta = entry.value;
      final p = meta.lastPrinting;
      if (p == null) continue;
      try {
        meta.printDataId = await _upsertPrintDataForCard(
          card.id,
          p,
          faceIndex: 0,
          localizedTypeLines: localizedTypeLines,
        );
      } catch (e) {
        yield _CardRunEvent(message: 'Print data upsert failed: $e');
      }
    }

    // Build printing rows now that all artists/localization per (set, lang) are collected.
    final printingRows = printingData.entries.map((e) {
      final parts = e.key.split('|');
      final meta = e.value;
      return db.CardDiscoveredPrintingsCompanion.insert(
        cardId: card.id,
        setCode: parts[0],
        lang: parts[1],
        setName: meta.setName,
        releasedAt: meta.releasedAt,
        artists: Value(meta.artists.isEmpty ? null : meta.artists.join(',')),
        printDataId: Value(meta.printDataId),
        collectorNumber: Value(meta.collectorNumber),
        rarity: Value(meta.rarity),
        isUniversesBeyond: Value(meta.universesBeyond),
      );
    }).toList();

    // Replace discovered sets and printings for this card
    await database.cardDiscoveredSetsDao.replaceSetsForCard(
      card.id,
      discoveredSets,
    );
    await database.cardDiscoveredPrintingsDao.replaceForCard(
      card.id,
      printingRows,
    );

    if (discoveredSets.isNotEmpty) {
      final setsList = discoveredSets.toList()..sort();
      yield _CardRunEvent(message: 'Sets found: ${setsList.join(', ')}');
      for (final setCode in discoveredSets) {
        unawaited(setIconService.getIconBytes(setCode));
      }
    }

    // --------------------------------------------------
    // 2) Resolve face cards (DFC split or simple rename)
    // --------------------------------------------------
    // List of (db.Card, faceName, faceIndex) triples.
    final faceCards = <(db.Card, String, int)>[];

    if (actualCardName != null) {
      final faceNames = _splitFaceNames(actualCardName);

      if (faceNames.length > 1) {
        // If this card's name already matches one of the faces, it was
        // previously split — skip re-splitting to avoid reverting the name.
        final cardNorm = normalizeCardName(card.name);
        final existingIndex = faceNames.indexWhere(
          (f) => normalizeCardName(f) == cardNorm,
        );

        if (existingIndex >= 0) {
          faceCards.add((card, card.name, existingIndex));
          // Backfill face_index for cards split before it existed (pre-v20).
          if (card.faceIndex != existingIndex) {
            await database.cardsDao.setFaceIndex(card.id, existingIndex);
          }
          // Best-effort: fill in sibling links if not yet set for already-split cards.
          if (card.dfcSiblingId == null) {
            for (int i = 0; i < faceNames.length; i++) {
              if (i == existingIndex) continue;
              final sibNorm = normalizeCardName(faceNames[i]);
              // The same card may be in the project more than once (e.g. two
              // arts imported from a folder): prefer a face not linked yet.
              final sibs = await (database.select(database.cards)
                    ..where(
                      (c) =>
                          c.projectId.equals(projectId) &
                          c.normalizedName.equals(sibNorm),
                    )
                    ..orderBy([(c) => OrderingTerm(expression: c.id)]))
                  .get();
              final sib = sibs.firstWhereOrNull((s) => s.dfcSiblingId == null) ??
                  sibs.firstOrNull;
              if (sib != null) {
                await database.cardsDao.setSiblingId(
                  cardId: card.id,
                  siblingId: sib.id,
                );
                if (sib.dfcSiblingId == null) {
                  await database.cardsDao.setSiblingId(
                    cardId: sib.id,
                    siblingId: card.id,
                  );
                }
              }
            }
          }
        } else {
          yield _CardRunEvent(
            message: 'DFC detected, splitting into: ${faceNames.join(' / ')}',
          );

          // Rename the original card to face 0.
          await database.cardsDao.renameCard(
            cardId: card.id,
            newName: faceNames[0],
            normalizedName: normalizeCardName(faceNames[0]),
          );
          await database.cardsDao.setFaceIndex(card.id, 0);
          faceCards.add((card, faceNames[0], 0));

          // Create a DB card for each remaining face. Each copy of a card
          // present twice in the project gets its own face rows.
          for (int i = 1; i < faceNames.length; i++) {
            final faceName = faceNames[i];
            final faceId = await database.into(database.cards).insert(
                  db.CardsCompanion.insert(
                    projectId: projectId,
                    name: faceName,
                    normalizedName: normalizeCardName(faceName),
                  ),
                );
            final faceCard = await database.cardsDao.getById(faceId);
            if (faceCard != null) {
              faceCards.add((faceCard, faceName, i));
              await database.cardsDao.setFaceIndex(faceCard.id, i);
              // Propagate the deck-import version hint to the new face row so
              // each face can resolve it against its own printings.
              if (card.importSetHint != null &&
                  faceCard.importSetHint == null) {
                await database.cardsDao.setImportHints(
                  faceCard.id,
                  card.importSetHint,
                  card.importCnHint,
                );
              }
            }
          }

          // Link all face cards as siblings (2-face DFCs only).
          if (faceCards.length == 2) {
            final (fc0, _, _) = faceCards[0];
            final (fc1, _, _) = faceCards[1];
            await database.cardsDao.setSiblingId(
              cardId: fc0.id,
              siblingId: fc1.id,
            );
            await database.cardsDao.setSiblingId(
              cardId: fc1.id,
              siblingId: fc0.id,
            );
          }
        }
      } else {
        if (actualCardName != card.name) {
          await database.cardsDao.renameCard(
            cardId: card.id,
            newName: actualCardName,
            normalizedName: normalizeCardName(actualCardName),
          );
          yield _CardRunEvent(message: 'Renamed card to: $actualCardName');
        }
        faceCards.add((card, actualCardName, 0));
      }
    } else {
      faceCards.add((card, card.name, 0));
    }

    // Upsert print data and discovered printings for face[1+] now that their
    // DB IDs are known. Face[0] was already processed above using card.id.
    for (final (faceCard, _, faceIndex) in faceCards) {
      if (faceIndex == 0) continue;
      final faceRows = <db.CardDiscoveredPrintingsCompanion>[];
      for (final entry in printingData.entries) {
        final meta = entry.value;
        final lp = meta.lastPrinting;
        if (lp == null) continue;
        int? facePrintDataId;
        try {
          facePrintDataId = await _upsertPrintDataForCard(
            faceCard.id,
            lp,
            faceIndex: faceIndex,
            localizedTypeLines: localizedTypeLines,
          );
        } catch (e) {
          yield _CardRunEvent(message: 'Print data upsert for face $faceIndex failed: $e');
        }
        final parts = entry.key.split('|');
        faceRows.add(db.CardDiscoveredPrintingsCompanion.insert(
          cardId: faceCard.id,
          setCode: parts[0],
          lang: parts[1],
          setName: meta.setName,
          releasedAt: meta.releasedAt,
          artists: Value(meta.artists.isEmpty ? null : meta.artists.join(',')),
          printDataId: Value(facePrintDataId),
          collectorNumber: Value(meta.collectorNumber),
          rarity: Value(meta.rarity),
          isUniversesBeyond: Value(meta.universesBeyond),
        ));
      }
      await database.cardDiscoveredSetsDao.replaceSetsForCard(faceCard.id, discoveredSets);
      await database.cardDiscoveredPrintingsDao.replaceForCard(faceCard.id, faceRows);
    }

    // Insert per-face flavor texts now that we know the face card IDs.
    for (final (fSet, fCollector, fLang, faceFlavors, hasLoc) in flavorEntries) {
      for (final (faceCard, _, faceIndex) in faceCards) {
        final flavor =
            faceIndex < faceFlavors.length ? faceFlavors[faceIndex] : null;
        if (flavor == null || flavor.isEmpty) continue;
        await database.flavorTextDao.upsertFlavorOptions([
          db.FlavorTextOptionsCompanion.insert(
            cardId: faceCard.id,
            sourceProviderId: providerId,
            flavor: flavor,
            printingSet: Value(fSet),
            printingCollectorNumber: Value(fCollector),
            lang: Value(fLang),
            hasLocalization: Value(hasLoc),
          ),
        ]);
      }
    }

    // Persist the Scryfall layout and card type on every face card.
    if (scryfallLayout != null && scryfallLayout.isNotEmpty) {
      for (final (fc, _, _) in faceCards) {
        await database.cardsDao.setLayout(fc.id, scryfallLayout);
        if (scryfallCardType != null) {
          await database.cardsDao.setCardType(fc.id, scryfallCardType);
        }
      }
    }

    // --------------------------------------------------
    // 3) MagicVille download for each face card
    // --------------------------------------------------
    // A card whose artwork came from a local folder already has the picture
    // the user wants: its faces get their data and text, not more artworks.
    // Run on its own, the back face of such a card counts too.
    Future<bool> holdsLocalArt(int? cardId) async =>
        cardId != null &&
        (await database.artworksDao.getNonDiscardedArtworksForCard(cardId)).any(
          (a) => a.sourceProviderId == SourceProviderId.localFolder.dbValue,
        );
    final hasLocalArt =
        await holdsLocalArt(card.id) || await holdsLocalArt(card.dfcSiblingId);

    for (final (faceCard, faceName, faceIndex) in faceCards) {
      if (faceCards.length > 1) {
        yield _CardRunEvent(message: 'Downloading artworks for face: $faceName');
      }
      yield* _downloadMagicVilleArtworks(
        downloadArtworks: !hasLocalArt,
        projectId: projectId,
        card: faceCard,
        faceName: faceName,
        providerId: providerId,
        printings: printings,
        seedFromNameOnly: seedFromNameOnly,
        faceIndex: faceIndex,
        fallbacks: fallbacks,
        isToken: isToken,
        skipMagicVille: !queryMagicVille,
      );

      // SMF Corp does not depend on MagicVille, so it runs here rather than
      // inside the artwork pass, which returns early when no MagicVille page
      // is found. It costs two WebView page loads per card, so it is read
      // only when Settings ask for it; a skip is logged so nobody has to
      // guess why no SMF Corp line appears.
      if (!isToken) {
        final readSmfCorp = querySmfCorp ??
            await GlobalSettingsDao(database).shouldReadSmfCorp();
        if (!readSmfCorp) {
          yield _CardRunEvent(
            message: querySmfCorp == false
                ? 'SMF Corp: not queried (unticked for this refresh)'
                : 'SMF Corp: not read (enable it under Settings › Card text)',
          );
        } else if (!smfcorp.isSupported) {
          yield const _CardRunEvent(
            message: 'SMF Corp: no WebView available on this platform',
          );
        } else {
          yield* _readSmfCorp(faceCard, faceName, printings);
        }
      }

      // Auto-select the single artwork if none was chosen yet; mark up to date.
      final fresh = await (database.select(database.cards)
            ..where((t) => t.id.equals(faceCard.id)))
          .getSingleOrNull();
      final arts = await database.artworksDao
          .getNonDiscardedArtworksForCard(faceCard.id);
      var autoPreferred = false;
      if (fresh != null && fresh.preferredArtworkId == null && arts.length == 1) {
        await database.cardsDao.setPreferredArtwork(faceCard.id, arts.first.id);
        autoPreferred = true;
      }

      // Apply a deck-import version hint ("4 Bolt (M11) 149") now that this
      // face's printings are discovered — only if no version was chosen yet.
      final hint = fresh?.importSetHint;
      var hintApplied = false;
      if (fresh != null &&
          hint != null &&
          fresh.selectedSetCode == null &&
          !fresh.selectedSetIsVoid) {
        final applied = await versionSelection.applyImportHint(
          cardId: faceCard.id,
          setHint: hint,
          collectorNumberHint: fresh.importCnHint,
        );
        if (applied) {
          yield _CardRunEvent(
            message:
                'Pre-selected version from import hint: ${hint.toUpperCase()}',
          );
          await database.cardsDao.clearImportHints(faceCard.id);
          hintApplied = true;
        }
      }

      // A picture imported from a local folder is already the preferred
      // artwork; now that the printings are known, select the version that
      // matches it (its artist, and the set named in its file name).
      if (fresh != null && fresh.localArtPending && !hintApplied) {
        final preferredId = fresh.preferredArtworkId;
        final localArt = preferredId == null
            ? null
            : await database.artworksDao.getById(preferredId);
        if (localArt != null && !localArt.isDiscarded) {
          await versionSelection.autoSelectVersionForArtwork(
            cardId: faceCard.id,
            artwork: localArt,
            setHint: fresh.importSetNameHint,
          );
          final setHint = fresh.importSetNameHint;
          yield _CardRunEvent(
            message: setHint == null
                ? 'Selected version for the imported picture'
                    ' (${localArt.artist})'
                : 'Selected version for the imported picture'
                    ' (${localArt.artist}, [$setHint])',
          );
        }
        await database.cardsDao.setLocalArtPending(faceCard.id, pending: false);
        hintApplied = true;
      }

      // The auto-preferred artwork must drive the version the same way a manual
      // "set preferred" does — unless an import hint already picked one.
      if (autoPreferred &&
          !hintApplied &&
          fresh != null &&
          fresh.selectedSetCode == null &&
          !fresh.selectedSetIsVoid) {
        await versionSelection.autoSelectVersionForArtwork(
          cardId: faceCard.id,
          artwork: arts.first,
        );
        yield _CardRunEvent(
          message: 'Auto-selected version for the single artwork found',
        );
      }

      // A face skipped for its local-folder artwork (the back of an imported
      // double-faced card) has nothing more to fetch either.
      if (arts.isNotEmpty || hasLocalArt) {
        await database.cardsDao.setUpToDate(faceCard.id, true);
      }
    }

    // --------------------------------------------------
    // 4) Discover and import related tokens
    // --------------------------------------------------
    if (importTokens) {
      final allParts = named['all_parts'] as List<dynamic>?;
      if (allParts != null) {
        // `all_parts` often lists the same token once per source-card printing,
        // so deduplicate by normalized name — process each token type once.
        final processedTokenNames = <String>{};
        for (final part in allParts) {
          if (part['object'] != 'related_card' ||
              part['component'] != 'token') {
            continue;
          }
          final tokenName = (part['name'] as String?)?.trim();
          final tokenScryfallId = part['id'] as String?;
          if (tokenName == null || tokenScryfallId == null) continue;
          if (!processedTokenNames.add(normalizeCardName(tokenName))) continue;

          final tokenCard = await _insertOrGetTokenCard(
            projectId, tokenName, tokenScryfallId,
          );
          if (tokenCard == null) continue;

          // Skip tokens that already have artworks (re-run dedup).
          final existingArts = await database.artworksDao
              .getNonDiscardedArtworksForCard(tokenCard.id);
          if (existingArts.isNotEmpty) {
            yield _CardRunEvent(
              message: 'Token $tokenName: artworks already downloaded, skipping.',
            );
            continue;
          }

          yield _CardRunEvent(message: 'Token found: $tokenName — fetching…');
          try {
            yield* _runForCard(
              projectId: projectId,
              card: tokenCard,
              providerId: providerId,
              overrideScryfallId: tokenScryfallId,
              seedFromNameOnly: false,
              importTokens: false,
              useScryfallFallback: useScryfallFallback,
              skipBasicLands: skipBasicLands,
            );
          } catch (e) {
            yield _CardRunEvent(message: 'Token $tokenName failed: $e');
          }
        }
      }
    }
  }

  /// For each card name in [names], fetch from Scryfall and insert any tokens
  /// referenced in [all_parts] into [projectId]. The source cards themselves
  /// are NOT inserted. Returns the total number of token rows upserted.
  Future<int> importTokensFromCardNames(
    int projectId,
    List<String> names,
  ) async {
    final seenTokenIds = <String>{};
    int count = 0;

    for (final name in names) {
      final Map<String, dynamic> card;
      try {
        card = await scryfall.namedFuzzy(name);
      } catch (_) {
        continue;
      }
      final allParts = card['all_parts'] as List<dynamic>?;
      if (allParts == null) continue;

      for (final part in allParts) {
        if (part['object'] != 'related_card' ||
            part['component'] != 'token') {
          continue;
        }
        final tokenName = (part['name'] as String?)?.trim();
        final tokenId = part['id'] as String?;
        if (tokenName == null || tokenId == null) continue;
        if (!seenTokenIds.add(tokenId)) continue;

        // Derive layout from type_line ("Emblem …" → emblem, else token).
        final typeLine = (part['type_line'] as String?)?.trim() ?? '';
        final layout = typeLine.startsWith('Emblem') ? 'emblem' : 'token';
        final tokenCardType = _extractCardType(typeLine);

        final result = await _insertOrGetTokenCard(projectId, tokenName, tokenId);
        if (result == null) continue;
        await database.cardsDao.setLayout(result.id, layout);
        if (tokenCardType != null) {
          await database.cardsDao.setCardType(result.id, tokenCardType);
        }
        count++;
      }
    }

    return count;
  }

  Stream<DownloadProgress> runForSingleCard({
    required int projectId,
    required int cardId,
    DownloadRunLog? log,
    bool useScryfallFallback = false,
    bool queryMagicVille = true,
    bool? querySmfCorp,
  }) async* {
    final providerId = SourceProviderId.scryfallMagicville.dbValue;

    final card = await (database.select(
      database.cards,
    )..where((t) => t.id.equals(cardId))).getSingleOrNull();

    if (card == null) {
      yield const DownloadProgress(
        totalCards: 1,
        processedCards: 1,
        artworksDiscovered: 0,
        artworksDownloaded: 0,
        message: 'Card not found.',
      );
      return;
    }

    int discovered = 0;
    int downloaded = 0;

    yield DownloadProgress(
      totalCards: 1,
      processedCards: 0,
      artworksDiscovered: 0,
      artworksDownloaded: 0,
      currentCardName: card.name,
      message: 'Refreshing…',
    );

    await for (final ev in _runForCard(
      projectId: projectId,
      card: card,
      providerId: providerId,
      useScryfallFallback: useScryfallFallback,
      queryMagicVille: queryMagicVille,
      querySmfCorp: querySmfCorp,
    )) {
      discovered += ev.discoveredDelta;
      downloaded += ev.downloadedDelta;

      if (ev.message != null) {
        log?.add('${card.name}: ${ev.message}');
      }

      yield DownloadProgress(
        totalCards: 1,
        processedCards: 0,
        artworksDiscovered: discovered,
        artworksDownloaded: downloaded,
        currentCardName: card.name,
        message: ev.message,
      );
    }

    yield DownloadProgress(
      totalCards: 1,
      processedCards: 1,
      artworksDiscovered: discovered,
      artworksDownloaded: downloaded,
      currentCardName: card.name,
      message: 'Refresh complete.',
    );
  }

  Stream<DownloadProgress> runForSingleCardNameOnly({
    required int projectId,
    required int cardId,
    DownloadRunLog? log,
    bool useScryfallFallback = false,
    bool queryMagicVille = true,
    bool? querySmfCorp,
  }) async* {
    final providerId = SourceProviderId.scryfallMagicville.dbValue;

    final card = await (database.select(
      database.cards,
    )..where((t) => t.id.equals(cardId))).getSingleOrNull();

    if (card == null) {
      yield const DownloadProgress(
        totalCards: 1,
        processedCards: 1,
        artworksDiscovered: 0,
        artworksDownloaded: 0,
        message: 'Card not found.',
      );
      return;
    }

    int discovered = 0;
    int downloaded = 0;

    yield DownloadProgress(
      totalCards: 1,
      processedCards: 0,
      artworksDiscovered: 0,
      artworksDownloaded: 0,
      currentCardName: card.name,
      message: 'Refreshing (name only)…',
    );

    await for (final ev in _runForCard(
      projectId: projectId,
      card: card,
      providerId: providerId,
      seedFromNameOnly: true,
      useScryfallFallback: useScryfallFallback,
      queryMagicVille: queryMagicVille,
      querySmfCorp: querySmfCorp,
    )) {
      discovered += ev.discoveredDelta;
      downloaded += ev.downloadedDelta;

      if (ev.message != null) log?.add('${card.name}: ${ev.message}');

      yield DownloadProgress(
        totalCards: 1,
        processedCards: 0,
        artworksDiscovered: discovered,
        artworksDownloaded: downloaded,
        currentCardName: card.name,
        message: ev.message,
      );
    }

    yield DownloadProgress(
      totalCards: 1,
      processedCards: 1,
      artworksDiscovered: discovered,
      artworksDownloaded: downloaded,
      currentCardName: card.name,
      message: 'Refresh complete.',
    );
  }

  Stream<DownloadProgress> runForProject(
    int projectId, {
    DownloadRunLog? log,
    bool runFromNameOnly = false,
    bool importTokens = false,
    bool useScryfallFallback = false,
    bool skipBasicLands = false,
  }) async* {
    log?.add('Starting project download (all cards)');
    final providerId = SourceProviderId.scryfallMagicville.dbValue;

    final cards = await (database.select(
      database.cards,
    )..where((t) => t.projectId.equals(projectId))).get();

    int processed = 0;
    int discovered = 0;
    int downloaded = 0;

    yield DownloadProgress(
      totalCards: cards.length,
      processedCards: 0,
      artworksDiscovered: 0,
      artworksDownloaded: 0,
      message: 'Starting…',
    );

    for (final card in cards) {
      yield DownloadProgress(
        totalCards: cards.length,
        processedCards: processed,
        artworksDiscovered: discovered,
        artworksDownloaded: downloaded,
        currentCardName: card.name,
        message: 'Starting card…',
      );

      await for (final ev in _runForCard(
        projectId: projectId,
        card: card,
        providerId: providerId,
        seedFromNameOnly: runFromNameOnly,
        importTokens: importTokens,
        useScryfallFallback: useScryfallFallback,
        skipBasicLands: skipBasicLands,
      )) {
        discovered += ev.discoveredDelta;
        downloaded += ev.downloadedDelta;

        if (ev.message != null) {
          log?.add('${card.name}: ${ev.message}');
        }

        yield DownloadProgress(
          totalCards: cards.length,
          processedCards: processed,
          artworksDiscovered: discovered,
          artworksDownloaded: downloaded,
          currentCardName: card.name,
          message: ev.message,
        );
      }

      processed++;
      yield DownloadProgress(
        totalCards: cards.length,
        processedCards: processed,
        artworksDiscovered: discovered,
        artworksDownloaded: downloaded,
        currentCardName: card.name,
        message: 'Card done.',
      );
    }

    yield DownloadProgress(
      totalCards: cards.length,
      processedCards: processed,
      artworksDiscovered: discovered,
      artworksDownloaded: downloaded,
      message: 'All done.',
    );
  }

  Stream<DownloadProgress> runForProjectMissingOnly(
    int projectId, {
    DownloadRunLog? log,
    bool runFromNameOnly = false,
    bool importTokens = false,
    bool useScryfallFallback = false,
    bool skipBasicLands = false,
  }) async* {
    log?.add('Starting project download (missing cards)');
    final providerId = SourceProviderId.scryfallMagicville.dbValue;

    final cards = await database.cardsDao.getCardsMissingArtworks(projectId);

    int processed = 0;
    int discovered = 0;
    int downloaded = 0;

    yield DownloadProgress(
      totalCards: cards.length,
      processedCards: 0,
      artworksDiscovered: 0,
      artworksDownloaded: 0,
      message: 'Starting…',
    );

    for (final card in cards) {
      await for (final ev in _runForCard(
        projectId: projectId,
        card: card,
        providerId: providerId,
        seedFromNameOnly: runFromNameOnly,
        importTokens: importTokens,
        useScryfallFallback: useScryfallFallback,
        skipBasicLands: skipBasicLands,
      )) {
        discovered += ev.discoveredDelta;
        downloaded += ev.downloadedDelta;

        if (ev.message != null) {
          log?.add('${card.name}: ${ev.message}');
        }

        yield DownloadProgress(
          totalCards: cards.length,
          processedCards: processed,
          artworksDiscovered: discovered,
          artworksDownloaded: downloaded,
          currentCardName: card.name,
          message: ev.message,
        );
      }

      processed++;
      yield DownloadProgress(
        totalCards: cards.length,
        processedCards: processed,
        artworksDiscovered: discovered,
        artworksDownloaded: downloaded,
        currentCardName: card.name,
        message: 'Card done.',
      );
    }

    yield DownloadProgress(
      totalCards: cards.length,
      processedCards: processed,
      artworksDiscovered: discovered,
      artworksDownloaded: downloaded,
      message: 'All done.',
    );
  }

  Stream<DownloadProgress> runForProjectPendingOnly(
    int projectId, {
    DownloadRunLog? log,
    bool runFromNameOnly = false,
    bool importTokens = false,
    bool useScryfallFallback = false,
    bool skipBasicLands = false,
  }) async* {
    log?.add('Starting project download (pending cards only)');
    final providerId = SourceProviderId.scryfallMagicville.dbValue;

    final cards = await database.cardsDao.getCardsPending(projectId);

    int processed = 0;
    int discovered = 0;
    int downloaded = 0;

    yield DownloadProgress(
      totalCards: cards.length,
      processedCards: 0,
      artworksDiscovered: 0,
      artworksDownloaded: 0,
      message: 'Starting…',
    );

    for (final card in cards) {
      await for (final ev in _runForCard(
        projectId: projectId,
        card: card,
        providerId: providerId,
        seedFromNameOnly: runFromNameOnly,
        importTokens: importTokens,
        useScryfallFallback: useScryfallFallback,
        skipBasicLands: skipBasicLands,
      )) {
        discovered += ev.discoveredDelta;
        downloaded += ev.downloadedDelta;

        if (ev.message != null) {
          log?.add('${card.name}: ${ev.message}');
        }

        yield DownloadProgress(
          totalCards: cards.length,
          processedCards: processed,
          artworksDiscovered: discovered,
          artworksDownloaded: downloaded,
          currentCardName: card.name,
          message: ev.message,
        );
      }

      processed++;
      yield DownloadProgress(
        totalCards: cards.length,
        processedCards: processed,
        artworksDiscovered: discovered,
        artworksDownloaded: downloaded,
        currentCardName: card.name,
        message: 'Card done.',
      );
    }

    yield DownloadProgress(
      totalCards: cards.length,
      processedCards: processed,
      artworksDiscovered: discovered,
      artworksDownloaded: downloaded,
      message: 'All done.',
    );
  }

  /// Extracts the canonical card type from a Scryfall type line.
  /// "Legendary Artifact Creature — Golem" → "Artifact Creature"
  /// "Basic Land" → "Land"
  String? _extractCardType(String? typeLine) {
    if (typeLine == null || typeLine.isEmpty) return null;
    const mainTypes = {
      'Artifact', 'Battle', 'Conspiracy', 'Creature', 'Dungeon',
      'Enchantment', 'Instant', 'Land', 'Phenomenon', 'Plane',
      'Planeswalker', 'Scheme', 'Sorcery', 'Tribal', 'Vanguard',
    };
    final dashIdx = typeLine.indexOf(' — ');
    final beforeDash =
        (dashIdx >= 0 ? typeLine.substring(0, dashIdx) : typeLine).trim();
    final types =
        beforeDash.split(' ').where((w) => mainTypes.contains(w)).toList();
    return types.isEmpty ? null : types.join(' ');
  }
}

/// Scryfall marks every Universes Beyond printing (Final Fantasy, Lord of the
/// Rings, Doctor Who, the Secret Lair crossovers…) with this promo type.
bool _isUniversesBeyond(Map<String, dynamic> printing) {
  final promoTypes = printing['promo_types'] as List<dynamic>?;
  return promoTypes?.any((t) => t == 'universesbeyond') ?? false;
}

/// Printed (localized) type lines keyed by language and English type line,
/// gathered from every printing of one card. A printing whose own
/// `printed_type_line` is missing can take the line of a sibling printing
/// with the same English type line, which guarantees the borrowed text
/// describes the same types.
class _LocalizedTypeLines {
  final Map<String, Map<String, String>> _byLang = {};

  _LocalizedTypeLines.collect(Iterable<Map<String, dynamic>> printings) {
    for (final p in printings) {
      final lang = (p['lang'] as String?)?.trim();
      if (lang == null || lang.isEmpty || lang == 'en') continue;
      final faces = p['card_faces'] as List<dynamic>?;
      final sources = (faces != null && faces.isNotEmpty)
          ? [p, ...faces.cast<Map<String, dynamic>>()]
          : [p];
      for (final src in sources) {
        final english = (src['type_line'] as String?)?.trim();
        final printed = (src['printed_type_line'] as String?)?.trim();
        if (english == null || english.isEmpty) continue;
        if (printed == null || printed.isEmpty || printed == english) continue;
        _byLang.putIfAbsent(lang, () => {}).putIfAbsent(english, () => printed);
      }
    }
  }

  String? lookup(String lang, String englishTypeLine) =>
      _byLang[lang]?[englishTypeLine];
}
