import 'package:flutter/material.dart';
import '../theme/m3e_tokens.dart';
import '../widgets/app_snackbar.dart';

class _PlanCardData {
  final String id;
  final String name;
  final String price;
  final String? originalPrice;
  final String subtitle;
  final List<String> features;
  final bool isRecommended;

  const _PlanCardData({
    required this.id,
    required this.name,
    required this.price,
    this.originalPrice,
    required this.subtitle,
    required this.features,
    this.isRecommended = false,
  });
}

/// Material 3 Expressive subscription & plan comparison screen.
class PlansScreen extends StatelessWidget {
  final String currentPlanId;
  final bool isLoggedIn;

  const PlansScreen({
    super.key,
    required this.currentPlanId,
    required this.isLoggedIn,
  });

  static const List<_PlanCardData> _tiers = [
    _PlanCardData(
      id: 'free',
      name: 'Free',
      price: r'$0',
      subtitle: 'Dùng ngoại tuyến không cần tài khoản',
      features: [
        'Ghi chú & Veil Keep cục bộ',
        'Mã hóa XChaCha20-Poly1305',
        'Speech offline (Vosk / Sherpa)',
        'Không gồm AI & đồng bộ đám mây',
      ],
    ),
    _PlanCardData(
      id: 'standard',
      name: 'Standard',
      price: r'$0',
      originalPrice: r'$5',
      subtitle: 'Ưu đãi ra mắt • Dành cho tài khoản mới',
      features: [
        '300 AI credits / tháng',
        'Model tầng Fast (nhanh, tiết kiệm)',
        'Đồng bộ đám mây 100 MB (text)',
        '20 lượt ưu tiên / giờ',
      ],
    ),
    _PlanCardData(
      id: 'pro',
      name: 'Pro',
      price: r'$10',
      subtitle: 'Dành cho công việc và học tập hằng ngày',
      isRecommended: true,
      features: [
        '2.500 AI credits / tháng',
        'Model tầng Fast + Balanced',
        'Đồng bộ đám mây 5 GB (text)',
        '150 lượt ưu tiên / giờ',
      ],
    ),
    _PlanCardData(
      id: 'ultra',
      name: 'Ultra',
      price: r'$30',
      subtitle: 'Cho người dùng chuyên sâu & tài liệu lớn',
      features: [
        '8.500 AI credits / tháng',
        'Full 3 tầng: Fast + Balanced + Reasoning',
        'Đồng bộ đám mây 30 GB (text)',
        'Luôn ưu tiên không giới hạn',
      ],
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final activeId = isLoggedIn ? currentPlanId.toLowerCase() : 'free';

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text('Gói & Nâng cấp'),
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1160),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 36),
                children: [
                  Text(
                    'Chọn gói phù hợp với nhu cầu của bạn',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 24),
                  PlanComparisonGrid(
                    currentPlanId: activeId,
                    isLoggedIn: isLoggedIn,
                  ),
                  const SizedBox(height: 28),
                  _StudentPlansSection(
                    activePlanId: activeId,
                    isLoggedIn: isLoggedIn,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Reusable M3E subscription plan grid used both inline in Settings and on PlansScreen.
class PlanComparisonGrid extends StatelessWidget {
  final String currentPlanId;
  final bool isLoggedIn;

  const PlanComparisonGrid({
    super.key,
    required this.currentPlanId,
    required this.isLoggedIn,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final activeId = isLoggedIn ? currentPlanId.toLowerCase() : 'free';

    return LayoutBuilder(
      builder: (context, constraints) {
        final crossCount = constraints.maxWidth >= 920
            ? 4
            : constraints.maxWidth >= 560
                ? 2
                : 1;
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: PlansScreen._tiers.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossCount,
            crossAxisSpacing: 16,
            mainAxisSpacing: 16,
            mainAxisExtent: 316,
          ),
          itemBuilder: (context, index) {
            final tier = PlansScreen._tiers[index];
            final isCurrent = tier.id == activeId;
            return _buildPlanCard(context, theme, cs, tier, isCurrent);
          },
        );
      },
    );
  }

  Widget _buildPlanCard(
    BuildContext context,
    ThemeData theme,
    ColorScheme cs,
    _PlanCardData tier,
    bool isCurrent,
  ) {
    final borderColor = tier.isRecommended
        ? cs.primary
        : isCurrent
            ? M3ETokens.vaultSafeEmerald
            : cs.outlineVariant.withValues(alpha: 0.3);

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: tier.isRecommended
            ? cs.primaryContainer.withValues(alpha: 0.24)
            : cs.surfaceContainer,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: borderColor,
          width: (tier.isRecommended || isCurrent) ? 1.5 : 0.8,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  tier.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (isCurrent)
                _badge('Hiện tại', M3ETokens.vaultSafeEmerald.withValues(alpha: 0.16), M3ETokens.vaultSafeEmerald)
              else if (tier.isRecommended)
                _badge('Phổ biến', cs.primaryContainer, cs.onPrimaryContainer),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                tier.price,
                style: theme.textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                  color: cs.onSurface,
                ),
              ),
              Text(
                ' / tháng',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              if (tier.originalPrice != null) ...[
                const SizedBox(width: 8),
                Text(
                  tier.originalPrice!,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                    decoration: TextDecoration.lineThrough,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 4),
          Text(
            tier.subtitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: tier.features
                  .map(
                    (f) => Padding(
                      padding: const EdgeInsets.only(bottom: 7),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Icon(
                              Icons.check_rounded,
                              size: 16,
                              color: tier.id == 'free'
                                  ? cs.onSurfaceVariant
                                  : cs.primary,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              f,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: cs.onSurface,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                  .toList(),
            ),
          ),
          SizedBox(
            width: double.infinity,
            child: (isCurrent || tier.id == 'free')
                ? OutlinedButton(
                    onPressed: null,
                    style: OutlinedButton.styleFrom(
                      shape: const StadiumBorder(),
                    ),
                    child: Text(isCurrent ? 'Đang sử dụng' : 'Mặc định khi offline'),
                  )
                : FilledButton(
                    onPressed: () {
                      if (!isLoggedIn && tier.id != 'free') {
                        AppSnackBar.info(
                          context,
                          'Vui lòng đăng nhập trong Cài đặt trước khi đăng ký gói ${tier.name}.',
                        );
                        return;
                      }
                      AppSnackBar.info(
                        context,
                        'Cổng thanh toán cho gói ${tier.name} đang được hoàn thiện.',
                      );
                    },
                    style: FilledButton.styleFrom(
                      shape: const StadiumBorder(),
                    ),
                    child: Text(tier.id == 'standard' ? 'Kích hoạt ưu đãi' : 'Nâng cấp ${tier.name}'),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _badge(String label, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: fg,
        ),
      ),
    );
  }
}

/// 3-tier M3E Student plans section displayed directly beneath the 4 main plans.
class _StudentPlansSection extends StatelessWidget {
  final String activePlanId;
  final bool isLoggedIn;

  const _StudentPlansSection({
    required this.activePlanId,
    required this.isLoggedIn,
  });

  static const List<_PlanCardData> _studentTiers = [
    _PlanCardData(
      id: 'student_lite',
      name: 'Student Lite',
      price: r'$1.5',
      originalPrice: r'$5',
      subtitle: 'Học tập cơ bản • Nhiều dung lượng',
      features: [
        '400 AI credits / tháng',
        'Model tầng Fast',
        'Đồng bộ đám mây 2 GB (text)',
        '200 lượt ưu tiên / giờ',
      ],
    ),
    _PlanCardData(
      id: 'student_plus',
      name: 'Student Plus',
      price: r'$3',
      originalPrice: r'$10',
      subtitle: 'Phù hợp sinh viên chuyên ngành',
      isRecommended: true,
      features: [
        '1.200 AI credits / tháng',
        'Model tầng Fast + Balanced',
        'Đồng bộ đám mây 10 GB (text)',
        '200 lượt ưu tiên / giờ',
      ],
    ),
    _PlanCardData(
      id: 'student_max',
      name: 'Student Max',
      price: r'$12',
      originalPrice: r'$30',
      subtitle: 'Nghiên cứu & luận văn dung lượng lớn',
      features: [
        '3.500 AI credits / tháng',
        'Full 3 tầng: Fast + Balanced + Reasoning',
        'Đồng bộ đám mây 50 GB (text)',
        '500 lượt ưu tiên / giờ',
      ],
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.school_rounded, size: 22, color: cs.primary),
            const SizedBox(width: 8),
            Text(
              'Gói Student',
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(
                color: cs.secondaryContainer,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                'Ưu đãi học sinh • sinh viên',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: cs.onSecondaryContainer,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, constraints) {
            final crossCount = constraints.maxWidth >= 820
                ? 3
                : constraints.maxWidth >= 560
                    ? 2
                    : 1;
            return GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _studentTiers.length,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossCount,
                crossAxisSpacing: 16,
                mainAxisSpacing: 16,
                mainAxisExtent: 312,
              ),
              itemBuilder: (context, index) {
                final tier = _studentTiers[index];
                final isCurrent = tier.id == activePlanId;
                return _buildCard(context, theme, cs, tier, isCurrent);
              },
            );
          },
        ),
      ],
    );
  }

