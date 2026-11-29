import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// Brand heading for the drawer and About section, both on primaryContainer.
class AppHeading extends StatelessWidget {
  const AppHeading({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final foreground = theme.colorScheme.onPrimaryContainer;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SvgPicture.asset(
          'assets/valve.svg',
          width: 48,
          height: 48,
          colorFilter: ColorFilter.mode(foreground, BlendMode.srcIn),
          excludeFromSemantics: true,
        ),
        const SizedBox(height: 8),
        Text(
          'GroundPipe',
          style: theme.textTheme.headlineSmall?.copyWith(
            color: foreground,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }
}
