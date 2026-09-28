import 'package:flutter/material.dart';

import '../core/state_tone.dart';

class StateChip extends StatelessWidget {
  const StateChip({super.key, required this.label, required this.tone});

  final String label;
  final StateTone tone;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: tone.background(scheme),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: Theme.of(context)
            .textTheme
            .labelSmall
            ?.copyWith(color: tone.foreground(scheme)),
      ),
    );
  }
}

/// A small coloured dot for dense lists.
class StateDot extends StatelessWidget {
  const StateDot({super.key, required this.tone, this.size = 10});

  final StateTone tone;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (tone) {
      StateTone.good => const Color(0xFF2FA84F),
      StateTone.warn => const Color(0xFFE0A100),
      StateTone.bad => scheme.error,
      StateTone.idle => scheme.outline,
    };
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}
