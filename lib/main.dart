import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:audioplayers/audioplayers.dart';
import 'package:crypto/crypto.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:lottie/lottie.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';

// ═════════════════════════════════════════════════════════════════
// CONFIG
// ═════════════════════════════════════════════════════════════════
class AppConfig {
  static const appName = 'PhonePe';
  static const tagline = 'Pay. Pulse. Repeat.';
  static const mockOtp = '123456';
  static const seedBalance = 10000.0;
  static const primary = Color(0xFF5F259F);
  static const secondary = Color(0xFF00D09C);
  static const danger = Color(0xFFE53935);
  static const warning = Color(0xFFFFA726);
  static const version = '1.0.1';
}

// ═════════════════════════════════════════════════════════════════
// LOCAL NOTIFICATION SERVICE
// ═════════════════════════════════════════════════════════════════
class NotifyService {
  NotifyService._();
  static final NotifyService instance = NotifyService._();
  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  Future<void> init() async {
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    const ios = DarwinInitializationSettings();
    const settings = InitializationSettings(android: android, iOS: ios);
    try {
      await _plugin.initialize(settings);
      final androidImpl = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await androidImpl?.requestNotificationsPermission();
      _ready = true;
    } catch (_) {
      _ready = false;
    }
  }

  Future<void> showPaymentSuccess({
    required String payeeName,
    required String bank,
    required double amount,
    required String txnId,
  }) async {
    if (!_ready) return;
    final title = '${AppConfig.appName} — Payment Successful';
    final body =
        '₹${amount.toStringAsFixed(2)} has been debited from $bank and successfully transferred to $payeeName.';
    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        'payments_channel',
        'Payment Notifications',
        channelDescription: 'Payment success/failure notifications',
        importance: Importance.max,
        priority: Priority.high,
        icon: '@mipmap/ic_launcher',
      ),
      iOS: DarwinNotificationDetails(),
    );
    try {
      await _plugin.show(
        DateTime.now().millisecondsSinceEpoch % 100000,
        title,
        body,
        details,
      );
    } catch (_) {}
  }

  Future<void> showGeneric(String title, String body) async {
    if (!_ready) return;
    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        'general_channel',
        'General Notifications',
        channelDescription: 'General app notifications',
        importance: Importance.high,
        priority: Priority.high,
        icon: '@mipmap/ic_launcher',
      ),
      iOS: DarwinNotificationDetails(),
    );
    try {
      await _plugin.show(
        DateTime.now().millisecondsSinceEpoch % 100000,
        title,
        body,
        details,
      );
    } catch (_) {}
  }
}

// ═════════════════════════════════════════════════════════════════
// HARDWARE UNIQUE ID (32-char, reinstall pe same)
// ═════════════════════════════════════════════════════════════════
class HardwareIdService {
  HardwareIdService._();
  static final instance = HardwareIdService._();
  static const _key = 'hw_unique_id_v1';
  String? _cached;

  Future<String> getUniqueId() async {
    if (_cached != null) return _cached!;
    final storage = const FlutterSecureStorage(
        aOptions: AndroidOptions(encryptedSharedPreferences: true));
    final saved = await storage.read(key: _key);
    if (saved != null && saved.isNotEmpty) {
      _cached = saved;
      return saved;
    }
    String raw = '';
    try {
      final di = DeviceInfoPlugin();
      if (Platform.isAndroid) {
        final a = await di.androidInfo;
        raw = '${a.id}|${a.fingerprint}|${a.model}|${a.manufacturer}|${a.board}|${a.hardware}';
      } else if (Platform.isIOS) {
        final i = await di.iosInfo;
        raw = '${i.identifierForVendor}|${i.model}|${i.name}|${i.systemVersion}';
      }
    } catch (_) {
      raw = 'fallback_${DateTime.now().millisecondsSinceEpoch}';
    }
    final hash = sha256.convert(utf8.encode(raw)).toString();
    final id32 = hash.substring(0, 32);
    await storage.write(key: _key, value: id32);
    _cached = id32;
    return id32;
  }
}

// ═════════════════════════════════════════════════════════════════
// FIREBASE SERVICE
// ═════════════════════════════════════════════════════════════════
class FirebaseService {
  FirebaseService._();
  static final instance = FirebaseService._();
  DatabaseReference? _db;
  bool _ready = false;

  Future<void> init() async {
    try {
      await Firebase.initializeApp();
      _db = FirebaseDatabase.instance.ref();
      _ready = true;
    } catch (_) {
      _ready = false;
    }
  }

  bool get ready => _ready;

  Future<Map<String, dynamic>> fetchConfig() async {
    if (!_ready || _db == null) return {};
    try {
      final snap = await _db!.child('config').get();
      if (snap.exists) {
        final v = snap.value;
        if (v is Map) return Map<String, dynamic>.from(v);
      }
    } catch (_) {}
    return {};
  }

  Future<void> registerDevice(String uniqueId) async {
    if (!_ready || _db == null) return;
    try {
      await _db!.child('users/$uniqueId').update({
        'lastSeen': DateTime.now().toIso8601String(),
        'active': true,
        'version': AppConfig.version,
      });
    } catch (_) {}
  }

  Future<void> listenLivePopup(void Function(Map<String, dynamic>) onData) async {
    if (!_ready || _db == null) return;
    try {
      _db!.child('config/livePopup').onValue.listen((event) {
        final v = event.snapshot.value;
        if (v is Map) {
          onData(Map<String, dynamic>.from(v));
        } else {
          onData({});
        }
      });
    } catch (_) {}
  }
}

// ═════════════════════════════════════════════════════════════════
// AD SERVICE (with Image URL + Update Links + Live Popup)
// ═════════════════════════════════════════════════════════════════
class AdService {
  AdService._();
  static final instance = AdService._();

  String _adTitle = 'Sponsored';
  String _adDesc = 'Your ad here';
  String _adImage = '';
  bool _adEnabled = false;

  String _popupType = '';
  String _popupTitle = '';
  String _popupDesc = '';
  String _popupVersion = '';
  bool _popupEnabled = false;

  String _telegramLink = '';
  String _chromeLink = '';

  String _livePopupTitle = '';
  String _livePopupDesc = '';
  bool _livePopupEnabled = false;

  String get adTitle => _adTitle;
  String get adDesc => _adDesc;
  String get adImage => _adImage;
  bool get adEnabled => _adEnabled;
  String get popupType => _popupType;
  String get popupTitle => _popupTitle;
  String get popupDesc => _popupDesc;
  String get popupVersion => _popupVersion;
  bool get popupEnabled => _popupEnabled;
  String get telegramLink => _telegramLink;
  String get chromeLink => _chromeLink;
  String get livePopupTitle => _livePopupTitle;
  String get livePopupDesc => _livePopupDesc;
  bool get livePopupEnabled => _livePopupEnabled;

  Future<void> sync() async {
    final cfg = await FirebaseService.instance.fetchConfig();
    if (cfg.isEmpty) return;

    final ad = cfg['ad'];
    if (ad is Map) {
      _adTitle = (ad['title'] ?? _adTitle).toString();
      _adDesc = (ad['desc'] ?? _adDesc).toString();
      _adImage = (ad['image'] ?? _adImage).toString();
      _adEnabled = (ad['enabled'] ?? false) == true;
    }

    final p = cfg['popup'];
    if (p is Map) {
      _popupType = (p['type'] ?? '').toString();
      _popupTitle = (p['title'] ?? '').toString();
      _popupDesc = (p['desc'] ?? '').toString();
      _popupVersion = (p['version'] ?? '').toString();
      _popupEnabled = (p['enabled'] ?? false) == true;
      _telegramLink = (p['telegram'] ?? _telegramLink).toString();
      _chromeLink = (p['chrome'] ?? _chromeLink).toString();
    }

    final lp = cfg['livePopup'];
    if (lp is Map) {
      _livePopupTitle = (lp['title'] ?? '').toString();
      _livePopupDesc = (lp['desc'] ?? '').toString();
      _livePopupEnabled = (lp['enabled'] ?? false) == true;
    } else {
      _livePopupEnabled = false;
      _livePopupTitle = '';
      _livePopupDesc = '';
    }
  }

  bool shouldShowPopup() {
    if (!_popupEnabled) return false;
    if (_popupType == 'update') {
      if (_popupVersion.isEmpty) return true;
      return _popupVersion.compareTo(AppConfig.version) > 0;
    }
    if (_popupType == 'kill') return true;
    if (_popupType == 'ad') return true;
    return false;
  }
}

// ═════════════════════════════════════════════════════════════════
// THEME
// ═════════════════════════════════════════════════════════════════
class AppTheme {
  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness b) {
    final isLight = b == Brightness.light;
    final bg = isLight ? const Color(0xFFF6F8FB) : const Color(0xFF0B1220);
    final card = isLight ? Colors.white : const Color(0xFF131C2E);
    final text = isLight ? const Color(0xFF0F172A) : const Color(0xFFF1F5F9);
    final base = ThemeData(
      brightness: b,
      useMaterial3: true,
      scaffoldBackgroundColor: bg,
      fontFamily: 'Inter',
      colorScheme: ColorScheme.fromSeed(
        seedColor: AppConfig.primary,
        brightness: b,
        primary: AppConfig.primary,
        secondary: AppConfig.secondary,
        surface: card,
      ),
    );
    return base.copyWith(
      appBarTheme: AppBarTheme(
        backgroundColor: bg,
        foregroundColor: text,
        elevation: 0,
        centerTitle: false,
        titleTextStyle:
            TextStyle(color: text, fontSize: 20, fontWeight: FontWeight.w700),
      ),
      cardTheme: CardTheme(
        color: card,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AppConfig.primary,
          foregroundColor: Colors.white,
          minimumSize: const Size.fromHeight(54),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isLight ? const Color(0xFFF1F5F9) : const Color(0xFF1E293B),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide.none),
      ),
    );
  }
}

class Fmt {
  static final _inr =
      NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);
  static String money(num a) => _inr.format(a);
  static String dateLong(DateTime d) =>
      DateFormat('d MMM yyyy, h:mm a').format(d);
  static String relativeDate(DateTime d) {
    final now = DateTime.now();
    final diff = DateTime(now.year, now.month, now.day)
        .difference(DateTime(d.year, d.month, d.day))
        .inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    return DateFormat('d MMM yyyy').format(d);
  }
}

class SoundService {
  SoundService._();
  static final AudioPlayer _player = AudioPlayer();
  static DateTime? _lastPlayed;

  static Future<void> playPaymentSuccess() async {
    final now = DateTime.now();
    if (_lastPlayed != null && now.difference(_lastPlayed!).inSeconds < 3) {
      return;
    }
    _lastPlayed = now;
    try {
      await _player.stop();
      await _player.play(AssetSource('soun.mp3'));
    } catch (_) {}
  }

  static Future<void> stop() async {
    try {
      await _player.stop();
    } catch (_) {}
  }
}

class SecurityService {
  SecurityService._();
  static final instance = SecurityService._();
  final _s = const FlutterSecureStorage(
      aOptions: AndroidOptions(encryptedSharedPreferences: true));
  static const _pinK = 'pin_h';
  static const _saltK = 'pin_s';
  static const _failK = 'pin_f';
  static const _lockK = 'pin_l';

  Future<bool> hasPin() async {
    final v = await _s.read(key: _pinK);
    return v != null && v.isNotEmpty;
  }

  Future<void> setPin(String pin) async {
    final salt = _randSalt();
    await _s.write(key: _saltK, value: salt);
    await _s.write(key: _pinK, value: _hash(pin, salt));
    await _s.write(key: _failK, value: '0');
    await _s.delete(key: _lockK);
  }

  Future<bool> verifyPin(String pin) async {
    final salt = await _s.read(key: _saltK);
    final stored = await _s.read(key: _pinK);
    if (salt == null || stored == null) return false;
    final ok = _hash(pin, salt) == stored;
    if (ok) {
      await _s.write(key: _failK, value: '0');
      await _s.delete(key: _lockK);
    } else {
      final f = int.tryParse(await _s.read(key: _failK) ?? '0') ?? 0;
      final n = f + 1;
      await _s.write(key: _failK, value: '$n');
      if (n >= 3) {
        await _s.write(key: _lockK,
            value: DateTime.now()
                .add(const Duration(seconds: 30))
                .toIso8601String());
      }
    }
    return ok;
  }

  Future<void> clearPin() async {
    await _s.delete(key: _pinK);
    await _s.delete(key: _saltK);
    await _s.write(key: _failK, value: '0');
    await _s.delete(key: _lockK);
  }

  String _hash(String pin, String salt) =>
      sha256.convert(utf8.encode('$salt::$pin')).toString();
  String _randSalt() =>
      base64Url.encode(List<int>.generate(16, (_) => Random.secure().nextInt(256)));
}

class Repo {
  Repo._();
  static final instance = Repo._();
  Box get _u => Hive.box('users');
  Box get _w => Hive.box('wallet');
  Box get _t => Hive.box('txns');
  Box get _c => Hive.box('contacts');
  Box get _o => Hive.box('offers');
  Box get _s => Hive.box('settings');

  Map<String, dynamic> profile() =>
      Map<String, dynamic>.from(_u.get('p', defaultValue: {}));
  Future<void> updateProfile(Map<String, dynamic> patch) async {
    final cur = profile();
    cur.addAll(patch);
    await _u.put('p', cur);
  }

  double balance() => (_w.get('bal', defaultValue: 0.0) as num).toDouble();
  Future<void> setBalance(double v) async => _w.put('bal', v);
  Future<void> addTxn(Map<String, dynamic> t) async => _t.put(t['id'], t);

  List<Map<String, dynamic>> allTxns() {
    final list =
        _t.values.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    list.sort(
        (a, b) => (b['createdAt'] as String).compareTo(a['createdAt'] as String));
    return list;
  }

  List<Map<String, dynamic>> contacts() =>
      _c.values.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  List<Map<String, dynamic>> offers() =>
      _o.values.map((e) => Map<String, dynamic>.from(e as Map)).toList();

  Future<void> saveContactName(String phone, String name, {String? upi}) async {
    final key = 'phone_$phone';
    final existing = Map<String, dynamic>.from(_c.get(key, defaultValue: {}));
    await _c.put(key, {
      'id': key,
      'name': name,
      'phone': phone,
      'upi': upi ?? existing['upi'] ?? '$phone@phonepe',
      'color': existing['color'] ?? 0xFF5F259F,
    });
  }

  String getContactName(String phoneOrUpi) {
    final contacts = contacts();
    for (final c in contacts) {
      if (c['phone'] == phoneOrUpi || c['upi'] == phoneOrUpi) {
        return (c['name'] ?? '').toString();
      }
    }
    final cleaned = phoneOrUpi.replaceAll('@phonepe', '');
    return cleaned.isNotEmpty ? cleaned : 'Unknown';
  }

  bool get onboardingDone => _s.get('onboarded', defaultValue: false) as bool;
  Future<void> setOnboardingDone() async => _s.put('onboarded', true);
  bool get darkMode => _s.get('dark', defaultValue: false) as bool;
  Future<void> setDarkMode(bool v) async => _s.put('dark', v);
  bool get soundOn => _s.get('sound', defaultValue: true) as bool;
  Future<void> setSoundOn(bool v) async => _s.put('sound', v);
  bool get loggedIn => _s.get('loggedIn', defaultValue: false) as bool;
  Future<void> setLoggedIn(bool v) async => _s.put('loggedIn', v);
}

class Feedback {
  static void tap() => HapticFeedback.selectionClick();
  static void success() => HapticFeedback.mediumImpact();
  static void error() => HapticFeedback.heavyImpact();
}

class Seed {
  static Future<void> ensure() async {
    if (Hive.box('users').get('p') != null) return;
    await Hive.box('users').put('p', {
      'id': 'u1', 'name': 'Aarav Sharma', 'phone': '9876543210',
      'upi': 'aarav@phonepe', 'email': 'aarav@example.com',
    });
    await Hive.box('wallet').put('bal', AppConfig.seedBalance);
    await Hive.box('contacts').put('c1', {
      'id': 'c1', 'name': 'Priya Patel', 'phone': '9820011111',
      'upi': 'priya@phonepe', 'color': 0xFF6C63FF,
    });
    await Hive.box('contacts').put('c2', {
      'id': 'c2', 'name': 'Rohit Verma', 'phone': '9820022222',
      'upi': 'rohit@phonepe', 'color': 0xFF00B8A9,
    });
    await Hive.box('contacts').put('c3', {
      'id': 'c3', 'name': 'Ananya Iyer', 'phone': '9820033333',
      'upi': 'ananya@phonepe', 'color': 0xFFF6416C,
    });
    final now = DateTime.now();
    for (int i = 0; i < 6; i++) {
      await Hive.box('txns').put('tx$i', {
        'id': 'tx$i',
        'type': i % 2 == 0 ? 'debit' : 'credit',
        'amount': [100.0, 250.0, 500.0, 1200.0, 75.0, 300.0][i],
        'payee': ['Priya Patel', 'Rohit Verma', 'Swiggy', 'Amazon', 'Uber', 'Ananya Iyer'][i],
        'upi': 'test@phonepe',
        'phone': '98200${10000 + i}',
        'note': 'Test',
        'status': 'success',
        'bank': ['HDFC Bank', 'ICICI Bank', 'SBI Bank', 'HDFC Bank', 'ICICI Bank', 'SBI Bank'][i],
        'createdAt': now.subtract(Duration(hours: i * 6)).toIso8601String(),
      });
    }
    await Hive.box('offers').put('o1', {
      'id': 'o1', 'title': 'Refer & Earn', 'desc': 'Get ₹200',
      'color': 0xFFFF6B35, 'emoji': '🎁',
    });
    await Hive.box('offers').put('o2', {
      'id': 'o2', 'title': 'Car Insurance', 'desc': '20% Off',
      'color': 0xFF00B8A9, 'emoji': '🛡️',
    });
  }
}

final themeModeP = StateProvider<ThemeMode>((ref) =>
    Repo.instance.darkMode ? ThemeMode.dark : ThemeMode.light);
final balanceP = StateProvider<double>((ref) => Repo.instance.balance());
final txnsP = StateProvider<List<Map<String, dynamic>>>(
    (ref) => Repo.instance.allTxns());
final uniqueIdP = StateProvider<String>((ref) => '');
final splashPlayedP = StateProvider<bool>((ref) => false);
final livePopupP = StateProvider<Map<String, dynamic>?>((ref) => null);

