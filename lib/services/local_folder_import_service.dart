import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../core/normalize.dart';
import '../data/db/app_database.dart' as db;
import '../data/models/provider_id.dart';
import '../data/repositories/artwork_repository.dart';
import 'image_store.dart';
import 'version_selection_service.dart';

/// One picture found in a local folder, with what its file name says.
class LocalArtFile {
  final String path;
  final String cardName;
  final String artist;

  /// Set name (or set code) from the optional "[...]" part, null when absent.
  final String? setHint;

  const LocalArtFile({
    required this.path,
    required this.cardName,
    required this.artist,
    this.setHint,
  });
}

/// A picture paired with the card it is imported into.
class LocalArtAssignment {
  final LocalArtFile file;
  final int cardId;

  const LocalArtAssignment({required this.file, required this.cardId});
}

/// Outcome of a folder import, for the summary shown to the user.
class LocalFolderImportResult {
  /// Cards created by the import (cards already in the project not counted).
  final int cardsAdded;
  final int picturesImported;

  /// Cards whose data was already fetched: picture and version selected now.
  final int selectedNow;

  /// Cards flagged so the next Fetch Data selects their version.
  final int flagged;

  /// File name → reason, for pictures that could not be imported.
  final Map<String, String> skipped;

  const LocalFolderImportResult({
    required this.cardsAdded,
    required this.picturesImported,
    required this.selectedNow,
    required this.flagged,
    required this.skipped,
  });
}

/// Imports a folder of pictures named "Card name (Artist) [Set name].ext"
/// into a project.
///
/// Every picture becomes the preferred (custom) artwork of its own card, so a
/// card present twice in the folder gives two cards (see [assignCards]). When the card's data is
/// already fetched, its version is selected right away (artist + set hint);
/// otherwise the card is flagged ([db.Card.localArtPending]) and the next
/// Fetch Data selects the version matching the imported picture.
class LocalFolderImportService {
  final db.AppDatabase database;
  final ImageStore imageStore;
  final ArtworkRepository artworkRepo;
  final VersionSelectionService versionSelection;

  LocalFolderImportService({
    required this.database,
    required this.imageStore,
    required this.artworkRepo,
    required this.versionSelection,
  });

  static const imageExtensions = {'.jpg', '.jpeg', '.png', '.webp'};
  static const unknownArtist = 'Unknown Artist';

  // "Name (Artist) [Set]" plus what this app's own export may append: a
  // "{collector number}" and a "_2" de-duplication suffix. The name is
  // greedy so a card name holding parentheses keeps them; the artist is the
  // last parenthesised group.
  static final _namePattern = RegExp(
    r'^(.*\S)\s*\(([^()]*)\)\s*(?:\[([^\[\]]*)\])?\s*(?:\{[^{}]*\})?\s*(?:_\d+)?$',
  );

  /// Reads a picture's file name. A name without "(Artist)" is still taken
  /// as a card name, with an unknown artist. Returns null for anything that
  /// is not a supported picture or leaves no card name.
  static LocalArtFile? parseFileName(String path) {
    final ext = p.extension(path).toLowerCase();
    if (!imageExtensions.contains(ext)) return null;
    final stem = p.basenameWithoutExtension(path).trim();

    final m = _namePattern.firstMatch(stem);
    if (m != null) {
      final name = m.group(1)!.trim();
      final artist = m.group(2)!.trim();
      final set = m.group(3)?.trim();
      if (name.isEmpty) return null;
      return LocalArtFile(
        path: path,
        cardName: name,
        artist: artist.isEmpty ? unknownArtist : artist,
        setHint: (set == null || set.isEmpty) ? null : set,
      );
    }

    // No "(Artist)": the name, minus a trailing "[Set]" if any.
    final bracket = RegExp(r'^(.*\S)\s*\[([^\[\]]*)\]$').firstMatch(stem);
    final name = (bracket?.group(1) ?? stem).trim();
    if (name.isEmpty) return null;
    final set = bracket?.group(2)?.trim();
    return LocalArtFile(
      path: path,
      cardName: name,
      artist: unknownArtist,
      setHint: (set == null || set.isEmpty) ? null : set,
    );
  }

  /// Lists the pictures under [dirPath] (subfolders included), sorted by path
  /// so the import is deterministic.
  static Future<List<LocalArtFile>> scanFolder(String dirPath) async {
    final files = <LocalArtFile>[];
    await for (final entity
        in Directory(dirPath).list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final parsed = parseFileName(entity.path);
      if (parsed != null) files.add(parsed);
    }
    files.sort(
      (a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()),
    );
    return files;
  }

  /// Card names found in [files], deduplicated, in file order.
  static List<String> cardNames(List<LocalArtFile> files) {
    final seen = <String>{};
    return [
      for (final f in files)
        if (seen.add(normalizeCardName(f.cardName))) f.cardName,
    ];
  }

