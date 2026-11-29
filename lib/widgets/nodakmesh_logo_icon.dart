import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The NodakMesh logo (the hexagon mesh from nodakmesh.org) drawn in one
/// colour, so it can stand in for an [Icon]: it takes its size and colour
/// from the surrounding [IconTheme] (the navigation bar's selected and
/// unselected colours, for example).
class NodakMeshLogoIcon extends StatelessWidget {
  final double? size;
  final Color? color;

  const NodakMeshLogoIcon({super.key, this.size, this.color});

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    final s = size ?? theme.size ?? 24;
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: s,
        child: CustomPaint(
          painter: _LogoPainter(color ?? theme.color ?? Colors.black),
        ),
      ),
    );
  }
}

class _LogoPainter extends CustomPainter {
  final Color color;

  _LogoPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    // The website's artwork is 512 units with the outer hexagon from 32 to
    // 480; scale it so the hexagon and its stroke fill the icon box like a
    // Material icon.
    final scale = size.width / 484;
    canvas.translate(-14 * scale, -14 * scale);
    Offset p(double x, double y) => Offset(x * scale, y * scale);
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    final fill = Paint()..color = color;

    final outer = Path()
      ..moveTo(256 * scale, 32 * scale)
      ..lineTo(448 * scale, 144 * scale)
      ..lineTo(448 * scale, 368 * scale)
      ..lineTo(256 * scale, 480 * scale)
      ..lineTo(64 * scale, 368 * scale)
      ..lineTo(64 * scale, 144 * scale)
      ..close();
    canvas.drawPath(outer, stroke..strokeWidth = math.max(1.5, 36 * scale));

    const inner = [
      (256.0, 96.0),
      (384.0, 168.0),
      (384.0, 312.0),
      (256.0, 384.0),
      (128.0, 312.0),
      (128.0, 168.0),
    ];
    stroke.strokeWidth = math.max(1.2, 24 * scale);
    for (final (x, y) in inner) {
      canvas.drawLine(p(256, 256), p(x, y), stroke);
      canvas.drawCircle(p(x, y), 30 * scale, fill);
    }
    canvas.drawCircle(p(256, 256), 48 * scale, fill);
  }

  @override
  bool shouldRepaint(_LogoPainter old) => old.color != color;
}
