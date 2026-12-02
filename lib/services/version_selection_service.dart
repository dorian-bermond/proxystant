import 'package:collection/collection.dart';

import '../data/db/app_database.dart';
import '../data/db/daos.dart';

/// Resolves which printing a card should use once an artwork has been picked.
///
/// Shared by the artworks grid and the fullscreen preview so that setting a
/// preferred artwork always triggers the same version selection.
class VersionSelectionService {
  final AppDatabase db;
  final GlobalSettingsDao settingsDao;

  VersionSelectionService({required this.db, required this.settingsDao});

  /// Picks the printing that best matches [artwork] and stores it as the
  /// selected version of [cardId].
  ///
  /// Preference order: a printing crediting the artwork's artist in the default
  /// language, then any printing in the default language, then the first known
  /// printing (see [pickPrinting]). The artwork's artist is always written,
  /// even when the card has no discovered printings.
  ///
  /// [setHint] (a set name or code, e.g. from a local folder import) is tried
  /// before anything else: see [pickPrinting].
  Future<void> autoSelectVersionForArtwork({
    required int cardId,
    required Artwork artwork,
    String? setHint,
  }) async {
    final defaultLang = await settingsDao.getDefaultLanguage();
    final preferNewest = await settingsDao.getDefaultVersionNewest();
    final avoidUniversesBeyond = await settingsDao.getAvoidUniversesBeyond();
    final allowedUniversesBeyondSets = avoidUniversesBeyond
        ? (await settingsDao.getAllowedUniversesBeyondSets()).toSet()
        : const <String>{};
    final setOrder = await _setOrderForCard(cardId);

    final printings = await db.printDataDao.getDiscoveredPrintingsForCard(
      cardId,
    );

    if (printings.isNotEmpty) {
      final target = pickPrinting(
        printings,
        defaultLang: defaultLang,
        artist: artwork.artist,
        preferNewest: preferNewest,
        avoidUniversesBeyond: avoidUniversesBeyond,
        allowedUniversesBeyondSets: allowedUniversesBeyondSets,
        setOrder: setOrder,
        setHint: setHint,
      );

      final setCode = target['set_code'] as String;
      final lang = target['lang'] as String;
      final collectorNumber = target['collector_number'] as String?;

      await db.cardsDao.setSelectedSet(
        cardId: cardId,
        setCode: setCode,
        lang: lang,
        isVoid: true,
        collectorNumber: collectorNumber,
      );
      await db.printDataDao.populateUsedFromPrinting(
        cardId: cardId,
        setCode: setCode,
        lang: lang,
      );
    }

    // Always write the artist from the selected artwork (populateUsedFromPrinting
    // intentionally omits it; only artwork selection should set this field).
    await db.printDataDao.setArtistForCard(cardId, artwork.artist);
  }

  /// Chooses among [printings] (rows of `card_discovered_printings`, oldest
  /// first) the one whose print data the card should use.
  ///
  /// Preference: a printing crediting [artist] in [defaultLang], then any
  /// printing in [defaultLang], then the first one; [preferNewest] flips the
  /// release order first. With [avoidUniversesBeyond], that whole ladder runs
  /// over the non-Universes-Beyond printings first and only falls back to the
  /// crossover ones when the card has nothing else, so a Sol Ring whose art
  /// came from a Final Fantasy deck still takes its text from a regular set.
  /// Sets in [allowedUniversesBeyondSets] (lower-case codes) are exempt and
  /// rank like regular printings.
  ///
  /// [setOrder] (the project's preferred sets, most preferred first) comes
  /// before all of that: the first listed set the card was printed in wins,
  /// with the same language/artist ladder applied inside that set. A set the
  /// user listed is wanted as such, so Universes Beyond avoidance does not
  /// apply to it.
  ///
  /// [setHint], when given, comes first of all: printings whose set code or
  /// set name matches it (see [matchesSetHint]) are tried with the same
  /// ladder. A hint matching nothing is ignored.
  static Map<String, Object?> pickPrinting(
    List<Map<String, Object?>> printings, {
    required String defaultLang,
    required String artist,
    required bool preferNewest,
    required bool avoidUniversesBeyond,
    Set<String> allowedUniversesBeyondSets = const {},
    List<String> setOrder = const [],
    String? setHint,
  }) {
    final ordered = preferNewest ? printings.reversed.toList() : printings;
    final artistNorm = artist.toLowerCase().trim();

    Map<String, Object?>? ladder(List<Map<String, Object?>> pool) {
      if (pool.isEmpty) return null;
      // 1. Printing whose artist set includes the artwork artist, in default lang
      final byArtist = pool.firstWhereOrNull((p) {
        if ((p['lang'] as String?) != defaultLang) return false;
        final raw = (p['artists'] as String?) ?? '';
        return raw.split(',').any((a) => a.toLowerCase().trim() == artistNorm);
      });
      // 2. Any printing in default language; 3. any printing.
      return byArtist ??
          pool.firstWhereOrNull((p) => (p['lang'] as String?) == defaultLang) ??
          pool.first;
    }

    if (setHint != null && setHint.trim().isNotEmpty) {
      final pick = ladder(
        ordered.where((p) => matchesSetHint(p, setHint)).toList(),
      );
      if (pick != null) return pick;
    }

    for (final set in setOrder) {
      final code = set.toLowerCase();
      final inSet = ordered
          .where((p) => (p['set_code'] as String?)?.toLowerCase() == code)
          .toList();
      final pick = ladder(inSet);
      if (pick != null) return pick;
    }

    if (avoidUniversesBeyond) {
      bool allowed(Map<String, Object?> p) {
        if (!isUniversesBeyond(p)) return true;
        final set = (p['set_code'] as String?)?.toLowerCase();
        return set != null && allowedUniversesBeyondSets.contains(set);
      }

      final regular = ordered.where(allowed).toList();
      final pick = ladder(regular);
      if (pick != null) return pick;
    }
    return ladder(ordered)!;
  }

