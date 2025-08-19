import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:retrodealthings/pashapasha.dart';

import 'package:timezone/timezone.dart' as tz;
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:appsflyer_sdk/appsflyer_sdk.dart'
    show AppsFlyerOptions, AppsflyerSdk;
import 'package:url_launcher/url_launcher.dart';

// --- BridgeTokenChannel: единственный источник fcm_token ---
class BridgeTokenChannel {
  static const MethodChannel _channel = MethodChannel('com.example.fcm/token');

  static void listen(void Function(String token) onToken) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'setToken') {
        final String token = call.arguments as String;
        onToken(token);
      }
    });
  }

  // Явный запрос токена у нативного слоя (iOS/Android должны ответить через setToken)
  static Future<void> requestToken() async {
    try {
      await _channel.invokeMethod('getToken');
    } catch (_) {}
  }
}

// --- DeviceAppContext ---
class DeviceAppContext {
  final String? deviceId;
  final String? sessionId;
  final String? platform;
  final String? osVersion;
  final String? appVersion;
  final String? language;
  final String? timezone;
  final bool pushEnabled;

  DeviceAppContext({
    this.deviceId,
    this.sessionId,
    this.platform,
    this.osVersion,
    this.appVersion,
    this.language,
    this.timezone,
    this.pushEnabled = true,
  });

  Map<String, dynamic> toJson({String? token}) => {
    "fcm_token": token ?? 'missing_token',
    "device_id": deviceId ?? 'missing_id',
    "app_name": "retrodealthings",
    "instance_id": sessionId ?? 'missing_session',
    "platform": platform ?? 'missing_system',
    "os_version": osVersion ?? 'missing_build',
    "app_version": appVersion ?? 'missing_app',
    "language": language ?? 'en',
    "timezone": timezone ?? 'UTC',
    "push_enabled": pushEnabled,
  };
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  tzdata.initializeTimeZones();
  await Firebase.initializeApp();
  runApp(MyApp());
}

class MyApp extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      themeMode: ThemeMode.system,
      theme: ThemeData(brightness: Brightness.light),
      darkTheme: ThemeData(brightness: Brightness.dark),
      builder: (context, child) {
        final isDark =
            MediaQuery.of(context).platformBrightness == Brightness.dark;
        SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarBrightness:
          isDark ? Brightness.dark : Brightness.light, // iOS
          statusBarIconBrightness:
          isDark ? Brightness.light : Brightness.dark, // Android
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarIconBrightness:
          isDark ? Brightness.light : Brightness.dark,
        ));
        return child!;
      },
      home: EntryPortal(""),
    );
  }
}

class EntryPortal extends StatefulWidget {
  final String? initialArg;

  const EntryPortal(this.initialArg, {super.key});

  @override
  State<EntryPortal> createState() => _EntryPortalState();
}

