import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import '../main.dart';
import '../services/theme_manager.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final List<_FireSootParticle> _particles = [];
  final math.Random _rng = math.Random();
  Duration _lastTick = Duration.zero;
  double _elapsedSec = 0.0;

  @override
  void initState() {
    super.initState();
    // Pre-populate a dense bed of rising blue fire & soot particles across all ages
    // so the fire is already alive on frame 0.
    for (int i = 0; i < 125; i++) {
      _particles.add(_spawnParticle(initialAge: _rng.nextDouble()));
    }

    _ticker = createTicker((elapsed) {
      final dt = _lastTick == Duration.zero
          ? 0.016
          : ((elapsed - _lastTick).inMicroseconds / 1000000.0).clamp(0.0, 0.05);
      _lastTick = elapsed;
      _elapsedSec += dt;

      for (int i = 0; i < _particles.length; i++) {
        final p = _particles[i];
        p.age += dt * p.riseRate;
        p.angle += dt * p.spinSpeed;
        p.tumblePhase += dt * p.tumbleSpeed;
        if (p.age >= 1.0) {
          _particles[i] = _spawnParticle(initialAge: 0.0);
        }
      }
      if (mounted) {
        setState(() {});
      }
    })..start();

    Future.delayed(const Duration(milliseconds: 1850), () {
      if (mounted) {
        Navigator.of(context).pushReplacement(
          PageRouteBuilder(
            pageBuilder: (_, __, ___) => const MainNavigationShell(),
            transitionDuration: const Duration(milliseconds: 550),
            transitionsBuilder: (_, animation, __, child) {
              return FadeTransition(opacity: animation, child: child);
            },
          ),
        );
      }
    });
  }

  _FireSootParticle _spawnParticle({required double initialAge}) {
    final isMicroSpark = _rng.nextDouble() < 0.28;
    // Build a jagged 4-to-6 vertex carbon-soot flake polygon normalized around (0,0)
    final sides = isMicroSpark ? 4 : (4 + _rng.nextInt(3));
    final aspect = isMicroSpark ? (0.7 + _rng.nextDouble() * 0.5) : (0.55 + _rng.nextDouble() * 0.9);
    final vertices = List<Offset>.generate(sides, (idx) {
      final baseTheta = (idx / sides) * math.pi * 2.0;
      final jitterTheta = baseTheta + (_rng.nextDouble() - 0.5) * 0.35;
      final r = 0.65 + _rng.nextDouble() * 0.55;
      return Offset(math.cos(jitterTheta) * r * aspect, math.sin(jitterTheta) * r);
    });

    return _FireSootParticle(
      xNorm: _rng.nextDouble(),
      age: initialAge,
      riseRate: isMicroSpark
          ? (0.42 + _rng.nextDouble() * 0.38)
          : (0.24 + _rng.nextDouble() * 0.30),
      maxHeightFactor: isMicroSpark
          ? (0.22 + _rng.nextDouble() * 0.34)
          : (0.34 + _rng.nextDouble() * 0.44),
      baseSize: isMicroSpark
          ? (1.6 + _rng.nextDouble() * 1.8)
          : (2.8 + _rng.nextDouble() * 4.4),
      swayAmp: 8.0 + _rng.nextDouble() * 24.0,
      swayFreq: 2.2 + _rng.nextDouble() * 3.4,
      swayPhase: _rng.nextDouble() * math.pi * 2.0,
      driftX: (_rng.nextDouble() - 0.5) * 28.0,
      angle: _rng.nextDouble() * math.pi * 2.0,
      spinSpeed: (_rng.nextBool() ? 1.0 : -1.0) * (1.8 + _rng.nextDouble() * 5.2),
      tumblePhase: _rng.nextDouble() * math.pi * 2.0,
      tumbleSpeed: 2.0 + _rng.nextDouble() * 4.5,
      isMicroSpark: isMicroSpark,
      vertices: vertices,
    );
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: ThemeManager.overlayStyleFor(true),
      child: Scaffold(
        backgroundColor: const Color(0xFF05080E),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Blue Fire Base, Neon Glow & Rotating Carbon-Soot Particles
          RepaintBoundary(
            child: CustomPaint(
              painter: _BlueFirePainter(
                particles: _particles,
                elapsedSec: _elapsedSec,
              ),
              size: Size.infinite,
            ),
          ),

          // Centered Flare Emblem & Wordmark
          Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Spacer(flex: 5),
                Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF0EA5E9).withValues(alpha: 0.24),
                        blurRadius: 48,
                        spreadRadius: 6,
                      ),
                    ],
                  ),
                  child: Image.asset(
                    'assets/flame_symbol.png',
                    width: 118,
                    height: 118,
                    fit: BoxFit.contain,
                  ),
                ),
                const SizedBox(height: 22),
                Text(
                  'flare',
                  style: ThemeManager.displayHeadingStyle(
                    fontSize: 38,
                    color: Colors.white,
                    letterSpacing: 1.5,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Offline Messaging',
                  style: GoogleFonts.outfit(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: Colors.white54,
                    letterSpacing: 2.0,
                  ),
                ),
                const Spacer(flex: 6),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }
}

