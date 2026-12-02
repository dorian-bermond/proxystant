import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/progress_dialog.dart';
import '../../data/db/daos.dart';
import '../../providers/providers.dart';
import 'widgets/set_icon.dart';

/// The project's preferred sets, most preferred first.
///
/// Version selection tries these sets before anything else, both when an
/// artwork is starred and from the "Preselect versions" button here, which
/// walks every card of the project at once.
class SetOrderScreen extends ConsumerStatefulWidget {
  final int projectId;
  const SetOrderScreen({super.key, required this.projectId});

  @override
  ConsumerState<SetOrderScreen> createState() => _SetOrderScreenState();
}

class _SetOrderScreenState extends ConsumerState<SetOrderScreen> {
  List<String> _order = const [];
  Map<String, String> _knownSets = const {};
  bool _onlyUnselected = true;
  bool _loading = true;
  bool _running = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final db = ref.read(dbProvider);
    final results = await Future.wait([
      db.projectsDao.getSetOrder(widget.projectId),
      db.printDataDao.getProjectSets(widget.projectId),
    ]);
    if (!mounted) return;
    setState(() {
      _order = results[0] as List<String>;
      _knownSets = results[1] as Map<String, String>;
      _loading = false;
    });
  }

  Future<void> _save(List<String> order) async {
    setState(() => _order = order);
    await ref.read(dbProvider).projectsDao.setSetOrder(widget.projectId, order);
  }

  String _label(String code) {
    final name = _knownSets[code];
    return name == null || name.isEmpty
        ? code.toUpperCase()
        : '${code.toUpperCase()} — $name';
  }

  Future<void> _preselect() async {
    final db = ref.read(dbProvider);
    final bulk = ref.read(bulkCardActionsServiceProvider);
    final cards = await db.cardsDao.getCardsFiltered(
      widget.projectId,
      filter: CardFilter.all,
    );
    if (!mounted) return;

    final candidates = _onlyUnselected
        ? cards
              .where((c) => c.selectedSetCode == null && !c.selectedSetIsVoid)
              .length
        : cards.length;
    if (candidates == 0) {
      _snack('Every card already has a version.');
      return;
    }

    setState(() => _running = true);
    try {
      final done = await runWithProgressDialog<int>(
        context: context,
        title: 'Preselecting versions…',
        task: (report) => bulk.preselectBySetOrder(
          cards,
          setOrder: _order,
          onlyUnselected: _onlyUnselected,
          onProgress: report,
        ),
      );
      if (!mounted) return;
      final missed = candidates - done;
      _snack(
        'Versions set for $done card(s)'
        '${missed > 0 ? ', $missed not printed in any listed set' : ''}.',
      );
    } catch (e) {
      if (mounted) _snack('Preselect failed: $e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  void _snack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Set order')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  'Sets to take versions from, most preferred first. Each '
                  'card gets the first set it was printed in; cards printed '
                  'in none of them fall back to the usual choice. The order '
                  'also applies whenever an artwork is starred.',
                  style: textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),

                // ── Picker ─────────────────────────────────────────────────
                if (_knownSets.isEmpty)
                  Text(
                    'No sets known yet. Run Fetch Data first so the cards\' '
                    'printings are discovered.',
                    style: textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  )
                else
                  DropdownButtonFormField<String>(
                    // Rebuilt after each pick so the field shows the hint
                    // again instead of the set that just joined the list.
                    key: ValueKey(_order.length),
                    initialValue: null,
                    decoration: const InputDecoration(
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    hint: const Text('Add a set…'),
                    isExpanded: true,
                    items: _knownSets.keys.map((code) {
                      final taken = _order.contains(code);
                      final color = taken
                          ? cs.onSurface.withValues(alpha: 0.38)
                          : null;
                      return DropdownMenuItem(
                        value: code,
                        enabled: !taken,
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                _label(code),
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
                      if (code == null || _order.contains(code)) return;
                      _save([..._order, code]);
                    },
                  ),
                const SizedBox(height: 12),

                // ── Ordered list ───────────────────────────────────────────
                if (_order.isEmpty)
                  Text(
                    'No preferred set yet.',
                    style: textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  )
                else
                  Container(
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: ReorderableListView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      buildDefaultDragHandles: false,
                      itemCount: _order.length,
                      // onReorderItem already accounts for the removed item,
                      // unlike the deprecated onReorder.
                      onReorderItem: (from, to) {
                        final next = [..._order];
                        final moved = next.removeAt(from);
                        next.insert(to, moved);
                        _save(next);
                      },
                      itemBuilder: (context, i) {
                        final code = _order[i];
                        return ListTile(
                          key: ValueKey(code),
                          dense: true,
                          leading: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ReorderableDragStartListener(
                                index: i,
                                child: const Icon(Icons.drag_handle),
                              ),
                              const SizedBox(width: 12),
                              Text(
                                '${i + 1}.',
                                style: textTheme.bodySmall?.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(width: 8),
                              SetIcon(code),
                            ],
                          ),
                          title: Text(
                            _label(code),
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete_outline, size: 20),
                            tooltip: 'Remove',
                            onPressed: () =>
                                _save([for (final c in _order) if (c != code) c]),
                          ),
                        );
                      },
                    ),
                  ),

                const SizedBox(height: 24),
                const Divider(),
                const SizedBox(height: 8),

                // ── Apply ──────────────────────────────────────────────────
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('Only cards without a version'),
                  subtitle: const Text(
                    'Unchecked, every card is re-pointed at its first listed '
                    'set, including versions picked by hand.',
                  ),
                  value: _onlyUnselected,
                  onChanged: _running
                      ? null
                      : (v) => setState(() => _onlyUnselected = v ?? true),
                ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: _order.isEmpty || _running ? null : _preselect,
                  icon: const Icon(Icons.low_priority),
                  label: const Text('Preselect versions'),
                ),
              ],
            ),
    );
  }
}