  Future<List<String>> _setOrderForCard(int cardId) async {
    final card = await db.cardsDao.getById(cardId);
    if (card == null) return const [];
    return db.projectsDao.getSetOrder(card.projectId);
  }

  /// Selects, for [cardId], a printing from the first set in [setOrder] the
  /// card was printed in, preferring the default language, and returns that
  /// set code. Returns null and changes nothing when the card appears in none
  /// of the listed sets. The artist of the preferred artwork, when there is
  /// one, is carried over so the used print data stays consistent.
  Future<String?> selectBySetOrder({
    required int cardId,
    required List<String> setOrder,
  }) async {
    if (setOrder.isEmpty) return null;
    final defaultLang = await settingsDao.getDefaultLanguage();
    final printings = await db.printDataDao.getDiscoveredPrintingsForCard(
      cardId,
    );
    if (printings.isEmpty) return null;

    for (final set in setOrder) {
      final code = set.toLowerCase();
      final inSet = printings
          .where((p) => (p['set_code'] as String?)?.toLowerCase() == code)
          .toList();
      if (inSet.isEmpty) continue;

      final target =
          inSet.firstWhereOrNull((p) => (p['lang'] as String?) == defaultLang)
              ?? inSet.first;
      final setCode = target['set_code'] as String;
      final lang = target['lang'] as String;
      await db.cardsDao.setSelectedSet(
        cardId: cardId,
        setCode: setCode,
        lang: lang,
        isVoid: true,
        collectorNumber: target['collector_number'] as String?,
      );
      await db.printDataDao.populateUsedFromPrinting(
        cardId: cardId,
        setCode: setCode,
        lang: lang,
      );

      final card = await db.cardsDao.getById(cardId);
      final artworkId = card?.preferredArtworkId;
      if (artworkId != null) {
        final artwork = await db.artworksDao.getById(artworkId);
        if (artwork != null) {
          await db.printDataDao.setArtistForCard(cardId, artwork.artist);
        }
      }
      return setCode;
    }
    return null;
  }

  /// Whether [printing] belongs to the set designated by [hint], which may be
  /// a set code ("M11") or a set name ("Magic 2011"). Names are compared on
  /// letters and digits only, since file names cannot hold characters such
  /// as ':' ("Commander Legends: Battle for Baldur's Gate").
  static bool matchesSetHint(Map<String, Object?> printing, String hint) {
    final h = hint.trim().toLowerCase();
    if (h.isEmpty) return false;
    final code = (printing['set_code'] as String?)?.toLowerCase();
    if (code == h) return true;
    final name = printing['set_name'] as String?;
    if (name == null) return false;
    final hk = _setNameKey(h);
    return hk.isNotEmpty && _setNameKey(name) == hk;
  }

  static String _setNameKey(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

  /// SQLite stores the flag as 0/1; rows discovered before the column existed
  /// are null and count as regular.
  static bool isUniversesBeyond(Map<String, Object?> printing) {
    final v = printing['is_universes_beyond'];
    return v == 1 || v == true;
  }

  /// Applies a deck-import set hint (e.g. from an Arena line
  /// "4 Lightning Bolt (M11) 149"): selects the discovered printing matching
  /// [setHint], preferring the default language.
  ///
  /// Returns true if a matching printing was found and selected; false means
  /// the hint set is not among the discovered printings and the caller should
  /// silently fall back to normal behavior.
  ///
  /// The artist is not written here — only artwork selection owns it.
  Future<bool> applyImportHint({
    required int cardId,
    required String setHint,
    String? collectorNumberHint,
  }) async {
    final defaultLang = await settingsDao.getDefaultLanguage();
    final printings = await db.printDataDao.getDiscoveredPrintingsForCard(
      cardId,
    );

    final matches = printings
        .where((p) => (p['set_code'] as String?) == setHint)
        .toList();
    if (matches.isEmpty) return false;

    final target =
        matches.firstWhereOrNull((p) => (p['lang'] as String?) == defaultLang)
            ?? matches.first;
    final lang = target['lang'] as String;

    await db.cardsDao.setSelectedSet(
      cardId: cardId,
      setCode: setHint,
      lang: lang,
      isVoid: true,
      collectorNumber:
          collectorNumberHint ?? target['collector_number'] as String?,
    );
    await db.printDataDao.populateUsedFromPrinting(
      cardId: cardId,
      setCode: setHint,
      lang: lang,
    );
    return true;
  }
}
