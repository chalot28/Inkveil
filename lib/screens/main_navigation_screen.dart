import 'package:flutter/material.dart';
import 'note_list_screen.dart';
import 'favorites_screen.dart';
import 'archive_screen.dart';
import 'settings_screen.dart';
import 'gemini_screen.dart';
import '../providers/theme_provider.dart';
import '../theme/m3e_tokens.dart';

class MainNavigationScreen extends StatefulWidget {
  final ThemeProvider themeProvider;

  const MainNavigationScreen({super.key, required this.themeProvider});

  @override
  State<MainNavigationScreen> createState() => _MainNavigationScreenState();
}

class _MainNavigationScreenState extends State<MainNavigationScreen> {
  int _selectedIndex = 0;
  bool _isRailExtended = false;

  void _onItemTapped(int index) {
    setState(() {
      _selectedIndex = index;
    });
  }

  List<Widget> get _screens => <Widget>[
        NoteListScreen(
          onAskAi: () => _onItemTapped(2),
          onOpenVault: () => _onItemTapped(3),
        ),
        const FavoritesScreen(),
        const GeminiScreen(),
        const ArchiveScreen(),
        SettingsScreen(themeProvider: widget.themeProvider),
      ];

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= 1024;
        if (isDesktop) {
          return _buildDesktopLayout(context);
        }
        return _buildMobileLayout(context);
      },
    );
  }

  Widget _buildDesktopLayout(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: Row(
        children: [
          NavigationRail(
            extended: _isRailExtended,
            backgroundColor: colorScheme.surfaceContainerLow,
            selectedIndex: _selectedIndex,
            onDestinationSelected: _onItemTapped,
            leading: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: IconButton(
                tooltip: _isRailExtended ? 'Thu gọn' : 'Mở rộng',
                icon: Icon(_isRailExtended ? Icons.menu_open : Icons.menu),
                onPressed: () => setState(() => _isRailExtended = !_isRailExtended),
              ),
            ),
            destinations: [
              const NavigationRailDestination(
                icon: Icon(Icons.note_outlined),
                selectedIcon: Icon(Icons.note),
                label: Text('Ghi chú'),
              ),
              const NavigationRailDestination(
                icon: Icon(Icons.star_outline),
                selectedIcon: Icon(Icons.star),
                label: Text('Yêu thích'),
              ),
              NavigationRailDestination(
                icon: Icon(Icons.auto_awesome_outlined),
                selectedIcon: Icon(Icons.auto_awesome, color: M3ETokens.aiIndigo),
                label: Text('Trợ lý'),
              ),
              const NavigationRailDestination(
                icon: Icon(Icons.shield_outlined),
                selectedIcon: Icon(Icons.shield, color: M3ETokens.vaultSafeEmerald),
                label: Text('Vault & Lưu trữ'),
              ),
              const NavigationRailDestination(
                icon: Icon(Icons.settings_outlined),
                selectedIcon: Icon(Icons.settings),
                label: Text('Cài đặt'),
              ),
            ],
          ),
          VerticalDivider(width: 1, thickness: 1, color: colorScheme.outlineVariant.withValues(alpha: 0.25)),
          Expanded(child: _screens[_selectedIndex]),
        ],
      ),
    );
  }

  Widget _buildMobileLayout(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: _screens[_selectedIndex],
      bottomNavigationBar: NavigationBar(
        backgroundColor: colorScheme.surfaceContainerLow,
        indicatorColor: colorScheme.primaryContainer.withValues(alpha: 0.65),
        selectedIndex: _selectedIndex,
        onDestinationSelected: _onItemTapped,
        destinations: <NavigationDestination>[
          const NavigationDestination(
            icon: Icon(Icons.note_outlined),
            selectedIcon: Icon(Icons.note),
            label: 'Ghi chú',
          ),
          const NavigationDestination(
            icon: Icon(Icons.star_outline),
            selectedIcon: Icon(Icons.star),
            label: 'Yêu thích',
          ),
          NavigationDestination(
            icon: Icon(Icons.auto_awesome_outlined),
            selectedIcon: Icon(Icons.auto_awesome, color: M3ETokens.aiIndigo),
            label: 'Trợ lý',
          ),
          const NavigationDestination(
            icon: Icon(Icons.shield_outlined),
            selectedIcon: Icon(Icons.shield, color: M3ETokens.vaultSafeEmerald),
            label: 'Vault',
          ),
          const NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'Cài đặt',
          ),
        ],
      ),
    );
  }

}