class _FireSootParticle {
  final double xNorm;
  double age;
  final double riseRate;
  final double maxHeightFactor;
  final double baseSize;
  final double swayAmp;
  final double swayFreq;
  final double swayPhase;
  final double driftX;
  double angle;
  final double spinSpeed;
  double tumblePhase;
  final double tumbleSpeed;
  final bool isMicroSpark;
  final List<Offset> vertices;

  _FireSootParticle({
    required this.xNorm,
    required this.age,
    required this.riseRate,
    required this.maxHeightFactor,
    required this.baseSize,
    required this.swayAmp,
    required this.swayFreq,
    required this.swayPhase,
    required this.driftX,
    required this.angle,
    required this.spinSpeed,
    required this.tumblePhase,
    required this.tumbleSpeed,
    required this.isMicroSpark,
    required this.vertices,
  });
}

class _BlueFirePainter extends CustomPainter {
  final List<_FireSootParticle> particles;
  final double elapsedSec;

  _BlueFirePainter({
    required this.particles,
    required this.elapsedSec,
  });

  static Color _colorForAge(double age) {
    // Hot blazing blueish-white & electric cyan-blue at the base ->
    // vibrant neon blue mid-flame -> duller, darker slate-navy blue carbon soot as it rises
    if (age < 0.14) {
      return Color.lerp(const Color(0xFFEAF9FF), const Color(0xFF38BDF8), age / 0.14)!;
    } else if (age < 0.42) {
      return Color.lerp(const Color(0xFF38BDF8), const Color(0xFF0284C7), (age - 0.14) / 0.28)!;
    } else if (age < 0.72) {
      return Color.lerp(const Color(0xFF0284C7), const Color(0xFF1E3A8A), (age - 0.42) / 0.30)!;
    } else {
      return Color.lerp(const Color(0xFF1E3A8A), const Color(0xFF0F1B3D), (age - 0.72) / 0.28)!;
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    if (w <= 0 || h <= 0) return;

    final pulse = 0.92 + 0.08 * math.sin(elapsedSec * 7.5);
    final slowBreath = 0.90 + 0.10 * math.sin(elapsedSec * 3.1 + 1.1);

    // 1. Wide Ambient Neon Fire Atmosphere Rising from the Straight Bottom Base
    final outerGlowHeight = h * 0.40;
    final outerGlowRect = Rect.fromLTWH(0, h - outerGlowHeight, w, outerGlowHeight);
    final outerGlowPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.bottomCenter,
        end: Alignment.topCenter,
        colors: [
          Color.fromRGBO(56, 189, 248, 0.34 * slowBreath),
          Color.fromRGBO(14, 165, 233, 0.18 * slowBreath),
          Color.fromRGBO(29, 78, 216, 0.07 * slowBreath),
          Colors.transparent,
        ],
        stops: const [0.0, 0.24, 0.58, 1.0],
      ).createShader(outerGlowRect);
    canvas.drawRect(outerGlowRect, outerGlowPaint);

    // 2. Intense Lower Neon Band Right Above the Straight Base
    final innerGlowHeight = h * 0.12;
    final innerGlowRect = Rect.fromLTWH(0, h - innerGlowHeight, w, innerGlowHeight);
    final innerGlowPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.bottomCenter,
        end: Alignment.topCenter,
        colors: [
          Color.fromRGBO(186, 238, 255, 0.58 * pulse),
          Color.fromRGBO(34, 211, 238, 0.30 * pulse),
          Colors.transparent,
        ],
        stops: const [0.0, 0.35, 1.0],
      ).createShader(innerGlowRect);
    canvas.drawRect(innerGlowRect, innerGlowPaint);

