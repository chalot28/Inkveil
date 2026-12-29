import 'dart:io';
import 'package:flutter/material.dart';
import 'note_list_screen.dart';
import 'favorites_screen.dart';
import 'archive_screen.dart';
import 'settings_screen.dart';
import 'gemini_screen.dart';
import 'plans_screen.dart';
import '../providers/theme_provider.dart';
import '../services/auth_service.dart';
import '../services/update_service.dart';
import '../services/worker_api_client.dart';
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
  bool _isLoggedIn = false;
  String _planId = 'standard';

  @override
  void initState() {
    super.initState();
    _refreshPlanState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _silentCheckForUpdates();
    });
  }

  Future<void> _refreshPlanState() async {
    final user = await AuthService().getCurrentUser();
    String plan = 'standard';
    if (user != null && WorkerApiClient().isConfigured) {
      try {
        final q = await WorkerApiClient().getAiQuota();
        plan = (q['plan'] ?? 'standard').toString();
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _isLoggedIn = user != null;
      _planId = plan;
    });
  }

  Future<void> _silentCheckForUpdates() async {
    try {
      final updateService = UpdateService();
      await updateService.initialize();

      // On Windows/macOS, let WinSparkle/Sparkle check natively in background when appcast exists.
      if (Platform.isWindows || Platform.isMacOS) {
        final handled = await updateService.tryNativeDesktopUpdate(inBackground: true);
        if (handled) return;
      }

      final info = await updateService.checkForUpdate(force: false);
      if (!mounted || info == null) return;

      // Show a non-blocking snackbar instead of ambushing the user with a locked popup.
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          showCloseIcon: true,
          duration: const Duration(seconds: 5),
          persist: false,
          content: Text('Inkveil ${info.tagName} đã sẵn sàng để cập nhật.'),
          action: SnackBarAction(
            label: 'Xem',
            onPressed: () {
              if (mounted) UpdateDialog.show(context, info);
            },
          ),
        ),
      );
    } catch (_) {
      // Silent on startup when offline or rate-limited.
    }
  }

  void _onItemTapped(int index) {
    setState(() {
      _selectedIndex = index;
    });
    if (index == 5) {
      _refreshPlanState();
    }
  }

  List<Widget> get _screens => <Widget>[
        NoteListScreen(
          onAskAi: () => _onItemTapped(2),
          onOpenVault: () => _onItemTapped(3),
        ),
        const FavoritesScreen(),
        const GeminiScreen(),
        const ArchiveScreen(),
        SettingsScreen(
          themeProvider: widget.themeProvider,
          onOpenPlans: () {
            final isDesktop = MediaQuery.of(context).size.width >= 1024;
            if (isDesktop) {
              _onItemTapped(5);
            } else {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => PlansScreen(
                    currentPlanId: _planId,
                    isLoggedIn: _isLoggedIn,
                  ),
                ),
              );
            }
          },
        ),
        PlansScreen(
          currentPlanId: _planId,
          isLoggedIn: _isLoggedIn,
        ),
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final railBg = Color.alphaBlend(
      colorScheme.primary.withValues(alpha: isDark ? 0.05 : 0.045),
      colorScheme.surfaceContainerLow,
    );

    final primaryItems = <({
      int index,
      String label,
      IconData? icon,
      IconData? selectedIcon,
      Color? selectedIconColor,
      bool isAi,
    })>[
      (
        index: 0,
        label: 'Ghi chú',
        icon: Icons.note_outlined,
        selectedIcon: Icons.note_rounded,
        selectedIconColor: null,
        isAi: false,
      ),
      (
        index: 1,
        label: 'Yêu thích',
        icon: Icons.star_outline_rounded,
        selectedIcon: Icons.star_rounded,
        selectedIconColor: null,
        isAi: false,
      ),
      (
        index: 2,
        label: 'Trợ lý',
        icon: null,
        selectedIcon: null,
        selectedIconColor: null,
        isAi: true,
      ),
      (
        index: 3,
        label: 'Veil Keep',
        icon: Icons.shield_outlined,
        selectedIcon: Icons.shield_rounded,
        selectedIconColor: M3ETokens.vaultSafeEmerald,
        isAi: false,
      ),
    ];

    Widget buildRailItem({
      required int index,
      required String label,
      IconData? icon,
      IconData? selectedIcon,
      Color? selectedIconColor,
      bool isAi = false,
    }) {
      final selected = _selectedIndex == index;
      final fg = selected
          ? (selectedIconColor ?? colorScheme.onPrimaryContainer)
          : colorScheme.onSurfaceVariant;
      final bg = selected
          ? colorScheme.primaryContainer
          : Colors.transparent;

      final glyph = isAi
          ? InkveilAiMark(size: 22, color: fg)
          : Icon(selected ? (selectedIcon ?? icon) : icon, size: 20, color: fg);

      final button = Material(
        color: bg,
        borderRadius: BorderRadius.circular(_isRailExtended ? 14 : 20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: BorderRadius.circular(_isRailExtended ? 14 : 20),
          hoverColor: colorScheme.primary.withValues(alpha: 0.08),
          splashColor: colorScheme.primary.withValues(alpha: 0.14),
          onTap: () => _onItemTapped(index),
          child: SizedBox(
            height: 40,
            width: double.infinity,
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.centerLeft,
                minWidth: 184,
                maxWidth: 184,
                child: Row(
                  children: [
                    SizedBox(
                      width: 40,
                      height: 40,
                      child: Center(child: glyph),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: AnimatedOpacity(
                        opacity: _isRailExtended ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 160),
                        child: Padding(
                          padding: const EdgeInsets.only(right: 12),
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: selected
                                  ? colorScheme.onPrimaryContainer
                                  : colorScheme.onSurface,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      if (_isRailExtended) {
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          child: button,
        );
      }
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        child: Tooltip(
          message: label,
          preferBelow: false,
          waitDuration: const Duration(milliseconds: 260),
          child: button,
        ),
      );
    }

    return Scaffold(
      backgroundColor: colorScheme.surface,
      body: SafeArea(
        child: Row(
          children: [
            // Modern floating vertical pill dock matching Inkveil's mobile
            // bottom bar and floating editor formatting dock.
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 240),
                curve: Curves.easeOutCubic,
                width: _isRailExtended ? 200 : 56,
                decoration: BoxDecoration(
                  color: railBg,
                  borderRadius: BorderRadius.circular(_isRailExtended ? 22 : 28),
                  border: Border.all(
                    color: colorScheme.primary.withValues(alpha: isDark ? 0.14 : 0.10),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: isDark ? 0.28 : 0.05),
                      blurRadius: 16,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 10),
                    // Top collapse/expand button
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 7),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Tooltip(
                          message: _isRailExtended ? 'Thu gọn' : 'Mở rộng',
                          preferBelow: false,
                          child: Material(
                            color: Colors.transparent,
                            shape: const CircleBorder(),
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              hoverColor: colorScheme.primary.withValues(alpha: 0.08),
                              onTap: () =>
                                  setState(() => _isRailExtended = !_isRailExtended),
                              child: SizedBox(
                                width: 40,
                                height: 40,
                                child: Icon(
                                  _isRailExtended
                                      ? Icons.menu_open_rounded
                                      : Icons.menu_rounded,
                                  size: 20,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    // Primary navigation group (top)
                    for (final item in primaryItems)
                      buildRailItem(
                        index: item.index,
                        label: item.label,
                        icon: item.icon,
                        selectedIcon: item.selectedIcon,
                        selectedIconColor: item.selectedIconColor,
                        isAi: item.isAi,
                      ),
                    const Spacer(),
                    // Utility group anchored cleanly at the bottom
                    buildRailItem(
                      index: 4,
                      label: 'Cài đặt',
                      icon: Icons.settings_outlined,
                      selectedIcon: Icons.settings_rounded,
                    ),
                    const SizedBox(height: 4),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(7, 0, 7, 10),
                      child: _buildActivePlanBadge(colorScheme),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(child: _screens[_selectedIndex]),
          ],
        ),
      ),
    );
  }

  Widget _buildActivePlanBadge(ColorScheme colorScheme) {
    final planName = !_isLoggedIn
        ? 'Free'
        : switch (_planId.toLowerCase()) {
            'student_lite' => 'Student Lite',
            'student_plus' => 'Student Plus',
            'student_max' => 'Student Max',
            'pro' => 'Pro',
            'ultra' => 'Ultra',
            _ => 'Standard',
          };
    final isSelected = _selectedIndex == 5;
    final isPaid = _isLoggedIn &&
        const {'student_lite', 'student_plus', 'student_max', 'pro', 'ultra'}
            .contains(_planId.toLowerCase());
    final bg = (isSelected || isPaid)
        ? colorScheme.primaryContainer
        : colorScheme.primary.withValues(alpha: 0.08);
    final fg = (isSelected || isPaid)
        ? colorScheme.onPrimaryContainer
        : colorScheme.onSurfaceVariant;
    final icon = _isLoggedIn
        ? Icons.workspace_premium_rounded
        : Icons.person_outline_rounded;

    return Tooltip(
      message: 'Nâng cấp gói ($planName)',
      preferBelow: false,
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(_isRailExtended ? 14 : 20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: BorderRadius.circular(_isRailExtended ? 14 : 20),
          onTap: () => _onItemTapped(5),
          child: SizedBox(
            height: 40,
            width: double.infinity,
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.centerLeft,
                minWidth: 184,
                maxWidth: 184,
                child: Row(
                  children: [
                    SizedBox(
                      width: 40,
                      height: 40,
                      child: Center(child: Icon(icon, size: 19, color: fg)),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: AnimatedOpacity(
                        opacity: _isRailExtended ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 160),
                        child: Padding(
                          padding: const EdgeInsets.only(right: 12),
                          child: Text(
                            planName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: fg,
                              letterSpacing: 0.1,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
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

    final mobileIndex = _selectedIndex >= items.length ? items.length - 1 : _selectedIndex;
    return Scaffold(
      body: _screens[mobileIndex],
      bottomNavigationBar: _M3EBottomNavBar(
        items: items,
        selectedIndex: mobileIndex,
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