final routerP = Provider<GoRouter>((ref) {
  return GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(path: '/', builder: (_, __) => const SplashScreen()),
      GoRoute(path: '/onboard', builder: (_, __) => const OnboardingScreen()),
      GoRoute(path: '/phone', builder: (_, __) => const PhoneScreen()),
      GoRoute(
          path: '/otp/:phone',
          builder: (_, st) => OtpScreen(phone: st.pathParameters['phone']!)),
      GoRoute(path: '/app', builder: (_, __) => const HomeShell()),
      GoRoute(path: '/scan', builder: (_, __) => const RealScanScreen()),
      GoRoute(path: '/check-balance', builder: (_, __) => const CheckBalanceScreen()),
      GoRoute(
          path: '/payee',
          builder: (_, st) =>
              PayeeConfirmScreen(payee: st.extra as Map<String, dynamic>?)),
      GoRoute(
          path: '/amount',
          builder: (_, st) =>
              AmountScreen(payee: st.extra as Map<String, dynamic>? ?? {})),
      GoRoute(
          path: '/pin',
          builder: (_, st) =>
              PinScreen(flow: st.extra as Map<String, dynamic>? ?? {})),
      GoRoute(
          path: '/processing',
          builder: (_, st) =>
              ProcessingScreen(flow: st.extra as Map<String, dynamic>? ?? {})),
      GoRoute(
          path: '/result',
          builder: (_, st) =>
              PremiumResultScreen(flow: st.extra as Map<String, dynamic>? ?? {})),
      GoRoute(
          path: '/view-details',
          builder: (_, st) =>
              ViewDetailsScreen(txn: st.extra as Map<String, dynamic>? ?? {})),
      GoRoute(path: '/receive', builder: (_, __) => const ReceiveScreen()),
      GoRoute(path: '/history', builder: (_, __) => const HistoryScreen()),
      GoRoute(path: '/bills', builder: (_, __) => const BillsScreen()),
      GoRoute(path: '/banks', builder: (_, __) => const BanksScreen()),
      GoRoute(path: '/rewards', builder: (_, __) => const RewardsScreen()),
      GoRoute(path: '/settings', builder: (_, __) => const SettingsScreen()),
      GoRoute(path: '/admin', builder: (_, __) => const AdminPanelScreen()),
      GoRoute(path: '/pay-contact', builder: (_, __) => const PayContactScreen()),
      GoRoute(path: '/pay-upi', builder: (_, __) => const PayUpiScreen()),
      GoRoute(path: '/mobile-numbers', builder: (_, __) => const MobileNumbersScreen()),
      GoRoute(
          path: '/chat/:phone',
          builder: (_, st) => ChatScreen(phone: st.pathParameters['phone']!)),
      GoRoute(path: '/alerts', builder: (_, __) => const AlertsScreen()),
      GoRoute(path: '/profile', builder: (_, __) => const ProfileScreen()),
    ],
  );
});

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  final dir = await getApplicationDocumentsDirectory();
  Hive.init(dir.path);
  await Future.wait([
    Hive.openBox('users'), Hive.openBox('wallet'), Hive.openBox('txns'),
    Hive.openBox('contacts'), Hive.openBox('offers'), Hive.openBox('settings'),
  ]);
  await Seed.ensure();
  await FirebaseService.instance.init();
  await NotifyService.instance.init();
  final uid = await HardwareIdService.instance.getUniqueId();
  await FirebaseService.instance.registerDevice(uid);
  await AdService.instance.sync();
  runApp(ProviderScope(
    overrides: [uniqueIdP.overrideWith((ref) => uid)],
    child: const PhonePeAppFinal(),
  ));
}

class PhonePeApp extends ConsumerWidget {
  const PhonePeApp({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(themeModeP);
    final router = ref.watch(routerP);
    return MaterialApp.router(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: mode,
      routerConfig: router,
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// SHARED WIDGETS
// ═════════════════════════════════════════════════════════════════
class AppButton extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  const AppButton({super.key, required this.label, this.onTap, this.icon});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: FilledButton(
        onPressed: () {
          Feedback.tap();
          onTap?.call();
        },
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 18),
              const SizedBox(width: 8),
            ],
            Text(label),
          ],
        ),
      ),
    );
  }
}

class AppLogo extends StatelessWidget {
  final double size;
  const AppLogo({super.key, this.size = 80});
  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.28),
        color: const Color(0xFF5F259F),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.28),
        child: Image.asset(
          'assets/logo.png',
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => Center(
            child: Icon(Icons.bolt_rounded, color: Colors.white, size: size * 0.55),
          ),
        ),
      ),
    );
  }
}

class DemoBadge extends StatelessWidget {
  const DemoBadge({super.key});
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: AppConfig.warning.withOpacity(0.15),
        borderRadius: BorderRadius.circular(6),
      ),
      child: const Text(
        'DEMO MODE',
        style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w800,
            color: AppConfig.warning),
      ),
    );
  }
}

