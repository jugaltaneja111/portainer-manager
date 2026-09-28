import 'package:flutter/material.dart';

/// Colours for container and stack states, readable in both themes.
enum StateTone { good, warn, bad, idle }

extension StateToneColors on StateTone {
  Color background(ColorScheme scheme) => switch (this) {
        StateTone.good => scheme.brightness == Brightness.dark
            ? const Color(0xFF1E4D2B)
            : const Color(0xFFD6F5DD),
        StateTone.warn => scheme.brightness == Brightness.dark
            ? const Color(0xFF5A4300)
            : const Color(0xFFFFEFC2),
        StateTone.bad => scheme.errorContainer,
        StateTone.idle => scheme.surfaceContainerHighest,
      };

  Color foreground(ColorScheme scheme) => switch (this) {
        StateTone.good => scheme.brightness == Brightness.dark
            ? const Color(0xFFB5F0C3)
            : const Color(0xFF0D5223),
        StateTone.warn => scheme.brightness == Brightness.dark
            ? const Color(0xFFFFE08A)
            : const Color(0xFF5C4300),
        StateTone.bad => scheme.onErrorContainer,
        StateTone.idle => scheme.onSurfaceVariant,
      };
}
