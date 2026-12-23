import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// The transparent artwork lets the theme color show through the feather slit.
class FeatherBell extends StatelessWidget {
  const FeatherBell({super.key, required this.size});
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.primary,
          borderRadius: BorderRadius.circular(size * 0.27),
        ),
        child: Padding(
          padding: EdgeInsets.all(size * 0.09),
          child: SvgPicture.asset(
            'assets/ui/feather-bell.svg',
            excludeFromSemantics: true,
            colorFilter: ColorFilter.mode(colors.onPrimary, BlendMode.srcIn),
          ),
        ),
      ),
    );
  }
}
