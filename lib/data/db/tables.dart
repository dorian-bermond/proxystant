import 'package:drift/drift.dart';

class Projects extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
  DateTimeColumn get createdAt => dateTime()();
  TextColumn get frame => text().nullable()();
  // JSON array of set codes, most preferred first. Version selection tries
  // these sets in order before its usual ladder. null/empty = no preference.
  TextColumn get setOrder => text().nullable()();
}

class ProjectSources extends Table {
  IntColumn get projectId => integer()();
  TextColumn get sourceProviderId => text()();

  @override
  Set<Column> get primaryKey => {projectId, sourceProviderId};
}

class Cards extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get projectId => integer()();

  TextColumn get name => text()();
  TextColumn get normalizedName => text()();

  IntColumn get preferredArtworkId => integer().nullable()();
  IntColumn get selectedFlavorTextId => integer().nullable()();
  TextColumn get customFlavorText => text().nullable()();
  BoolColumn get noFlavorText => boolean().withDefault(const Constant(false))();
  TextColumn get selectedSetCode => text().nullable().named('selected_extension_set')();
  TextColumn get selectedSetLang => text().nullable().named('selected_extension_lang')();
  BoolColumn get selectedSetIsVoid =>
      boolean().withDefault(const Constant(false)).named('selected_extension_is_void')();
  TextColumn get layout => text().nullable()();
  TextColumn get cardType => text().nullable()();
  TextColumn get frame => text().nullable()();
  TextColumn get scryfallId => text().nullable()();
  BoolColumn get isUpToDate => boolean().nullable()();
  // Collector number of the selected printing (set by Fetch Data / version selection).
  TextColumn get selectedCollectorNumber => text().nullable()();
  // For DFC cards: points to the card row representing the other face.
  IntColumn get dfcSiblingId => integer().nullable()();
  // 0-based face index for split/DFC cards. NULL = single-faced or pre-v20 row
  // (treated as front); backfilled by Fetch Data.
  IntColumn get faceIndex => integer().nullable()();
  // Set-code / collector-number hint captured at deck import ("4 Bolt (M11) 149").
  // Applied once printings are discovered, only if no version is selected yet;
  // cleared after a successful apply.
  TextColumn get importSetHint => text().nullable()();
  TextColumn get importCnHint => text().nullable()();
  // Set hint from a local folder import ("Name (Artist) [Set].jpg"): a set
  // name or a set code, matched against the discovered printings.
  TextColumn get importSetNameHint => text().nullable()();
  // Set by a local folder import on cards whose data was not fetched yet: the
  // imported picture is already the preferred artwork, and the next Fetch
  // Data selects the version matching it (artist + set hint), then clears it.
  BoolColumn get localArtPending =>
      boolean().withDefault(const Constant(false))();
}

class CardDiscoveredSets extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get cardId => integer()();
  TextColumn get setCode => text()();

  @override
  List<String> get customConstraints => ['UNIQUE(card_id, set_code)'];
}

class CardDiscoveredPrintings extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get cardId => integer()();
  TextColumn get setCode => text()();
  TextColumn get lang => text()();
  TextColumn get setName => text()();
  TextColumn get releasedAt => text()();
  // Comma-separated artist names found in this set/lang (may be >1 for alternate art).
  TextColumn get artists => text().nullable()();
  // FK to card_print_data.id for the functional reading of this printing.
  IntColumn get printDataId => integer().nullable()();
  // Representative collector number and rarity for this set/lang combination.
  TextColumn get collectorNumber => text().nullable()();
  TextColumn get rarity => text().nullable()();
  // Scryfall tags Universes Beyond printings with the "universesbeyond" promo
  // type. null = discovered before the column existed (unknown).
  BoolColumn get isUniversesBeyond => boolean().nullable()();

  @override
  List<String> get customConstraints => ['UNIQUE(card_id, set_code, lang)'];
}