class _EntryPortalState extends State<EntryPortal>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  late InAppWebViewController _webCtrl;

  DeviceAppContext? _ctx;

  bool _isLoadingPage = false;
  bool _webMountAllowed = true;
  bool _reloadFlip = false;
  AppsflyerSdk? _afSdk;
  String _afUid = "";
  String _afPayload = " ";
  DateTime? _lastPausedAt;
  String _currentUrl = "https://ap.myappdom.click";
  String? _fcmToken; // берём только через BridgeTokenChannel
  bool _savedataHandled = false;
  bool _webIsReady = false;
  bool _showOverlayLoader = true;

  // Локальные поля для анимации лоадера
  late final AnimationController _loaderController;
  double _loaderProgress = 0.0;

  final Set<String> _externalPlatformHosts = {
    't.me',
    'telegram.me',
    'telegram.dog',
    'wa.me',
    'api.whatsapp.com',
    'chat.whatsapp.com',
    'bnl.com',
    'www.bnl.com',
  };
  final Set<String> _externalPlatformSchemes = {'tg', 'telegram', 'whatsapp', 'bnl'};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initAppsFlyer();
    // Лоадер
    _loaderController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat();
    _tickLoaderProgress();

    // Метаданные
    _collectDeviceAppMeta();

    // Токен FCM: только из BridgeTokenChannel
    BridgeTokenChannel.listen((token) {
      _onIncomingFcmToken(token);
    });
    // Просим нативный слой прислать токен сразу
    _ensureBridgeToken();

    // FCM BG handler
    FirebaseMessaging.onBackgroundMessage(_backgroundHandler);

    // AppsFlyer


    // Канал по нажатию на уведомление
    _initNotificationTapChannel();

    // Запрашиваем только разрешения FCM. Без getToken().
    _askFcmPermissionsOnly();

    // Foreground уведомления
    FirebaseMessaging.onMessage.listen((RemoteMessage msg) {
      if (msg.data['uri'] != null) {
        _navigateToUri(msg.data['uri'].toString());
      } else {
        _navigateHome();
      }
    });
    FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage msg) {
      if (msg.data['uri'] != null) {
        _navigateToUri(msg.data['uri'].toString());
      } else {
        _navigateHome();
      }
    });

    // Повторная попытка запроса токена, если не пришёл сразу
    Future.delayed(const Duration(seconds: 3), _ensureBridgeToken);

    // Плановый инжект
    Future.delayed(const Duration(seconds: 8), () async {
      await _injectRawPayloadToJs();
      await _persistAppDataToLocalStorage();
      if (mounted) {
        setState(() {
          _showOverlayLoader = false;
        });
      }
    });

    Future.delayed(const Duration(seconds: 12), () {
      if (_savedataHandled == false) {
        print("load save");
      }
    });
  }

  Future<void> _ensureBridgeToken() async {
    if (_fcmToken != null && _fcmToken!.isNotEmpty) return;
    await BridgeTokenChannel.requestToken();
  }

  Future<void> _tickLoaderProgress() async {
    while (mounted && _showOverlayLoader) {
      await Future.delayed(const Duration(milliseconds: 120));
      setState(() {
        if (_loaderProgress < 0.9) {
          _loaderProgress = (_loaderProgress + 0.04).clamp(0.0, 0.9);
        }
      });
    }
  }

  void _onIncomingFcmToken(String token) async {
    if (!mounted) return;
    if (token.isEmpty) return;
    setState(() {
      _fcmToken = token;
    });
    await _persistAppDataToLocalStorage();
  //  await _injectRawPayloadToJs();
  }

  Future<void> _collectDeviceAppMeta() async {
    final deviceInfo = DeviceInfoPlugin();
    String? devId;
    String? platform;
    String? osVer;

    if (Platform.isAndroid) {
      final ai = await deviceInfo.androidInfo;
      devId = ai.id;
      platform = "android";
      osVer = ai.version.release;
    } else if (Platform.isIOS) {
      final ii = await deviceInfo.iosInfo;
      devId = ii.identifierForVendor;
      platform = "ios";
      osVer = ii.systemVersion;
    }

    final pkg = await PackageInfo.fromPlatform();

    final lang = Platform.localeName.split('_')[0];
    final tzName = tz.local.name;

    if (!mounted) return;
    setState(() {
      _ctx = DeviceAppContext(
        deviceId: devId,
        sessionId: "session-${DateTime.now().millisecondsSinceEpoch}",
        platform: platform,
        osVersion: osVer,
        appVersion: pkg.version,
        language: lang,
        timezone: tzName,
        pushEnabled: true,
      );
    });
  }

  static Future<void> _backgroundHandler(RemoteMessage message) async {
    print('BG MSG: ${message.data}');
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _loaderController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _lastPausedAt = DateTime.now();
    }
    if (state == AppLifecycleState.resumed) {
      if (Platform.isIOS && _lastPausedAt != null) {
        final now = DateTime.now();
        final diff = now.difference(_lastPausedAt!);
        if (diff > const Duration(minutes: 25)) {
          _softReloadWebview();
        }
      }
      _lastPausedAt = null;
    }
  }

  void _softReloadWebview() {
    setState(() {
      _webMountAllowed = false;
    });
    Future.delayed(const Duration(milliseconds: 50), () {
      if (!mounted) return;
      setState(() {
        _webMountAllowed = true;
      });
    });
  }

  void _navigateToUri(String url) {
    _webCtrl.loadUrl(urlRequest: URLRequest(url: WebUri(url)));
    setState(() {
      _currentUrl = url;
    });
  }

  void _navigateHome() {
    _webCtrl.loadUrl(
      urlRequest: URLRequest(url: WebUri("https://ap.myappdom.click")),
    );
    setState(() {
      _currentUrl = "https://ap.myappdom.click";
    });
  }

  void _initAppsFlyer() {
    final opts = AppsFlyerOptions(
      afDevKey: "qsBLmy7dAXDQhowM8V3ca4",
      appId: "6749950299",
      showDebug: true,
      timeToWaitForATTUserAuthorization: 0,
    );
    _afSdk = AppsflyerSdk(opts);
    _afSdk?.initSdk(
      registerConversionDataCallback: true,
      registerOnAppOpenAttributionCallback: true,
      registerOnDeepLinkingCallback: true,
    );
    _afSdk?.startSDK();
    _afSdk?.onInstallConversionData((data) {
      if (!mounted) return;
      setState(() {

        _afPayload = data.toString();
        print("ConvDAA"+_afPayload.toString());
      });
    });
    _afSdk!.getAppsFlyerUID().then((uid) {
      if (!mounted) return;
      setState(() {
        _afUid = uid.toString();
      });
    });
  }

  void _initNotificationTapChannel() {
    MethodChannel('com.example.fcm/notification').setMethodCallHandler((
        call,
        ) async {
      if (call.method == "onNotificationTap") {
        final Map<String, dynamic> payload = Map<String, dynamic>.from(
          call.arguments,
        );

        print('Payload: $payload');
        print('Payload["uri"]: ${payload["uri"]}');

        final uri = payload["uri"];
        if (uri != null && !uri.contains("Нет URI")) {
          Navigator.pushAndRemoveUntil(
            context,
            MaterialPageRoute(builder: (context) => HyperRouteShell(uri)),
                (route) => false,
          );
        }
      }
    });
  }

  // Только запрос разрешений; не вызываем getToken()
  Future<void> _askFcmPermissionsOnly() async {
    FirebaseMessaging fcm = FirebaseMessaging.instance;
    await fcm.requestPermission(alert: true, badge: true, sound: true);
  }

  Future<void> _injectRawPayloadToJs() async {
    if (_ctx == null) return;

    // На iOS не шлём "missing_token" — ждём реальный токен через BridgeTokenChannel
    if (Platform.isIOS && (_fcmToken == null || _fcmToken!.isEmpty)) {
      await BridgeTokenChannel.requestToken();
      return;
    }

    final content = {
      "content": {
        "af_data": _afPayload.toString(),
        "af_id": _afUid,
        "fb_app_name": "retrodealthings",
        "app_name": "retrodealthings",
        "deep": null,
        "bundle_identifier": "com.retrodealthisns.retrodealthings",
        "app_version": _ctx?.appVersion,
        "apple_id": "6749950299",
        ..._ctx!.toJson(token: _fcmToken),
        "useruid": _afUid,
      },
    };

    final jsonStr = jsonEncode(content);
    print("Cosmos JSON: $jsonStr");

    if (!_webIsReady) return;
    await _webCtrl.evaluateJavascript(
      source: "sendRawData(${jsonEncode(jsonStr)});",
    );
  }

  Future<void> _persistAppDataToLocalStorage() async {
    setState(() => _reloadFlip = true);
    try {
      if (_ctx == null) return;

      // На iOS не пишем app_data без реального токена
      if (Platform.isIOS && (_fcmToken == null || _fcmToken!.isEmpty)) {
        await BridgeTokenChannel.requestToken();
        return;
      }

      final data = _ctx!.toJson(token: _fcmToken);
      if (!_webIsReady) return;
      await _webCtrl.evaluateJavascript(
        source: '''
      localStorage.setItem('app_data', JSON.stringify(${jsonEncode(data)}));
      ''',
      );
    } finally {
      if (mounted) {
        setState(() => _reloadFlip = false);
      }
    }
  }

  final List<ContentBlocker> _adBlockers = [
    ContentBlocker(
      trigger: ContentBlockerTrigger(urlFilter: ".*.doubleclick.net/.*"),
      action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    // Обновляем SystemUiOverlayStyle под тему
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final overlay = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness:
      isDark ? Brightness.light : Brightness.dark,
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlay,
      child: Scaffold(
        backgroundColor: const Color(0xFF1A1A22),
        body: Stack(
          alignment: Alignment.center,
          children: [
            if (_webMountAllowed)
              InAppWebView(
                initialSettings: InAppWebViewSettings(
                  javaScriptEnabled: true,
                  disableDefaultErrorPage: true,
                  // contentBlockers: _adBlockers,
                  mediaPlaybackRequiresUserGesture: false,
                  allowsInlineMediaPlayback: true,
                  allowsPictureInPictureMediaPlayback: true,
                  useOnDownloadStart: true,
                  javaScriptCanOpenWindowsAutomatically: true,
                  useShouldOverrideUrlLoading: true,
                  supportMultipleWindows: true,
                ),
                initialUrlRequest: URLRequest(url: WebUri(_currentUrl)),
                onWebViewCreated: (controller) {
                  _webCtrl = controller;
                  _webIsReady = true;

                  _webCtrl.addJavaScriptHandler(
                    handlerName: 'onServerResponse',
                    callback: (args) {
                      final savedata =
                      args.isNotEmpty ? args[0]['savedata'] : null;
                      print('datasave ' + savedata.toString());

                      if (args[0]['savedata'].toString() == "false") {
                        setState(() {
                          _savedataHandled = true;
                        });
                        Navigator.pushAndRemoveUntil(
                          context,
                          MaterialPageRoute(
                              builder: (context) => RetroWebScreen()),
                              (route) => false,
                        );
                      }

                      return args.reduce((a, b) => a + b);
                    },
                  );

                  if (_fcmToken != null && _fcmToken!.isNotEmpty) {
                    _persistAppDataToLocalStorage();
              //      _injectRawPayloadToJs();
                  } else {
                    _ensureBridgeToken();
                  }
                },
                onLoadStart: (controller, url) async {
                  setState(() {
                    _isLoadingPage = true;
                  });
                  final u = url;
                  if (u != null) {
                    if (_isBareEmailUri(u)) {
                      try {
                        await controller.stopLoading();
                      } catch (_) {}
                      final mailto = _convertBareEmailToMailto(u);
                      await _openMailViaInAppBrowser(mailto);
                      return;
                    }
                    final s = u.scheme.toLowerCase();
                    if (s != 'http' && s != 'https') {
                      try {
                        await controller.stopLoading();
                      } catch (_) {}
                    }
                  }
                },
                onLoadStop: (controller, url) async {
                  await controller.evaluateJavascript(
                    source: "console.log('Portal loaded!');",
                  );
                  await _persistAppDataToLocalStorage();
                  setState(() {
                    _isLoadingPage = false;
                  });
                },
                shouldOverrideUrlLoading: (controller, action) async {
                  final uri = action.request.url;
                  if (uri == null) return NavigationActionPolicy.ALLOW;

                  if (_isBareEmailUri(uri)) {
                    final mailto = _convertBareEmailToMailto(uri);
                    await _openMailViaInAppBrowser(mailto);
                    return NavigationActionPolicy.CANCEL;
                  }

                  final scheme = uri.scheme.toLowerCase();

                  if (scheme == 'mailto') {
                    await _openMailViaInAppBrowser(uri);
                    return NavigationActionPolicy.CANCEL;
                  }

                  if (_isExternalPlatformLink(uri)) {
                    await _openInAppHttpBrowser(_normalizeToWebUri(uri));
                    return NavigationActionPolicy.CANCEL;
                  }

                  if (scheme != 'http' && scheme != 'https') {
                    return NavigationActionPolicy.CANCEL;
                  }

                  return NavigationActionPolicy.ALLOW;
                },
                onCreateWindow: (controller, request) async {
                  final uri = request.request.url;
                  if (uri == null) return false;

                  if (_isBareEmailUri(uri)) {
                    final mailto = _convertBareEmailToMailto(uri);
                    await _openMailViaInAppBrowser(mailto);
                    return false;
                  }

                  final scheme = uri.scheme.toLowerCase();

                  if (scheme == 'mailto') {
                    await _openMailViaInAppBrowser(uri);
                    return false;
                  }

                  if (_isExternalPlatformLink(uri)) {
                    await _openInAppHttpBrowser(_normalizeToWebUri(uri));
                    return false;
                  }

                  if (scheme == 'http' || scheme == 'https') {
                    controller.loadUrl(urlRequest: URLRequest(url: uri));
                  }
                  return false;
                },
                onDownloadStartRequest: (controller, request) async {
                  await _openInAppHttpBrowser(request.url);
                },
              ),

            if (_showOverlayLoader)
              Container(
                color: const Color(0xFF1A1A22),
                alignment: Alignment.center,
                child: _NeonRetroLoader(
                  animation: _loaderController,
                  progress: _loaderProgress,
                ),
              ),
          ],
        ),
      ),
    );
  }

  // --- EMAIL helpers ---
  bool _isBareEmailUri(Uri uri) {
    final s = uri.scheme;
    if (s.isNotEmpty) return false;
    final raw = uri.toString();
    return raw.contains('@') && !raw.contains(' ');
  }

  Uri _convertBareEmailToMailto(Uri uri) {
    final full = uri.toString();
    final parts = full.split('?');
    final email = parts.first;
    final qp =
    parts.length > 1 ? Uri.splitQueryString(parts[1]) : <String, String>{};
    return Uri(
      scheme: 'mailto',
      path: email,
      queryParameters: qp.isEmpty ? null : qp,
    );
  }

  // --- External platform links ---
  bool _isExternalPlatformLink(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (_externalPlatformSchemes.contains(scheme)) return true;

    if (scheme == 'http' || scheme == 'https') {
      final host = uri.host.toLowerCase();
      if (_externalPlatformHosts.contains(host)) return true;
    }
    return false;
  }

  Uri _normalizeToWebUri(Uri uri) {
    final scheme = uri.scheme.toLowerCase();

    // Telegram
    if (scheme == 'tg' || scheme == 'telegram') {
      final qp = uri.queryParameters;
      final domain = qp['domain'];
      if (domain != null && domain.isNotEmpty) {
        return Uri.https('t.me', '/$domain', {
          if (qp['start'] != null) 'start': qp['start']!,
        });
      }
      final path = uri.path.isNotEmpty ? uri.path : '';
      return Uri.https('t.me', '/$path',
          uri.queryParameters.isEmpty ? null : uri.queryParameters);
    }

    // WhatsApp
    if (scheme == 'whatsapp') {
      final qp = uri.queryParameters;
      final phone = qp['phone'];
      final text = qp['text'];
      if (phone != null && phone.isNotEmpty) {
        return Uri.https('wa.me', '/${_digitsAndPlus(phone)}',
            {if (text != null && text.isNotEmpty) 'text': text});
      }
      return Uri.https(
          'wa.me', '/', {if (text != null && text.isNotEmpty) 'text': text});
    }

    // BNL
    if (scheme == 'bnl') {
      final newPath = uri.path.isNotEmpty ? uri.path : '';
      return Uri.https('bnl.com', '/$newPath',
          uri.queryParameters.isEmpty ? null : uri.queryParameters);
    }

    return uri;
  }

  // --- Mail via in-app browser (Gmail Web) ---
  Future<bool> _openMailViaInAppBrowser(Uri mailtoUri) async {
    final gmailUri = _gmailComposeFromMailto(mailtoUri);
    return await _openInAppHttpBrowser(gmailUri);
  }

  Uri _gmailComposeFromMailto(Uri mailto) {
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
    return Uri.https('mail.google.com', '/mail/', params);
  }

  // --- Open http/https in in-app browser ---
  Future<bool> _openInAppHttpBrowser(Uri uri) async {
    try {
      if (await launchUrl(uri, mode: LaunchMode.inAppBrowserView)) return true;
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      debugPrint('openInAppBrowser error: $e; url=$uri');
      try {
        return await launchUrl(uri, mode: LaunchMode.externalApplication);
      } catch (_) {
        return false;
      }
    }
  }

  String _digitsAndPlus(String input) =>
      input.replaceAll(RegExp(r'[^0-9+]'), '');
}

// Неоновый лоадер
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

// Экран для https://ww.myappdom.click/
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
      settings: PullToRefreshSettings(color: Color(0xFF00FFF5)),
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

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final overlay = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness:
      isDark ? Brightness.light : Brightness.dark,
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlay,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Stack(
            children: [
              InAppWebView(
                initialUrlRequest: URLRequest(url: uri),
                initialSettings: InAppWebViewSettings(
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
                    value: _isLoading
                        ? (_progress / 100).clamp(0, 1).toDouble()
                        : 0,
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
      ),
    );
  }
}