  /// Gives every picture of [files] its own card of [projectId] and returns
  /// the pairing, creating the cards that are missing.
  ///
  /// One picture is one card: a folder holding the same card twice (two
  /// arts of "Jeska's Will") yields two cards. Cards already in the project
  /// are reused, first the one already holding a picture imported from that
  /// very file (so re-importing a folder changes nothing), then the others
  /// in creation order; pictures left over get a new card each.
  Future<({List<LocalArtAssignment> assignments, int cardsAdded})>
      assignCards(int projectId, List<LocalArtFile> files) async {
    final byName = <String, List<LocalArtFile>>{};
    for (final f in files) {
      byName.putIfAbsent(normalizeCardName(f.cardName), () => []).add(f);
    }

    final assigned = <String, int>{}; // file path → card id
    var added = 0;
    for (final MapEntry(key: normalized, value: group) in byName.entries) {
      final rows = await (database.select(database.cards)
            ..where(
              (t) =>
                  t.projectId.equals(projectId) &
                  t.normalizedName.equals(normalized),
            )
            ..orderBy([(t) => OrderingTerm(expression: t.id)]))
          .get();
      final free = rows.map((c) => c.id).toList();
      final pending = <LocalArtFile>[];

      // 1. A card already holding a picture from this exact file.
      for (final f in group) {
        final art = free.isEmpty
            ? null
            : await (database.select(database.artworks)
                  ..where(
                    (t) =>
                        t.cardId.isIn(free) &
                        t.sourceProviderId
                            .equals(SourceProviderId.localFolder.dbValue) &
                        t.sourceUrl.equals(f.path),
                  )
                  ..limit(1))
                .getSingleOrNull();
        if (art != null) {
          assigned[f.path] = art.cardId;
          free.remove(art.cardId);
        } else {
          pending.add(f);
        }
      }

      // 2. The other cards of that name, oldest first; 3. new cards.
      for (final f in pending) {
        if (free.isNotEmpty) {
          assigned[f.path] = free.removeAt(0);
        } else {
          assigned[f.path] = await database.into(database.cards).insert(
                db.CardsCompanion.insert(
                  projectId: projectId,
                  name: f.cardName,
                  normalizedName: normalized,
                ),
              );
          added++;
        }
      }
    }

    return (
      assignments: [
        for (final f in files)
          LocalArtAssignment(file: f, cardId: assigned[f.path]!),
      ],
      cardsAdded: added,
    );
  }

  /// Imports the pictures of [assignments] (see [assignCards]) into
  /// [projectId]: see the class doc. [onProgress] gets (done, total).
  Future<LocalFolderImportResult> importPictures(
    int projectId,
    List<LocalArtAssignment> assignments, {
    int cardsAdded = 0,
    void Function(int done, int total)? onProgress,
  }) async {
    final skipped = <String, String>{};
    var imported = 0;
    var selectedNow = 0;
    var flagged = 0;

    var done = 0;
    for (final LocalArtAssignment(:file, :cardId) in assignments) {
      onProgress?.call(done++, assignments.length);
      final card = await database.cardsDao.getById(cardId);
      if (card == null) {
        skipped[p.basename(file.path)] = 'card not found in the project';
        continue;
      }

      final db.Artwork art;
      try {
        art = await _importOne(projectId, card, file);
        imported++;
      } catch (e) {
        skipped[p.basename(file.path)] = '$e';
        continue;
      }

      await database.cardsDao.setPreferredArtwork(card.id, art.id);

      final printings =
          await database.printDataDao.getDiscoveredPrintingsForCard(card.id);
      if (printings.isNotEmpty) {
        // Data already fetched: select the version now, as a manual pick of
        // this artwork would.
        await versionSelection.autoSelectVersionForArtwork(
          cardId: card.id,
          artwork: art,
          setHint: file.setHint,
        );
        await database.cardsDao.setLocalArtPending(card.id, pending: false);
        selectedNow++;
      } else {
        await database.cardsDao.setLocalArtPending(
          card.id,
          pending: true,
          setHint: file.setHint,
        );
        flagged++;
      }
    }
    onProgress?.call(assignments.length, assignments.length);

    return LocalFolderImportResult(
      cardsAdded: cardsAdded,
      picturesImported: imported,
      selectedNow: selectedNow,
      flagged: flagged,
      skipped: skipped,
    );
  }

  /// Copies one picture into the project as a custom artwork of [card]. A
  /// picture imported earlier from the same file is reused, so importing the
  /// same folder twice does not duplicate artworks.
  Future<db.Artwork> _importOne(
    int projectId,
    db.Card card,
    LocalArtFile f,
  ) async {
    final existing = await (database.select(database.artworks)
          ..where(
            (t) =>
                t.cardId.equals(card.id) &
                t.sourceProviderId.equals(SourceProviderId.localFolder.dbValue) &
                t.sourceUrl.equals(f.path) &
                t.isDiscarded.equals(false),
          )
          ..limit(1))
        .getSingleOrNull();
    if (existing != null && await File(existing.localPath).exists()) {
      return existing;
    }

    final bytes = await File(f.path).readAsBytes();
    final occurrence =
        await artworkRepo.countArtistOccurrencesForCard(card.id, f.artist);
    final stored = await imageStore.saveArtwork(
      projectId: projectId,
      cardName: card.name,
      artistName: f.artist,
      bytes: bytes,
      contentType: 'application/octet-stream',
      occurrenceIndexForSameArtist: occurrence,
    );
    final id = await database.artworksDao.insertArtwork(
      db.ArtworksCompanion.insert(
        cardId: card.id,
        sourceProviderId: SourceProviderId.localFolder.dbValue,
        artist: f.artist,
        width: stored.width,
        height: stored.height,
        // The original file, so a re-import of the same folder is recognised.
        sourceUrl: f.path,
        localPath: stored.originalFile.path,
        downloadedAt: DateTime.now(),
      ),
    );
    return (await database.artworksDao.getById(id))!;
  }
}

