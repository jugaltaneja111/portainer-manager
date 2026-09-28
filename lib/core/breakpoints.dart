import 'package:flutter/widgets.dart';

const double kTabletBreakpoint = 600;
const double kWideBreakpoint = 1000;

bool isTabletWidth(double width) => width >= kTabletBreakpoint;

bool isWideWidth(double width) => width >= kWideBreakpoint;

extension BreakpointContext on BuildContext {
  double get screenWidth => MediaQuery.sizeOf(this).width;

  bool get isTablet => isTabletWidth(screenWidth);

  bool get isWide => isWideWidth(screenWidth);

  EdgeInsets get pagePadding => isTablet
      ? const EdgeInsets.symmetric(horizontal: 24, vertical: 16)
      : const EdgeInsets.symmetric(horizontal: 12, vertical: 12);
}
