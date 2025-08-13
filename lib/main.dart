import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Опционально: включаем дебаг WebView на Android
  if (Platform.isAndroid) {
    await InAppWebViewController.setWebContentsDebuggingEnabled(true);
  }

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    const neonCyan = Color(0xFF00FFF5);

    return MaterialApp(
      debugShowCheckedModeBanner: false,

      theme: ThemeData(
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: neonCyan,
          brightness: Brightness.dark,
        ),
        scaffoldBackgroundColor: Colors.black,
        useMaterial3: true,
      ),
      home: const RetroWebScreen(),
    );
  }
}
class RetroWebScreen extends StatefulWidget {
  const RetroWebScreen({Key? key}) : super(key: key);

  @override
  State<RetroWebScreen> createState() => _RetroWebScreenState();
}

class _RetroWebScreenState extends State<RetroWebScreen>
    with SingleTickerProviderStateMixin {
  InAppWebViewController? _controller;
  late final PullToRefreshController _pullToRefreshController;

  bool _isLoading = true;
  int _progress = 0;

  late final AnimationController _glowController;

  @override
  void initState() {
    super.initState();

    _pullToRefreshController = PullToRefreshController(
      settings:  PullToRefreshSettings(color: Color(0xFF00FFF5)),
      onRefresh: () async {
        if (Platform.isAndroid) {
          await _controller?.reload();
        } else if (Platform.isIOS) {
          final url = await _controller?.getUrl();
          if (url != null) {
            await _controller?.loadUrl(urlRequest: URLRequest(url: url));
          } else {
            await _controller?.reload();
          }
        }
      },
    );

    _glowController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _glowController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final uri = WebUri('https://ww.myappdom.click/');

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: [
            InAppWebView(
              initialUrlRequest: URLRequest(url: uri),
              initialSettings:  InAppWebViewSettings(
                javaScriptEnabled: true,
                allowsInlineMediaPlayback: true,
                mediaPlaybackRequiresUserGesture: false,
                isInspectable: true,
              ),
              pullToRefreshController: _pullToRefreshController,
              onWebViewCreated: (controller) {
                _controller = controller;
              },
              onLoadStart: (controller, url) {
                setState(() => _isLoading = true);
              },
              onLoadStop: (controller, url) {
                _pullToRefreshController.endRefreshing();
                setState(() {
                  _isLoading = false;
                  _progress = 100;
                });
              },
              onLoadError: (controller, url, code, message) {
                _pullToRefreshController.endRefreshing();
                setState(() => _isLoading = false);
              },
              onProgressChanged: (controller, progress) {
                if (progress == 100) _pullToRefreshController.endRefreshing();
                setState(() {
                  _progress = progress;
                  _isLoading = progress < 100;
                });
              },
            ),

            // Неоновая верхняя полоса прогресса
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: AnimatedOpacity(
                opacity: _isLoading ? 1 : 0,
                duration: const Duration(milliseconds: 250),
                child: LinearProgressIndicator(
                  minHeight: 3,
                  value: _isLoading ? (_progress / 100).clamp(0, 1).toDouble() : 0,
                  color: const Color(0xFF00FFF5),
                  backgroundColor: const Color(0x3300FFF5),
                ),
              ),
            ),

            // Оверлей с неоновым Retro-лоадером
            if (_isLoading)
              Positioned.fill(
                child: Container(
                  color: Colors.black,
                  child: Center(
                    child: _NeonRetroLoader(
                      animation: _glowController,
                      progress: _progress / 100,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _NeonRetroLoader extends StatelessWidget {
  const _NeonRetroLoader({
    required this.animation,
    required this.progress,
  });

  final Animation<double> animation;
  final double progress;

  @override
  Widget build(BuildContext context) {
    const neonCyan = Color(0xFF00FFF5);
    const neonPink = Color(0xFFFF2D95);

    return AnimatedBuilder(
      animation: animation,
      builder: (context, _) {
        final t = (math.sin(animation.value * 2 * math.pi) + 1) / 2; // 0..1
        final glow = 8.0 + 24.0 * t;

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Светящийся “ретро”-круг с текстом Retro
            Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: neonCyan.withOpacity(0.85), width: 2),
                boxShadow: [
                  BoxShadow(
                    color: neonCyan.withOpacity(0.75),
                    blurRadius: glow,
                    spreadRadius: 1,
                  ),
                  BoxShadow(
                    color: neonPink.withOpacity(0.45),
                    blurRadius: glow * 1.2,
                    spreadRadius: 1,
                  ),
                ],
                gradient: SweepGradient(
                  colors: [
                    neonCyan.withOpacity(0.0),
                    neonCyan.withOpacity(0.95),
                    neonPink.withOpacity(0.95),
                    neonCyan.withOpacity(0.0),
                  ],
                  stops: const [0.0, 0.45, 0.75, 1.0],
                  transform: GradientRotation(animation.value * 2 * math.pi),
                ),
              ),
              child: Center(
                child: Text(
                  'Retro',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.2,
                    color: Colors.white,
                    shadows: [
                      Shadow(color: neonCyan.withOpacity(0.95), blurRadius: glow),
                      Shadow(color: neonPink.withOpacity(0.7), blurRadius: glow * 1.3),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 18),
            // Неоновый индикатор прогресса
            SizedBox(
              width: 160,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: progress.clamp(0, 1),
                  minHeight: 6,
                  color: neonCyan,
                  backgroundColor: const Color(0x3300FFF5),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}