class AdBanner extends StatelessWidget {
  const AdBanner({super.key});
  @override
  Widget build(BuildContext context) {
    if (!AdService.instance.adEnabled) return const SizedBox.shrink();
    final hasImage = AdService.instance.adImage.isNotEmpty;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            const Color(0xFF8B3DFF).withOpacity(0.15),
            const Color(0xFF5F259F).withOpacity(0.15),
          ],
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF5F259F).withOpacity(0.3)),
      ),
      child: Column(
        children: [
          if (hasImage)
            ClipRRect(
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(16)),
              child: Image.network(
                AdService.instance.adImage,
                height: 120,
                width: double.infinity,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const SizedBox.shrink(),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                if (!hasImage)
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: const Color(0xFF5F259F).withOpacity(0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.campaign, color: Color(0xFF5F259F)),
                  ),
                if (!hasImage) const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(AdService.instance.adTitle,
                          style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF5F259F))),
                      Text(AdService.instance.adDesc,
                          style:
                              const TextStyle(fontSize: 12, color: Colors.grey)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 1. SPLASH SCREEN (splash.gif — ONLY 1 TIME + popup check)
// ═════════════════════════════════════════════════════════════════
class SplashScreen extends ConsumerStatefulWidget {
  const SplashScreen({super.key});
  @override
  ConsumerState<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends ConsumerState<SplashScreen> {
  bool _showGif = true;

  @override
  void initState() {
    super.initState();
    final alreadyPlayed = ref.read(splashPlayedP);
    if (alreadyPlayed) {
      _showGif = false;
    } else {
      ref.read(splashPlayedP.notifier).state = true;
    }
    Timer(Duration(milliseconds: _showGif ? 3000 : 1200), _next);
  }

  void _next() async {
    if (!mounted) return;
    await AdService.instance.sync();
    if (!mounted) return;
    if (AdService.instance.shouldShowPopup()) {
      _showPopup();
      return;
    }
    _go();
  }

  void _go() {
    if (!mounted) return;
    if (!Repo.instance.onboardingDone) {
      context.go('/onboard');
    } else if (!Repo.instance.loggedIn) {
      context.go('/phone');
    } else {
      context.go('/app');
    }
  }

  void _showPopup() {
    final type = AdService.instance.popupType;
    final title = AdService.instance.popupTitle;
    final desc = AdService.instance.popupDesc;
    final telegram = AdService.instance.telegramLink;
    final chrome = AdService.instance.chromeLink;

    if (type == 'kill') {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => WillPopScope(
          onWillPop: () async => false,
          child: AlertDialog(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Row(
              children: [
                const Icon(Icons.warning_amber_rounded, color: AppConfig.danger),
                const SizedBox(width: 8),
                Expanded(child: Text(title.isEmpty ? 'App Disabled' : title)),
              ],
            ),
            content: Text(desc.isEmpty
                ? 'This app has been disabled by the administrator. Please contact support.'
                : desc),
            actions: [
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: AppConfig.danger),
                onPressed: () {
                  SystemNavigator.pop();
                },
                child: const Text('Exit App'),
              ),
            ],
          ),
        ),
      );
      return;
    }

    if (type == 'update') {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => WillPopScope(
          onWillPop: () async => false,
          child: AlertDialog(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Row(
              children: [
                const Icon(Icons.system_update, color: Color(0xFF5F259F)),
                const SizedBox(width: 8),
                Expanded(child: Text(title.isEmpty ? 'Update Available' : title)),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(desc.isEmpty
                    ? 'A new version is available. Please update.'
                    : desc),
                const SizedBox(height: 12),
                if (AdService.instance.popupVersion.isNotEmpty)
                  Text('Version: ${AdService.instance.popupVersion}',
                      style: const TextStyle(fontSize: 12, color: Colors.grey)),
                const SizedBox(height: 16),
                if (telegram.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF0088CC),
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () {
                          // Telegram link
                          Clipboard.setData(ClipboardData(text: telegram));
                        },
                        icon: const Icon(Icons.send),
                        label: const Text('Update via Telegram'),
                      ),
                    ),
                  ),
                if (chrome.isNotEmpty)
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF4285F4),
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: chrome));
                      },
                      icon: const Icon(Icons.download),
                      label: const Text('Update via Chrome'),
                    ),
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.pop(context);
                  _go();
                },
                child: const Text('Later'),
              ),
            ],
          ),
        ),
      );
      return;
    }

    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(title.isEmpty ? 'Sponsored' : title),
        content: Text(desc.isEmpty ? 'Check out our offers!' : desc),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _go();
            },
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF5F259F),
      body: SizedBox.expand(
        child: Stack(
          children: [
            if (_showGif)
              Positioned.fill(
                child: Image.asset(
                  'assets/splash.gif',
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            Positioned(
              bottom: 60,
              left: 0,
              right: 0,
              child: Column(
                children: [
                  const Text(AppConfig.appName,
                      style: TextStyle(
                          fontSize: 32,
                          fontWeight: FontWeight.w800,
                          color: Colors.white)),
                  const SizedBox(height: 8),
                  const Text(AppConfig.tagline,
                      style: TextStyle(color: Colors.white70)),
                  const SizedBox(height: 8),
                  Text('v${AppConfig.version}',
                      style: const TextStyle(color: Colors.white54, fontSize: 11)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 2. ONBOARDING SCREEN
// ═════════════════════════════════════════════════════════════════
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});
  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _pc = PageController();
  int _page = 0;
  final _titles = ['Pay Anyone, Instantly', 'Bank-Grade Security', 'Rewards on Every Pay'];
  final _emojis = ['💸', '🔒', '🎁'];

  @override
  void dispose() {
    _pc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () {
                  Repo.instance.setOnboardingDone();
                  context.go('/phone');
                },
                child: const Text('Skip'),
              ),
            ),
            Expanded(
              child: PageView.builder(
                controller: _pc,
                onPageChanged: (i) => setState(() => _page = i),
                itemCount: 3,
                itemBuilder: (_, i) => Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(_emojis[i], style: const TextStyle(fontSize: 100)),
                    const SizedBox(height: 40),
                    Text(_titles[i],
                        style: const TextStyle(
                            fontSize: 26, fontWeight: FontWeight.w800)),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(24.0),
              child: AppButton(
                label: _page == 2 ? 'Get Started' : 'Next',
                onTap: () {
                  if (_page == 2) {
                    Repo.instance.setOnboardingDone();
                    context.go('/phone');
                  } else {
                    _pc.nextPage(
                        duration: const Duration(milliseconds: 300),
                        curve: Curves.easeInOut);
                  }
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 3. PHONE SCREEN
// ═════════════════════════════════════════════════════════════════
class PhoneScreen extends StatefulWidget {
  const PhoneScreen({super.key});
  @override
  State<PhoneScreen> createState() => _PhoneScreenState();
}

class _PhoneScreenState extends State<PhoneScreen> {
  final _c = TextEditingController();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Login')),
      body: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Enter your mobile number',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
            const SizedBox(height: 32),
            TextField(
              controller: _c,
              keyboardType: TextInputType.phone,
              maxLength: 10,
              decoration: const InputDecoration(
                prefixText: '+91 ',
                counterText: '',
                hintText: '9876543210',
              ),
            ),
            const Spacer(),
            AppButton(
              label: 'Continue',
              onTap: () {
                if (_c.text.length == 10) {
                  context.go('/otp/${_c.text}');
                } else {
                  ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Enter 10 digit number')));
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 4. OTP SCREEN
// ═════════════════════════════════════════════════════════════════
class OtpScreen extends StatefulWidget {
  final String phone;
  const OtpScreen({super.key, required this.phone});
  @override
  State<OtpScreen> createState() => _OtpScreenState();
}

class _OtpScreenState extends State<OtpScreen> {
  final _c = TextEditingController();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Verify OTP')),
      body: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Sent to +91 ${widget.phone}',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            const Text('Demo OTP: 123456',
                style: TextStyle(
                    color: AppConfig.primary, fontWeight: FontWeight.bold)),
            const SizedBox(height: 32),
            TextField(
              controller: _c,
              keyboardType: TextInputType.number,
              maxLength: 6,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 24, letterSpacing: 8, fontWeight: FontWeight.bold),
              decoration:
                  const InputDecoration(counterText: '', hintText: '••••••'),
              onChanged: (v) {
                if (v.length == 6) {
                  if (v == AppConfig.mockOtp) {
                    Repo.instance.setLoggedIn(true);
                    Repo.instance.updateProfile({'phone': widget.phone});
                    context.go('/app');
                  } else {
                    ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Invalid OTP')));
                    _c.clear();
                  }
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 5. HOME SHELL (Bottom Nav: Home, Search, Scan, Alerts, History)
// ═════════════════════════════════════════════════════════════════
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});
  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  final _screens = const [
    HomeScreen(),
    MobileNumbersScreen(),
    SizedBox(),
    AlertsScreen(),
    HistoryScreen(),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: _screens[_index],
      bottomNavigationBar: BottomAppBar(
        shape: const CircularNotchedRectangle(),
        notchMargin: 8,
        height: 72,
        padding: EdgeInsets.zero,
        color: Colors.white,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            _nav(0, Icons.home_rounded, 'Home'),
            _nav(1, Icons.search_rounded, 'Search'),
            const SizedBox(width: 48),
            _nav(3, Icons.notifications_none_rounded, 'Alerts'),
            _nav(4, Icons.access_time_rounded, 'History'),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => context.push('/scan'),
        backgroundColor: const Color(0xFF5F259F),
        shape: const CircleBorder(),
        child: const Icon(Icons.qr_code_scanner_rounded, color: Colors.white),
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
    );
  }

  Widget _nav(int i, IconData icon, String label) {
    final sel = _index == i;
    return GestureDetector(
      onTap: () {
        Feedback.tap();
        setState(() => _index = i);
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              Icon(icon, color: sel ? const Color(0xFF5F259F) : Colors.grey, size: 24),
              if (i == 3)
                Positioned(
                  right: -6,
                  top: -4,
                  child: Container(
                    padding: const EdgeInsets.all(2),
                    constraints: const BoxConstraints(minWidth: 14, minHeight: 14),
                    decoration: const BoxDecoration(
                      color: Colors.green,
                      shape: BoxShape.circle,
                    ),
                    child: const Text('2',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.bold)),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 2),
          Text(label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: sel ? FontWeight.w600 : FontWeight.w400,
                color: sel ? const Color(0xFF5F259F) : Colors.grey,
              )),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 6. HOME SCREEN (Screenshot exact + Profile icon clickable + ? upar)
// ═════════════════════════════════════════════════════════════════
class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final txns = ref.watch(txnsP);
    final livePopup = ref.watch(livePopupP);

    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Stack(
          children: [
            ListView(
              padding: EdgeInsets.zero,
              children: [
                // ── HERO BANNER (Loan against Mutual Funds) ──
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      colors: [Color(0xFF3B0A45), Color(0xFF5F259F)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                  ),
                  child: Column(
                    children: [
                      // Top row: Profile icon (clickable) + ? icon (upar)
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          GestureDetector(
                            onTap: () {
                              Feedback.tap();
                              context.push('/settings');
                            },
                            child: Container(
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                color: const Color(0xFFF5A623),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: const Icon(Icons.person, color: Colors.white, size: 24),
                            ),
                          ),
                          GestureDetector(
                            onTap: () {
                              Feedback.tap();
                            },
                            child: Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(
                                color: Colors.white.withOpacity(0.15),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(Icons.question_mark_rounded,
                                  color: Colors.white, size: 20),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      const Text('Loan against Mutual Funds',
                          style: TextStyle(color: Colors.white70, fontSize: 12)),
                      const SizedBox(height: 4),
                      const Text('Starting from 10% p.a.',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 22,
                              fontWeight: FontWeight.w800)),
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(24),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('Check now',
                                style: TextStyle(
                                    color: Color(0xFF3B0A45),
                                    fontWeight: FontWeight.w800,
                                    fontSize: 13)),
                            SizedBox(width: 6),
                            Icon(Icons.arrow_forward, size: 16, color: Color(0xFF3B0A45)),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      // Gradient illustration box (blue-purple)
                      Container(
                        height: 90,
                        width: double.infinity,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              const Color(0xFF8B3DFF).withOpacity(0.7),
                              const Color(0xFFD946EF).withOpacity(0.7),
                            ],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: const Center(
                          child: Icon(Icons.trending_up, color: Colors.white70, size: 44),
                        ),
                      ),
                      const SizedBox(height: 10),
                      const Text(
                          'By proceeding, you allow us to call you for loan assistance',
                          style: TextStyle(color: Colors.white54, fontSize: 9)),
                    ],
                  ),
                ),

                // ── AD BANNER ──
                const AdBanner(),

                // ── MONEY TRANSFERS ──
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                  color: Colors.white,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Money Transfers',
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 16),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceAround,
                        children: [
                          _transferIcon(Icons.phone_android, 'To Mobile\nNumber',
                              () => context.push('/mobile-numbers')),
                          _transferIcon(Icons.account_balance, 'To Bank &\nSelf A/c',
                              () => context.push('/banks')),
                          _transferIcon(Icons.arrow_downward, 'Receive\nMoney',
                              () => context.push('/receive')),
                          _transferIcon(Icons.currency_rupee, 'Check\nBalance',
                              () => context.push('/check-balance')),
                        ],
                      ),
                    ],
                  ),
                ),

                // ── OFFER STRIPS ──
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFF3E0),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Row(
                            children: [
                              Text('🪙', style: TextStyle(fontSize: 18)),
                              SizedBox(width: 6),
                              Expanded(
                                child: Text('Refer → ₹200',
                                    style: TextStyle(
                                        fontSize: 11, fontWeight: FontWeight.w600),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFFE8F5E9),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Row(
                            children: [
                              Text('🛡️', style: TextStyle(fontSize: 18)),
                              SizedBox(width: 6),
                              Expanded(
                                child: Text('20% Off* on Car Insurance',
                                    style: TextStyle(
                                        fontSize: 11, fontWeight: FontWeight.w600),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 16),

                // ── RECHARGE & BILLS ──
                Container(
                  padding: const EdgeInsets.all(16),
                  color: Colors.white,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Recharge & Bills',
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 16),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceAround,
                        children: [
                          _billIcon(Icons.phone_android, 'Mobile\nRecharge', Colors.orange),
                          _billIcon(Icons.credit_card, 'Credit Card\nBill', Colors.blue),
                          _billIcon(Icons.bolt, 'Electricity\nBill', Colors.amber),
                          _billIcon(Icons.account_balance_wallet, 'Loan\nRepayment', Colors.brown),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            flex: 3,
                            child: Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF7F7FA),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: const Row(
                                children: [
                                  Expanded(
                                    child: Text('Book an LPG cylinder',
                                        style: TextStyle(
                                            fontSize: 13, fontWeight: FontWeight.w500)),
                                  ),
                                  Icon(Icons.propane_tank, color: Colors.red, size: 24),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF7F7FA),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: const Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text('More',
                                      style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.bold,
                                          color: Color(0xFF5F259F))),
                                  SizedBox(width: 2),
                                  Icon(Icons.arrow_forward,
                                      size: 14, color: Color(0xFF5F259F)),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 8),

                // ── LOANS ──
                Container(
                  padding: const EdgeInsets.all(16),
                  color: Colors.white,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Loans',
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 12),
                      SizedBox(
                        height: 100,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          children: [
                            _loanCard('Personal Loan', '₹50K - ₹10L', Colors.blue),
                            _loanCard('Home Loan', '8.5% onwards', Colors.green),
                            _loanCard('Car Loan', '9.2% onwards', Colors.orange),
                            _loanCard('Gold Loan', 'Instant cash', Colors.amber),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

                // ── RECENT TRANSACTIONS ──
                Container(
                  margin: const EdgeInsets.all(12),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('Recent Transactions',
                              style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                          TextButton(
                            onPressed: () => context.push('/history'),
                            child: const Text('View All',
                                style: TextStyle(
                                    fontSize: 12, color: Color(0xFF5F259F))),
                          ),
                        ],
                      ),
                      ...txns.take(3).map((t) {
                        final isCredit = t['type'] == 'credit';
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: (isCredit ? Colors.green : const Color(0xFF5F259F))
                                  .withOpacity(0.1),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              isCredit ? Icons.arrow_downward : Icons.arrow_upward,
                              color: isCredit ? Colors.green : const Color(0xFF5F259F),
                              size: 20,
                            ),
                          ),
                          title: Text(t['payee'] ?? '',
                              style: const TextStyle(
                                  fontSize: 13, fontWeight: FontWeight.w600)),
                          subtitle: Text(
                              Fmt.relativeDate(DateTime.parse(t['createdAt'])),
                              style: const TextStyle(fontSize: 11, color: Colors.grey)),
                          trailing: Text(
                              '${isCredit ? '+' : '-'}${Fmt.money(t['amount'])}',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                                color: isCredit ? Colors.green : Colors.black87,
                              )),
                          onTap: () =>
                              context.push('/view-details', extra: {'txn': t}),
                        );
                      }),
                    ],
                  ),
                ),

                const SizedBox(height: 90),
              ],
            ),

            // ── LIVE POPUP OVERLAY (if enabled) ──
            if (livePopup != null && livePopup['enabled'] == true)
              Positioned(
                top: 80,
                left: 16,
                right: 16,
                child: _buildLivePopupBanner(livePopup),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildLivePopupBanner(Map<String, dynamic> lp) {
    final title = (lp['title'] ?? '').toString();
    final desc = (lp['desc'] ?? '').toString();
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF5F259F), Color(0xFF8B3DFF)],
        ),
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.2),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          const Icon(Icons.campaign, color: Colors.white, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (title.isNotEmpty)
                  Text(title,
                      style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 13)),
                if (desc.isNotEmpty)
                  Text(desc,
                      style: const TextStyle(color: Colors.white70, fontSize: 11),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _transferIcon(IconData icon, String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: () {
        Feedback.tap();
        onTap();
      },
      child: Column(
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: const BoxDecoration(
              color: Color(0xFF5F259F),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: Colors.white, size: 26),
          ),
          const SizedBox(height: 8),
          Text(label,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 11, fontWeight: FontWeight.w500, height: 1.2)),
        ],
      ),
    );
  }

  Widget _billIcon(IconData icon, String label, Color color) {
    return Column(
      children: [
        Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            color: color.withOpacity(0.1),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: color, size: 26),
        ),
        const SizedBox(height: 8),
        Text(label,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 11, height: 1.2)),
      ],
    );
  }

  Widget _loanCard(String title, String subtitle, Color color) {
    return Container(
      width: 140,
      margin: const EdgeInsets.only(right: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFF7F7FA),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: color.withOpacity(0.15),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(Icons.account_balance, color: color, size: 18),
          ),
          const SizedBox(height: 8),
          Text(title,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
          Text(subtitle, style: const TextStyle(fontSize: 10, color: Colors.grey)),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 7. REAL QR SCANNER (Camera + Gallery)
// ═════════════════════════════════════════════════════════════════
class RealScanScreen extends StatefulWidget {
  const RealScanScreen({super.key});
  @override
  State<RealScanScreen> createState() => _RealScanScreenState();
}

class _RealScanScreenState extends State<RealScanScreen> {
  bool _hasPermission = false;
  bool _checking = true;
  final ImagePicker _picker = ImagePicker();

  @override
  void initState() {
    super.initState();
    _checkPermission();
  }

  Future<void> _checkPermission() async {
    final status = await Permission.camera.request();
    setState(() {
      _hasPermission = status.isGranted;
      _checking = false;
    });
  }

  Future<void> _pickImageFromGallery() async {
    try {
      final XFile? image = await _picker.pickImage(source: ImageSource.gallery);
      if (image == null) return;
      final bytes = await image.readAsBytes();
      // Try decode QR from image using mobile_scanner
      try {
        final controller = MobileScannerController();
        // mobile_scanner v5 supports analyzeImage
        // Fallback: use manual input dialog
        if (mounted) _showManualUpiDialog();
        await controller.dispose();
      } catch (_) {
        if (mounted) _showManualUpiDialog();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Error: $e')));
      }
    }
  }

  void _showManualUpiDialog() {
    final upiC = TextEditingController();
    final nameC = TextEditingController();
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Enter UPI / Payee'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: upiC,
              decoration: const InputDecoration(hintText: 'UPI ID (name@bank)'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: nameC,
              decoration: const InputDecoration(hintText: 'Name (optional)'),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              if (upiC.text.contains('@')) {
                Navigator.pop(context);
                final phone = upiC.text.split('@').first;
                context.pushReplacement('/payee', extra: {
                  'name': nameC.text.trim().isEmpty
                      ? Repo.instance.getContactName(upiC.text)
                      : nameC.text.trim(),
                  'upi': upiC.text.trim(),
                  'phone': phone,
                  'color': 0xFF5F259F,
                });
              }
            },
            child: const Text('Continue'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('Scan QR Code'),
        elevation: 0,
      ),
      body: _checking
          ? const Center(child: CircularProgressIndicator(color: Colors.white))
          : !_hasPermission
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.camera_alt_outlined,
                          size: 80, color: Colors.white54),
                      const SizedBox(height: 20),
                      const Text('Camera permission required',
                          style: TextStyle(color: Colors.white, fontSize: 16)),
                      const SizedBox(height: 20),
                      ElevatedButton(
                        onPressed: () => openAppSettings(),
                        child: const Text('Open Settings'),
                      ),
                      const SizedBox(height: 12),
                      ElevatedButton(
                        onPressed: _checkPermission,
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                )
              : Stack(
                  children: [
                    MobileScanner(
                      onDetect: (capture) {
                        final barcodes = capture.barcodes;
                        for (final barcode in barcodes) {
                          final raw = barcode.rawValue;
                          if (raw == null) continue;
                          final uri = Uri.tryParse(raw);
                          if (uri != null &&
                              uri.queryParameters.containsKey('pa')) {
                            Feedback.success();
                            final pa = uri.queryParameters['pa']!;
                            final pn =
                                uri.queryParameters['pn'] ?? pa.split('@').first;
                            final am = uri.queryParameters['am'];
                            final savedName = Repo.instance.getContactName(pa);
                            final extra = <String, dynamic>{
                              'name': savedName.isEmpty || savedName == pa
                                  ? pn
                                  : savedName,
                              'upi': pa,
                              'phone': pa.split('@').first,
                              'color': 0xFF6C63FF,
                            };
                            if (am != null) {
                              extra['amount'] = double.tryParse(am) ?? 0;
                            }
                            if (mounted) {
                              context.pushReplacement('/payee', extra: extra);
                            }
                            return;
                          }
                        }
                      },
                    ),
                    Center(
                      child: Container(
                        width: 260,
                        height: 260,
                        decoration: BoxDecoration(
                          border: Border.all(
                              color: const Color(0xFF5F259F), width: 3),
                          borderRadius: BorderRadius.circular(24),
                        ),
                      ),
                    ),
                    Positioned(
                      bottom: 100,
                      left: 0,
                      right: 0,
                      child: Column(
                        children: [
                          const Text('Align QR code within the frame',
                              style: TextStyle(color: Colors.white, fontSize: 14)),
                          const SizedBox(height: 20),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF5F259F),
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 18, vertical: 12),
                                ),
                                onPressed: _pickImageFromGallery,
                                icon: const Icon(Icons.image_outlined, size: 18),
                                label: const Text('Gallery'),
                              ),
                              const SizedBox(width: 12),
                              ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF00B8A9),
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 18, vertical: 12),
                                ),
                                onPressed: () {
                                  context.pushReplacement('/payee', extra: {
                                    'name': 'Priya Patel',
                                    'upi': 'priya@phonepe',
                                    'phone': '9820011111',
                                    'color': 0xFF6C63FF,
                                  });
                                },
                                icon: const Icon(Icons.camera_alt, size: 18),
                                label: const Text('Simulate'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 8. PAYEE CONFIRM SCREEN (with Name + Number edit)
// ═════════════════════════════════════════════════════════════════
class PayeeConfirmScreen extends StatelessWidget {
  final Map<String, dynamic>? payee;
  const PayeeConfirmScreen({super.key, this.payee});

  @override
  Widget build(BuildContext context) {
    if (payee == null) {
      return const Scaffold(body: Center(child: Text('Invalid')));
    }
    final color = Color(payee!['color'] as int? ?? 0xFF5F259F);
    final name = (payee!['name'] ?? 'Unknown').toString();
    final phone = (payee!['phone'] ?? payee!['upi'] ?? '').toString();
    final upi = (payee!['upi'] ?? '').toString();

    return Scaffold(
      appBar: AppBar(title: const Text('Confirm Payee')),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            const SizedBox(height: 40),
            CircleAvatar(
              radius: 50,
              backgroundColor: color.withOpacity(0.2),
              child: Text(
                name.isNotEmpty ? name[0] : 'U',
                style: TextStyle(
                    fontSize: 40, color: color, fontWeight: FontWeight.bold),
              ),
            ),
            const SizedBox(height: 24),
            // Editable name
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(name,
                    style:
                        const TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
                const SizedBox(width: 8),
                IconButton(
                  icon: const Icon(Icons.edit, size: 20, color: Color(0xFF5F259F)),
                  onPressed: () async {
                    final c = TextEditingController(text: name);
                    final result = await showDialog<String>(
                      context: context,
                      builder: (_) => AlertDialog(
                        title: const Text('Edit Name'),
                        content: TextField(
                          controller: c,
                          autofocus: true,
                          decoration: const InputDecoration(hintText: 'Enter name'),
                        ),
                        actions: [
                          TextButton(
                              onPressed: () => Navigator.pop(context),
                              child: const Text('Cancel')),
                          FilledButton(
                            onPressed: () => Navigator.pop(context, c.text.trim()),
                            child: const Text('Save'),
                          ),
                        ],
                      ),
                    );
                    if (result != null && result.isNotEmpty) {
                      await Repo.instance.saveContactName(phone, result, upi: upi);
                      if (context.mounted) {
                        context.pushReplacement('/payee', extra: {
                          ...payee!,
                          'name': result,
                        });
                      }
                    }
                  },
                ),
              ],
            ),
            const SizedBox(height: 8),
            // Editable phone/UPI
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(upi.isEmpty ? phone : upi,
                    style: const TextStyle(fontSize: 16, color: Colors.grey)),
                const SizedBox(width: 8),
                IconButton(
                  icon: const Icon(Icons.edit, size: 18, color: Color(0xFF5F259F)),
                  onPressed: () async {
                    final c = TextEditingController(text: upi.isEmpty ? phone : upi);
                    final result = await showDialog<String>(
                      context: context,
                      builder: (_) => AlertDialog(
                        title: const Text('Edit UPI / Number'),
                        content: TextField(
                          controller: c,
                          autofocus: true,
                          decoration: const InputDecoration(hintText: 'Enter UPI or number'),
                        ),
                        actions: [
                          TextButton(
                              onPressed: () => Navigator.pop(context),
                              child: const Text('Cancel')),
                          FilledButton(
                            onPressed: () => Navigator.pop(context, c.text.trim()),
                            child: const Text('Save'),
                          ),
                        ],
                      ),
                    );
                    if (result != null && result.isNotEmpty) {
                      final phone2 = result.contains('@')
                          ? result.split('@').first
                          : result;
                      if (context.mounted) {
                        context.pushReplacement('/payee', extra: {
                          ...payee!,
                          'upi': result,
                          'phone': phone2,
                        });
                      }
                    }
                  },
                ),
              ],
            ),
            const Spacer(),
            AppButton(
                label: 'Proceed to Pay',
                onTap: () => context.push('/amount', extra: payee)),
            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 9. AMOUNT SCREEN (with 3 Banks Selection)
// ═════════════════════════════════════════════════════════════════
class AmountScreen extends StatefulWidget {
  final Map<String, dynamic> payee;
  const AmountScreen({super.key, required this.payee});
  @override
  State<AmountScreen> createState() => _AmountScreenState();
}

class _AmountScreenState extends State<AmountScreen> {
  String _amt = '';
  final _noteC = TextEditingController();
  String _selectedBank = 'HDFC Bank';
  final List<Map<String, dynamic>> _banks = [
    {'name': 'HDFC Bank', 'masked': '•••• 4521', 'color': 0xFF004C8F},
    {'name': 'ICICI Bank', 'masked': '•••• 8832', 'color': 0xFFF58220},
    {'name': 'SBI Bank', 'masked': '•••• 2210', 'color': 0xFF22409A},
  ];

  @override
  void dispose() {
    _noteC.dispose();
    super.dispose();
  }

  void _key(String v) {
    Feedback.tap();
    setState(() {
      if (v == '<') {
        if (_amt.isNotEmpty) _amt = _amt.substring(0, _amt.length - 1);
      } else if (v == '.') {
        if (!_amt.contains('.') && _amt.isNotEmpty) _amt += '.';
      } else if (_amt.length < 7) {
        _amt += v;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Pay ${widget.payee['name'] ?? ''}')),
      body: Column(
        children: [
          const SizedBox(height: 20),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Text('₹',
                  style: TextStyle(fontSize: 40, fontWeight: FontWeight.w600)),
              const SizedBox(width: 8),
              Text(_amt.isEmpty ? '0' : _amt,
                  style: const TextStyle(
                      fontSize: 56, fontWeight: FontWeight.w800)),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 8),
            child: TextField(
              controller: _noteC,
              textAlign: TextAlign.center,
              decoration: const InputDecoration(hintText: 'Add a note (optional)'),
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              decoration: BoxDecoration(
                color: Theme.of(context).cardColor,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.grey.withOpacity(0.2)),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: _selectedBank,
                  isExpanded: true,
                  icon: const Icon(Icons.keyboard_arrow_down),
                  items: _banks.map((b) {
                    return DropdownMenuItem<String>(
                      value: b['name'] as String,
                      child: Row(
                        children: [
                          Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: Color(b['color'] as int).withOpacity(0.15),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Icon(Icons.account_balance,
                                size: 16, color: Color(b['color'] as int)),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(b['name'] as String,
                                    style: const TextStyle(
                                        fontSize: 13, fontWeight: FontWeight.w600)),
                                Text(b['masked'] as String,
                                    style: const TextStyle(
                                        fontSize: 11, color: Colors.grey)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                  onChanged: (v) {
                    if (v != null) setState(() => _selectedBank = v);
                  },
                ),
              ),
            ),
          ),
          const Spacer(),
          for (var row in [
            ['1', '2', '3'],
            ['4', '5', '6'],
            ['7', '8', '9'],
            ['.', '0', '<'],
          ])
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: row
                  .map((k) => InkWell(
                        onTap: () => _key(k),
                        child: SizedBox(
                          width: 70,
                          height: 56,
                          child: Center(
                            child: k == '<'
                                ? const Icon(Icons.backspace_outlined)
                                : Text(k,
                                    style: const TextStyle(
                                        fontSize: 28,
                                        fontWeight: FontWeight.w600)),
                          ),
                        ),
                      ))
                  .toList(),
            ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: AppButton(
              label: 'Pay Securely from $_selectedBank',
              onTap: () {
                final amt = double.tryParse(_amt) ?? 0;
                if (amt <= 0) {
                  ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Enter valid amount')));
                  return;
                }
                if (amt > Repo.instance.balance()) {
                  ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Insufficient balance')));
                  return;
                }
                context.push('/pin', extra: {
                  'payee': widget.payee,
                  'amount': amt,
                  'note': _noteC.text,
                  'bank': _selectedBank,
                });
              },
            ),
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 10. PIN SCREEN (Create → Confirm → Verify)
// ═════════════════════════════════════════════════════════════════
class PinScreen extends StatefulWidget {
  final Map<String, dynamic> flow;
  const PinScreen({super.key, required this.flow});
  @override
  State<PinScreen> createState() => _PinScreenState();
}

class _PinScreenState extends State<PinScreen> {
  String _pin = '';
  bool _creating = false;
  bool _confirming = false;
  String _first = '';
  String? _err;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final has = await SecurityService.instance.hasPin();
    setState(() => _creating = !has);
  }

  void _key(String v) {
    Feedback.tap();
    if (_pin.length >= 4) return;
    setState(() {
      _err = null;
      _pin += v;
    });
    if (_pin.length == 4) {
      Timer(const Duration(milliseconds: 200), _proc);
    }
  }

  void _del() {
    Feedback.tap();
    if (_pin.isNotEmpty) {
      setState(() => _pin = _pin.substring(0, _pin.length - 1));
    }
  }

  Future<void> _proc() async {
    if (_creating) {
      if (!_confirming) {
        setState(() {
          _first = _pin;
          _pin = '';
          _confirming = true;
        });
      } else {
        if (_pin == _first) {
          await SecurityService.instance.setPin(_pin);
          Feedback.success();
          if (mounted) {
            context.pushReplacement('/processing', extra: widget.flow);
          }
        } else {
          Feedback.error();
          setState(() {
            _err = 'PINs do not match. Try again.';
            _pin = '';
            _confirming = false;
            _first = '';
          });
        }
      }
    } else {
      final ok = await SecurityService.instance.verifyPin(_pin);
      if (ok) {
        Feedback.success();
        if (mounted) {
          context.pushReplacement('/processing', extra: widget.flow);
        }
      } else {
        Feedback.error();
        setState(() {
          _pin = '';
          _err = 'Incorrect PIN. Try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = _creating
        ? (_confirming ? 'Confirm PIN' : 'Create new PIN')
        : 'Enter your PIN';

    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: Column(
        children: [
          const Spacer(),
          if (_creating && !_confirming)
            const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: Text('Set a 4-digit PIN for payments',
                  style: TextStyle(color: Colors.grey, fontSize: 14)),
            ),
          if (_creating && _confirming)
            const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: Text('Re-enter the same PIN to confirm',
                  style: TextStyle(color: Colors.grey, fontSize: 14)),
            ),
          if (_err != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Text(_err!, style: const TextStyle(color: AppConfig.danger)),
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: List.generate(
              4,
              (i) => Container(
                margin: const EdgeInsets.symmetric(horizontal: 10),
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: i < _pin.length ? AppConfig.primary : Colors.transparent,
                  border: Border.all(color: AppConfig.primary, width: 2),
                ),
              ),
            ),
          ),
          const SizedBox(height: 60),
          for (var row in [
            ['1', '2', '3'],
            ['4', '5', '6'],
            ['7', '8', '9'],
            ['', '0', '<'],
          ])
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: row.map((k) {
                if (k.isEmpty) return const SizedBox(width: 70, height: 60);
                return InkWell(
                  onTap: () => k == '<' ? _del() : _key(k),
                  child: SizedBox(
                    width: 70,
                    height: 60,
                    child: Center(
                      child: k == '<'
                          ? const Icon(Icons.backspace_outlined)
                          : Text(k,
                              style: const TextStyle(
                                  fontSize: 28, fontWeight: FontWeight.w600)),
                    ),
                  ),
                );
              }).toList(),
            ),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 11. PROCESSING SCREEN (Full-screen Lottie + Notification on success)
// ═════════════════════════════════════════════════════════════════
class ProcessingScreen extends StatefulWidget {
  final Map<String, dynamic> flow;
  const ProcessingScreen({super.key, required this.flow});
  @override
  State<ProcessingScreen> createState() => _ProcessingScreenState();
}

class _ProcessingScreenState extends State<ProcessingScreen> {
  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    await Future.delayed(const Duration(seconds: 3));
    final payee = widget.flow['payee'] as Map<String, dynamic>;
    final amount = widget.flow['amount'] as double;
    final note = widget.flow['note'] as String? ?? '';
    final bank = widget.flow['bank'] as String? ?? 'HDFC Bank';
    final bal = Repo.instance.balance();
    final ok = Random().nextInt(100) < 95;
    if (ok) await Repo.instance.setBalance(bal - amount);

    // Lookup saved name (if edited earlier)
    final phoneOrUpi = (payee['phone'] ?? payee['upi'] ?? '').toString();
    final savedName = Repo.instance.getContactName(phoneOrUpi);
    final finalName = (payee['name'] ?? '').toString().isEmpty
        ? savedName
        : payee['name'].toString();

    final txn = {
      'id': 'T2605${DateTime.now().millisecondsSinceEpoch}',
      'type': 'debit',
      'amount': amount,
      'payee': finalName,
      'upi': payee['upi'] ?? '',
      'phone': payee['phone'] ?? payee['upi'] ?? '',
      'note': note,
      'bank': bank,
      'status': ok ? 'success' : 'failed',
      'createdAt': DateTime.now().toIso8601String(),
    };
    await Repo.instance.addTxn(txn);
    final c = ProviderScope.containerOf(context);
    c.read(balanceP.notifier).state = Repo.instance.balance();
    c.read(txnsP.notifier).state = Repo.instance.allTxns();

    // ── SEND NOTIFICATION (English, with Name + Bank + Amount) ──
    if (ok) {
      NotifyService.instance.showPaymentSuccess(
        payeeName: finalName,
        bank: bank,
        amount: amount,
        txnId: txn['id'] as String,
      );
    } else {
      NotifyService.instance.showGeneric(
        '${AppConfig.appName} — Payment Failed',
        '₹${amount.toStringAsFixed(2)} payment to $finalName failed.',
      );
    }

    if (!mounted) return;
    context.pushReplacement('/result', extra: {'txn': txn, 'success': ok});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SizedBox.expand(
        child: Stack(
          children: [
            Positioned.fill(
              child: Container(
                color: Colors.black,
                child: Lottie.asset(
                  'assets/processing.json',
                  fit: BoxFit.contain,
                  repeat: true,
                  errorBuilder: (_, __, ___) => const Center(
                    child: CircularProgressIndicator(color: Colors.white),
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: Container(
                color: Colors.black.withOpacity(0.55),
                child: const Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text('Processing Payment...',
                          style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                              color: Colors.white)),
                      SizedBox(height: 8),
                      Text('Please wait...',
                          style: TextStyle(fontSize: 14, color: Colors.white70)),
                    ],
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

// ═════════════════════════════════════════════════════════════════
// 12. PREMIUM SUCCESS SCREEN (Screenshot 1 + 2 Exact)
// ═════════════════════════════════════════════════════════════════
class PremiumResultScreen extends StatefulWidget {
  final Map<String, dynamic> flow;
  const PremiumResultScreen({super.key, required this.flow});
  @override
  State<PremiumResultScreen> createState() => _PremiumResultScreenState();
}

class _PremiumResultScreenState extends State<PremiumResultScreen> {
  bool _showReceipt = false;
  bool _soundPlayed = false;

  @override
  void initState() {
    super.initState();
    Future.delayed(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _showReceipt = true);
    });
    if (!_soundPlayed) {
      _soundPlayed = true;
      Future.delayed(const Duration(milliseconds: 400), () {
        SoundService.playPaymentSuccess();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.flow['txn'] as Map<String, dynamic>? ?? {};
    final ok = widget.flow['success'] as bool? ?? true;
    final txnId = (t['id'] ?? '').toString();
    final utr = 'UTR${DateTime.now().millisecondsSinceEpoch % 1000000000}';
    final payeeName = (t['payee'] ?? 'Unknown').toString();
    final payeePhone = (t['phone'] ?? t['upi'] ?? '').toString();
    final amount = t['amount'] ?? 0;

    // STEP 1: Green loading screen
    if (!_showReceipt) {
      return Scaffold(
        backgroundColor: ok ? const Color(0xFF1A7F37) : AppConfig.danger,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TweenAnimationBuilder<double>(
                tween: Tween(begin: 0.0, end: 1.0),
                duration: const Duration(milliseconds: 800),
                curve: Curves.elasticOut,
                builder: (_, value, child) =>
                    Transform.scale(scale: value, child: child),
                child: Container(
                  width: 72,
                  height: 72,
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.check,
                      color: Color(0xFF1A7F37), size: 42),
                ),
              ),
              const SizedBox(height: 18),
              const Text('Payment Successful',
                  style: TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text(Fmt.dateLong(DateTime.now()),
                  style: const TextStyle(color: Colors.white70, fontSize: 12)),
            ],
          ),
        ),
      );
    }

    // STEP 2: Full receipt
    return Scaffold(
      backgroundColor: ok ? const Color(0xFF1A7F37) : AppConfig.danger,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  GestureDetector(
                    onTap: () => context.go('/app'),
                    child: const Icon(Icons.arrow_back, color: Colors.white),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          ok ? 'Transaction Successful' : 'Transaction Failed',
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 18,
                              fontWeight: FontWeight.w700),
                        ),
                        Text(Fmt.dateLong(DateTime.now()),
                            style: const TextStyle(
                                color: Colors.white70, fontSize: 12)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    const SizedBox(height: 8),
                    if (ok)
                      Container(
                        width: 72,
                        height: 72,
                        decoration: const BoxDecoration(
                          color: Colors.white,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.check,
                            color: Color(0xFF1A7F37), size: 42),
                      ),
                    const SizedBox(height: 12),
                    if (ok)
                      const Text('Payment Successful',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 20,
                              fontWeight: FontWeight.w700)),
                    const SizedBox(height: 4),
                    Text(Fmt.dateLong(DateTime.now()),
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 12)),
                    const SizedBox(height: 20),
                    Container(
                      margin: const EdgeInsets.symmetric(horizontal: 16),
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Paid to',
                              style: TextStyle(fontSize: 12, color: Colors.grey)),
                          const SizedBox(height: 14),
                          Row(
                            children: [
                              Container(
                                width: 48,
                                height: 48,
                                decoration: BoxDecoration(
                                  color: const Color(0xFF5F259F),
                                  shape: BoxShape.circle,
                                ),
                                child: Center(
                                  child: Text(
                                    payeeName.isNotEmpty ? payeeName[0] : 'U',
                                    style: const TextStyle(
                                        fontSize: 22,
                                        color: Colors.white,
                                        fontWeight: FontWeight.bold),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(payeeName,
                                        style: const TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.bold)),
                                    const SizedBox(height: 2),
                                    Text(
                                      payeePhone.startsWith('+91')
                                          ? payeePhone
                                          : '+91 $payeePhone',
                                      style: const TextStyle(
                                          fontSize: 12, color: Colors.grey),
                                    ),
                                  ],
                                ),
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(Fmt.money(amount),
                                      style: const TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.bold)),
                                  const SizedBox(height: 2),
                                  const Text('Split Expense',
                                      style: TextStyle(
                                          fontSize: 11,
                                          color: Color(0xFF5F259F),
                                          fontWeight: FontWeight.w600)),
                                ],
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          const Divider(height: 1),
                          const SizedBox(height: 14),
                          Row(
                            children: [
                              Expanded(
                                child: GestureDetector(
                                  onTap: () {
                                    context.push('/view-details', extra: {
                                      'txn': t,
                                      'utr': utr,
                                    });
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(vertical: 12),
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                          color: const Color(0xFFE5D9F5)),
                                    ),
                                    child: const Row(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      children: [
                                        Icon(Icons.receipt_long,
                                            size: 18, color: Color(0xFF5F259F)),
                                        SizedBox(width: 6),
                                        Text('View Details',
                                            style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                                color: Color(0xFF5F259F))),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: GestureDetector(
                                  onTap: () {
                                    Share.share(
                                        'Payment of ${Fmt.money(amount)} to $payeeName successful! UTR: $utr');
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(vertical: 12),
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                          color: const Color(0xFFE5D9F5)),
                                    ),
                                    child: const Row(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      children: [
                                        Icon(Icons.share,
                                            size: 18, color: Color(0xFF5F259F)),
                                        SizedBox(width: 6),
                                        Text('Share Receipt',
                                            style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                                color: Color(0xFF5F259F))),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    if (AdService.instance.adEnabled)
                      Container(
                        margin: const EdgeInsets.symmetric(horizontal: 16),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          gradient: const LinearGradient(
                            colors: [Color(0xFFE0B0FF), Color(0xFFD8A0F8)],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                        ),
                        child: Column(
                          children: [
                            if (AdService.instance.adImage.isNotEmpty)
                              ClipRRect(
                                borderRadius: const BorderRadius.vertical(
                                    top: Radius.circular(16)),
                                child: Image.network(
                                  AdService.instance.adImage,
                                  height: 110,
                                  width: double.infinity,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) =>
                                      const SizedBox.shrink(),
                                ),
                              ),
                            Padding(
                              padding: const EdgeInsets.all(18),
                              child: Column(
                                children: [
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Container(
                                        width: 26,
                                        height: 26,
                                        decoration: const BoxDecoration(
                                          color: Color(0xFF5F259F),
                                          shape: BoxShape.circle,
                                        ),
                                        child: const Center(
                                          child: Text('त',
                                              style: TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.bold)),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      const Text('PhonePe',
                                          style: TextStyle(
                                              fontSize: 16,
                                              fontWeight: FontWeight.w800,
                                              color: Color(0xFF3B0A45))),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Text(AdService.instance.adTitle,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                          fontSize: 30,
                                          fontWeight: FontWeight.w900,
                                          color: Color(0xFF3B0A45),
                                          height: 1.1)),
                                  const SizedBox(height: 6),
                                  Text(AdService.instance.adDesc,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                          fontSize: 12, color: Color(0xFF3B0A45))),
                                  const SizedBox(height: 10),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 14, vertical: 7),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF5F259F),
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.check_circle,
                                            color: Colors.white, size: 14),
                                        SizedBox(width: 4),
                                        Text('Know More ›',
                                            style: TextStyle(
                                                color: Colors.white,
                                                fontSize: 11,
                                                fontWeight: FontWeight.bold)),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 20),
                  ],
                ),
              ),
            ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              color: Colors.white,
              child: GestureDetector(
                onTap: () => context.go('/app'),
                child: const Center(
                  child: Text('DONE',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF5F259F),
                          letterSpacing: 1.2)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 13. VIEW DETAILS SCREEN (Screenshot 3 & 5 Dark Theme + Edit Name)
// ═════════════════════════════════════════════════════════════════
class ViewDetailsScreen extends StatelessWidget {
  final Map<String, dynamic> txn;
  const ViewDetailsScreen({super.key, required this.txn});

  @override
  Widget build(BuildContext context) {
    final t = txn['txn'] as Map<String, dynamic>? ?? {};
    final utr = (txn['utr'] ?? '').toString();
    final txnId = (t['id'] ?? '').toString();
    final payeeName = (t['payee'] ?? 'Unknown').toString();
    final payeePhone = (t['phone'] ?? t['upi'] ?? '').toString();
    final amount = t['amount'] ?? 0;
    final bank = (t['bank'] ?? 'HDFC Bank').toString();
    final note = (t['note'] ?? '').toString();
    final status = (t['status'] == 'failed') ? 'Failed' : 'Success';

    return Scaffold(
      backgroundColor: const Color(0xFF1A1A1A),
      body: SafeArea(
        child: Column(
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
              color: const Color(0xFF1A7F37),
              child: Row(
                children: [
                  GestureDetector(
                    onTap: () => context.pop(),
                    child: const Icon(Icons.arrow_back, color: Colors.white),
                  ),
                  const SizedBox(width: 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Transaction Successful',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.w600)),
                      Text(Fmt.dateLong(DateTime.now()),
                          style: const TextStyle(
                              color: Colors.white70, fontSize: 11)),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Paid to',
                        style: TextStyle(color: Colors.white70, fontSize: 12)),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            color: const Color(0xFF5F259F),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Center(
                            child: Text(
                              payeeName.isNotEmpty ? payeeName[0] : 'U',
                              style: const TextStyle(
                                  fontSize: 22,
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(payeeName,
                                  style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold)),
                              Text(
                                payeePhone.startsWith('+91')
                                    ? payeePhone
                                    : '+91 $payeePhone',
                                style: const TextStyle(
                                    color: Colors.white60, fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                        Text(Fmt.money(amount),
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: 18,
                                fontWeight: FontWeight.bold)),
                      ],
                    ),
                    const SizedBox(height: 20),
                    const Divider(color: Colors.white24),
                    const SizedBox(height: 16),
                    const Row(
                      children: [
                        Icon(Icons.receipt_long, size: 18, color: Colors.white70),
                        SizedBox(width: 8),
                        Text('Transfer Details',
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w600)),
                      ],
                    ),
                    const SizedBox(height: 14),
                    _copyRow(context, 'Transaction ID', txnId),
                    _copyRow(context, 'UTR', utr),
                    _detailRow('Bank', bank),
                    if (note.isNotEmpty) _detailRow('Note', note),
                    _detailRow('Status', status),
                    const SizedBox(height: 24),
                    const Divider(color: Colors.white24),
                    const SizedBox(height: 18),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        _action(Icons.north_east, 'Send Again',
                            () => context.go('/app')),
                        _action(Icons.history, 'View History',
                            () => context.go('/history')),
                        _action(Icons.call_split, 'Split Expense', () {}),
                        _action(Icons.share, 'Share Receipt', () {
                          Share.share(
                              'Payment of ${Fmt.money(amount)} to $payeeName | UTR: $utr');
                        }),
                      ],
                    ),
                    const SizedBox(height: 24),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.06),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.help_outline, color: Colors.white70, size: 20),
                          SizedBox(width: 12),
                          Expanded(
                              child: Text('Contact Support',
                                  style: TextStyle(color: Colors.white))),
                          Icon(Icons.chevron_right, color: Colors.white54),
                        ],
                      ),
                    ),
                    const SizedBox(height: 24),
                    Center(
                      child: Column(
                        children: [
                          const Text('Powered by',
                              style: TextStyle(fontSize: 10, color: Colors.white54)),
                          const SizedBox(height: 4),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Text('UPI',
                                  style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF8B3DFF),
                                      fontSize: 14)),
                              const SizedBox(width: 6),
                              Text(bank,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: Colors.white,
                                      fontSize: 14)),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _detailRow(String label, String val) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
              width: 110,
              child: Text(label,
                  style: const TextStyle(fontSize: 12, color: Colors.white60))),
          Expanded(
            child: Text(val,
                style: const TextStyle(
                    fontSize: 13,
                    color: Colors.white,
                    fontWeight: FontWeight.w500)),
          ),
        ],
      ),
    );
  }

  Widget _copyRow(BuildContext context, String label, String val) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
              width: 110,
              child: Text(label,
                  style: const TextStyle(fontSize: 12, color: Colors.white60))),
          Expanded(
            child: Text(val,
                style: const TextStyle(
                    fontSize: 13,
                    color: Colors.white,
                    fontWeight: FontWeight.w500)),
          ),
          GestureDetector(
            onTap: () {
              Clipboard.setData(ClipboardData(text: val));
              ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('$label copied')));
            },
            child: const Icon(Icons.copy, size: 16, color: Color(0xFF8B3DFF)),
          ),
        ],
      ),
    );
  }

  Widget _action(IconData icon, String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: const Color(0xFF5F259F).withOpacity(0.35),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: Colors.white, size: 22),
          ),
          const SizedBox(height: 6),
          Text(label, style: const TextStyle(fontSize: 10, color: Colors.white70)),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 14. CHECK BALANCE SCREEN (PIN → c1.mp4 video 1 time → 3 banks)
// ═════════════════════════════════════════════════════════════════
class CheckBalanceScreen extends StatefulWidget {
  const CheckBalanceScreen({super.key});
  @override
  State<CheckBalanceScreen> createState() => _CheckBalanceScreenState();
}

class _CheckBalanceScreenState extends State<CheckBalanceScreen> {
  int _step = 0;
  String _pin = '';
  String? _err;
  String _selectedBank = 'HDFC Bank';
  bool _revealed = false;
  VideoPlayerController? _videoController;
  bool _videoPlayed = false;

  final List<Map<String, dynamic>> _banks = [
    {'name': 'HDFC Bank', 'masked': '•••• 4521', 'color': 0xFF004C8F},
    {'name': 'ICICI Bank', 'masked': '•••• 8832', 'color': 0xFFF58220},
    {'name': 'SBI Bank', 'masked': '•••• 2210', 'color': 0xFF22409A},
  ];

  @override
  void dispose() {
    _videoController?.dispose();
    super.dispose();
  }

  void _key(String v) {
    Feedback.tap();
    if (_pin.length >= 4) return;
    setState(() {
      _err = null;
      _pin += v;
    });
    if (_pin.length == 4) {
      Timer(const Duration(milliseconds: 200), _verifyPin);
    }
  }

  void _del() {
    Feedback.tap();
    if (_pin.isNotEmpty) {
      setState(() => _pin = _pin.substring(0, _pin.length - 1));
    }
  }

  Future<void> _verifyPin() async {
    final has = await SecurityService.instance.hasPin();
    if (!has) {
      setState(() {
        _err = 'No PIN set. Please make a payment first to create PIN.';
        _pin = '';
      });
      return;
    }
    final ok = await SecurityService.instance.verifyPin(_pin);
    if (ok) {
      Feedback.success();
      if (!_videoPlayed) {
        _videoPlayed = true;
        setState(() => _step = 1);
        _playVideo();
      } else {
        setState(() => _step = 2);
      }
    } else {
      Feedback.error();
      setState(() {
        _pin = '';
        _err = 'Incorrect PIN. Try again.';
      });
    }
  }

  Future<void> _playVideo() async {
    try {
      _videoController = VideoPlayerController.asset('assets/c1.mp4');
      await _videoController!.initialize();
      if (!mounted) return;
      _videoController!.setLooping(false);
      _videoController!.play();
      setState(() {});

      // Wait for video to complete (or max 6 sec)
      final duration = _videoController!.value.duration;
      final wait = duration.inSeconds > 0
          ? (duration.inSeconds > 6 ? 6 : duration.inSeconds)
          : 4;
      await Future.delayed(Duration(seconds: wait));
      if (mounted) setState(() => _step = 2);
    } catch (_) {
      await Future.delayed(const Duration(seconds: 2));
      if (mounted) setState(() => _step = 2);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_step == 0) return _buildPinStep();
    if (_step == 1) return _buildVideoStep();
    return _buildBanksStep();
  }

  Widget _buildPinStep() {
    return Scaffold(
      backgroundColor: const Color(0xFF0F0F1A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0F0F1A),
        foregroundColor: Colors.white,
        title: const Text('Enter PIN'),
      ),
      body: Column(
        children: [
          const Spacer(),
          const Text('Enter your 4-digit PIN',
              style: TextStyle(color: Colors.white70, fontSize: 14)),
          const SizedBox(height: 20),
          if (_err != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Text(_err!, style: const TextStyle(color: Colors.red)),
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: List.generate(
              4,
              (i) => Container(
                margin: const EdgeInsets.symmetric(horizontal: 10),
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: i < _pin.length ? Colors.white : Colors.transparent,
                  border: Border.all(color: Colors.white, width: 2),
                ),
              ),
            ),
          ),
          const SizedBox(height: 60),
          for (var row in [
            ['1', '2', '3'],
            ['4', '5', '6'],
            ['7', '8', '9'],
            ['', '0', '<'],
          ])
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: row.map((k) {
                if (k.isEmpty) return const SizedBox(width: 70, height: 60);
                return InkWell(
                  onTap: () => k == '<' ? _del() : _key(k),
                  child: SizedBox(
                    width: 70,
                    height: 60,
                    child: Center(
                      child: k == '<'
                          ? const Icon(Icons.backspace_outlined, color: Colors.white)
                          : Text(k,
                              style: const TextStyle(
                                  fontSize: 28,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white)),
                    ),
                  ),
                );
              }).toList(),
            ),
        ],
      ),
    );
  }

  Widget _buildVideoStep() {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SizedBox.expand(
        child: Stack(
          children: [
            if (_videoController != null && _videoController!.value.isInitialized)
              Center(
                child: AspectRatio(
                  aspectRatio: _videoController!.value.aspectRatio,
                  child: VideoPlayer(_videoController!),
                ),
              )
            else
              const Center(child: CircularProgressIndicator(color: Colors.white)),
            Positioned(
              bottom: 60,
              left: 0,
              right: 0,
              child: const Column(
                children: [
                  Text('Fetching Balance...',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBanksStep() {
    final totalBal = Repo.instance.balance();
    final bankBalances = {
      'HDFC Bank': totalBal,
      'ICICI Bank': 15000.0,
      'SBI Bank': 8500.0,
    };
    final selectedBal = bankBalances[_selectedBank] ?? 0.0;

    return Scaffold(
      backgroundColor: const Color(0xFF0F0F1A),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  children: [
                    const SizedBox(height: 20),
                    Container(
                      width: 80,
                      height: 80,
                      decoration: const BoxDecoration(
                        color: Color(0xFF1EA958),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.check, color: Colors.white, size: 45),
                    ),
                    const SizedBox(height: 20),
                    const Text('Bank balance fetched successfully',
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: Colors.white)),
                    const SizedBox(height: 24),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1C1C2E),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Column(
                        children: [
                          const Text('Select Bank',
                              style: TextStyle(fontSize: 12, color: Colors.white60)),
                          const SizedBox(height: 12),
                          ..._banks.map((b) {
                            final sel = _selectedBank == b['name'];
                            return GestureDetector(
                              onTap: () {
                                Feedback.tap();
                                setState(() {
                                  _selectedBank = b['name'] as String;
                                  _revealed = false;
                                });
                              },
                              child: Container(
                                margin: const EdgeInsets.only(bottom: 8),
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: sel
                                      ? const Color(0xFF5F259F).withOpacity(0.2)
                                      : Colors.white.withOpacity(0.03),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: sel
                                        ? const Color(0xFF5F259F)
                                        : Colors.white12,
                                    width: sel ? 2 : 1,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 36,
                                      height: 36,
                                      decoration: BoxDecoration(
                                        color: Color(b['color'] as int)
                                            .withOpacity(0.2),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Icon(Icons.account_balance,
                                          size: 18, color: Color(b['color'] as int)),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(b['name'] as String,
                                              style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w600)),
                                          Text(b['masked'] as String,
                                              style: const TextStyle(
                                                  color: Colors.white54,
                                                  fontSize: 11)),
                                        ],
                                      ),
                                    ),
                                    if (sel)
                                      const Icon(Icons.check_circle,
                                          color: Color(0xFF5F259F), size: 22),
                                  ],
                                ),
                              ),
                            );
                          }),
                        ],
                      ),
                    ),
                    const SizedBox(height: 24),
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1C1C2E),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Column(
                        children: [
                          Text('$_selectedBank — Available Balance',
                              style: const TextStyle(
                                  fontSize: 12, color: Colors.white60)),
                          const SizedBox(height: 8),
                          GestureDetector(
                            onTap: () {
                              Feedback.tap();
                              setState(() => _revealed = !_revealed);
                            },
                            child: Text(
                              _revealed ? Fmt.money(selectedBal) : '₹ ••••••••',
                              style: const TextStyle(
                                  fontSize: 32,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white),
                            ),
                          ),
                          const SizedBox(height: 8),
                          if (!_revealed)
                            const Text('Tap amount to reveal',
                                style: TextStyle(
                                    color: Colors.white54, fontSize: 11)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 24),
                    const Align(
                      alignment: Alignment.centerLeft,
                      child: Text('Sponsored Links',
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: Colors.white)),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        _sponsored('Kotak811', Icons.business, Colors.red),
                        _sponsored('RummyCircle', Icons.casino, Colors.orange),
                        _sponsored('Shopsy', Icons.shopping_bag, Colors.purple),
                        _sponsored('A23 Rummy', Icons.style, Colors.brown),
                      ],
                    ),
                    const SizedBox(height: 24),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1C1C2E),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.trending_up, color: Colors.green),
                          SizedBox(width: 12),
                          Expanded(
                            child: Text(
                                'Grow your money with Best SIP Funds. Start with just Rs. 100.',
                                style: TextStyle(
                                    color: Colors.white70, fontSize: 12)),
                          ),
                          Icon(Icons.chevron_right, color: Colors.white54),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              color: const Color(0xFF1C1C2E),
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF5F259F),
                  minimumSize: const Size.fromHeight(50),
                ),
                onPressed: () => context.pop(),
                child: const Text('DONE',
                    style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sponsored(String name, IconData icon, Color color) {
    return Column(
      children: [
        Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: color.withOpacity(0.2),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: color, size: 24),
        ),
        const SizedBox(height: 6),
        Text(name, style: const TextStyle(fontSize: 10, color: Colors.white70)),
      ],
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 15. HISTORY SCREEN (Screenshot 7 Exact)
// ═════════════════════════════════════════════════════════════════
class HistoryScreen extends ConsumerWidget {
  const HistoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final txns = ref.watch(txnsP);

    return Scaffold(
      backgroundColor: const Color(0xFFF7F7FA),
      body: SafeArea(
        child: Column(
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
              color: const Color(0xFF5F259F),
              child: const Row(
                children: [
                  Icon(Icons.arrow_back, color: Colors.white),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text('Transaction History',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.w600)),
                  ),
                  Icon(Icons.help_outline, color: Colors.white),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              color: Colors.white,
              child: Row(
                children: [
                  _filterChip('Month', true),
                  const SizedBox(width: 8),
                  _filterChip('Categories', false),
                  const Spacer(),
                  _filterChip('Filters', false),
                ],
              ),
            ),
            Expanded(
              child: txns.isEmpty
                  ? const Center(child: Text('No transactions yet'))
                  : ListView.builder(
                      padding: const EdgeInsets.all(12),
                      itemCount: txns.length,
                      itemBuilder: (_, i) {
                        final t = txns[i];
                        final failed = t['status'] == 'failed';
                        final bank = (t['bank'] ?? 'HDFC Bank').toString();
                        return GestureDetector(
                          onTap: () => context.push('/view-details', extra: {
                            'txn': t,
                            'utr':
                                'UTR${t['id'].hashCode.abs() % 1000000000}',
                          }),
                          child: Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 44,
                                  height: 44,
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF5F259F)
                                        .withOpacity(0.1),
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(Icons.north_east,
                                      color: Color(0xFF5F259F), size: 22),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text('Paid to\n${t['payee'] ?? ''}',
                                          style: const TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600)),
                                      const SizedBox(height: 4),
                                      Text(
                                          Fmt.relativeDate(
                                              DateTime.parse(t['createdAt'])),
                                          style: const TextStyle(
                                              fontSize: 11,
                                              color: Colors.grey)),
                                    ],
                                  ),
                                ),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(Fmt.money(t['amount']),
                                        style: const TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.bold)),
                                    const SizedBox(height: 4),
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(failed ? 'Failed' : 'Debited from',
                                            style: TextStyle(
                                                fontSize: 10,
                                                color: failed
                                                    ? AppConfig.danger
                                                    : Colors.grey)),
                                        if (!failed) ...[
                                          const SizedBox(width: 4),
                                          Container(
                                            width: 14,
                                            height: 14,
                                            decoration: BoxDecoration(
                                              color: const Color(0xFF5F259F)
                                                  .withOpacity(0.15),
                                              borderRadius:
                                                  BorderRadius.circular(3),
                                            ),
                                            child: const Icon(
                                                Icons.account_balance,
                                                size: 8,
                                                color: Color(0xFF5F259F)),
                                          ),
                                        ],
                                      ],
                                    ),
                                    Text(bank,
                                        style: const TextStyle(
                                            fontSize: 9, color: Colors.grey)),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _filterChip(String label, bool active) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: active ? const Color(0xFF5F259F).withOpacity(0.1) : Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
            color: active ? const Color(0xFF5F259F) : Colors.grey.shade300),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                color: active ? const Color(0xFF5F259F) : Colors.black87,
              )),
          const SizedBox(width: 4),
          Icon(Icons.arrow_drop_down,
              size: 16, color: active ? const Color(0xFF5F259F) : Colors.grey),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 16. MOBILE NUMBERS SCREEN (Search — Unknown box + Edit popup)
// ═════════════════════════════════════════════════════════════════
class MobileNumbersScreen extends ConsumerStatefulWidget {
  const MobileNumbersScreen({super.key});
  @override
  ConsumerState<MobileNumbersScreen> createState() => _MobileNumbersScreenState();
}

class _MobileNumbersScreenState extends ConsumerState<MobileNumbersScreen> {
  final _searchC = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchC.dispose();
    super.dispose();
  }

  final List<Map<String, dynamic>> _directory = [
    {'phone': '9876543210', 'name': 'Aarav Sharma', 'upi': 'aarav@phonepe'},
    {'phone': '9820011111', 'name': 'Priya Patel', 'upi': 'priya@phonepe'},
    {'phone': '9820022222', 'name': 'Rohit Verma', 'upi': 'rohit@phonepe'},
    {'phone': '9820033333', 'name': 'Ananya Iyer', 'upi': 'ananya@phonepe'},
    {'phone': '9820044444', 'name': 'Kabir Singh', 'upi': 'kabir@phonepe'},
    {'phone': '9820055555', 'name': 'Neha Gupta', 'upi': 'neha@phonepe'},
    {'phone': '9820066666', 'name': 'Arjun Reddy', 'upi': 'arjun@phonepe'},
    {'phone': '9820077777', 'name': 'Sneha Rao', 'upi': 'sneha@phonepe'},
    {'phone': '9820088888', 'name': 'Vikram Mehta', 'upi': 'vikram@phonepe'},
    {'phone': '9820099999', 'name': 'Divya Nair', 'upi': 'divya@phonepe'},
  ];

  // Include saved contacts (from Hive) in search
  List<Map<String, dynamic>> get _allContacts {
    final saved = Repo.instance.contacts();
    final combined = [..._directory];
    for (final s in saved) {
      final exists = combined.any((d) => d['phone'] == s['phone']);
      if (!exists) combined.add(s);
    }
    return combined;
  }

  List<Map<String, dynamic>> get _filtered {
    final all = _allContacts;
    if (_query.isEmpty) return all;
    final q = _query.toLowerCase();
    final numeric = q.replaceAll(RegExp(r'[^0-9]'), '');
    final results = all
        .where((d) =>
            (d['name'] ?? '').toString().toLowerCase().contains(q) ||
            (d['phone'] ?? '').toString().contains(q) ||
            (numeric.isNotEmpty && (d['phone'] ?? '').toString().contains(numeric)))
        .toList();

    // If query is 10-digit number and no match → show Unknown card
    if (results.isEmpty && numeric.length == 10) {
      return [
        {
          'phone': numeric,
          'name': 'Unknown',
          'upi': '$numeric@phonepe',
          'isUnknown': true,
        }
      ];
    }
    return results;
  }

  @override
  Widget build(BuildContext context) {
    final txns = ref.watch(txnsP);
    return Scaffold(
      backgroundColor: const Color(0xFFF7F7FA),
      appBar: AppBar(
        title: const Text('Search'),
        backgroundColor: const Color(0xFF5F259F),
        foregroundColor: Colors.white,
      ),
      body: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            color: Colors.white,
            child: TextField(
              controller: _searchC,
              keyboardType: TextInputType.text,
              decoration: InputDecoration(
                hintText: 'Search name or number...',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _query.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _searchC.clear();
                          setState(() => _query = '');
                        },
                      )
                    : null,
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          Expanded(
            child: _query.isEmpty
                ? _buildDefaultView(txns)
                : _buildSearchResults(),
          ),
        ],
      ),
    );
  }

  Widget _buildDefaultView(List<Map<String, dynamic>> txns) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Text('Recent Numbers',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
        ),
        ..._directory.take(5).map((d) => _numberTile(d)),
        const SizedBox(height: 16),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Text('Recent Transactions',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
        ),
        ...txns.take(3).map((t) {
          return ListTile(
            leading: CircleAvatar(
              backgroundColor: const Color(0xFF5F259F).withOpacity(0.15),
              child: const Icon(Icons.receipt_long,
                  color: Color(0xFF5F259F), size: 20),
            ),
            title: Text(t['payee'] ?? ''),
            subtitle: Text(
                '${t['upi'] ?? ''} • ${Fmt.relativeDate(DateTime.parse(t['createdAt']))}'),
            trailing: Text(Fmt.money(t['amount']),
                style: const TextStyle(fontWeight: FontWeight.bold)),
          );
        }),
      ],
    );
  }

  Widget _buildSearchResults() {
    final results = _filtered;
    if (results.isEmpty) {
      return const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.search_off, size: 60, color: Colors.grey),
            SizedBox(height: 12),
            Text('No results found', style: TextStyle(color: Colors.grey)),
          ],
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: results.length,
      itemBuilder: (_, i) => _numberTile(results[i]),
    );
  }

  Widget _numberTile(Map<String, dynamic> d) {
    final color = const Color(0xFF5F259F);
    final isUnknown = d['isUnknown'] == true;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: color.withOpacity(0.15),
          child: Text(
            isUnknown ? '?' : (d['name'] ?? 'U').toString()[0],
            style: TextStyle(color: color, fontWeight: FontWeight.bold),
          ),
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(d['name'] ?? '',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            IconButton(
              icon: const Icon(Icons.edit, size: 16, color: Color(0xFF5F259F)),
              onPressed: () => _showEditPopup(d),
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              padding: EdgeInsets.zero,
            ),
          ],
        ),
        subtitle: Text('+91 ${d['phone']}'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () {
          Feedback.tap();
          if (isUnknown) {
            _showEditPopup(d);
          } else {
            context.push('/chat/${d['phone']}', extra: d);
          }
        },
      ),
    );
  }

  void _showEditPopup(Map<String, dynamic> d) {
    final phone = (d['phone'] ?? '').toString();
    final upi = (d['upi'] ?? '$phone@phonepe').toString();
    final nameC = TextEditingController(
        text: (d['name'] == 'Unknown' || d['isUnknown'] == true)
            ? ''
            : (d['name'] ?? '').toString());
    final phoneC = TextEditingController(text: phone);
    final upiC = TextEditingController(text: upi);

    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Edit Contact'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameC,
              autofocus: true,
              decoration: const InputDecoration(
                  labelText: 'Name', hintText: 'Enter name'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: phoneC,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                  labelText: 'Phone', hintText: '10-digit number'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: upiC,
              decoration: const InputDecoration(
                  labelText: 'UPI ID', hintText: 'name@bank'),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              final newName = nameC.text.trim();
              final newPhone = phoneC.text.trim();
              final newUpi = upiC.text.trim();
              if (newName.isEmpty || newPhone.isEmpty) {
                ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Enter name & phone')));
                return;
              }
              await Repo.instance
                  .saveContactName(newPhone, newName, upi: newUpi);
              if (mounted) {
                Navigator.pop(context);
                setState(() {});
                ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Contact saved ✓')));
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 17. CHAT SCREEN (Payment entry + Pencil Edit name/number)
// ═════════════════════════════════════════════════════════════════
class ChatScreen extends ConsumerStatefulWidget {
  final String phone;
  const ChatScreen({super.key, required this.phone});
  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  final _msgC = TextEditingController();
  String _contactName = '';
  String _contactUpi = '';
  final List<Map<String, dynamic>> _messages = [];

  @override
  void initState() {
    super.initState();
    _loadContact();
  }

  void _loadContact() {
    final user = Repo.instance.profile();
    final contacts = Repo.instance.contacts();
    String name = 'Unknown';
    String upi = '${widget.phone}@phonepe';
    for (final c in contacts) {
      if (c['phone'] == widget.phone) {
        name = c['name'] ?? name;
        upi = c['upi'] ?? upi;
        break;
      }
    }
    if (widget.phone == user['phone']) {
      name = user['name'] ?? name;
      upi = user['upi'] ?? upi;
    }
    setState(() {
      _contactName = name;
      _contactUpi = upi;
    });
    final txns = Repo.instance.allTxns();
    for (final t in txns) {
      if (t['upi'] == upi || t['phone'] == widget.phone) {
        _messages.add({
          'from': 'me',
          'text': 'Paid ${Fmt.money(t['amount'])}',
          'time': t['createdAt'],
        });
      }
    }
  }

  @override
  void dispose() {
    _msgC.dispose();
    super.dispose();
  }

  void _editName() {
    final c = TextEditingController(text: _contactName == 'Unknown' ? '' : _contactName);
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Edit Name'),
        content: TextField(
          controller: c,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Enter name'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              final n = c.text.trim();
              if (n.isNotEmpty) {
                await Repo.instance.saveContactName(widget.phone, n, upi: _contactUpi);
                setState(() => _contactName = n);
              }
              if (mounted) Navigator.pop(context);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  void _sendMessage() {
    final text = _msgC.text.trim();
    if (text.isEmpty) return;
    setState(() {
      _messages.add({
        'from': 'me',
        'text': text,
        'time': DateTime.now().toIso8601String(),
      });
    });
    _msgC.clear();
  }

  void _payNow() {
    context.push('/amount', extra: {
      'name': _contactName,
      'upi': _contactUpi,
      'phone': widget.phone,
      'color': 0xFF5F259F,
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF7F7FA),
      appBar: AppBar(
        backgroundColor: const Color(0xFF5F259F),
        foregroundColor: Colors.white,
        title: Row(
          children: [
            CircleAvatar(
              radius: 18,
              backgroundColor: Colors.white.withOpacity(0.2),
              child: Text(
                _contactName.isNotEmpty && _contactName != 'Unknown'
                    ? _contactName[0]
                    : '?',
                style: const TextStyle(
                    color: Colors.white, fontWeight: FontWeight.bold),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_contactName,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w600)),
                  Text('+91 ${widget.phone}',
                      style: const TextStyle(
                          fontSize: 11, color: Colors.white70)),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(Icons.edit, color: Colors.white, size: 20),
              onPressed: _editName,
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            margin: const EdgeInsets.all(12),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                  colors: [Color(0xFF5F259F), Color(0xFF8B3DFF)]),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Pay to $_contactName',
                          style: const TextStyle(
                              color: Colors.white, fontWeight: FontWeight.w600)),
                      const Text('Quick payment via UPI',
                          style: TextStyle(color: Colors.white70, fontSize: 11)),
                    ],
                  ),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: const Color(0xFF5F259F),
                  ),
                  onPressed: _payNow,
                  child: const Text('Pay Now'),
                ),
              ],
            ),
          ),
          Expanded(
            child: _messages.isEmpty
                ? const Center(
                    child: Text('No messages yet',
                        style: TextStyle(color: Colors.grey)),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(12),
                    itemCount: _messages.length,
                    itemBuilder: (_, i) {
                      final m = _messages[i];
                      final isMe = m['from'] == 'me';
                      return Align(
                        alignment:
                            isMe ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 10),
                          constraints: BoxConstraints(
                              maxWidth: MediaQuery.of(context).size.width * 0.7),
                          decoration: BoxDecoration(
                            color: isMe ? const Color(0xFF5F259F) : Colors.white,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(m['text'] ?? '',
                                  style: TextStyle(
                                      color:
                                          isMe ? Colors.white : Colors.black87,
                                      fontSize: 14)),
                              const SizedBox(height: 4),
                              Text(
                                Fmt.relativeDate(DateTime.parse(m['time'])),
                                style: TextStyle(
                                    fontSize: 10,
                                    color: isMe ? Colors.white70 : Colors.grey),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          Container(
            padding: const EdgeInsets.all(8),
            color: Colors.white,
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _msgC,
                    decoration: InputDecoration(
                      hintText: 'Type message...',
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide.none),
                      filled: true,
                      fillColor: const Color(0xFFF1F5F9),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 10),
                    ),
                    onSubmitted: (_) => _sendMessage(),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  onPressed: _sendMessage,
                  icon: const Icon(Icons.send, color: Color(0xFF5F259F)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 18. ALERTS SCREEN
// ═════════════════════════════════════════════════════════════════
class AlertsScreen extends StatelessWidget {
  const AlertsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF7F7FA),
      appBar: AppBar(
        title: const Text('Alerts'),
        backgroundColor: const Color(0xFF5F259F),
        foregroundColor: Colors.white,
      ),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          _alertTile(
            Icons.check_circle,
            Colors.green,
            'Payment Successful',
            '₹123 paid to Priya Patel',
            'Just now',
          ),
          _alertTile(
            Icons.card_giftcard,
            const Color(0xFF5F259F),
            'Cashback Received',
            'You earned ₹25 cashback',
            '2 hours ago',
          ),
          _alertTile(
            Icons.info,
            Colors.orange,
            'New Offer Available',
            'Get 20% off on Car Insurance',
            '1 day ago',
          ),
          _alertTile(
            Icons.receipt_long,
            Colors.blue,
            'Bill Due',
            'Electricity bill due on 20 Dec',
            '2 days ago',
          ),
        ],
      ),
    );
  }

  Widget _alertTile(
      IconData icon, Color color, String title, String subtitle, String time) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: color.withOpacity(0.15),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: color, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600)),
                Text(subtitle,
                    style: const TextStyle(fontSize: 12, color: Colors.grey)),
              ],
            ),
          ),
          Text(time, style: const TextStyle(fontSize: 10, color: Colors.grey)),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 19. SHARED: Pencil Edit Name Dialog
