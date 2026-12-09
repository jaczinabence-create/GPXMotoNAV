import 'package:flutter/material.dart';

const Color racingGold = Color(0xFFD4AF37);
const Color racingBronze = Color(0xFF8B6B2E);
const Color racingRed = Color(0xFF9E3434);
const Color racingPanel = Color(0xFF151A20);
const Color racingBorder = Color(0xFF343B45);

class RacingStripe extends StatelessWidget {
  const RacingStripe({super.key, this.width = 150, this.height = 5});
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: width,
        height: height,
        child: CustomPaint(painter: _RacingStripePainter()),
      );
}

class _RacingStripePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    const colors = <Color>[racingGold, racingBronze, racingRed, Color(0xFF424A55)];
    const widths = <double>[0.43, 0.20, 0.13, 0.24];
    var x = 0.0;
    for (var i = 0; i < colors.length; i++) {
      final w = size.width * widths[i];
      final path = Path()
        ..moveTo(x + size.height * 0.8, 0)
        ..lineTo(x + w, 0)
        ..lineTo(x + w - size.height * 0.8, size.height)
        ..lineTo(x, size.height)
        ..close();
      canvas.drawPath(path, Paint()..color = colors[i]);
      x += w;
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class RacingPageHeader extends StatelessWidget {
  const RacingPageHeader({
    super.key,
    required this.eyebrow,
    required this.title,
    this.subtitle,
    this.horizontalPadding = 18,
  });

  final String eyebrow;
  final String title;
  final String? subtitle;
  final double horizontalPadding;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(horizontalPadding, 18, horizontalPadding, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const RacingStripe(width: 34, height: 4),
                const SizedBox(width: 9),
                Text(
                  eyebrow.toUpperCase(),
                  style: const TextStyle(
                    color: racingGold,
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 2,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              title,
              style: const TextStyle(
                color: Color(0xFFF0F1F2),
                fontSize: 25,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.2,
              ),
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 4),
              Text(subtitle!, style: const TextStyle(color: Colors.white54, fontSize: 12)),
            ],
            const SizedBox(height: 12),
            const RacingStripe(width: 188, height: 4),
          ],
        ),
      );
}
