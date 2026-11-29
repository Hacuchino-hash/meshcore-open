import 'package:flutter/material.dart';

import '../theme/mesh_theme.dart';

/// The NodakMesh "section-road grid": a faint one-mile square grid, like the
/// section roads seen from the air over the Dakota prairie, with one wheat
/// gold node at a crossing. Drawn behind [child]; static, no animation.
///
/// Use it sparingly (the connect screen's empty state), never behind lists.
class SectionRoadGrid extends StatelessWidget {
  final Widget child;

  const SectionRoadGrid({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeSemantics(
          child: RepaintBoundary(
            child: CustomPaint(
              painter: _SectionRoadPainter(
                line: scheme.outline,
                node: dark ? MeshPalette.wheat : MeshPalette.lightWheat,
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class _SectionRoadPainter extends CustomPainter {
  final Color line;
  final Color node;

  const _SectionRoadPainter({required this.line, required this.node});

  static const double _spacing = 64;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final center = size.center(Offset.zero);
    // Fade the roads out toward the edges so the grid frames the content
    // instead of filling the screen.
    final radius = size.shortestSide * 0.75;
    final paint = Paint()
      ..strokeWidth = 1
      ..shader = RadialGradient(
        colors: [line.withValues(alpha: 0.55), line.withValues(alpha: 0)],
      ).createShader(Rect.fromCircle(center: center, radius: radius));

    final startX = center.dx - (center.dx / _spacing).ceil() * _spacing;
    for (var x = startX; x <= size.width; x += _spacing) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    final startY = center.dy - (center.dy / _spacing).ceil() * _spacing;
    for (var y = startY; y <= size.height; y += _spacing) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }

    final crossing = center + const Offset(_spacing, -2 * _spacing);
    canvas.drawCircle(crossing, 3.5, Paint()..color = node);
  }

  @override
  bool shouldRepaint(_SectionRoadPainter old) =>
      old.line != line || old.node != node;
}
