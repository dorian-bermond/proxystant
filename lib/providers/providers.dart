import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/grid_layout.dart';
import '../core/storage_paths.dart';
import '../data/db/app_database.dart';
import '../data/repositories/project_repository.dart';
import '../data/repositories/card_repository.dart';
import '../data/repositories/artwork_repository.dart';

import '../services/http_client.dart';
import '../services/scryfall_client.dart';
import '../services/cloudflare_session.dart';
import '../services/magicville_parser.dart';
import '../services/magicville_client.dart';
import '../services/smfcorp_client.dart';
import '../services/smfcorp_parser.dart';
import '../services/image_store.dart';
import '../services/download_pipeline.dart';
import '../services/project_duplication_service.dart';

import '../core/thumb_path.dart';

import '../services/bulk_card_actions_service.dart';
import '../services/discard_service.dart';
import '../services/export_readiness_service.dart';
import '../services/export_service.dart';
import '../services/version_selection_service.dart';
import '../services/update_service.dart';
import '../services/set_icon_service.dart';
import '../services/deck_import_service.dart';
import '../services/local_folder_import_service.dart';
import '../data/db/daos.dart';

class ThemeModeNotifier extends AsyncNotifier<ThemeMode> {
  static const _fileName = 'theme_mode.txt';

  @override
  Future<ThemeMode> build() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final file = File(p.join(dir.path, _fileName));
      if (await file.exists()) {
        return _parse(await file.readAsString());
      }
    } catch (_) {}
    return ThemeMode.system;
  }

  Future<void> setMode(ThemeMode mode) async {
    state = AsyncData(mode);
    try {
      final dir = await getApplicationSupportDirectory();
      await File(p.join(dir.path, _fileName)).writeAsString(_serialize(mode));
    } catch (_) {}
  }

  static ThemeMode _parse(String s) => switch (s.trim()) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };

  static String _serialize(ThemeMode m) => switch (m) {
    ThemeMode.light => 'light',
    ThemeMode.dark => 'dark',
    ThemeMode.system => 'system',
  };
}

final themeModeProvider = AsyncNotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);

/// Forced tiles-per-row for the card grids. Held in a notifier rather than read
/// per screen so changing it in Settings re-lays the grids immediately.
class GridColumnsNotifier extends AsyncNotifier<GridColumnsSettings> {
  GlobalSettingsDao get _dao => ref.read(globalSettingsDaoProvider);

  @override
  Future<GridColumnsSettings> build() async {
    final results = await Future.wait([
      _dao.getGridColumns(),
      _dao.getGridColumnsLandscapeOverride(),
      _dao.getGridColumnsLandscape(),
    ]);
    return GridColumnsSettings(
      columns: results[0] as int?,
      landscapeOverride: results[1] as bool,
      landscapeColumns: results[2] as int?,
    );
  }

  GridColumnsSettings get _current => switch (state) {
    AsyncData(:final value) => value,
    _ => GridColumnsSettings.auto,
  };

  Future<void> setColumns(int? columns) async {
    state = AsyncData(
      _current.copyWith(columns: columns, clearColumns: columns == null),
    );
    await _dao.setGridColumns(columns);
  }

  Future<void> setLandscapeOverride(bool enabled) async {
    state = AsyncData(_current.copyWith(landscapeOverride: enabled));
    await _dao.setGridColumnsLandscapeOverride(enabled);
  }

  Future<void> setLandscapeColumns(int? columns) async {
    state = AsyncData(
      _current.copyWith(
        landscapeColumns: columns,
        clearLandscapeColumns: columns == null,
      ),
    );
    await _dao.setGridColumnsLandscape(columns);
  }
}

final gridColumnsProvider =
    AsyncNotifierProvider<GridColumnsNotifier, GridColumnsSettings>(
      GridColumnsNotifier.new,
    );

/// The forced column count to use right now, or null for width-driven sizing.
/// Grids read this instead of the raw settings so orientation is handled once.
int? forcedGridColumns(WidgetRef ref, BuildContext context) {
  final settings = switch (ref.watch(gridColumnsProvider)) {
    AsyncData(:final value) => value,
    _ => GridColumnsSettings.auto,
  };
  return settings.columnsFor(MediaQuery.orientationOf(context));
}

final exportServiceProvider = Provider<ExportService>((ref) {
  return ExportService(
    ref.read(dbProvider),
    settingsDao: ref.read(globalSettingsDaoProvider),
  );
});

final exportReadinessServiceProvider = Provider<ExportReadinessService>((ref) {
  return ExportReadinessService(ref.read(dbProvider));
});

final dbProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

final storagePathsProvider = Provider<StoragePaths>((ref) => StoragePaths());

