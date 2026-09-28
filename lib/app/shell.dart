import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../core/breakpoints.dart';

class AppShell extends StatelessWidget {
  const AppShell({super.key, required this.location, required this.child});

  final String location;
  final Widget child;

  static const List<String> _paths = [
    '/',
    '/containers',
    '/stacks',
    '/images',
    '/more',
  ];

  static const List<String> _labels = [
    'Dashboard',
    'Containers',
    'Stacks',
    'Images',
    'More',
  ];

  static const List<IconData> _icons = [
    Icons.space_dashboard_outlined,
    Icons.view_in_ar_outlined,
    Icons.layers_outlined,
    Icons.album_outlined,
    Icons.more_horiz,
  ];

  static const List<IconData> _selectedIcons = [
    Icons.space_dashboard,
    Icons.view_in_ar,
    Icons.layers,
    Icons.album,
    Icons.more_horiz,
  ];

  int get _selectedIndex {
    for (var index = 1; index < _paths.length; index++) {
      final path = _paths[index];
      if (location == path || location.startsWith('$path/')) return index;
    }
    return 0;
  }

  void _onSelect(BuildContext context, int index) {
    final path = _paths[index];
    if (location == path) return;
    context.go(path);
  }

  @override
  Widget build(BuildContext context) {
    final index = _selectedIndex;

    if (context.isTablet) {
      return Scaffold(
        body: Row(
          children: [
            SafeArea(
              right: false,
              child: NavigationRail(
                selectedIndex: index,
                extended: context.isWide,
                labelType: context.isWide
                    ? NavigationRailLabelType.none
                    : NavigationRailLabelType.all,
                onDestinationSelected: (value) => _onSelect(context, value),
                leading: const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Icon(Icons.sailing_outlined, size: 28),
                ),
                destinations: [
                  for (var i = 0; i < _paths.length; i++)
                    NavigationRailDestination(
                      icon: Icon(_icons[i]),
                      selectedIcon: Icon(_selectedIcons[i]),
                      label: Text(_labels[i]),
                    ),
                ],
              ),
            ),
            const VerticalDivider(width: 1),
            Expanded(child: child),
          ],
        ),
      );
    }

    return Scaffold(
      body: child,
      bottomNavigationBar: NavigationBar(
        selectedIndex: index,
        onDestinationSelected: (value) => _onSelect(context, value),
        destinations: [
          for (var i = 0; i < _paths.length; i++)
            NavigationDestination(
              icon: Icon(_icons[i]),
              selectedIcon: Icon(_selectedIcons[i]),
              label: _labels[i],
            ),
        ],
      ),
    );
  }
}
