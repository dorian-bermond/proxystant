import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/grid_layout.dart';
import '../../core/type_line_style.dart';
import '../../data/db/daos.dart';
import '../../providers/providers.dart';
import '../project_home/widgets/set_icon.dart';

const _kLanguages = [
  ('en', 'English'),
  ('fr', 'French'),
  ('de', 'German'),
  ('it', 'Italian'),
  ('es', 'Spanish'),
  ('pt', 'Portuguese'),
  ('ja', '日本語'),
  ('ko', '한국어'),
  ('ru', 'Русский'),
  ('zhs', '中文 (简)'),
  ('zht', '中文 (繁)'),
  ('ph', 'Phyrexian'),
];

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  Set<String> _selectedLangs = const {'en'};
  String _defaultLang = 'en';
  bool _defaultVersionNewest = true;
  bool _avoidUniversesBeyond = false;
  String _cardTextSource = GlobalSettingsDao.textSourceScryfall;
  bool _readSmfCorp = false;
  List<String> _allowedUniversesBeyondSets = const [];
  Map<String, String> _knownUniversesBeyondSets = const {};
  TypeLineStyle _typeLineStyle = TypeLineStyle.asPrinted;
  int? _basicsProjectId;
  int? _globalFramesProjectId;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final dao = ref.read(globalSettingsDaoProvider);
    final results = await Future.wait([
      dao.getPreferredLanguages(),
      dao.getOrCreateBasicsProjectId(),
      dao.getOrCreateGlobalFramesProjectId(),
      dao.getDefaultLanguage(),
      dao.getDefaultVersionNewest(),
      dao.getTypeLineStyle(),
      dao.getAvoidUniversesBeyond(),
      dao.getAllowedUniversesBeyondSets(),
      ref.read(dbProvider).printDataDao.getUniversesBeyondSets(),
      dao.getCardTextSource(),
      dao.getReadSmfCorp(),
    ]);
    if (mounted) {
      setState(() {
        _selectedLangs = Set<String>.from(results[0] as List<String>);
        _basicsProjectId = results[1] as int;
        _globalFramesProjectId = results[2] as int;
        _defaultLang = results[3] as String;
        _defaultVersionNewest = results[4] as bool;
        _typeLineStyle = results[5] as TypeLineStyle;
        _avoidUniversesBeyond = results[6] as bool;
        _allowedUniversesBeyondSets = results[7] as List<String>;
        _knownUniversesBeyondSets = results[8] as Map<String, String>;
        _cardTextSource = results[9] as String;
        _readSmfCorp = results[10] as bool;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                // ── Theme ─────────────────────────────────────────────────
                _sectionHeader(context, Icons.palette_outlined, 'Theme'),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<ThemeMode>(
                    segments: const [
                      ButtonSegment(
                        value: ThemeMode.light,
                        icon: Icon(Icons.light_mode_outlined),
                        label: Text('Light'),
                      ),
                      ButtonSegment(
                        value: ThemeMode.dark,
                        icon: Icon(Icons.dark_mode_outlined),
                        label: Text('Dark'),
                      ),
                      ButtonSegment(
                        value: ThemeMode.system,
                        icon: Icon(Icons.brightness_auto_outlined),
                        label: Text('Auto'),
                      ),
                    ],
                    selected: {
                      switch (ref.watch(themeModeProvider)) {
                        AsyncData(:final value) => value,
                        _ => ThemeMode.system,
                      }
                    },
                    onSelectionChanged: (s) =>
                        ref.read(themeModeProvider.notifier).setMode(s.first),
                  ),
                ),

                const SizedBox(height: 28),
                const Divider(),
                const SizedBox(height: 16),

                // ── Layout ────────────────────────────────────────────────
                _sectionHeader(context, Icons.grid_view, 'Layout'),
                const SizedBox(height: 4),
                Text(
                  'How many cards share a row in the cards grid, a card\'s '
                  'artworks and the frame picker. Auto sizes tiles to the '
                  'window.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 12),
                ..._layoutControls(context),

                const SizedBox(height: 28),
                const Divider(),
                const SizedBox(height: 16),

                // ── Languages ─────────────────────────────────────────────
                _sectionHeader(context, Icons.language, 'Card Languages'),
                const SizedBox(height: 4),
                Text(
                  'Cards will be fetched in these languages. English is always included.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _kLanguages.map((entry) {
                    final code = entry.$1;
                    final label = entry.$2;
                    final isSelected = _selectedLangs.contains(code);
                    final isEn = code == 'en';
                    return FilterChip(
                      label: Text(label),
                      selected: isSelected,
                      onSelected: isEn
                          ? null
                          : (v) async {
                              setState(() {
                                if (v) {
                                  _selectedLangs.add(code);
                                } else {
                                  _selectedLangs.remove(code);
                                }
                              });
                              await ref
                                  .read(globalSettingsDaoProvider)
                                  .setPreferredLanguages(
                                    _selectedLangs.toList(),
                                  );
                            },
                    );
                  }).toList(),
                ),

                const SizedBox(height: 28),
                const Divider(),
                const SizedBox(height: 16),

                // ── Version Defaults ──────────────────────────────────────
                _sectionHeader(context, Icons.tune, 'Version Defaults'),
                const SizedBox(height: 4),
                Text(
                  'When you star an artwork, these settings auto-select the matching version.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    const Expanded(child: Text('Default language')),
                    DropdownButton<String>(
                      value: _selectedLangs.contains(_defaultLang)
                          ? _defaultLang
                          : _selectedLangs.first,
                      items: _selectedLangs.map((code) {
                        final label = _kLanguages
                            .firstWhere(
                              (l) => l.$1 == code,
                              orElse: () => (code, code),
                            )
                            .$2;
                        return DropdownMenuItem(
                          value: code,
                          child: Text(label),
                        );
                      }).toList(),
                      onChanged: (v) async {
                        if (v == null) return;
                        setState(() => _defaultLang = v);
                        await ref
                            .read(globalSettingsDaoProvider)
                            .setDefaultLanguage(v);
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Expanded(child: Text('Default version')),
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(value: false, label: Text('Oldest')),
                        ButtonSegment(value: true, label: Text('Newest')),
                      ],
                      selected: {_defaultVersionNewest},
                      onSelectionChanged: (s) async {
                        final v = s.first;
                        setState(() => _defaultVersionNewest = v);
                        await ref
                            .read(globalSettingsDaoProvider)
                            .setDefaultVersionNewest(v);
                      },
                    ),
                  ],
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('Avoid Universes Beyond printings'),
                  subtitle: const Text(
                    'Print data comes from another printing when the card has '
                    'one. Cards fetched before this option existed need a new '
                    'Fetch Data to be recognised.',
                  ),
                  value: _avoidUniversesBeyond,
                  onChanged: (v) async {
                    final avoid = v ?? false;
                    setState(() => _avoidUniversesBeyond = avoid);
                    await ref
                        .read(globalSettingsDaoProvider)
                        .setAvoidUniversesBeyond(avoid);
                  },
                ),
                if (_avoidUniversesBeyond) ..._allowedUniversesBeyondControls(context),
                const SizedBox(height: 12),
                const Text('Card text'),
                const SizedBox(height: 4),
                Text(
                  'Name, type line and rules text copied into a version when '
                  'it is selected; both alternatives cover French and English '
                  'and need a Fetch Data to be read. MagicVille gives one '
                  'current wording per card, no flavor text. SMF Corp gives '
                  'the wording and flavor text as printed on the selected '
                  'edition, at the cost of two extra page loads per card.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 6),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(
                        value: GlobalSettingsDao.textSourceScryfall,
                        label: Text('Scryfall'),
                      ),
                      ButtonSegment(
                        value: GlobalSettingsDao.textSourceMagicVille,
                        label: Text('MagicVille'),
                      ),
                      ButtonSegment(
                        value: GlobalSettingsDao.textSourceSmfCorp,
                        label: Text('SMF Corp'),
                      ),
                    ],
                    selected: {_cardTextSource},
                    onSelectionChanged: (s) async {
                      final v = s.first;
                      setState(() => _cardTextSource = v);
                      await ref
                          .read(globalSettingsDaoProvider)
                          .setCardTextSource(v);
                    },
                  ),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('Read SMF Corp during Fetch Data'),
                  subtitle: Text(
                    _cardTextSource == GlobalSettingsDao.textSourceSmfCorp
                        ? 'Always on while SMF Corp is the text source.'
                        : 'Offers its readings as a choice on the Print Data '
                            'tab without making them the default. Two extra '
                            'page loads per card.',
                  ),
                  value: _readSmfCorp ||
                      _cardTextSource == GlobalSettingsDao.textSourceSmfCorp,
                  onChanged:
                      _cardTextSource == GlobalSettingsDao.textSourceSmfCorp
                      ? null
                      : (v) async {
                          final read = v ?? false;
                          setState(() => _readSmfCorp = read);
                          await ref
                              .read(globalSettingsDaoProvider)
                              .setReadSmfCorp(read);
                        },
                ),

                const SizedBox(height: 28),
                const Divider(),
                const SizedBox(height: 16),

                // ── Print Data Post-processing ────────────────────────────
                _sectionHeader(
                  context,
                  Icons.auto_fix_high_outlined,
                  'Print Data Post-processing',
                ),
                const SizedBox(height: 4),
                Text(
                  'Rules applied to the print data when a project is exported. '
                  'The stored data is never changed, so switching a rule '
                  'restyles the next export without fetching anything again.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 16),

                _ruleHeader(context, 'Type line'),
                const SizedBox(height: 4),
                Text(
                  'How type lines are written, whatever language the card was '
                  'fetched in. "Printed" keeps them as the card prints them.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 12),
                ..._typeLineControls(context),

                const SizedBox(height: 28),
                const Divider(),
                const SizedBox(height: 16),

                // ── Global Basics ─────────────────────────────────────────
                _sectionHeader(
                  context,
                  Icons.auto_awesome_mosaic_outlined,
                  'Default Artworks',
                ),
                const SizedBox(height: 4),
                Text(
                  'Artworks for these cards are shared across all projects. '
                  'When you add one to a new project, its artwork and settings '
                  'are copied automatically.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 12),
                if (_basicsProjectId != null) ...[
                  _BasicsCardList(projectId: _basicsProjectId!),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () =>
                              context.go('/projects/$_basicsProjectId'),
                          icon: const Icon(Icons.open_in_new, size: 18),
                          label: const Text('Manage Basics'),
                        ),
                      ),
                    ],
                  ),
                ],

                const SizedBox(height: 28),
                const Divider(),
                const SizedBox(height: 16),

                // ── Default Frames ────────────────────────────────────────
                _sectionHeader(
                  context,
                  Icons.style_outlined,
                  'Default Frames',
                ),
                const SizedBox(height: 4),
                Text(
                  'Applied to new projects when they are created. '
                  'Changing this will not affect existing projects.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 12),
                if (_globalFramesProjectId != null) ...[
                  _GlobalFramesSummary(projectId: _globalFramesProjectId!),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            await context.push(
                              '/projects/$_globalFramesProjectId/frames',
                            );
                            if (mounted) setState(() {});
                          },
                          icon: const Icon(Icons.edit_outlined, size: 18),
                          label: const Text('Edit Default Frames'),
                        ),
                      ),
                    ],
                  ),
                ],

                const SizedBox(height: 32),
              ],
            ),
    );
  }

  /// "Cards per row" plus the optional landscape override. Reads the notifier
  /// so the grids and these controls always agree.
  List<Widget> _layoutControls(BuildContext context) {
    final settings = switch (ref.watch(gridColumnsProvider)) {
      AsyncData(:final value) => value,
      _ => GridColumnsSettings.auto,
    };
    final notifier = ref.read(gridColumnsProvider.notifier);

    return [
      Row(
        children: [
          const Expanded(child: Text('Cards per row')),
          _columnsDropdown(
            value: settings.columns,
            onChanged: notifier.setColumns,
          ),
        ],
      ),
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        title: const Text('Different value in landscape'),
        value: settings.landscapeOverride,
        onChanged: (v) => notifier.setLandscapeOverride(v ?? false),
      ),
      if (settings.landscapeOverride)
        Row(
          children: [
            const Expanded(child: Text('Cards per row (landscape)')),
            _columnsDropdown(
              value: settings.landscapeColumns,
              onChanged: notifier.setLandscapeColumns,
            ),
          ],
        ),
    ];
  }

  /// Allow-list of Universes Beyond sets that rank like regular printings:
  /// a picker over the sets the app has seen, with chosen ones greyed out,
  /// and the chosen ones listed below with a remove button.
  List<Widget> _allowedUniversesBeyondControls(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    Future<void> save(List<String> codes) async {
      setState(() => _allowedUniversesBeyondSets = codes);
      await ref
          .read(globalSettingsDaoProvider)
          .setAllowedUniversesBeyondSets(codes);
    }

    String label(String code) {
      final name = _knownUniversesBeyondSets[code];
      return name == null || name.isEmpty
          ? code.toUpperCase()
          : '${code.toUpperCase()} — $name';
    }

    return [
      Padding(
        padding: const EdgeInsets.only(left: 48, bottom: 8),
        child: Text(
          'Except these sets, which count as regular printings:',
          style: textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
      ),
      Padding(
        padding: const EdgeInsets.only(left: 48),
        child: _knownUniversesBeyondSets.isEmpty
            ? Text(
                'No Universes Beyond set seen yet. They appear here once a '
                'card with such a printing has been fetched.',
                style: textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              )
            : DropdownButtonFormField<String>(
                // Rebuilt after each pick so the field shows the hint again
                // instead of the set that was just moved to the list.
                key: ValueKey(_allowedUniversesBeyondSets.length),
                initialValue: null,
                decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                hint: const Text('Allow a set…'),
                isExpanded: true,
                items: _knownUniversesBeyondSets.keys.map((code) {
                  final taken = _allowedUniversesBeyondSets.contains(code);
                  final color = taken ? cs.onSurface.withValues(alpha: 0.38) : null;
                  return DropdownMenuItem(
                    value: code,
                    enabled: !taken,
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            label(code),
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: color),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SetIcon(code, color: color),
                      ],
                    ),
                  );
                }).toList(),
                onChanged: (code) {
                  if (code == null || _allowedUniversesBeyondSets.contains(code)) {
                    return;
                  }
                  save([..._allowedUniversesBeyondSets, code]);
                },
              ),
      ),
      if (_allowedUniversesBeyondSets.isNotEmpty) ...[
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.only(left: 48),
          child: Container(
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              children: [
                for (var i = 0; i < _allowedUniversesBeyondSets.length; i++) ...[
                  if (i > 0)
                    Divider(
                      height: 1,
                      indent: 16,
                      endIndent: 16,
                      color: cs.outlineVariant.withValues(alpha: 0.5),
                    ),
                  ListTile(
                    dense: true,
                    leading: SetIcon(_allowedUniversesBeyondSets[i]),
                    title: Text(
                      label(_allowedUniversesBeyondSets[i]),
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline, size: 20),
                      tooltip: 'Remove',
                      onPressed: () => save([
                        for (final c in _allowedUniversesBeyondSets)
                          if (c != _allowedUniversesBeyondSets[i]) c,
                      ]),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
      const SizedBox(height: 4),
    ];
  }

  /// The two type-line rules plus a live example in the default language
  /// (English when the default language has no rules of its own).
  List<Widget> _typeLineControls(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    const examples = {
      'en': 'Legendary Creature — Human Wizard Rogue',
      'fr': 'Créature légendaire : humain et sorcier et gredin',
      'de': 'Legendäre Kreatur — Mensch, Zauberer, Schurke',
      'it': 'Creatura Leggendaria — Umano Mago Furfante',
      'es': 'Criatura legendaria — Humano hechicero pícaro',
      'pt': 'Criatura Lendária — Humano Mago Ladino',
    };
    final exampleLang = examples.containsKey(_defaultLang) ? _defaultLang : 'en';
    final example = formatTypeLine(
      examples[exampleLang]!,
      style: _typeLineStyle,
      lang: exampleLang,
    );

    Future<void> save(TypeLineStyle style) async {
      setState(() => _typeLineStyle = style);
      await ref.read(globalSettingsDaoProvider).setTypeLineStyle(style);
    }

    return [
      const Text('Between types and subtypes'),
      const SizedBox(height: 6),
      SizedBox(
        width: double.infinity,
        child: SegmentedButton<TypeSeparatorStyle>(
            segments: const [
              ButtonSegment(
                value: TypeSeparatorStyle.printed,
                label: Text('Printed'),
              ),
              ButtonSegment(
                value: TypeSeparatorStyle.dash,
                label: Text('—'),
              ),
              ButtonSegment(
                value: TypeSeparatorStyle.colon,
                label: Text(':'),
              ),
            ],
            selected: {_typeLineStyle.typeSeparator},
            onSelectionChanged: (s) =>
                save(_typeLineStyle.copyWith(typeSeparator: s.first)),
        ),
      ),
      const SizedBox(height: 12),
      const Text('Between subtypes'),
      const SizedBox(height: 6),
      SizedBox(
        width: double.infinity,
        child: SegmentedButton<SubtypeSeparatorStyle>(
            segments: const [
              ButtonSegment(
                value: SubtypeSeparatorStyle.printed,
                label: Text('Printed'),
              ),
              ButtonSegment(
                value: SubtypeSeparatorStyle.space,
                label: Text('Space'),
              ),
              ButtonSegment(
                value: SubtypeSeparatorStyle.conjunction,
                label: Text('and / et'),
              ),
            ],
            selected: {_typeLineStyle.subtypeSeparator},
            onSelectionChanged: (s) =>
                save(_typeLineStyle.copyWith(subtypeSeparator: s.first)),
        ),
      ),
      const SizedBox(height: 12),
      Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(8),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Text(
          example,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                fontStyle: FontStyle.italic,
              ),
        ),
      ),
    ];
  }

  Widget _columnsDropdown({
    required int? value,
    required ValueChanged<int?> onChanged,
  }) {
    return DropdownButton<int?>(
      value: value,
      items: [
        const DropdownMenuItem<int?>(value: null, child: Text('Auto')),
        for (var n = 1; n <= kMaxForcedColumns; n++)
          DropdownMenuItem<int?>(value: n, child: Text('$n')),
      ],
      // A null selection is the real "Auto" value here, so it must not be
      // treated as "nothing chosen".
      onChanged: onChanged,
    );
  }

  /// A rule's heading inside the Print Data Post-processing category.
  Widget _ruleHeader(BuildContext context, String title) {
    return Text(title, style: Theme.of(context).textTheme.titleSmall);
  }

  Widget _sectionHeader(BuildContext context, IconData icon, String title) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 20, color: cs.primary),
        const SizedBox(width: 8),
        Text(title, style: Theme.of(context).textTheme.titleMedium),
      ],
    );
  }
}

