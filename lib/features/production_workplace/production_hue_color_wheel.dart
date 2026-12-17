import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

class HueColorWheel extends StatelessWidget {
  const HueColorWheel({
    super.key,
    required this.color,
    required this.onChanged,
  });

  final Color color;
  final ValueChanged<Color> onChanged;

  void _select(Offset position, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final delta = position - center;
    final radius = size.width / 2;
    final distance = delta.distance.clamp(0.0, radius).toDouble();
    final hue = ((delta.direction * 180 / 3.141592653589793 + 360) % 360).toDouble();
    final saturation = (distance / radius).clamp(0.12, 1.0).toDouble();
    onChanged(HSVColor.fromAHSV(1, hue, saturation, 0.92).toColor());
  }

  @override
  Widget build(BuildContext context) {
    const wheelSize = 224.0;
    return SizedBox(
      width: wheelSize,
      height: wheelSize,
      child: LayoutBuilder(
        builder: (context, constraints) => GestureDetector(
          onPanDown: (event) => _select(event.localPosition, constraints.biggest),
          onPanUpdate: (event) => _select(event.localPosition, constraints.biggest),
          child: CustomPaint(
            painter: _HueWheelPainter(color),
            size: const Size.square(wheelSize),
          ),
        ),
      ),
    );
  }
}

class _HueWheelPainter extends CustomPainter {
  const _HueWheelPainter(this.selectedColor);

  final Color selectedColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2 - 5;
    final rect = Rect.fromCircle(center: center, radius: radius);
    final huePaint = Paint()
      ..shader = const SweepGradient(
        colors: [
          Color(0xFFFF0000),
          Color(0xFFFFFF00),
          Color(0xFF00FF00),
          Color(0xFF00FFFF),
          Color(0xFF0000FF),
          Color(0xFFFF00FF),
          Color(0xFFFF0000),
        ],
      ).createShader(rect);
    canvas.drawCircle(center, radius, huePaint);
    final saturationPaint = Paint()
      ..shader = RadialGradient(
        colors: [Colors.white, Colors.white.withValues(alpha: 0)],
      ).createShader(rect);
    canvas.drawCircle(center, radius, saturationPaint);

    final hsv = HSVColor.fromColor(selectedColor);
    final angle = hsv.hue * math.pi / 180;
    final markerRadius = radius * hsv.saturation;
    final marker = center + Offset(
      markerRadius * math.cos(angle),
      markerRadius * math.sin(angle),
    );
    canvas.drawCircle(
      marker,
      10,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
    canvas.drawCircle(marker, 7, Paint()..color = selectedColor);
  }

  @override
  bool shouldRepaint(covariant _HueWheelPainter oldDelegate) =>
      oldDelegate.selectedColor != selectedColor;
}
