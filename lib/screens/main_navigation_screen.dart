import 'package:flutter/material.dart';
import 'note_list_screen.dart';
import 'favorites_screen.dart';
import 'archive_screen.dart';
import 'settings_screen.dart';
import 'gemini_screen.dart';
import '../providers/theme_provider.dart';
import '../services/update_service.dart';
import '../theme/m3e_tokens.dart';
import '../widgets/inkveil_ai_mark.dart';
import '../widgets/update_dialog.dart';

class MainNavigationScreen extends StatefulWidget {
  final ThemeProvider themeProvider;

  const MainNavigationScreen({super.key, required this.themeProvider});

  @override
  State<MainNavigationScreen> createState() => _MainNavigationScreenState();
}

class _MainNavigationScreenState extends State<MainNavigationScreen> {
  int _selectedIndex = 0;
  bool _isRailExtended = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _silentCheckForUpdates();
    });
  }

  Future<void> _silentCheckForUpdates() async {
    try {
      final info = await UpdateService().checkForUpdate(force: false);
      if (!mounted || info == null) return;
      await UpdateDialog.show(context, info);
    } catch (_) {
      // Silent on startup when offline or rate-limited.
    }
  }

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
                icon: InkveilAiMark(
                  size: 28,
                  color: colorScheme.onSurfaceVariant,
                ),
                selectedIcon: InkveilAiMark(
                  size: 29,
                  color: colorScheme.onSecondaryContainer,
                ),
                label: const Text('Trợ lý'),
              ),
              const NavigationRailDestination(
                icon: Icon(Icons.shield_outlined),
                selectedIcon: Icon(Icons.shield, color: M3ETokens.vaultSafeEmerald),
                label: Text('Veil Keep'),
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
    final items = <_NavItemData>[
      const _NavItemData(
        icon: Icons.note_outlined,
        selectedIcon: Icons.note_rounded,
        label: 'Ghi chú',
      ),
      const _NavItemData(
        icon: Icons.star_outline_rounded,
        selectedIcon: Icons.star_rounded,
        label: 'Yêu thích',
      ),
      const _NavItemData(
        icon: Icons.auto_awesome_outlined,
        selectedIcon: Icons.auto_awesome_rounded,
        label: 'Trợ lý',
      ),
      const _NavItemData(
        icon: Icons.shield_outlined,
        selectedIcon: Icons.shield_rounded,
        label: 'Veil Keep',
      ),
      const _NavItemData(
        icon: Icons.settings_outlined,
        selectedIcon: Icons.settings_rounded,
        label: 'Cài đặt',
      ),
    ];

    return Scaffold(
      body: _screens[_selectedIndex],
      bottomNavigationBar: _M3EBottomNavBar(
        items: items,
        selectedIndex: _selectedIndex,
        onSelected: _onItemTapped,
      ),
    );
  }
}

class _NavItemData {
  final IconData icon;
  final IconData selectedIcon;
  final String label;

  const _NavItemData({
    required this.icon,
    required this.selectedIcon,
    required this.label,
  });
}

/// Material 3 Expressive (M3E) floating short bottom navigation bar.
/// Uses balanced horizontal margins, adaptive capsule indicators (never
/// touching screen edges on narrow viewports), semantic accent pills, and
/// expressive spring icon bounce.
class _M3EBottomNavBar extends StatelessWidget {
  final List<_NavItemData> items;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  const _M3EBottomNavBar({
    required this.items,
    required this.selectedIndex,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
        child: Container(
          height: 58,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          decoration: BoxDecoration(
            color: isDark ? cs.surfaceContainer : cs.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: isDark ? 0.25 : 0.42),
              width: 0.8,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.32 : 0.08),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            children: List.generate(items.length, (i) {
              final item = items[i];
              final isSelected = i == selectedIndex;
              final pillColor = isSelected
                  ? cs.primaryContainer.withValues(alpha: isDark ? 0.88 : 0.82)
                  : Colors.transparent;
              final activeFg = cs.onPrimaryContainer;
              final inactiveFg = cs.onSurfaceVariant;

              return Expanded(
                child: Tooltip(
                  message: item.label,
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: () => onSelected(i),
                      borderRadius: BorderRadius.circular(
                        M3ETokens.chipPillRadius,
                      ),
                      splashColor: cs.primary.withValues(alpha: 0.12),
                      highlightColor: Colors.transparent,
                      child: Center(
                        child: AnimatedContainer(
                          duration: M3ETokens.springDuration,
                          curve: Curves.easeOutCubic,
                          height: 44,
                          width: isSelected ? 54 : 44,
                          decoration: BoxDecoration(
                            color: pillColor,
                            borderRadius: BorderRadius.circular(
                              M3ETokens.chipPillRadius,
                            ),
                          ),
                          alignment: Alignment.center,
                          child: AnimatedScale(
                            duration: M3ETokens.springDuration,
                            curve: M3ETokens.springCurve,
                            scale: isSelected ? 1.08 : 1.0,
                            child: i == 2
                                ? InkveilAiMark(
                                    size: 28,
                                    color: isSelected ? activeFg : inactiveFg,
                                  )
                                : Icon(
                                    isSelected ? item.selectedIcon : item.icon,
                                    size: 23,
                                    color: isSelected ? activeFg : inactiveFg,
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }
}
