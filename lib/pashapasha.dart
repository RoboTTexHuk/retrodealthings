import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:appsflyer_sdk/appsflyer_sdk.dart' show AppsFlyerOptions, AppsflyerSdk;
import 'package:device_info_plus/device_info_plus.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodCall, MethodChannel;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:timezone/data/latest.dart' as timezone_data;
import 'package:timezone/timezone.dart' as timezone;
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import 'main.dart' show MainClass, WebViewPage, QuantumPortalView, PortalScreen, VortexGate, EntryPortal;

// --- FCM BG HANDLER ---
@pragma('vm:entry-point')
Future<void> omegaBgHook(RemoteMessage alphaMsg) async {
  print("Message ID: ${alphaMsg.messageId}");
  print("Message Data: ${alphaMsg.data}");
}

// --- ROOT WIDGET ---
class HyperRouteShell extends StatefulWidget with WidgetsBindingObserver {
  String seedUrl;
  HyperRouteShell(this.seedUrl, {super.key});

  @override
  State<HyperRouteShell> createState() => _HyperRouteShellState(seedUrl);
}

class _HyperRouteShellState extends State<HyperRouteShell> with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  _HyperRouteShellState(this._entryUrl);

  // WebView controller
  late InAppWebViewController _web;

  // Device/app/meta
  String? _fcmToken;
  String? _deviceId;
  String? _sessionId;
  String? _platformName;
  String? _osVersion;
  String? _appVersion;
  bool _pushAllowed = true;
  bool _busyFlag = false;

  String _entryUrl;
  DateTime? _pausedAt;

  // External platform rules
  final Set<String> _xHosts = {
    't.me', 'telegram.me', 'telegram.dog',
    'wa.me', 'api.whatsapp.com', 'chat.whatsapp.com',
    'bnl.com', 'www.bnl.com',
  };
  final Set<String> _xSchemes = {'tg', 'telegram', 'whatsapp', 'bnl'};

  // AppsFlyer
  AppsflyerSdk? _af;
  String _afUid = "";
  String _afPayload = "";

  // Loader (Neon)
  late final AnimationController _animCtrl;
  double _loaderProgress = 0.0;
  bool _showOverlayLoader = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    // Loader init
    _animCtrl = AnimationController(vsync: this, duration: const Duration(seconds: 2))..repeat();
    _advanceLoader();

    FirebaseMessaging.onBackgroundMessage(omegaBgHook);

    _wireAppsFlyer();
    _wireNotificationTapChannel();
    _initFcm();
    _collectDeviceAppInfo();

    _wireFcmForegroundHandlers();

    // отложенные действия
    Future.delayed(const Duration(seconds: 2), () {
      // placeholder для трекинга
    });
    Future.delayed(const Duration(seconds: 6), () {
     // _emitRawJsonToJs();
    });

    // фоновая подстраховка выключения лоадера
    Future.delayed(const Duration(seconds: 9), () {
      if (mounted) {
        setState(() => _showOverlayLoader = false);
      }
    });
  }

  Future<void> _advanceLoader() async {
    while (mounted && _showOverlayLoader) {
      await Future.delayed(const Duration(milliseconds: 120));
      setState(() {
        if (_loaderProgress < 0.9) {
          _loaderProgress = (_loaderProgress + 0.04).clamp(0.0, 0.9);
        }
      });
    }
  }

  void _wireFcmForegroundHandlers() {
    FirebaseMessaging.onMessage.listen((RemoteMessage m) {
      if (m.data['uri'] != null) {
        _jumpToUri(m.data['uri'].toString());
      } else {
        _fallbackToSeed();
      }
    });

    FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage m) {
      if (m.data['uri'] != null) {
        _jumpToUri(m.data['uri'].toString());
      } else {
        _fallbackToSeed();
      }
    });
  }

  void _jumpToUri(String uri) async {
    if (_web != null) {
      await _web.loadUrl(urlRequest: URLRequest(url: WebUri(uri)));
    }
  }

  void _fallbackToSeed() async {
    Future.delayed(const Duration(seconds: 3), () {
      if (_web != null) {
        _web.loadUrl(urlRequest: URLRequest(url: WebUri(_entryUrl)));
      }
    });
  }

  Future<void> _initFcm() async {
    FirebaseMessaging fcm = FirebaseMessaging.instance;
    await fcm.requestPermission(alert: true, badge: true, sound: true);
    _fcmToken = await fcm.getToken();
  }

  void _wireAppsFlyer() {
    final AppsFlyerOptions opts = AppsFlyerOptions(
      afDevKey: "qsBLmy7dAXDQhowM8V3ca4",
      appId: "6749950299",
      showDebug: true,
    );
    _af = AppsflyerSdk(opts);
    _af?.initSdk(
      registerConversionDataCallback: true,
      registerOnAppOpenAttributionCallback: true,
      registerOnDeepLinkingCallback: true,
    );
    _af?.startSDK(
      onSuccess: () => print("AppsFlyer OK"),
      onError: (int code, String message) => print("AppsFlyer Error: $code $message"),
    );
    _af?.onInstallConversionData((data) {
      setState(() {
        _afPayload = data.toString();
        // Не меняю ключи строк — вы просили
        _afUid = data['payload']?['af_status']?.toString() ?? _afUid;
      });
    });
    _af?.getAppsFlyerUID().then((id) {
      setState(() {
        _afUid = id.toString();
      });
    });
  }

  Future<void> _emitRawJsonToJs() async {
    print("Conversion Data: $_afPayload");

    final Map<String, dynamic> body = {
      "content": {
        "af_data": "$_afPayload",
        "af_id": "$_afUid",
        "fb_app_name": "amonjong",
        "app_name": "amonjong",
        "deep": null,
        "bundle_identifier": "com.amonjongtwostones.famojing.stonesamong.amonjongtwostones",
        "app_version": "1.0.0",
        "apple_id": "6748683192",
        "device_id": _deviceId ?? "default_device_id",
        "instance_id": _sessionId ?? "default_instance_id",
        "platform": _platformName ?? "unknown_platform",
        "os_version": _osVersion ?? "default_os_version",
        "app_version": _appVersion ?? "default_app_version",
        "language": _osVersion ?? "en",
        "timezone": _appVersion ?? "UTC",
        "push_enabled": _pushAllowed,
        "useruid": "$_afUid",
      },
    };

    final str = jsonEncode(body);
    print("My JSON Data: $str");

    if (_web != null) {
      await _web.evaluateJavascript(
        source: "sendRawData(${jsonEncode(str)});",
      );
    }

    if (mounted) setState(() => _showOverlayLoader = false);
  }

  Future<void> _collectDeviceAppInfo() async {
    try {
      final dev = DeviceInfoPlugin();
      if (Platform.isAndroid) {
        final a = await dev.androidInfo;
        _deviceId = a.id;
        _platformName = "android";
        _osVersion = a.version.release;
      } else if (Platform.isIOS) {
        final i = await dev.iosInfo;
        _deviceId = i.identifierForVendor;
        _platformName = "ios";
        _osVersion = i.systemVersion;
      }
      final pkg = await PackageInfo.fromPlatform();
      _sessionId = "session-${DateTime.now().millisecondsSinceEpoch}";
      _appVersion = pkg.version;
      // язык/таймзона берутся ниже по месту использования
    } catch (e) {
      debugPrint("Device Info Error: $e");
    }
  }

  void _wireNotificationTapChannel() {
    MethodChannel('com.example.fcm/notification').setMethodCallHandler((MethodCall call) async {
      if (call.method == "onNotificationTap") {
        final Map<String, dynamic> data = Map<String, dynamic>.from(call.arguments);
        print("URI data" + data['uri'].toString());
        if (data["uri"] != null && !data["uri"].contains("Нет URI")) {
          Navigator.pushAndRemoveUntil(
            context,
            MaterialPageRoute(builder: (context) => HyperRouteShell(data["uri"])),
                (route) => false,
          );
        }
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _animCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState phase) {
    if (phase == AppLifecycleState.paused) {
      _pausedAt = DateTime.now();
    }
    if (phase == AppLifecycleState.resumed) {
      if (Platform.isIOS && _pausedAt != null) {
        final now = DateTime.now();
        final dt = now.difference(_pausedAt!);
        if (dt > const Duration(minutes: 25)) {
          _restartToVortex();
        }
      }
      _pausedAt = null;
    }
  }

  void _restartToVortex() {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (context) =>  EntryPortal("")),
            (route) => false,
      );
    });
  }

  // --- NAV/WEB HELPERS ---

  bool _isBareEmail(Uri u) {
    final s = u.scheme;
    if (s.isNotEmpty) return false;
    final raw = u.toString();
    return raw.contains('@') && !raw.contains(' ');
  }

  Uri _toMailtoFromBare(Uri u) {
    final full = u.toString();
    final parts = full.split('?');
    final email = parts.first;
    final qp = parts.length > 1 ? Uri.splitQueryString(parts[1]) : <String, String>{};
    return Uri(scheme: 'mailto', path: email, queryParameters: qp.isEmpty ? null : qp);
  }

  bool _isExternalPlatform(Uri u) {
    final scheme = u.scheme.toLowerCase();
    if (_xSchemes.contains(scheme)) return true;

    if (scheme == 'http' || scheme == 'https') {
      final host = u.host.toLowerCase();
      if (_xHosts.contains(host)) return true;
    }
    return false;
  }

  Uri _toWebFriendly(Uri u) {
    final scheme = u.scheme.toLowerCase();

    if (scheme == 'tg' || scheme == 'telegram') {
      final qp = u.queryParameters;
      final domain = qp['domain'];
      if (domain != null && domain.isNotEmpty) {
        return Uri.https('t.me', '/$domain', {
          if (qp['start'] != null) 'start': qp['start']!,
        });
      }
      final path = u.path.isNotEmpty ? u.path : '';
      return Uri.https('t.me', '/$path', u.queryParameters.isEmpty ? null : u.queryParameters);
    }

    if (scheme == 'whatsapp') {
      final qp = u.queryParameters;
      final phone = qp['phone'];
      final text = qp['text'];
      if (phone != null && phone.isNotEmpty) {
        return Uri.https('wa.me', '/${_onlyDigitsPlus(phone)}', {
          if (text != null && text.isNotEmpty) 'text': text,
        });
      }
      return Uri.https('wa.me', '/', {if (text != null && text.isNotEmpty) 'text': text});
    }

    if (scheme == 'bnl') {
      final newPath = u.path.isNotEmpty ? u.path : '';
      return Uri.https('bnl.com', '/$newPath', u.queryParameters.isEmpty ? null : u.queryParameters);
    }

    return u;
  }

  Future<bool> _openMailInWeb(Uri mailto) async {
    final qp = mailto.queryParameters;
    final params = <String, String>{
      'view': 'cm',
      'fs': '1',
      if (mailto.path.isNotEmpty) 'to': mailto.path,
      if ((qp['subject'] ?? '').isNotEmpty) 'su': qp['subject']!,
      if ((qp['body'] ?? '').isNotEmpty) 'body': qp['body']!,
      if ((qp['cc'] ?? '').isNotEmpty) 'cc': qp['cc']!,
      if ((qp['bcc'] ?? '').isNotEmpty) 'bcc': qp['bcc']!,
    };
    final gmail = Uri.https('mail.google.com', '/mail/', params);
    return await _openHttpInApp(gmail);
  }

  Future<bool> _openHttpInApp(Uri u) async {
    try {
      if (await launchUrl(u, mode: LaunchMode.inAppBrowserView)) return true;
      return await launchUrl(u, mode: LaunchMode.externalApplication);
    } catch (e) {
      debugPrint('openInAppBrowser error: $e; url=$u');
      try {
        return await launchUrl(u, mode: LaunchMode.externalApplication);
      } catch (_) {
        return false;
      }
    }
  }

  String _onlyDigitsPlus(String s) => s.replaceAll(RegExp(r'[^0-9+]'), '');

  @override
  Widget build(BuildContext context) {
    _wireNotificationTapChannel();
    return Scaffold(
      backgroundColor: const Color(0xFF1A1A22),
      body: Stack(

        alignment: Alignment.center,
        children: [
          InAppWebView(
            initialSettings: InAppWebViewSettings(
              javaScriptEnabled: true,
              disableDefaultErrorPage: true,
              mediaPlaybackRequiresUserGesture: false,
              allowsInlineMediaPlayback: true,
              allowsPictureInPictureMediaPlayback: true,
              useOnDownloadStart: true,
              javaScriptCanOpenWindowsAutomatically: true,
              useShouldOverrideUrlLoading: true,
              supportMultipleWindows: true,
            ),
            initialUrlRequest: URLRequest(url: WebUri(_entryUrl)),
            onWebViewCreated: (ctrl) {
              _web = ctrl;
              _web.addJavaScriptHandler(
                handlerName: 'onServerResponse',
                callback: (args) {
                  print("JS Args: $args");
                  return args.reduce((value, element) => value + element);
                },
              );
            },
            // сторож: «голый email» и не-http(s)
            onLoadStart: (ctrl, url) async {
              if (url != null) {
                if (_isBareEmail(url)) {
                  try { await ctrl.stopLoading(); } catch (_) {}
                  final mailto = _toMailtoFromBare(url);
                  await _openMailInWeb(mailto);
                  return;
                }
                final s = url.scheme.toLowerCase();
                if (s != 'http' && s != 'https') {
                  try { await ctrl.stopLoading(); } catch (_) {}
                }
              }
            },
            onLoadStop: (ctrl, url) async {
              await ctrl.evaluateJavascript(source: "console.log('Hello from JS!');");
            },
            // перехваты навигаций
            shouldOverrideUrlLoading: (ctrl, nav) async {
              final uri = nav.request.url;
              if (uri == null) return NavigationActionPolicy.ALLOW;

              if (_isBareEmail(uri)) {
                final mailto = _toMailtoFromBare(uri);
                await _openMailInWeb(mailto);
                return NavigationActionPolicy.CANCEL;
              }

              final scheme = uri.scheme.toLowerCase();

              if (scheme == 'mailto') {
                await _openMailInWeb(uri);
                return NavigationActionPolicy.CANCEL;
              }

              if (_isExternalPlatform(uri)) {
                await _openHttpInApp(_toWebFriendly(uri));
                return NavigationActionPolicy.CANCEL;
              }

              if (scheme != 'http' && scheme != 'https') {
                return NavigationActionPolicy.CANCEL;
              }

              return NavigationActionPolicy.ALLOW;
            },
            // перехват target="_blank"
            onCreateWindow: (ctrl, req) async {
              final uri = req.request.url;
              if (uri == null) return false;

              if (_isBareEmail(uri)) {
                final mailto = _toMailtoFromBare(uri);
                await _openMailInWeb(mailto);
                return false;
              }

              final scheme = uri.scheme.toLowerCase();

              if (scheme == 'mailto') {
                await _openMailInWeb(uri);
                return false;
              }

              if (_isExternalPlatform(uri)) {
                await _openHttpInApp(_toWebFriendly(uri));
                return false;
              }

              if (scheme == 'http' || scheme == 'https') {
                ctrl.loadUrl(urlRequest: URLRequest(url: uri));
              }
              return false;
            },
          ),

          if (_showOverlayLoader)
            Container(
              color: const Color(0xFF121218),
              alignment: Alignment.center,
              child: _NeonRetroLoader(
                animation: _animCtrl,
                progress: _loaderProgress,
              ),
            ),
        ],
      ),
    );
  }
}

// --- Neon Loader widget ---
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
        final t = (math.sin(animation.value * 2 * math.pi) + 1) / 2;
        final glow = 8.0 + 24.0 * t;

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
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