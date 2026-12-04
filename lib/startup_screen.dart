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
  static const _background = Color(0xFF08090B);
  static const _tagline = 'RIDE  •  EXPLORE  •  NAVIGATE';

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2800),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          Future<void>.delayed(const Duration(milliseconds: 450), () {
            if (!mounted) return;
            Navigator.of(context).pushReplacement(
              PageRouteBuilder<void>(
                pageBuilder: (context, animation, secondaryAnimation) =>
                    widget.destinationBuilder(context),
                transitionsBuilder:
                    (context, animation, secondaryAnimation, child) {
                  return FadeTransition(opacity: animation, child: child);
                },
                transitionDuration: const Duration(milliseconds: 550),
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

  double _clamp(double value) => value.clamp(0.0, 1.0).toDouble();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _background,
      body: SafeArea(
        child: Center(
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, child) {
              final progress = Curves.easeInOutCubic.transform(
                _clamp(_controller.value / 0.78),
              );
              final glowOpacity = _clamp(
                (_controller.value - 0.48) / 0.22,
              );
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 22),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: double.infinity,
                      child: ShaderMask(
                        blendMode: BlendMode.dstIn,
                        shaderCallback: (bounds) {
                          final edge = progress.clamp(0.015, 1.0);
                          final softEdge = (edge + 0.075).clamp(0.0, 1.0);
                          return LinearGradient(
                            begin: Alignment.centerLeft,
                            end: Alignment.centerRight,
                            colors: const [
                              Colors.white,
                              Colors.white,
                              Colors.transparent,
                              Colors.transparent,
                            ],
                            stops: [0.0, edge, softEdge, 1.0],
                          ).createShader(bounds);
                        },
                        child: Image.asset(
                          'assets/icon.png',
                          fit: BoxFit.contain,
                        ),
                      ),
                    ),
                    const SizedBox(height: 26),
                    Opacity(
                      opacity: glowOpacity,
                      child: Container(
                        height: 1,
                        width: 190,
                        decoration: BoxDecoration(
                          color: _gold,
                          boxShadow: [
                            BoxShadow(
                              color: _gold.withOpacity(0.75),
                              blurRadius: 16,
                              spreadRadius: 1,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: List.generate(_tagline.length, (index) {
                        final start = 0.62 + index * 0.008;
                        final opacity = Curves.easeOut.transform(
                          _clamp((_controller.value - start) / 0.16),
                        );
                        return Opacity(
                          opacity: opacity,
                          child: Text(
                            _tagline[index],
                            style: TextStyle(
                              color: index.isEven
                                  ? Colors.white70
                                  : _gold,
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 1.3,
                            ),
                          ),
                        );
                      }),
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