// ═════════════════════════════════════════════════════════════════
Future<void> showEditNameDialog(
  BuildContext context,
  String currentName,
  Future<void> Function(String) onSave,
) async {
  final c = TextEditingController(text: currentName);
  final result = await showDialog<String>(
    context: context,
    builder: (_) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: const Text('Edit Name'),
      content: TextField(
        controller: c,
        autofocus: true,
        decoration: const InputDecoration(hintText: 'Enter name'),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.pop(context, c.text.trim()),
          child: const Text('Save'),
        ),
      ],
    ),
  );
  if (result != null && result.isNotEmpty) {
    await onSave(result);
  }
}

// ═════════════════════════════════════════════════════════════════
// 20. RECEIVE SCREEN
// ═════════════════════════════════════════════════════════════════
class ReceiveScreen extends StatelessWidget {
  const ReceiveScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final user = Repo.instance.profile();
    final upi = user['upi'] ?? 'user@phonepe';
    return Scaffold(
      appBar: AppBar(title: const Text('Receive Money')),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Column(
                children: [
                  QrImageView(data: upi, version: QrVersions.auto, size: 200),
                  const SizedBox(height: 12),
                  Text(user['name'] ?? '',
                      style:
                          const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 4),
                  Text(upi, style: const TextStyle(color: Colors.grey)),
                ],
              ),
            ),
            const SizedBox(height: 20),
            AppButton(
              label: 'Share UPI ID',
              icon: Icons.share,
              onTap: () => Share.share('Pay me on ${AppConfig.appName}: $upi'),
            ),
          ],
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 21. REWARDS SCREEN
// ═════════════════════════════════════════════════════════════════
class RewardsScreen extends StatefulWidget {
  const RewardsScreen({super.key});
  @override
  State<RewardsScreen> createState() => _RewardsScreenState();
}

