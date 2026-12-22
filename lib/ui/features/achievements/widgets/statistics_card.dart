import 'package:flutter/material.dart';

import '../../../core/theme/gt_tokens.dart';

class StatisticsCard extends StatelessWidget {
  const StatisticsCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(GtSpacing.s4),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  static Color backgroundOf(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
      ? context.gtColors.surface
      : GtPalette.navigationBackground;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: padding,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: backgroundOf(context),
      borderRadius: const BorderRadius.all(Radius.circular(6)),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(
            alpha: Theme.of(context).brightness == Brightness.dark ? .24 : .09,
          ),
          offset: const Offset(0, 2),
          blurRadius: 4,
        ),
      ],
    ),
    child: child,
  );
}