    // 3. Rotating Blue Fire & Cooling Carbon-Soot Particles
    final glowPaint = Paint()..style = PaintingStyle.fill;
    final corePaint = Paint()..style = PaintingStyle.fill;
    final path = Path();

    for (final p in particles) {
      final a = p.age.clamp(0.0, 1.0);
      // Slight upward acceleration then thermal drag near peak
      final riseCurve = math.pow(a, 0.88).toDouble();
      final y = h - 3.0 - (riseCurve * h * p.maxHeightFactor);
      final sway = math.sin(elapsedSec * p.swayFreq + p.swayPhase + a * 5.0) *
          p.swayAmp *
          (0.25 + a * 0.95);
      final x = (p.xNorm * w) + sway + (p.driftX * a);

      // Fade in instantaneously from the straight base, then fade out cleanly as soot cools
      final alpha = a < 0.05
          ? (a / 0.05)
          : (1.0 - math.pow((a - 0.05) / 0.95, 1.65).toDouble()).clamp(0.0, 1.0);
      if (alpha <= 0.01) continue;

      final color = _colorForAge(a);
      // Particles subtly expand/flatten or shrink as they burn & cool
      final sizeScale = p.isMicroSpark
          ? (1.0 - a * 0.55)
          : (0.85 + 0.35 * math.sin(a * math.pi)) * (1.0 - a * 0.35);
      final radius = (p.baseSize * sizeScale).clamp(0.9, 9.0);

      // 3D carbon-flake tumbling foreshortening along one axis
      final tumbleScaleX = 0.38 + 0.62 * math.cos(p.tumblePhase).abs();

      // Neon halo around hot & mid-flame particles (strongest near base, dims as they cool)
      final glowStrength = ((1.0 - a * 1.15).clamp(0.0, 1.0)) * alpha;
      if (glowStrength > 0.04) {
        final haloColor = Color.lerp(const Color(0xFF38BDF8), const Color(0xFF1D4ED8), a)!;
        glowPaint
          ..color = haloColor.withValues(alpha: (p.isMicroSpark ? 0.55 : 0.42) * glowStrength)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, radius * 1.9 + 2.5);
        canvas.drawCircle(Offset(x, y), radius * 1.55, glowPaint);
      }

      // Draw rotated jagged carbon-soot flake core
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(p.angle);
      canvas.scale(tumbleScaleX, 1.0);

      path.reset();
      for (int v = 0; v < p.vertices.length; v++) {
        final vx = p.vertices[v].dx * radius;
        final vy = p.vertices[v].dy * radius;
        if (v == 0) {
          path.moveTo(vx, vy);
        } else {
          path.lineTo(vx, vy);
        }
      }
      path.close();

      corePaint.color = color.withValues(alpha: alpha * (p.isMicroSpark ? 0.98 : 0.92));
      canvas.drawPath(path, corePaint);

      // Hot inner blueish-white glint on particles right near the base
      if (a < 0.22) {
        final hotAlpha = ((1.0 - a / 0.22) * alpha * 0.85).clamp(0.0, 1.0);
        corePaint.color = const Color(0xFFF0FAFF).withValues(alpha: hotAlpha);
        canvas.drawCircle(Offset.zero, radius * 0.42, corePaint);
      }
      canvas.restore();
    }

    // 4. Straight Bright Blueish-White Fire Base Along the Very Bottom Edge + Neon Halo
    final baseNeonHaloPaint = Paint()
      ..color = const Color(0xFF38BDF8).withValues(alpha: 0.85 * pulse)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18.0);
    canvas.drawRect(Rect.fromLTWH(-12, h - 10, w + 24, 16), baseNeonHaloPaint);

    final baseMidGlowPaint = Paint()
      ..color = const Color(0xFFBAE6FD).withValues(alpha: 0.92 * pulse)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7.0);
    canvas.drawRect(Rect.fromLTWH(-8, h - 6, w + 16, 10), baseMidGlowPaint);

    // Crisp straight blueish-white hot base line right at the bottom edge
    final straightBaseRect = Rect.fromLTWH(0, h - 4.0, w, 4.0);
    final straightBasePaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.bottomCenter,
        end: Alignment.topCenter,
        colors: [
          Color(0xFFF5FCFF), // Brilliant blueish-white core
          Color(0xFFD8F3FF),
          Color(0xFF7DD3FC),
        ],
      ).createShader(straightBaseRect);
    canvas.drawRect(straightBaseRect, straightBasePaint);
  }

  @override
  bool shouldRepaint(covariant _BlueFirePainter oldDelegate) => true;
}
