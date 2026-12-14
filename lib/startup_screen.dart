import 'dart:async';

import 'package:flutter/material.dart';

class StartupScreen extends StatefulWidget {
  const StartupScreen({
    super.key,
    required this.destinationBuilder,
  });

  final WidgetBuilder destinationBuilder;

  @override
  State<StartupScreen> createState() => _StartupScreenState();
}

class _StartupScreenState extends State<StartupScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  static const _gold = Color(0xFFD4AF37);
  static const _brightGold = Color(0xFFFFE7A0);
  static const _background = Color(0xFF08090B);
  static const _tagline = 'RIDE  •  EXPLORE  •  NAVIGATE';

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3300),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          Future<void>.delayed(const Duration(milliseconds: 500), () {
            if (!mounted) return;
            Navigator.of(context).pushReplacement(
              PageRouteBuilder<void>(
                pageBuilder: (context, animation, secondaryAnimation) =>
                    widget.destinationBuilder(context),
                transitionsBuilder:
                    (context, animation, secondaryAnimation, child) {
                  return FadeTransition(opacity: animation, child: child);
                },
                transitionDuration: const Duration(milliseconds: 600),
              ),
            );
          });
        }
      });
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  double _unit(double value) => value.clamp(0.0, 1.0).toDouble();

  double _reveal(int index, int count, double start, double end) {
    final slot = (end - start) / count;
    final from = start + slot * index;
    return Curves.easeOutCubic.transform(
      _unit((_controller.value - from) / (slot * 1.65)),
    );
  }

  Widget _letters(
    String value, {
    required Color color,
    required double fontSize,
    required double start,
    required double end,
    required double spacing,
    FontWeight weight = FontWeight.w800,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(value.length, (index) {
        final reveal = _reveal(index, value.length, start, end);
        return Opacity(
          opacity: reveal,
          child: Transform.translate(
            offset: Offset(0, (1 - reveal) * 9),
            child: Text(
              value[index],
              style: TextStyle(
                color: color,
                fontSize: fontSize,
                height: 1,
                fontWeight: weight,
                letterSpacing: spacing,
                shadows: [
                  Shadow(
                    color: _gold.withOpacity(0.25 * reveal),
                    blurRadius: 15,
                  ),
                ],
              ),
            ),
          ),
        );
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _background,
      body: SafeArea(
        child: Center(
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, child) {
              final lineProgress = Curves.easeInOutCubic.transform(
                _unit((_controller.value - 0.34) / 0.28),
              );
              final taglineProgress = _unit(
                (_controller.value - 0.70) / 0.12,
              );
              final glow = _unit((_controller.value - 0.48) / 0.2);

              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    // The logo is real text, revealed character by character.
                    // No bitmap is used, so the background never has to be removed.
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        _letters(
                          'GPX',
                          color: _gold,
                          fontSize: 52,
                          start: 0.08,
                          end: 0.39,
                          spacing: 2.2,
                        ),
                        const SizedBox(width: 8),
                        _letters(
                          'motoNAV',
                          color: const Color(0xFFE9E9E9),
                          fontSize: 35,
                          start: 0.28,
                          end: 0.66,
                          spacing: 0.2,
                          weight: FontWeight.w700,
                        ),
                      ],
                    ),
                    const SizedBox(height: 25),
                    SizedBox(
                      width: 260,
                      height: 3,
                      child: Stack(
                        alignment: Alignment.centerLeft,
                        children: [
                          Container(
                            height: 1,
                            decoration: BoxDecoration(
                              color: _gold.withOpacity(0.16),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                          FractionallySizedBox(
                            widthFactor: lineProgress,
                            child: Container(
                              height: 2,
                              decoration: BoxDecoration(
                                gradient: const LinearGradient(
                                  colors: [
                                    Color(0xFF80621B),
                                    _brightGold,
                                    _gold,
                                  ],
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: _gold.withOpacity(0.75 * glow),
                                    blurRadius: 12,
                                    spreadRadius: 1,
                                  ),
                                ],
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                          if (lineProgress > 0 && lineProgress < 1)
                            Positioned(
                              left: 260 * lineProgress - 4,
                              child: Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: _brightGold,
                                  shape: BoxShape.circle,
                                  boxShadow: [
                                    BoxShadow(
                                      color: _gold.withOpacity(0.9),
                                      blurRadius: 10,
                                      spreadRadius: 2,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    Opacity(
                      opacity: taglineProgress,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: List.generate(_tagline.length, (index) {
                          final local = _unit(
                            (taglineProgress * _tagline.length - index) * 1.4,
                          );
                          return Opacity(
                            opacity: local,
                            child: Text(
                              _tagline[index],
                              style: TextStyle(
                                color: index.isEven
                                    ? Colors.white70
                                    : _gold,
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 1.25,
                              ),
                            ),
                          );
                        }),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