// Shows the list of basics cards (name + checked state)
class _BasicsCardList extends ConsumerWidget {
  final int projectId;
  const _BasicsCardList({required this.projectId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final db = ref.read(dbProvider);
    final cs = Theme.of(context).colorScheme;

    return StreamBuilder(
      stream: db.cardsDao.watchCards(
        projectId,
        filter: CardFilter.all,
      ),
      builder: (context, snap) {
        final allCards = snap.data ?? [];
        if (allCards.isEmpty) return const SizedBox.shrink();

        return Container(
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            children: [
              for (int i = 0; i < allCards.length; i++) ...[
                if (i > 0)
                  Divider(
                    height: 1,
                    indent: 16,
                    endIndent: 16,
                    color: cs.outlineVariant.withValues(alpha: 0.5),
                  ),
                ListTile(
                  dense: true,
                  leading: Icon(
                    allCards[i].isUpToDate == true
                        ? Icons.check_circle_outline
                        : Icons.radio_button_unchecked,
                    size: 18,
                    color: allCards[i].isUpToDate == true
                        ? cs.primary
                        : cs.outlineVariant,
                  ),
                  title: Text(allCards[i].name),
                  subtitle: allCards[i].isUpToDate == true
                      ? null
                      : Text(
                          'Not downloaded yet',
                          style: TextStyle(
                            color: cs.onSurfaceVariant,
                            fontSize: 11,
                          ),
                        ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

// Shows a summary of the current global frame defaults
class _GlobalFramesSummary extends ConsumerWidget {
  final int projectId;
  const _GlobalFramesSummary({required this.projectId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final db = ref.read(dbProvider);

    return FutureBuilder(
      future: Future.wait([
        db.projectsDao.getLayoutFrames(projectId),
        db.projectsDao.getTypeFrames(projectId),
      ]),
      builder: (context, snap) {
        if (snap.hasError) {
          return Text(
            'Error: ${snap.error}',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: cs.error,
                ),
          );
        }
        final layoutFrames = snap.data?[0] ?? <String, String>{};
        final typeFrames = snap.data?[1] ?? <String, String>{};

        if (layoutFrames.isEmpty && typeFrames.isEmpty) {
          return Text(
            'No defaults set yet.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
          );
        }

        return Container(
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(8),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Column(
            children: [
              for (final e in layoutFrames.entries)
                _FrameRow(label: e.key, frame: e.value, cs: cs),
              for (final e in typeFrames.entries)
                _FrameRow(label: e.key, frame: e.value, cs: cs),
            ],
          ),
        );
      },
    );
  }
}

class _FrameRow extends StatelessWidget {
  final String label;
  final String frame;
  final ColorScheme cs;
  const _FrameRow({required this.label, required this.frame, required this.cs});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          Text(
            frame,
            style: TextStyle(color: cs.primary, fontSize: 13),
          ),
        ],
      ),
    );
  }
}