  Widget _buildCard(
    BuildContext context,
    ThemeData theme,
    ColorScheme cs,
    _PlanCardData tier,
    bool isCurrent,
  ) {
    final borderColor = isCurrent
        ? M3ETokens.vaultSafeEmerald
        : tier.isRecommended
            ? cs.primary
            : cs.outlineVariant.withValues(alpha: 0.32);

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: tier.isRecommended
            ? cs.secondaryContainer.withValues(alpha: 0.35)
            : cs.surfaceContainer,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: borderColor,
          width: (tier.isRecommended || isCurrent) ? 1.5 : 0.8,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  tier.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (isCurrent)
                _pill('Hiện tại', M3ETokens.vaultSafeEmerald.withValues(alpha: 0.16), M3ETokens.vaultSafeEmerald)
              else if (tier.isRecommended)
                _pill('Phổ biến', cs.primaryContainer, cs.onPrimaryContainer),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                tier.price,
                style: theme.textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                  color: cs.onSurface,
                ),
              ),
              Text(
                ' / tháng',
                style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              ),
              if (tier.originalPrice != null) ...[
                const SizedBox(width: 8),
                Text(
                  tier.originalPrice!,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                    decoration: TextDecoration.lineThrough,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 4),
          Text(
            tier.subtitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: tier.features
                  .map(
                    (f) => Padding(
                      padding: const EdgeInsets.only(bottom: 7),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Icon(Icons.check_rounded, size: 16, color: cs.primary),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              f,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurface),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                  .toList(),
            ),
          ),
          SizedBox(
            width: double.infinity,
            child: isCurrent
                ? OutlinedButton(
                    onPressed: null,
                    style: OutlinedButton.styleFrom(shape: const StadiumBorder()),
                    child: const Text('Đang sử dụng'),
                  )
                : FilledButton(
                    onPressed: () {
                      if (!isLoggedIn) {
                        AppSnackBar.info(
                          context,
                          'Vui lòng đăng nhập trong Cài đặt trước khi đăng ký ${tier.name}.',
                        );
                        return;
                      }
                      AppSnackBar.info(
                        context,
                        'Xác minh email sinh viên & cổng thanh toán cho ${tier.name} đang được hoàn thiện.',
                      );
                    },
                    style: FilledButton.styleFrom(shape: const StadiumBorder()),
                    child: Text('Đăng ký ${tier.name}'),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _pill(String label, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: fg),
      ),
    );
  }
}