class _RewardsScreenState extends State<RewardsScreen> {
  bool _scratched = false;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Rewards')),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                    colors: [AppConfig.primary, AppConfig.secondary]),
                borderRadius: BorderRadius.circular(20),
              ),
              child: const Column(
                children: [
                  Text('Total Cashback', style: TextStyle(color: Colors.white70)),
                  SizedBox(height: 8),
                  Text('₹245',
                      style: TextStyle(
                          fontSize: 32,
                          fontWeight: FontWeight.bold,
                          color: Colors.white)),
                ],
              ),
            ),
            const SizedBox(height: 20),
            const Align(
              alignment: Alignment.centerLeft,
              child: Text('Scratch Card',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(height: 12),
            GestureDetector(
              onTap: () {
                if (!_scratched) {
                  Feedback.success();
                  setState(() => _scratched = true);
                }
              },
              child: Container(
                height: 120,
                decoration: BoxDecoration(
                  color: _scratched
                      ? AppConfig.secondary.withOpacity(0.1)
                      : Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Center(
                  child: _scratched
                      ? const Text('🎉 You won ₹25!',
                          style: TextStyle(
                              fontSize: 18, fontWeight: FontWeight.bold))
                      : const Text('Tap to scratch',
                          style: TextStyle(color: Colors.grey)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 22. SETTINGS SCREEN (Profile icon click se open hoga)
// ═════════════════════════════════════════════════════════════════
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(themeModeP);
    final user = Repo.instance.profile();
    final uniqueId = ref.watch(uniqueIdP);

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          // ── PROFILE HEADER ──
          Container(
            padding: const EdgeInsets.all(20),
            margin: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF5F259F), Color(0xFF8B3DFF)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 32,
                  backgroundColor: Colors.white.withOpacity(0.25),
                  child: Text(
                    (user['name'] ?? 'U').toString()[0],
                    style: const TextStyle(
                        fontSize: 26,
                        color: Colors.white,
                        fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(user['name'] ?? 'User',
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 18,
                              fontWeight: FontWeight.bold)),
                      const SizedBox(height: 4),
                      Text(user['upi'] ?? '',
                          style: const TextStyle(
                              color: Colors.white70, fontSize: 12)),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.edit, color: Colors.white, size: 20),
                  onPressed: () async {
                    await showEditNameDialog(context, user['name'] ?? '', (v) async {
                      await Repo.instance.updateProfile({'name': v});
                      (context as Element).markNeedsBuild();
                    });
                  },
                ),
              ],
            ),
          ),

          const SizedBox(height: 8),

          // ── UNIQUE ID ──
          ListTile(
            leading: const Icon(Icons.fingerprint, color: Color(0xFF5F259F)),
            title: const Text('Device Unique ID'),
            subtitle: Text(uniqueId,
                style: const TextStyle(fontSize: 11, fontFamily: 'monospace')),
            trailing: IconButton(
              icon: const Icon(Icons.copy, size: 18),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: uniqueId));
                ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('ID copied')));
              },
            ),
          ),
          const Divider(),

          // ── DARK MODE + SOUND ──
          SwitchListTile(
            secondary: const Icon(Icons.dark_mode),
            title: const Text('Dark Mode'),
            value: mode == ThemeMode.dark,
            onChanged: (v) {
              Repo.instance.setDarkMode(v);
              ref.read(themeModeP.notifier).state =
                  v ? ThemeMode.dark : ThemeMode.light;
            },
          ),
          SwitchListTile(
            secondary: const Icon(Icons.volume_up),
            title: const Text('Sound'),
            value: Repo.instance.soundOn,
            onChanged: (v) async {
              await Repo.instance.setSoundOn(v);
              (context as Element).markNeedsBuild();
            },
          ),
          const Divider(),

          // ── QUICK LINKS ──
          ListTile(
            leading: const Icon(Icons.card_giftcard, color: Color(0xFF5F259F)),
            title: const Text('Rewards'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/rewards'),
          ),
          ListTile(
            leading: const Icon(Icons.receipt_long, color: Color(0xFF5F259F)),
            title: const Text('History'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/history'),
          ),
          ListTile(
            leading: const Icon(Icons.qr_code, color: Color(0xFF5F259F)),
            title: const Text('Receive Money'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/receive'),
          ),
          ListTile(
            leading: const Icon(Icons.account_balance, color: Color(0xFF5F259F)),
            title: const Text('Bank Accounts'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/banks'),
          ),

          const Divider(),

          // ── ADMIN PANEL ──
          ListTile(
            leading: const Icon(Icons.admin_panel_settings, color: Colors.orange),
            title: const Text('Admin Panel'),
            subtitle: const Text('Manage Ads, Popups, Kill App'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/admin'),
          ),
          const Divider(),

          // ── SECURITY ──
          ListTile(
            leading: const Icon(Icons.lock_outline),
            title: const Text('Reset PIN'),
            onTap: () async {
              await SecurityService.instance.clearPin();
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('PIN Reset Successful')));
            },
          ),
          ListTile(
            leading: const Icon(Icons.logout, color: AppConfig.danger),
            title: const Text('Logout', style: TextStyle(color: AppConfig.danger)),
            onTap: () {
              Repo.instance.setLoggedIn(false);
              context.go('/phone');
            },
          ),
          const SizedBox(height: 20),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 23. ADMIN PANEL SCREEN (Full features with Telegram/Chrome + 3 buttons)
// ═════════════════════════════════════════════════════════════════
class AdminPanelScreen extends ConsumerStatefulWidget {
  const AdminPanelScreen({super.key});
  @override
  ConsumerState<AdminPanelScreen> createState() => _AdminPanelScreenState();
}

class _AdminPanelScreenState extends ConsumerState<AdminPanelScreen> {
  final _adTitleC = TextEditingController();
  final _adDescC = TextEditingController();
  final _adImageC = TextEditingController();
  bool _adEnabled = false;

  String _popupType = 'update';
  final _popTitleC = TextEditingController();
  final _popDescC = TextEditingController();
  final _popVerC = TextEditingController();
  final _telegramC = TextEditingController();
  final _chromeC = TextEditingController();
  bool _popEnabled = false;

  final _liveTitleC = TextEditingController();
  final _liveDescC = TextEditingController();
  bool _liveEnabled = false;

  @override
  void initState() {
    super.initState();
    _adTitleC.text = AdService.instance.adTitle;
    _adDescC.text = AdService.instance.adDesc;
    _adImageC.text = AdService.instance.adImage;
    _adEnabled = AdService.instance.adEnabled;
    _popupType = AdService.instance.popupType.isEmpty
        ? 'update'
        : AdService.instance.popupType;
    _popTitleC.text = AdService.instance.popupTitle;
    _popDescC.text = AdService.instance.popupDesc;
    _popVerC.text = AdService.instance.popupVersion;
    _telegramC.text = AdService.instance.telegramLink;
    _chromeC.text = AdService.instance.chromeLink;
    _popEnabled = AdService.instance.popupEnabled;
    _liveTitleC.text = AdService.instance.livePopupTitle;
    _liveDescC.text = AdService.instance.livePopupDesc;
    _liveEnabled = AdService.instance.livePopupEnabled;
  }

  Future<void> _saveAd() async {
    final db = FirebaseDatabase.instance.ref();
    await db.child('config/ad').update({
      'title': _adTitleC.text.trim(),
      'desc': _adDescC.text.trim(),
      'image': _adImageC.text.trim(),
      'enabled': _adEnabled,
    });
    await AdService.instance.sync();
    if (mounted) _toast('✅ Ad settings saved!');
  }

  Future<void> _savePopup() async {
    final db = FirebaseDatabase.instance.ref();
    await db.child('config/popup').update({
      'type': _popupType,
      'title': _popTitleC.text.trim(),
      'desc': _popDescC.text.trim(),
      'version': _popVerC.text.trim(),
      'telegram': _telegramC.text.trim(),
      'chrome': _chromeC.text.trim(),
      'enabled': _popEnabled,
    });
    await AdService.instance.sync();
    if (mounted) _toast('🚀 Popup sent to all users!');
  }

  Future<void> _killAll() async {
    final db = FirebaseDatabase.instance.ref();
    await db.child('config/popup').update({
      'type': 'kill',
      'title': _popTitleC.text.trim().isEmpty ? 'App Disabled' : _popTitleC.text.trim(),
      'desc': _popDescC.text.trim().isEmpty
          ? 'This app has been disabled by the administrator.'
          : _popDescC.text.trim(),
      'version': AppConfig.version,
      'enabled': true,
    });
    await AdService.instance.sync();
    if (mounted) _toast('💀 App killed for all users!');
  }

  Future<void> _recoverApp() async {
    final db = FirebaseDatabase.instance.ref();
    await db.child('config/popup').update({
      'enabled': false,
    });
    await AdService.instance.sync();
    if (mounted) {
      setState(() => _popEnabled = false);
      _toast('♻️ App recovered — users can use app again');
    }
  }

  Future<void> _sendLivePopup() async {
    final db = FirebaseDatabase.instance.ref();
    await db.child('config/livePopup').update({
      'title': _liveTitleC.text.trim(),
      'desc': _liveDescC.text.trim(),
      'enabled': true,
    });
    await AdService.instance.sync();
    if (mounted) _toast('📢 Live popup sent!');
  }

  Future<void> _removeLivePopup() async {
    final db = FirebaseDatabase.instance.ref();
    await db.child('config/livePopup').update({
      'enabled': false,
      'title': '',
      'desc': '',
    });
    await AdService.instance.sync();
    if (mounted) {
      setState(() {
        _liveEnabled = false;
        _liveTitleC.clear();
        _liveDescC.clear();
      });
      _toast('🚫 Live popup removed');
    }
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Admin Panel'),
        backgroundColor: Colors.orange,
        foregroundColor: Colors.white,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // ── AD CONFIG ──
          _sectionTitle('📢 Ad Configuration'),
          _field('Ad Title', _adTitleC, hint: '86 LAKH+'),
          _field('Ad Description', _adDescC, hint: 'Insurance policies...', maxLines: 2),
          _field('Ad Image URL', _adImageC, hint: 'https://example.com/img.png'),
          _switch('Ad Enabled', _adEnabled, (v) => setState(() => _adEnabled = v)),
          _btn('💾 Save Ad Settings', _saveAd, color: const Color(0xFF5F259F)),

          const SizedBox(height: 24),
          const Divider(),
          const SizedBox(height: 16),

          // ── POPUP CONFIG ──
          _sectionTitle('🚨 Popup Configuration'),
          DropdownButtonFormField<String>(
            value: _popupType,
            decoration: const InputDecoration(labelText: 'Popup Type'),
            items: const [
              DropdownMenuItem(value: 'update', child: Text('📱 Update (No cut)')),
              DropdownMenuItem(value: 'kill', child: Text('💀 Kill App')),
              DropdownMenuItem(value: 'ad', child: Text('📢 Ad Popup')),
            ],
            onChanged: (v) {
              if (v != null) setState(() => _popupType = v);
            },
          ),
          const SizedBox(height: 8),
          _field('Popup Title', _popTitleC),
          _field('Popup Description', _popDescC, maxLines: 2),
          _field('Version (for Update)', _popVerC, hint: '1.0.2'),
          _field('Telegram Link', _telegramC, hint: 'https://t.me/yourchannel'),
          _field('Chrome Link', _chromeC, hint: 'https://example.com/app.apk'),
          _switch('Popup Enabled', _popEnabled, (v) => setState(() => _popEnabled = v)),

          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _btn('🚀 Send Popup', _savePopup, color: const Color(0xFF5F259F)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _btn('💀 Kill All', _killAll, color: AppConfig.danger),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _btn('♻️ Recover App', _recoverApp, color: const Color(0xFF1A7F37)),

          const SizedBox(height: 24),
          const Divider(),
          const SizedBox(height: 16),

          // ── LIVE POPUP (Real-time) ──
          _sectionTitle('📡 Live Popup (Real-time)'),
          _field('Live Popup Title', _liveTitleC, hint: 'Special Offer!'),
          _field('Live Popup Description', _liveDescC, hint: 'Get 50% off...', maxLines: 2),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _btn('📢 Live Popup', _sendLivePopup, color: const Color(0xFF5F259F)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _btn('🚫 Remove Live', _removeLivePopup, color: AppConfig.danger),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _btn('📝 Draft Text (Save only)', () async {
            // Save as draft in Firebase (not live)
            final db = FirebaseDatabase.instance.ref();
            await db.child('config/draft').update({
              'title': _liveTitleC.text.trim(),
              'desc': _liveDescC.text.trim(),
              'savedAt': DateTime.now().toIso8601String(),
            });
            if (mounted) _toast('📝 Draft saved');
          }, color: Colors.orange),

          const SizedBox(height: 24),
          const Divider(),
          const SizedBox(height: 16),

          const Text(
            'Note: All settings save to Firebase /config/ and are fetched by all users on next app open. Live popup shows in real-time without app restart.',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Text(t,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
      );

  Widget _field(String label, TextEditingController c,
      {String? hint, int maxLines = 1}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TextField(
        controller: c,
        maxLines: maxLines,
        decoration: InputDecoration(labelText: label, hintText: hint),
      ),
    );
  }

  Widget _switch(String label, bool value, ValueChanged<bool> onChanged) {
    return SwitchListTile(
      title: Text(label),
      value: value,
      onChanged: onChanged,
      contentPadding: EdgeInsets.zero,
    );
  }

  Widget _btn(String label, Future<void> Function() onTap, {Color? color}) {
    return SizedBox(
      width: double.infinity,
      child: FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: color ?? const Color(0xFF5F259F),
          minimumSize: const Size.fromHeight(48),
        ),
        onPressed: onTap,
        child: Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 24. BILLS SCREEN
// ═════════════════════════════════════════════════════════════════
class BillsScreen extends StatelessWidget {
  const BillsScreen({super.key});
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Bills & Recharge')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _billTile(context, Icons.phone_android, 'Mobile Recharge'),
          _billTile(context, Icons.tv, 'DTH Recharge'),
          _billTile(context, Icons.bolt, 'Electricity'),
          _billTile(context, Icons.local_fire_department, 'Gas'),
          _billTile(context, Icons.water_drop, 'Water'),
          _billTile(context, Icons.directions_car, 'FASTag'),
        ],
      ),
    );
  }

  Widget _billTile(BuildContext context, IconData icon, String title) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        leading: Icon(icon, color: AppConfig.primary),
        title: Text(title),
        trailing: const Icon(Icons.chevron_right),
        onTap: () {
          context.push('/amount', extra: {
            'name': title,
            'upi': 'bill@phonepe',
            'phone': '8087451231',
            'color': 0xFF5F259F,
          });
        },
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 25. BANKS SCREEN
// ═════════════════════════════════════════════════════════════════
class BanksScreen extends StatelessWidget {
  const BanksScreen({super.key});
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Bank Accounts')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: ListTile(
              leading: const Icon(Icons.account_balance, color: AppConfig.primary),
              title: const Text('HDFC Bank'),
              subtitle: const Text('•••• 4521'),
              trailing: const Chip(label: Text('Primary')),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.account_balance, color: AppConfig.primary),
              title: const Text('ICICI Bank'),
              subtitle: const Text('•••• 8832'),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.account_balance, color: AppConfig.primary),
              title: const Text('SBI Bank'),
              subtitle: const Text('•••• 2210'),
            ),
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 26. PAY CONTACT SCREEN
// ═════════════════════════════════════════════════════════════════
class PayContactScreen extends StatelessWidget {
  const PayContactScreen({super.key});
  @override
  Widget build(BuildContext context) {
    final contacts = Repo.instance.contacts();
    return Scaffold(
      appBar: AppBar(title: const Text('Pay Contact')),
      body: ListView.builder(
        itemCount: contacts.length,
        itemBuilder: (_, i) {
          final c = contacts[i];
          final col = Color(c['color'] as int? ?? 0xFF5F259F);
          return ListTile(
            leading: CircleAvatar(
              backgroundColor: col.withOpacity(0.2),
              child: Text(
                (c['name'] ?? 'U').toString()[0],
                style: TextStyle(color: col, fontWeight: FontWeight.bold),
              ),
            ),
            title: Text(c['name'] ?? ''),
            subtitle: Text(c['upi'] ?? ''),
            onTap: () => context.push('/amount', extra: c),
          );
        },
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 27. PAY UPI SCREEN
// ═════════════════════════════════════════════════════════════════
class PayUpiScreen extends StatefulWidget {
  const PayUpiScreen({super.key});
  @override
  State<PayUpiScreen> createState() => _PayUpiScreenState();
}

class _PayUpiScreenState extends State<PayUpiScreen> {
  final _c = TextEditingController();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Pay UPI ID')),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            TextField(
              controller: _c,
              decoration: const InputDecoration(
                  hintText: 'Enter UPI ID (e.g. name@bank)'),
            ),
            const SizedBox(height: 24),
            AppButton(
              label: 'Verify & Pay',
              onTap: () {
                if (_c.text.contains('@')) {
                  context.push('/amount', extra: {
                    'name': _c.text.split('@').first,
                    'upi': _c.text,
                    'phone': _c.text.split('@').first,
                    'color': 0xFF00B8A9,
                  });
                } else {
                  ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Invalid UPI ID')));
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 28. PROFILE SCREEN
// ═════════════════════════════════════════════════════════════════
class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = Repo.instance.profile();
    final uniqueId = ref.watch(uniqueIdP);

    return Scaffold(
      appBar: AppBar(title: const Text('Profile')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF5F259F), Color(0xFF8B3DFF)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              children: [
                CircleAvatar(
                  radius: 40,
                  backgroundColor: Colors.white.withOpacity(0.2),
                  child: Text(
                    (user['name'] ?? 'U').toString()[0],
                    style: const TextStyle(
                        fontSize: 32,
                        color: Colors.white,
                        fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(height: 12),
                Text(user['name'] ?? 'User',
                    style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: Colors.white)),
                const SizedBox(height: 4),
                Text(user['upi'] ?? '',
                    style: const TextStyle(color: Colors.white70)),
              ],
            ),
          ),
          const SizedBox(height: 20),
          Card(
            child: ListTile(
              leading: const Icon(Icons.edit, color: Color(0xFF5F259F)),
              title: const Text('Edit Name'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await showEditNameDialog(context, user['name'] ?? '', (v) async {
                  await Repo.instance.updateProfile({'name': v});
                  (context as Element).markNeedsBuild();
                });
              },
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.fingerprint, color: Color(0xFF5F259F)),
              title: const Text('Device Unique ID'),
              subtitle: Text(uniqueId,
                  style: const TextStyle(fontSize: 11, fontFamily: 'monospace')),
              trailing: IconButton(
                icon: const Icon(Icons.copy, size: 18),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: uniqueId));
                  ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('ID copied')));
                },
              ),
            ),
          ),
          const SizedBox(height: 20),
          AppButton(
            label: 'Go to Settings',
            icon: Icons.settings,
            onTap: () => context.push('/settings'),
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 29. POPUP MANAGER (Kill/Update/Ad + Update Links)
// ═════════════════════════════════════════════════════════════════
class PopupManager {
  PopupManager._();

  static Future<void> checkAndShow(BuildContext context) async {
    await AdService.instance.sync();
    if (!AdService.instance.shouldShowPopup()) return;
    if (!context.mounted) return;
    _show(context);
  }

  static void _show(BuildContext context) {
    final type = AdService.instance.popupType;
    final title = AdService.instance.popupTitle;
    final desc = AdService.instance.popupDesc;
    final telegram = AdService.instance.telegramLink;
    final chrome = AdService.instance.chromeLink;

    if (type == 'kill') {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => WillPopScope(
          onWillPop: () async => false,
          child: AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Row(
              children: [
                const Icon(Icons.warning_amber_rounded, color: AppConfig.danger),
                const SizedBox(width: 8),
                Expanded(child: Text(title.isEmpty ? 'App Disabled' : title)),
              ],
            ),
            content: Text(desc.isEmpty
                ? 'This app has been disabled by the administrator.'
                : desc),
            actions: [
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: AppConfig.danger),
                onPressed: () => SystemNavigator.pop(),
                child: const Text('Exit App'),
              ),
            ],
          ),
        ),
      );
      return;
    }

    if (type == 'update') {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => WillPopScope(
          onWillPop: () async => false,
          child: AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Row(
              children: [
                const Icon(Icons.system_update, color: Color(0xFF5F259F)),
                const SizedBox(width: 8),
                Expanded(child: Text(title.isEmpty ? 'Update Available' : title)),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(desc.isEmpty
                    ? 'A new version is available. Please update.'
                    : desc),
                const SizedBox(height: 12),
                if (AdService.instance.popupVersion.isNotEmpty)
                  Text('Version: ${AdService.instance.popupVersion}',
                      style: const TextStyle(fontSize: 12, color: Colors.grey)),
                const SizedBox(height: 16),
                if (telegram.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF0088CC),
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: telegram));
                          ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Telegram link copied')));
                        },
                        icon: const Icon(Icons.send, size: 18),
                        label: const Text('Update via Telegram'),
                      ),
                    ),
                  ),
                if (chrome.isNotEmpty)
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF4285F4),
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: chrome));
                        ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Chrome link copied')));
                      },
                      icon: const Icon(Icons.download, size: 18),
                      label: const Text('Update via Chrome'),
                    ),
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Later'),
              ),
            ],
          ),
        ),
      );
      return;
    }

    // ad popup
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(title.isEmpty ? 'Sponsored' : title),
        content: Text(desc.isEmpty ? 'Check out our offers!' : desc),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 30. LIVE POPUP WATCHER (Real-time from Firebase)
