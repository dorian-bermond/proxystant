import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../../providers/providers.dart';

/// A set's symbol, tinted to the current text colour.
///
/// Holds onto the future rather than calling the service straight from
/// [FutureBuilder]: the first lookup for a set hits the network, and rebuilding
/// with a fresh future would drop back to the placeholder each time.
/// Occupies its box even when there is no icon, so rows stay aligned.
class SetIcon extends ConsumerStatefulWidget {
  static const double size = 20;

  final String setCode;

  /// Tint; defaults to the theme's text colour.
  final Color? color;

  const SetIcon(this.setCode, {super.key, this.color});

  @override
  ConsumerState<SetIcon> createState() => _SetIconState();
}

class _SetIconState extends ConsumerState<SetIcon> {
  late Future<Uint8List?> _bytes;

  @override
  void initState() {
    super.initState();
    _bytes = ref.read(setIconServiceProvider).getIconBytes(widget.setCode);
  }

  @override
  void didUpdateWidget(SetIcon old) {
    super.didUpdateWidget(old);
    if (old.setCode != widget.setCode) {
      _bytes = ref.read(setIconServiceProvider).getIconBytes(widget.setCode);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _bytes,
      builder: (context, snap) {
        final bytes = snap.data;
        if (bytes == null) return const SizedBox(width: SetIcon.size);
        return SvgPicture.memory(
          bytes,
          width: SetIcon.size,
          height: SetIcon.size,
          colorFilter: ColorFilter.mode(
            widget.color ?? Theme.of(context).colorScheme.onSurface,
            BlendMode.srcIn,
          ),
        );
      },
    );
  }
}
