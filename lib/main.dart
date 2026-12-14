import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

class AppConfig {
  static const appName = 'Nox Pay';
  static const tagline = 'Pay. Pulse. Repeat.';
  static const mockOtp = '123456';
  static const seedBalance = 10000.0;
  static const primary = Color(0xFF0B6BFF);
  static const secondary = Color(0xFF00D09C);
  static const danger = Color(0xFFE53935);
  static const warning = Color(0xFFFFA726);
}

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
        titleTextStyle: TextStyle(color: text, fontSize: 20, fontWeight: FontWeight.w700),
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
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
    );
  }
}

class Fmt {
  static final _inr = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);
  static String money(num a) => _inr.format(a);
  static String dateLong(DateTime d) => DateFormat('d MMM yyyy, h:mm a').format(d);
  static String relativeDate(DateTime d) {
    final now = DateTime.now();
    final diff = DateTime(now.year, now.month, now.day)
        .difference(DateTime(d.year, d.month, d.day)).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    return DateFormat('d MMM yyyy').format(d);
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
        await _s.write(key: _lockK, value: DateTime.now().add(const Duration(seconds: 30)).toIso8601String());
      }
    }
    return ok;
  }

  Future<DateTime?> lockUntil() async {
    final v = await _s.read(key: _lockK);
    if (v == null) return null;
    final d = DateTime.tryParse(v);
    if (d == null || d.isBefore(DateTime.now())) {
      await _s.delete(key: _lockK);
      await _s.write(key: _failK, value: '0');
      return null;
    }
    return d;
  }

  Future<void> clearPin() async {
    await _s.delete(key: _pinK);
    await _s.delete(key: _saltK);
    await _s.write(key: _failK, value: '0');
    await _s.delete(key: _lockK);
  }

  String _hash(String pin, String salt) => sha256.convert(utf8.encode('$salt::$pin')).toString();
  String _randSalt() => base64Url.encode(List<int>.generate(16, (_) => Random.secure().nextInt(256)));
}

class Repo {
  Repo._();
  static final instance = Repo._();
  Box get _u => Hive.box('users');
  Box get _w => Hive.box('wallet');
  Box get _t => Hive.box('txns');
  Box get _c => Hive.box('contacts');
  Box get _b => Hive.box('banks');
  Box get _o => Hive.box('offers');
  Box get _r => Hive.box('rewards');
  Box get _s => Hive.box('settings');

  Map<String, dynamic> profile() => Map<String, dynamic>.from(_u.get('p', defaultValue: {}));
  double balance() => (_w.get('bal', defaultValue: 0.0) as num).toDouble();
  Future<void> setBalance(double v) async => _w.put('bal', v);
  Future<void> addTxn(Map<String, dynamic> t) async => _t.put(t['id'], t);

  List<Map<String, dynamic>> allTxns() {
    final list = _t.values.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    list.sort((a, b) => (b['createdAt'] as String).compareTo(a['createdAt'] as String));
    return list;
  }

  List<Map<String, dynamic>> contacts() => _c.values.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  List<Map<String, dynamic>> offers() => _o.values.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  Map<String, dynamic> rewardState() => Map<String, dynamic>.from(_r.get('state', defaultValue: {}));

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
      'upi': 'aarav@noxpay', 'email': 'aarav@example.com',
    });
    await Hive.box('wallet').put('bal', AppConfig.seedBalance);
    await Hive.box('contacts').put('c1', {
      'id': 'c1', 'name': 'Priya Patel', 'phone': '9820011111',
      'upi': 'priya@noxpay', 'color': 0xFF6C63FF,
    });
    await Hive.box('contacts').put('c2', {
      'id': 'c2', 'name': 'Rohit Verma', 'phone': '9820022222',
      'upi': 'rohit@noxpay', 'color': 0xFF00B8A9,
    });
    final now = DateTime.now();
    for (int i = 0; i < 5; i++) {
      await Hive.box('txns').put('tx$i', {
        'id': 'tx$i',
        'type': i % 2 == 0 ? 'debit' : 'credit',
        'amount': [100.0, 250.0, 500.0, 1200.0, 75.0][i],
        'payee': ['Priya Patel', 'Rohit Verma', 'Swiggy', 'Amazon', 'Uber'][i],
        'upi': 'test@noxpay',
        'note': 'Test',
        'status': 'success',
        'createdAt': now.subtract(Duration(hours: i * 6)).toIso8601String(),
      });
    }
    await Hive.box('offers').put('o1', {
      'id': 'o1', 'title': 'Flat ₹50 Cashback', 'desc': 'On recharge ₹199+',
      'color': 0xFF6C63FF, 'emoji': '💸',
    });
    await Hive.box('rewards').put('state', {'cashback': 245.0});
  }
}

final themeModeP = StateProvider<ThemeMode>((ref) =>
    Repo.instance.darkMode ? ThemeMode.dark : ThemeMode.light);
final balanceP = StateProvider<double>((ref) => Repo.instance.balance());
final txnsP = StateProvider<List<Map<String, dynamic>>>((ref) => Repo.instance.allTxns());

final routerP = Provider<GoRouter>((ref) {
  return GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(path: '/', builder: (_, __) => const SplashScreen()),
      GoRoute(path: '/onboard', builder: (_, __) => const OnboardingScreen()),
      GoRoute(path: '/phone', builder: (_, __) => const PhoneScreen()),
      GoRoute(path: '/otp/:phone', builder: (_, st) => OtpScreen(phone: st.pathParameters['phone']!)),
      GoRoute(path: '/app', builder: (_, __) => const HomeShell()),
      GoRoute(path: '/scan', builder: (_, __) => const ScanScreen()),
      GoRoute(path: '/payee', builder: (_, st) => PayeeConfirmScreen(payee: st.extra as Map<String, dynamic>?)),
      GoRoute(path: '/amount', builder: (_, st) => AmountScreen(payee: st.extra as Map<String, dynamic>? ?? {})),
      GoRoute(path: '/pin', builder: (_, st) => PinScreen(flow: st.extra as Map<String, dynamic>? ?? {})),
      GoRoute(path: '/processing', builder: (_, st) => ProcessingScreen(flow: st.extra as Map<String, dynamic>? ?? {})),
      GoRoute(path: '/result', builder: (_, st) => ResultScreen(flow: st.extra as Map<String, dynamic>? ?? {})),
      GoRoute(path: '/receive', builder: (_, __) => const ReceiveScreen()),
      GoRoute(path: '/history', builder: (_, __) => const HistoryScreen()),
      GoRoute(path: '/bills', builder: (_, __) => const BillsScreen()),
      GoRoute(path: '/banks', builder: (_, __) => const BanksScreen()),
      GoRoute(path: '/rewards', builder: (_, __) => const RewardsScreen()),
      GoRoute(path: '/settings', builder: (_, __) => const SettingsScreen()),
      GoRoute(path: '/pay-contact', builder: (_, __) => const PayContactScreen()),
      GoRoute(path: '/pay-upi', builder: (_, __) => const PayUpiScreen()),
    ],
  );
});

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final dir = await getApplicationDocumentsDirectory();
  Hive.init(dir.path);
  await Future.wait([
    Hive.openBox('users'), Hive.openBox('wallet'), Hive.openBox('txns'),
    Hive.openBox('contacts'), Hive.openBox('banks'), Hive.openBox('offers'),
    Hive.openBox('rewards'), Hive.openBox('settings'),
  ]);
  await Seed.ensure();
  runApp(const ProviderScope(child: NoxPayApp()));
}

class NoxPayApp extends ConsumerWidget {
  const NoxPayApp({super.key});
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
