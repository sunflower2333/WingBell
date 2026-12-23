import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// The launcher artwork without its background. The feather slit is transparent.
class FeatherBell extends StatelessWidget {
  const FeatherBell({super.key, required this.size});
  final double size;

  @override
  Widget build(BuildContext context) => SvgPicture.asset(
    'assets/ui/feather-bell.svg',
    width: size,
    height: size,
    excludeFromSemantics: true,
    colorFilter: ColorFilter.mode(
      Theme.of(context).colorScheme.primary.withValues(alpha: 0.90),
      BlendMode.srcIn,
    ),
  );
}