// ═════════════════════════════════════════════════════════════════
class LivePopupWatcher extends ConsumerStatefulWidget {
  const LivePopupWatcher({super.key});
  @override
  ConsumerState<LivePopupWatcher> createState() => _LivePopupWatcherState();
}

class _LivePopupWatcherState extends ConsumerState<LivePopupWatcher> {
  StreamSubscription? _sub;
  String? _lastShownId;

  @override
  void initState() {
    super.initState();
    _startListening();
  }

  void _startListening() async {
    if (!FirebaseService.instance.ready) return;
    final db = FirebaseDatabase.instance.ref('config/livePopup');
    _sub = db.onValue.listen((event) {
      final v = event.snapshot.value;
      if (v is Map) {
        final data = Map<String, dynamic>.from(v);
        ref.read(livePopupP.notifier).state = data;
        if (data['enabled'] == true && mounted) {
          final title = (data['title'] ?? '').toString();
          final desc = (data['desc'] ?? '').toString();
          final uniqueKey = '$title|$desc';
          if (uniqueKey.isNotEmpty &&
              uniqueKey != _lastShownId &&
              title.isNotEmpty) {
            _lastShownId = uniqueKey;
            // Notify user via local notification
            NotifyService.instance.showGeneric(
              title.isEmpty ? '📢 New from Admin' : title,
              desc.isEmpty ? 'You have a new notification' : desc,
            );
          }
        }
      } else {
        ref.read(livePopupP.notifier).state = null;
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return const SizedBox.shrink();
  }
}

// ═════════════════════════════════════════════════════════════════
// 31. QUICK ACTIONS
// ═════════════════════════════════════════════════════════════════
class QuickActions {
  static void openBalance(BuildContext context) => context.push('/check-balance');
  static void openMobileNumbers(BuildContext context) => context.push('/mobile-numbers');
  static void openHistory(BuildContext context) => context.push('/history');
  static void openAlerts(BuildContext context) => context.push('/alerts');
  static void openSettings(BuildContext context) => context.push('/settings');
  static void openAdmin(BuildContext context) => context.push('/admin');
  static void openProfile(BuildContext context) => context.push('/profile');
}

// ═════════════════════════════════════════════════════════════════
// 32. PAYMENT HELPER (Txn ID, UTR, Ref generation)
// ═════════════════════════════════════════════════════════════════
class PaymentHelper {
  PaymentHelper._();

  static String generateTxnId() {
    return 'T${DateTime.now().millisecondsSinceEpoch}';
  }

  static String generateUtr() {
    return 'UTR${DateTime.now().millisecondsSinceEpoch % 1000000000}';
  }

  static String generateRefId() {
    return 'REF${(DateTime.now().millisecondsSinceEpoch ~/ 1000) % 100000000}';
  }
}

// ═════════════════════════════════════════════════════════════════
// 33. APP SNACKBAR (Purple themed, used everywhere)
// ═════════════════════════════════════════════════════════════════
class AppSnackbar {
  static void show(BuildContext context, String message,
      {bool isError = false, IconData? icon}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: isError ? AppConfig.danger : const Color(0xFF1A1A1A),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        duration: const Duration(seconds: 2),
        content: Row(
          children: [
            if (icon != null) ...[
              Icon(icon, color: Colors.white, size: 20),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Text(message,
                  style: const TextStyle(
                      color: Colors.white, fontWeight: FontWeight.w500)),
            ),
          ],
        ),
      ),
    );
  }

  static void success(BuildContext context, String message) {
    show(context, message, icon: Icons.check_circle);
  }

  static void error(BuildContext context, String message) {
    show(context, message, isError: true, icon: Icons.error);
  }
}

// ═════════════════════════════════════════════════════════════════
// 34. SHIMMER BOX (Loading states)
// ═════════════════════════════════════════════════════════════════
class ShimmerBox extends StatefulWidget {
  final double height;
  final double? width;
  final double radius;
  const ShimmerBox({super.key, required this.height, this.width, this.radius = 12});