class Artworks extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get cardId => integer()();

  TextColumn get sourceProviderId => text()();
  TextColumn get remoteId => text().nullable()();

  TextColumn get printingSet => text().nullable()();
  TextColumn get printingCollectorNumber => text().nullable()();
  TextColumn get magicVilleRef => text().nullable()();

  TextColumn get artist => text()();
  IntColumn get width => integer()();
  IntColumn get height => integer()();

  TextColumn get sourceUrl => text()();
  TextColumn get localPath => text()();

  DateTimeColumn get downloadedAt => dateTime()();

  BoolColumn get isDiscarded => boolean().withDefault(const Constant(false))();

  @override
  List<String> get customConstraints => [
    'UNIQUE(card_id, source_provider_id, remote_id)',
  ];
}

/// Deduplicated functional readings of a card (one row per unique content per card).
/// Uniqueness key: (card_id, content_hash) where content_hash = SHA-256 of
/// all functional fields. artist / set / collector_number / rarity are excluded
/// from the hash — two printings that read identically share one row here.
@DataClassName('PrintData')
class CardPrintData extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get cardId => integer()();
  TextColumn get contentHash => text()();
  TextColumn get lang => text()();
  TextColumn get name => text()();
  TextColumn get flavorName => text().nullable()();
  TextColumn get manaCost => text().nullable()();
  TextColumn get typeLine => text().nullable()();
  TextColumn get oracleText => text().nullable()();
  TextColumn get flavorText => text().nullable()();
  TextColumn get power => text().nullable()();
  TextColumn get toughness => text().nullable()();
  TextColumn get loyalty => text().nullable()();
  TextColumn get colors => text().nullable()();        // JSON array e.g. '["W","U"]'
  TextColumn get colorIdentity => text().nullable()(); // JSON array
  // Default colour identity of a land, worked out as Proxyshop colours its
  // frame (see land_color_identity.dart); null for anything but a land. A
  // JSON array, used in place of colorIdentity when a version is selected.
  // Left out of the content hash: it follows from the English text, and
  // keeping it out keeps the hashes of rows fetched before it existed.
  TextColumn get landColorIdentity => text().nullable()();
  TextColumn get keywords => text().nullable()();      // JSON array
  TextColumn get layout => text().nullable()();
  // null = Scryfall (the default); 'magicville' = read off a MagicVille card
  // page, offered as an alternative reading for French and English.
  TextColumn get source => text().nullable()();

  @override
  List<String> get customConstraints => ['UNIQUE(card_id, content_hash)'];
}

/// Mutable per-card working copy of the selected print data.
/// One row per card — auto-filled when a version is chosen and editable by the user.
@DataClassName('UsedPrintData')
class CardUsedPrintData extends Table {
  IntColumn get cardId => integer()();
  TextColumn get lang => text().nullable()();
  TextColumn get name => text().nullable()();
  TextColumn get flavorName => text().nullable()();
  TextColumn get manaCost => text().nullable()();
  TextColumn get typeLine => text().nullable()();
  TextColumn get oracleText => text().nullable()();
  TextColumn get flavorText => text().nullable()();
  TextColumn get power => text().nullable()();
  TextColumn get toughness => text().nullable()();
  TextColumn get loyalty => text().nullable()();
  TextColumn get colors => text().nullable()();
  TextColumn get colorIdentity => text().nullable()();
  TextColumn get keywords => text().nullable()();
  TextColumn get layout => text().nullable()();
  TextColumn get setCode => text().nullable()();
  TextColumn get setName => text().nullable()();
  TextColumn get collectorNumber => text().nullable()();
  TextColumn get rarity => text().nullable()();
  TextColumn get artist => text().nullable()();

  @override
  Set<Column> get primaryKey => {cardId};
}

class FlavorTextOptions extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get cardId => integer()();
  TextColumn get sourceProviderId => text()();

  // IMPORTANT: avoid getter name "text"
  TextColumn get flavor => text()();

  TextColumn get printingSet => text().nullable()();
  TextColumn get printingCollectorNumber => text().nullable()();
  TextColumn get lang => text().nullable()();
  // null = old data; false = Scryfall has no localized text for this specific print.
  BoolColumn get hasLocalization => boolean().nullable()();

  @override
  List<String> get customConstraints => [
    'UNIQUE(card_id, printing_set, lang, flavor)',
  ];
}