final projectRepoProvider = Provider<ProjectRepository>(
  (ref) => ProjectRepository(ref.read(dbProvider)),
);
final cardRepoProvider = Provider<CardRepository>(
  (ref) => CardRepository(ref.read(dbProvider)),
);
final artworkRepoProvider = Provider<ArtworkRepository>(
  (ref) => ArtworkRepository(ref.read(dbProvider)),
);

final httpClientProvider = Provider<AppHttpClient>((ref) {
  final c = AppHttpClient();
  ref.onDispose(c.close);
  return c;
});

final scryfallClientProvider = Provider<ScryfallClient>(
  (ref) => ScryfallClient(ref.read(httpClientProvider)),
);
final magicVilleParserProvider = Provider<MagicVilleParser>(
  (ref) => MagicVilleParser(),
);
/// One shared challenge-clearing session: the cf_clearance cookie it wins is
/// reused by every MagicVille request, so the hidden WebView runs at most once
/// per app session rather than once per card.
final cloudflareSessionProvider = Provider<CloudflareSession>((ref) {
  final session = CloudflareSession();
  ref.onDispose(session.dispose);
  return session;
});

/// SMF Corp needs its own hidden WebView: same-origin fetches only work from
/// a page of the same host.
final smfCorpSessionProvider = Provider<CloudflareSession>((ref) {
  final session = CloudflareSession(origin: SmfCorpClient.base);
  ref.onDispose(session.dispose);
  return session;
});

final smfCorpClientProvider = Provider<SmfCorpClient>((ref) {
  return SmfCorpClient(
    SmfCorpParser(),
    session: ref.read(smfCorpSessionProvider),
  );
});

final magicVilleClientProvider = Provider<MagicVilleClient>((ref) {
  return MagicVilleClient(
    ref.read(magicVilleParserProvider),
    cloudflare: ref.read(cloudflareSessionProvider),
  );
});

final imageStoreProvider = Provider<ImageStore>(
  (ref) => ImageStore(ref.read(storagePathsProvider)),
);

final downloadPipelineProvider = Provider<DownloadPipeline>((ref) {
  return DownloadPipeline(
    database: ref.read(dbProvider),
    scryfall: ref.read(scryfallClientProvider),
    magicville: ref.read(magicVilleClientProvider),
    smfcorp: ref.read(smfCorpClientProvider),
    imageStore: ref.read(imageStoreProvider),
    artworkRepo: ref.read(artworkRepoProvider),
    setIconService: ref.read(setIconServiceProvider),
    versionSelection: ref.read(versionSelectionServiceProvider),
  );
});

final thumbPathProvider = Provider<ThumbPath>((ref) {
  return ThumbPath(ref.read(storagePathsProvider));
});

final discardServiceProvider = Provider<DiscardService>((ref) {
  return DiscardService(
    db: ref.read(dbProvider),
    imageStore: ref.read(imageStoreProvider),
    thumbPath: ref.read(thumbPathProvider),
  );
});

final setIconServiceProvider = Provider<SetIconService>(
  (ref) => SetIconService(ref.read(httpClientProvider)),
);

final deckImportServiceProvider = Provider<DeckImportService>(
  (ref) => DeckImportService(ref.read(httpClientProvider)),
);

final globalSettingsDaoProvider = Provider<GlobalSettingsDao>((ref) {
  return GlobalSettingsDao(ref.read(dbProvider));
});

final updateServiceProvider = Provider<UpdateService>((ref) {
  return UpdateService(ref.read(httpClientProvider));
});

final versionSelectionServiceProvider = Provider<VersionSelectionService>((ref) {
  return VersionSelectionService(
    db: ref.read(dbProvider),
    settingsDao: ref.read(globalSettingsDaoProvider),
  );
});

final bulkCardActionsServiceProvider = Provider<BulkCardActionsService>((ref) {
  return BulkCardActionsService(
    database: ref.read(dbProvider),
    versionSelection: ref.read(versionSelectionServiceProvider),
  );
});

final localFolderImportServiceProvider =
    Provider<LocalFolderImportService>((ref) {
  return LocalFolderImportService(
    database: ref.read(dbProvider),
    imageStore: ref.read(imageStoreProvider),
    artworkRepo: ref.read(artworkRepoProvider),
    versionSelection: ref.read(versionSelectionServiceProvider),
  );
});

final projectDuplicationServiceProvider =
    Provider<ProjectDuplicationService>((ref) {
  return ProjectDuplicationService(
    database: ref.read(dbProvider),
    storagePaths: ref.read(storagePathsProvider),
  );
});

final basicsProjectIdProvider = FutureProvider<int>((ref) {
  return ref.read(globalSettingsDaoProvider).getOrCreateBasicsProjectId();
});

final globalFramesProjectIdProvider = FutureProvider<int>((ref) {
  return ref.read(globalSettingsDaoProvider).getOrCreateGlobalFramesProjectId();
});