  @override
  State<ShimmerBox> createState() => _ShimmerBoxState();
}

class _ShimmerBoxState extends State<ShimmerBox>
    with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1200))
      ..repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (_, __) {
        return Container(
          height: widget.height,
          width: widget.width,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(widget.radius),
            gradient: LinearGradient(
              colors: [
                Colors.grey.withOpacity(0.2),
                Colors.grey.withOpacity(0.1),
                Colors.grey.withOpacity(0.2),
              ],
              stops: [
                (_ctrl.value - 0.3).clamp(0.0, 1.0),
                _ctrl.value.clamp(0.0, 1.0),
                (_ctrl.value + 0.3).clamp(0.0, 1.0),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 35. COPY HELPER
// ═════════════════════════════════════════════════════════════════
class CopyHelper {
  static void copy(BuildContext context, String text, {String? label}) {
    Clipboard.setData(ClipboardData(text: text));
    AppSnackbar.success(context, '${label ?? 'Copied'} ✓');
  }
}

// ═════════════════════════════════════════════════════════════════
// 36. TRANSACTION FORMATTERS
// ═════════════════════════════════════════════════════════════════
class TxnFormatter {
  static String typeLabel(String type) =>
      type == 'credit' ? 'Received' : 'Sent';

  static String statusLabel(String status) {
    switch (status) {
      case 'success':
        return 'Success';
      case 'failed':
        return 'Failed';
      case 'pending':
        return 'Pending';
      default:
        return status;
    }
  }

  static Color statusColor(String status) {
    switch (status) {
      case 'success':
        return const Color(0xFF1A7F37);
      case 'failed':
        return AppConfig.danger;
      case 'pending':
        return AppConfig.warning;
      default:
        return Colors.grey;
    }
  }

  static Color amountColor(String type) =>
      type == 'credit' ? const Color(0xFF1A7F37) : Colors.black87;

  static String shortId(String id) {
    if (id.length <= 8) return id;
    return '${id.substring(0, 4)}...${id.substring(id.length - 4)}';
  }
}

// ═════════════════════════════════════════════════════════════════
// 37. ERROR HANDLER
// ═════════════════════════════════════════════════════════════════
class ErrorHandler {
  static void handle(BuildContext context, dynamic error) {
    String message = 'Something went wrong';
    if (error is FirebaseException) {
      message = error.message ?? 'Firebase error';
    } else if (error is FormatException) {
      message = 'Invalid format';
    } else if (error is IOException) {
      message = 'Network error';
    } else {
      message = error.toString();
    }
    AppSnackbar.error(context, message);
  }

  static void handleSilent(dynamic error) {
    debugPrint('Error: $error');
  }
}

// ═════════════════════════════════════════════════════════════════
// 38. FIRST LAUNCH HELPER
// ═════════════════════════════════════════════════════════════════
class FirstLaunchHelper {
  static const _key = 'first_launch_done';

  static bool isFirstLaunch() {
    return !(Hive.box('settings').get(_key, defaultValue: false) as bool);
  }

  static Future<void> markDone() async {
    await Hive.box('settings').put(_key, true);
  }
}

// ═════════════════════════════════════════════════════════════════
// 39. NETWORK HELPER
// ═════════════════════════════════════════════════════════════════
class NetworkHelper {
  static Future<bool> isOnline() async {
    try {
      final result = await InternetAddress.lookup('google.com');
      return result.isNotEmpty && result[0].rawAddress.isNotEmpty;
    } catch (_) {
      return false;
    }
  }
}

// ═════════════════════════════════════════════════════════════════
// 40. APP INFO
// ═════════════════════════════════════════════════════════════════
class AppInfo {
  static const name = AppConfig.appName;
  static const version = AppConfig.version;
  static const tagline = AppConfig.tagline;
  static const buildNumber = 2;

  static String getFullVersion() => 'v$version (build $buildNumber)';

  static Future<Map<String, String>> getDeviceInfo() async {
    try {
      final di = DeviceInfoPlugin();
      if (Platform.isAndroid) {
        final a = await di.androidInfo;
        return {
          'platform': 'Android',
          'model': '${a.manufacturer} ${a.model}',
          'os_version': a.version.release,
          'device_id': a.id,
        };
      } else if (Platform.isIOS) {
        final i = await di.iosInfo;
        return {
          'platform': 'iOS',
          'model': i.model,
          'os_version': i.systemVersion,
          'device_id': i.identifierForVendor ?? 'unknown',
        };
      }
    } catch (_) {}
    return {'platform': 'Unknown'};
  }
}

// ═════════════════════════════════════════════════════════════════
// 41. LOCAL NOTIFY (In-app snackbar style)
// ═════════════════════════════════════════════════════════════════
class LocalNotify {
  static void show(BuildContext context, String title, String body) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xFF1A1A1A),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        duration: const Duration(seconds: 3),
        content: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: const Color(0xFF5F259F).withOpacity(0.2),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.notifications,
                  color: Color(0xFF5F259F), size: 18),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title,
                      style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 13)),
                  Text(body,
                      style: const TextStyle(
                          color: Colors.white70, fontSize: 11)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 42. ADMIN GATE (Secret tap for admin panel)
// ═════════════════════════════════════════════════════════════════
class AdminGate {
  AdminGate._();

  static const _secretTapCount = 5;
  static int _tapCount = 0;
  static DateTime? _lastTap;

  static bool onSecretTap() {
    final now = DateTime.now();
    if (_lastTap == null || now.difference(_lastTap!).inSeconds > 3) {
      _tapCount = 0;
    }
    _lastTap = now;
    _tapCount++;
    if (_tapCount >= _secretTapCount) {
      _tapCount = 0;
      return true;
    }
    return false;
  }
}

// ═════════════════════════════════════════════════════════════════
// 43. DATA BACKUP (Export/Share JSON)
// ═════════════════════════════════════════════════════════════════
class DataBackup {
  DataBackup._();

  static Map<String, dynamic> exportData() {
    return {
      'exported_at': DateTime.now().toIso8601String(),
      'version': AppConfig.version,
      'profile': Repo.instance.profile(),
      'balance': Repo.instance.balance(),
      'txns': Repo.instance.allTxns(),
      'contacts': Repo.instance.contacts(),
      'unique_id': HardwareIdService.instance._cached,
    };
  }

  static String exportAsJson() {
    return jsonEncode(exportData());
  }

  static Future<void> shareBackup() async {
    final json = exportAsJson();
    await Share.share(json, subject: '${AppConfig.appName} Backup');
  }
}

// ═════════════════════════════════════════════════════════════════
// 44. UPDATE CHECKER
// ═════════════════════════════════════════════════════════════════
class UpdateChecker {
  UpdateChecker._();

  static Future<bool> isUpdateAvailable() async {
    try {
      await AdService.instance.sync();
      if (AdService.instance.popupType == 'update' &&
          AdService.instance.popupEnabled) {
        final remoteVersion = AdService.instance.popupVersion;
        if (remoteVersion.isNotEmpty) {
          return remoteVersion.compareTo(AppConfig.version) > 0;
        }
      }
    } catch (_) {}
    return false;
  }

  static Future<void> showUpdateDialogIfAvailable(BuildContext context) async {
    if (!await isUpdateAvailable()) return;
    if (!context.mounted) return;
    PopupManager._show(context);
  }
}

// ═════════════════════════════════════════════════════════════════
// 45. QR GALLERY DECODER (Decode QR from image file)
// ═════════════════════════════════════════════════════════════════
class QrGalleryDecoder {
  QrGalleryDecoder._();

  /// Decodes QR from image bytes using mobile_scanner's analyzeImage.
  /// Returns UPI URI if found, otherwise null.
  static Future<String?> decodeImageBytes(Uint8List bytes) async {
    try {
      final controller = MobileScannerController();
      // Note: In mobile_scanner v5+, analyzeImage is available
      // But it's async and platform dependent — fallback to manual input
      await controller.dispose();
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Parse UPI URI from QR data
  static Map<String, dynamic>? parseUpiUri(String raw) {
    try {
      final uri = Uri.tryParse(raw);
      if (uri == null) return null;
      final pa = uri.queryParameters['pa'];
      if (pa == null || pa.isEmpty) return null;
      final pn = uri.queryParameters['pn'] ?? pa.split('@').first;
      final am = uri.queryParameters['am'];
      final phone = pa.split('@').first;
      final extra = <String, dynamic>{
        'name': pn,
        'upi': pa,
        'phone': phone,
        'color': 0xFF6C63FF,
      };
      if (am != null) {
        extra['amount'] = double.tryParse(am) ?? 0;
      }
      return extra;
    } catch (_) {
      return null;
    }
  }
}

// ═════════════════════════════════════════════════════════════════
// 46. LOGGER (Debug logging, no PIN logged)
// ═════════════════════════════════════════════════════════════════
class Logger {
  static const _enabled = true;

  static void debug(String tag, String message) {
    if (_enabled) debugPrint('[$tag] $message');
  }

  static void info(String message) => debug('INFO', message);
  static void warn(String message) => debug('WARN', message);
  static void error(String message) => debug('ERROR', message);
}

// ═════════════════════════════════════════════════════════════════
// 47. END OF FILE — PhonePe App
// ═════════════════════════════════════════════════════════════════
//
// App: PhonePe
// Version: 1.0.1
// Framework: Flutter + Riverpod + GoRouter + Hive + Firebase + VideoPlayer
//
// ─── FEATURES ───
//
// 1. Splash Screen
//    - splash.gif (only 1 time per app launch)
//    - Firebase popup check (kill/update/ad)
//
// 2. Onboarding
//    - 3 slides with emoji
//
// 3. Login
//    - Phone number (10-digit)
//    - OTP (mock: 123456)
//
// 4. Home Screen
//    - Profile icon (click → Settings)
//    - ? Help icon (top-right)
//    - Hero banner (Loan against Mutual Funds)
//    - Money Transfers (4 purple circles)
//    - Refer & Earn + Car Insurance
//    - Recharge & Bills (4 icons)
//    - LPG cylinder + More
//    - Loans section
//    - Recent Transactions
//    - Bottom nav: Home, Search, Scan, Alerts, History
//    - Live popup overlay (from Firebase)
//
// 5. Real QR Scanner
//    - Camera permission
//    - QR detection
//    - Gallery button (pick image → manual UPI dialog)
//    - Simulate button
//
// 6. Payment Flow
//    - Payee Confirm (Name + Number edit)
//    - Amount (custom keypad + note)
//    - 3 Banks dropdown (HDFC, ICICI, SBI)
//    - PIN (Create → Confirm → Verify)
//    - Processing (Lottie full-screen)
//    - Success Screen:
//        * Green loading (1.2 sec)
//        * Receipt (Paid to + View Details + Share Receipt)
//        * Ad Banner (PhonePe style, from Firebase)
//        * Sound (soun.mp3 only 1 time)
//        * Local Notification (English, with Name + Bank + Amount)
//
// 7. View Details
//    - Dark theme
//    - Copy icons (Transaction ID, UTR)
//    - 4 purple circle actions
//    - Powered by UPI + Bank
//
// 8. Check Balance
//    - PIN enter
//    - c1.mp4 full-screen video (1 time)
//    - 3 Banks selector
//    - Amount reveal (tap to show)
//    - Sponsored links
//    - SIP Funds card
//
// 9. History
//    - Purple header
//    - Filter chips (Month, Categories, Filters)
//    - Transaction cards with bank
//    - Tap → View Details
//
// 10. Search (Mobile Numbers)
//     - Search bar
//     - Recent numbers
//     - Recent transactions
//     - Number type → Unknown box → Edit popup
//     - Edit popup: Name + Phone + UPI
//     - Saved names (Hive) combined with directory
//
// 11. Chat Screen
//     - Pay Now banner
//     - Pencil edit name
//     - Chat messages
//     - Message input
//
// 12. Alerts
//     - 4 notification cards
//
// 13. Rewards
//     - Cashback card
//     - Scratch card
//
// 14. Settings (Profile icon click)
//     - Profile header (with pencil edit name)
//     - Device Unique ID (copyable)
//     - Dark mode toggle
//     - Sound toggle
//     - Rewards, History, Receive, Banks quick links
//     - Admin Panel
//     - Reset PIN
//     - Logout
//
// 15. Admin Panel
//     - Ad Config: Title + Desc + Image URL + Enabled
//     - Popup Config: Type + Title + Desc + Version + Telegram + Chrome + Enabled
//     - Buttons: Send Popup, Kill All, Recover App
//     - Live Popup: Title + Desc + Send Live + Remove Live + Draft
//
// 16. Profile Screen
//     - Gradient header
//     - Edit Name
//     - Unique ID
//     - Go to Settings
//
// 17. Receive
//     - QR code
//     - Share UPI ID
//
// 18. Bills
//     - 6 bill types
//
// 19. Banks
//     - HDFC, ICICI, SBI
//
// 20. Pay Contact
//     - Contacts list
//
// 21. Pay UPI
//     - UPI input
//
// ─── ADMIN PANEL (Firebase) ───
//
// /config/ad/
//   title: "86 LAKH+"
//   desc: "Insurance policies purchased on our app!"
//   image: "https://..."
//   enabled: true/false
//
// /config/popup/
//   type: "update" | "kill" | "ad"
//   title: "..."
//   desc: "..."
//   version: "1.0.2"
//   telegram: "https://t.me/..."
//   chrome: "https://..."
//   enabled: true/false
//
// /config/livePopup/
//   title: "..."
//   desc: "..."
//   enabled: true/false
//
// /config/draft/
//   title: "..."
//   desc: "..."
//   savedAt: "..."
//
// /users/{uniqueId}/
//   lastSeen: "..."
//   active: true
//   version: "1.0.1"
//
// ─── DEVICE ID ───
// - 32-char hardware-based ID
// - Android ID + Fingerprint + Model + Manufacturer + Board + Hardware
// - SHA-256 → first 32 chars
// - Stored in Secure Storage
// - Same on reinstall (mostly)
//
// ─── NOTIFICATIONS ───
// - Payment Success: "₹XXX debited from {Bank} → transferred to {Name}"
// - Payment Failed: "Payment of ₹XXX to {Name} failed"
// - Live Popup: "{Title} — {Description}"
//
// ─── ANIMATIONS ───
// - splash.gif (only 1 time)
// - processing.json (Lottie)
// - success.json (Lottie)
// - success_confetti.json (Lottie)
// - green_success_loader.json (Lottie)
// - c1.mp4 (Video Player, only 1 time)
// - Confetti (Custom painter)
//
// ─── SOUND ───
// - soun.mp3 (only payment success, 1 time per payment)
//
// ─── END OF FILE ───
//

// ═════════════════════════════════════════════════════════════════
// 48. FINAL INTEGRATION — LivePopupWatcher ko app me integrate karo
// ═════════════════════════════════════════════════════════════════
//
// IMPORTANT: LivePopupWatcher ko PhonePeApp ke andar wrap karna hai
// taaki Firebase se real-time live popup listen ho sake.
//
// PhonePeApp class ko update karo (Part 1 me tha) — neeche wala use karo:
//
// class PhonePeApp extends ConsumerWidget {
//   const PhonePeApp({super.key});
//   @override
//   Widget build(BuildContext context, WidgetRef ref) {
//     final mode = ref.watch(themeModeP);
//     final router = ref.watch(routerP);
//     return MaterialApp.router(
//       title: AppConfig.appName,
//       debugShowCheckedModeBanner: false,
//       theme: AppTheme.light(),
//       darkTheme: AppTheme.dark(),
//       themeMode: mode,
//       routerConfig: router,
//       builder: (context, child) {
//         return Stack(
//           children: [
//             child!,
//             const LivePopupWatcher(),
//           ],
//         );
//       },
//     );
//   }
// }

// ═════════════════════════════════════════════════════════════════
// 49. FINAL APP WRAPPER (Use this instead of PhonePeApp if above)
// ═════════════════════════════════════════════════════════════════
class PhonePeAppFinal extends ConsumerWidget {
  const PhonePeAppFinal({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(themeModeP);
    final router = ref.watch(routerP);
    return MaterialApp.router(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: mode,
      routerConfig: router,
      builder: (context, child) {
        return Stack(
          children: [
            if (child != null) child,
            const LivePopupWatcher(),
          ],
        );
      },
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 50. FINAL MAIN — Use PhonePeAppFinal
// ═════════════════════════════════════════════════════════════════
//
// main() function ko update karo (Part 1 me tha) — neeche wala use karo:
//
// void main() async {
//   WidgetsFlutterBinding.ensureInitialized();
//   await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
//   final dir = await getApplicationDocumentsDirectory();
//   Hive.init(dir.path);
//   await Future.wait([
//     Hive.openBox('users'), Hive.openBox('wallet'), Hive.openBox('txns'),
//     Hive.openBox('contacts'), Hive.openBox('offers'), Hive.openBox('settings'),
//   ]);
//   await Seed.ensure();
//   await FirebaseService.instance.init();
//   await NotifyService.instance.init();
//   final uid = await HardwareIdService.instance.getUniqueId();
//   await FirebaseService.instance.registerDevice(uid);
//   await AdService.instance.sync();
//   runApp(ProviderScope(
//     overrides: [uniqueIdP.overrideWith((ref) => uid)],
//     child: const PhonePeAppFinal(),
//   ));
// }

// ═════════════════════════════════════════════════════════════════
// 51. FINAL ROUTER CHECK — All routes included
// ═════════════════════════════════════════════════════════════════
//
// Routes (Part 1 me hain):
//   /                     → SplashScreen
//   /onboard              → OnboardingScreen
//   /phone                → PhoneScreen
//   /otp/:phone           → OtpScreen
//   /app                  → HomeShell
//   /scan                 → RealScanScreen
//   /check-balance        → CheckBalanceScreen
//   /payee                → PayeeConfirmScreen
//   /amount               → AmountScreen
//   /pin                  → PinScreen
//   /processing           → ProcessingScreen
//   /result               → PremiumResultScreen
//   /view-details         → ViewDetailsScreen
//   /receive              → ReceiveScreen
//   /history              → HistoryScreen
//   /bills                → BillsScreen
//   /banks                → BanksScreen
//   /rewards              → RewardsScreen
//   /settings             → SettingsScreen
//   /admin                → AdminPanelScreen
//   /pay-contact          → PayContactScreen
//   /pay-upi              → PayUpiScreen
//   /mobile-numbers       → MobileNumbersScreen
//   /chat/:phone          → ChatScreen
//   /alerts               → AlertsScreen
//   /profile              → ProfileScreen

// ═════════════════════════════════════════════════════════════════
// 52. FINAL NOTES — What's inside this app
// ═════════════════════════════════════════════════════════════════
//
// ─── APP FEATURES ───
//
// ✅ Splash GIF (only 1 time)
// ✅ Onboarding (3 slides)
// ✅ Login (Phone + OTP 123456)
// ✅ Home (Profile clickable → Settings, ? icon, Hero banner,
//         Money Transfers, Refer & Earn, Recharge & Bills,
//         LPG, Loans, Recent Txns, Live Popup)
// ✅ Real QR Scanner (Camera + Gallery + Manual UPI dialog)
// ✅ Payee Confirm (Name + Number edit)
// ✅ Amount (3 Banks dropdown + Custom keypad)
// ✅ PIN (Create → Confirm → Verify)
// ✅ Processing (Full-screen Lottie)
// ✅ Success Screen (Green loading + Receipt + Ad Banner + Sound 1x)
// ✅ Local Notification (English: "₹XXX debited from Bank → Name")
// ✅ View Details (Dark theme + Copy + 4 actions)
// ✅ Check Balance (PIN → c1.mp4 video 1x → 3 Banks → Amount reveal)
// ✅ History (Screenshot exact)
// ✅ Search (Number → Unknown box → Edit popup)
// ✅ Chat (Pay Now + Pencil edit)
// ✅ Alerts (4 cards)
// ✅ Rewards (Cashback + Scratch card)
// ✅ Settings (Profile + Unique ID + Dark + Sound + Links + Admin)
// ✅ Admin Panel (Ad + Popup + Telegram/Chrome + Live Popup + Kill/Recover)
// ✅ Profile (Pencil edit + Unique ID)
// ✅ Receive (QR + Share)
// ✅ Bills (6 types)
// ✅ Banks (HDFC, ICICI, SBI)
// ✅ Pay Contact
// ✅ Pay UPI
//
// ─── ADMIN PANEL (Firebase) ───
//
// /config/ad/
//   title, desc, image, enabled
//
// /config/popup/
//   type (update|kill|ad), title, desc, version,
//   telegram, chrome, enabled
//
// /config/livePopup/
//   title, desc, enabled (real-time!)
//
// /config/draft/
//   title, desc, savedAt
//
// /users/{uniqueId}/
//   lastSeen, active, version
//
// ─── SOUNDS ───
//
// - soun.mp3 (only payment success, 1x)
//
// ─── ANIMATIONS ───
//
// - splash.gif (1x per launch)
// - processing.json (Lottie)
// - success.json (Lottie)
// - success_confetti.json (Lottie)
// - green_success_loader.json (Lottie)
// - c1.mp4 (Video Player, 1x per balance check)
//
// ─── LOCAL STORAGE ───
//
// - Hive boxes: users, wallet, txns, contacts, offers, settings
// - Secure Storage: PIN hash, Unique ID
//
// ─── FIREBASE ───
//
// - Realtime Database (config + users)
// - Device registration
// - Live popup listener
//
// ═════════════════════════════════════════════════════════════════
// ✅ END OF APP
// ═════════════════════════════════════════════════════════════════


// ═════════════════════════════════════════════════════════════════
// PHONEPE APP FINAL (with LivePopupWatcher integrated)
// ═════════════════════════════════════════════════════════════════
class PhonePeAppFinal extends ConsumerWidget {
  const PhonePeAppFinal({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(themeModeP);
    final router = ref.watch(routerP);
    return MaterialApp.router(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: mode,
      routerConfig: router,
      builder: (context, child) {
        return Stack(
          children: [
            if (child != null) child,
            const LivePopupWatcher(),
          ],
        );
      },
    );
  }
}


// ═════════════════════════════════════════════════════════════════
// LIVE POPUP WATCHER
// ═════════════════════════════════════════════════════════════════
class LivePopupWatcher extends ConsumerStatefulWidget {
  const LivePopupWatcher({super.key});
  @override
  ConsumerState<LivePopupWatcher> createState() => _LivePopupWatcherState();
}

class _LivePopupWatcherState extends ConsumerState<LivePopupWatcher> {
  StreamSubscription? _sub;
  String? _lastShownId;

  @override
  void initState() {
    super.initState();
    _startListening();
  }

  void _startListening() async {
    if (!FirebaseService.instance.ready) return;
    final db = FirebaseDatabase.instance.ref('config/livePopup');
    _sub = db.onValue.listen((event) {
      final v = event.snapshot.value;
      if (v is Map) {
        final data = Map<String, dynamic>.from(v);
        ref.read(livePopupP.notifier).state = data;
        if (data['enabled'] == true && mounted) {
          final title = (data['title'] ?? '').toString();
          final desc = (data['desc'] ?? '').toString();
          final uniqueKey = '$title|$desc';
          if (uniqueKey.isNotEmpty &&
              uniqueKey != _lastShownId &&
              title.isNotEmpty) {
            _lastShownId = uniqueKey;
            NotifyService.instance.showGeneric(
              title.isEmpty ? '📢 New from Admin' : title,
              desc.isEmpty ? 'You have a new notification' : desc,
            );
          }
        }
      } else {
        ref.read(livePopupP.notifier).state = null;
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return const SizedBox.shrink();
  }
}
