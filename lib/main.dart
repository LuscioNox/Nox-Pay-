// lib/main.dart
// PayPulse / Nox Pay — Single-file UPI-style demo app.
// 100% offline, simulated payments.

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:confetti/confetti.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shimmer/shimmer.dart';
import 'package:share_plus/share_plus.dart';

// ═════════════════════════════════════════════════════════════════
// CONFIG
// ═════════════════════════════════════════════════════════════════
class AppConfig {
  static const appName = 'Nox Pay';
  static const tagline = 'Pay. Pulse. Repeat.';
  static const demoMode = true;
  static const mockOtp = '123456';
  static const seedBalance = 10000.0;
  static const maxPinAttempts = 3;
  static const lockoutSeconds = 30;
  static const primary = Color(0xFF0B6BFF);
  static const secondary = Color(0xFF00D09C);
  static const accent = Color(0xFFFF6B35);
  static const danger = Color(0xFFE53935);
  static const warning = Color(0xFFFFA726);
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
    final sub = isLight ? const Color(0xFF64748B) : const Color(0xFF94A3B8);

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
        systemOverlayStyle:
            isLight ? SystemUiOverlayStyle.dark : SystemUiOverlayStyle.light,
        titleTextStyle: TextStyle(
            color: text, fontSize: 20, fontWeight: FontWeight.w700),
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
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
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
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide.none),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: AppConfig.primary, width: 1.5)),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12)),
      ),
      dividerTheme: DividerThemeData(
          color: isLight ? const Color(0xFFE2E8F0) : const Color(0xFF1E293B)),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// FORMATTERS
// ═════════════════════════════════════════════════════════════════
class Fmt {
  static final _inr = NumberFormat.currency(
      locale: 'en_IN', symbol: '₹', decimalDigits: 2);
  static String money(num a) => _inr.format(a);

  static String dateShort(DateTime d) => DateFormat('d MMM').format(d);
  static String dateLong(DateTime d) =>
      DateFormat('d MMM yyyy, h:mm a').format(d);

  static String relativeDate(DateTime d) {
    final now = DateTime.now();
    final t0 = DateTime(now.year, now.month, now.day);
    final t1 = DateTime(d.year, d.month, d.day);
    final diff = t0.difference(t1).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    if (diff < 7) return DateFormat('EEEE').format(d);
    return DateFormat('d MMM yyyy').format(d);
  }
}

// ═════════════════════════════════════════════════════════════════
// SECURITY (PIN)
// ═════════════════════════════════════════════════════════════════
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
      if (n >= AppConfig.maxPinAttempts) {
        await _s.write(key: _lockK,
            value: DateTime.now()
                .add(const Duration(seconds: AppConfig.lockoutSeconds))
                .toIso8601String());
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

  String _hash(String pin, String salt) =>
      sha256.convert(utf8.encode('$salt::$pin')).toString();

  String _randSalt() {
    final r = Random.secure();
    return base64Url.encode(List<int>.generate(16, (_) => r.nextInt(256)));
  }
}

// ═════════════════════════════════════════════════════════════════
// REPOSITORY
// ═════════════════════════════════════════════════════════════════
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

  Map<String, dynamic> profile() =>
      Map<String, dynamic>.from(_u.get('p', defaultValue: {}));

  double balance() => (_w.get('bal', defaultValue: 0.0) as num).toDouble();

  Future<void> setBalance(double v) async => _w.put('bal', v);

  Future<void> addTxn(Map<String, dynamic> t) async {
    await _t.put(t['id'], t);
  }

  Future<void> updateTxn(String id, Map<String, dynamic> patch) async {
    final cur = Map<String, dynamic>.from(_t.get(id) ?? {});
    cur.addAll(patch);
    await _t.put(id, cur);
  }

  List<Map<String, dynamic>> allTxns() {
    final list = _t.values
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    list.sort((a, b) => (b['createdAt'] as String)
        .compareTo(a['createdAt'] as String));
    return list;
  }

  List<Map<String, dynamic>> contacts() =>
      _c.values.map((e) => Map<String, dynamic>.from(e as Map)).toList();

  List<Map<String, dynamic>> banks() =>
      _b.values.map((e) => Map<String, dynamic>.from(e as Map)).toList();

  List<Map<String, dynamic>> offers() =>
      _o.values.map((e) => Map<String, dynamic>.from(e as Map)).toList();

  Map<String, dynamic> rewardState() =>
      Map<String, dynamic>.from(_r.get('state', defaultValue: {}));

  Future<void> setRewardState(Map<String, dynamic> s) async =>
      _r.put('state', s);

  List<Map<String, dynamic>> rewardHistory() {
    final list = <Map<String, dynamic>>[];
    for (final k in _r.keys) {
      if (k == 'state') continue;
      list.add(Map<String, dynamic>.from(_r.get(k) as Map));
    }
    list.sort((a, b) => (b['date'] as String).compareTo(a['date'] as String));
    return list;
  }

  Future<void> addRewardHistory(Map<String, dynamic> h) async =>
      _r.put(h['id'], h);

  bool get onboardingDone =>
      _s.get('onboarded', defaultValue: false) as bool;

  Future<void> setOnboardingDone() async => _s.put('onboarded', true);

  bool get darkMode => _s.get('dark', defaultValue: false) as bool;
  Future<void> setDarkMode(bool v) async => _s.put('dark', v);

  bool get soundOn => _s.get('sound', defaultValue: true) as bool;
  Future<void> setSoundOn(bool v) async => _s.put('sound', v);

  
// ═════════════════════════════════════════════════════════════════
// ROUTER
// ═════════════════════════════════════════════════════════════════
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
      GoRoute(path: '/payee', builder: (_, st) {
        final extra = st.extra as Map<String, dynamic>?;
        return PayeeConfirmScreen(payee: extra);
      }),
      GoRoute(path: '/amount', builder: (_, st) {
        final extra = st.extra as Map<String, dynamic>? ?? {};
        return AmountScreen(payee: extra);
      }),
      GoRoute(path: '/pin', builder: (_, st) {
        final extra = st.extra as Map<String, dynamic>? ?? {};
        return PinScreen(flow: extra);
      }),
      GoRoute(path: '/processing', builder: (_, st) {
        final extra = st.extra as Map<String, dynamic>? ?? {};
        return ProcessingScreen(flow: extra);
      }),
      GoRoute(path: '/result', builder: (_, st) {
        final extra = st.extra as Map<String, dynamic>? ?? {};
        return ResultScreen(flow: extra);
      }),
      GoRoute(path: '/receive', builder: (_, __) => const ReceiveScreen()),
      GoRoute(path: '/history', builder: (_, __) => const HistoryScreen()),
      GoRoute(path: '/txn/:id', builder: (_, st) {
        final id = st.pathParameters['id']!;
        final list = Repo.instance.allTxns();
        final t = list.firstWhere((e) => e['id'] == id, orElse: () => {});
        return TxnDetailScreen(txn: t);
      }),
      GoRoute(path: '/bills', builder: (_, __) => const BillsScreen()),
      GoRoute(path: '/banks', builder: (_, __) => const BanksScreen()),
      GoRoute(path: '/rewards', builder: (_, __) => const RewardsScreen()),
      GoRoute(path: '/settings', builder: (_, __) => const SettingsScreen()),
      GoRoute(path: '/notifications', builder: (_, __) => const NotificationsScreen()),
      GoRoute(path: '/scan', builder: (_, __) => const ScanScreen()),
      GoRoute(path: '/pay-contact', builder: (_, __) => const PayContactScreen()),
      GoRoute(path: '/pay-upi', builder: (_, __) => const PayUpiScreen()),
    ],
  );
});

// ═════════════════════════════════════════════════════════════════
// APP INITIALIZATION
// ═════════════════════════════════════════════════════════════════
void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  final dir = await getApplicationDocumentsDirectory();
  Hive.init(dir.path);
  await Future.wait([
    Hive.openBox('users'),
    Hive.openBox('wallet'),
    Hive.openBox('txns'),
    Hive.openBox('contacts'),
    Hive.openBox('banks'),
    Hive.openBox('offers'),
    Hive.openBox('rewards'),
    Hive.openBox('settings'),
  ]);
  await Seed.ensure();
  runApp(const ProviderScope(child: PayPulseApp()));
}

class PayPulseApp extends ConsumerWidget {
  const PayPulseApp({super.key});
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
  final bool loading;
  final bool outlined;
  final IconData? icon;
  const AppButton({
    super.key,
    required this.label,
    this.onTap,
    this.loading = false,
    this.outlined = false,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final child = loading
        ? const SizedBox(
            width: 20, height: 20,
            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
        : Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 18),
                const SizedBox(width: 8),
              ],
              Text(label),
            ],
          );
    return SizedBox(
      width: double.infinity,
      child: GestureDetector(
        onTap: loading ? null : () {
          Feedback.tap();
          onTap?.call();
        },
        child: AnimatedScale(
          duration: const Duration(milliseconds: 100),
          scale: 1,
          child: outlined
              ? OutlinedButton(
                  onPressed: loading ? null : onTap,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(54),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                  child: child,
                )
              : FilledButton(
                  onPressed: loading ? null : onTap,
                  child: child,
                ),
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
        gradient: const LinearGradient(
          colors: [AppConfig.primary, AppConfig.secondary],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(size * 0.28),
        boxShadow: [
          BoxShadow(
            color: AppConfig.primary.withOpacity(0.3),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Center(
        child: Icon(Icons.bolt_rounded, color: Colors.white, size: size * 0.55),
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
            color: AppConfig.warning,
            letterSpacing: 0.5),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 1. SPLASH SCREEN
// ═════════════════════════════════════════════════════════════════
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});
  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  late Animation<double> _scale;
  late Animation<double> _fade;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1400))
      ..forward();
    _scale = Tween<double>(begin: 0.5, end: 1.0).animate(
        CurvedAnimation(parent: _ctrl, curve: Curves.elasticOut));
    _fade = CurvedAnimation(parent: _ctrl, curve: Curves.easeIn);
    Timer(const Duration(milliseconds: 2000), _next);
  }

  void _next() {
    if (!mounted) return;
    if (!Repo.instance.onboardingDone) {
      context.go('/onboard');
    } else if (!Repo.instance.loggedIn) {
      context.go('/phone');
    } else {
      context.go('/app');
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isDark
                ? [const Color(0xFF0B1220), AppConfig.primary.withOpacity(0.3)]
                : [Colors.white, AppConfig.primary.withOpacity(0.08)],
          ),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ScaleTransition(scale: _scale, child: const AppLogo(size: 120)),
              const SizedBox(height: 24),
              FadeTransition(
                opacity: _fade,
                child: Column(
                  children: [
                    Text(AppConfig.appName,
                        style: const TextStyle(
                            fontSize: 32, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 8),
                    Text(AppConfig.tagline,
                        style: const TextStyle(fontSize: 14, color: Colors.grey)),
                  ],
                ),
              ),
            ],
          ),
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

  final _slides = const [
    _Slide('💸', 'Pay Anyone, Instantly',
        'Send money to any UPI ID or phone number in seconds. Free, fast and secure.'),
    _Slide('🔒', 'Bank-Grade Security',
        'Your PIN is salted-hashed locally. Biometric lock and demo mode keep you safe.'),
    _Slide('🎁', 'Rewards on Every Pay',
        'Scratch cards, cashback and referral bonuses on every transaction.'),
  ];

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
                onPressed: _finish,
                child: const Text('Skip'),
              ),
            ),
            Expanded(
              child: PageView.builder(
                controller: _pc,
                onPageChanged: (i) => setState(() => _page = i),
                itemCount: _slides.length,
                itemBuilder: (_, i) => _slides[i],
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(
                _slides.length,
                (i) => AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  width: _page == i ? 24 : 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: _page == i ? AppConfig.primary : Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(24.0),
              child: AppButton(
                label: _page == _slides.length - 1 ? 'Get Started' : 'Next',
                onTap: () {
                  if (_page == _slides.length - 1) {
                    _finish();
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

  void _finish() {
    Repo.instance.setOnboardingDone();
    context.go('/phone');
  }
}

class _Slide extends StatelessWidget {
  final String emoji;
  final String title;
  final String desc;
  const _Slide(this.emoji, this.title, this.desc);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(32.0),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(emoji, style: const TextStyle(fontSize: 100)),
          const SizedBox(height: 40),
          Text(title,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800)),
          const SizedBox(height: 16),
          Text(desc,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 15, color: Colors.grey, height: 1.5)),
        ],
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
            const SizedBox(height: 8),
            const Text('We will send an OTP to verify your number.',
                style: TextStyle(color: Colors.grey)),
            const SizedBox(height: 32),
            TextField(
              controller: _c,
              keyboardType: TextInputType.phone,
              maxLength: 10,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              decoration: InputDecoration(
                prefixText: '+91  ',
                counterText: '',
                hintText: '9876543210',
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14)),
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
                      const SnackBar(content: Text('Enter a valid 10-digit number')));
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
  int _timer = 30;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _startTimer();
  }

  void _startTimer() {
    _timer = 30;
    _t?.cancel();
    _t = Timer.periodic(const Duration(seconds: 1), (tm) {
      if (_timer == 0) {
        tm.cancel();
      } else {
        setState(() => _timer--);
      }
    });
  }

  @override
  void dispose() {
    _c.dispose();
    _t?.cancel();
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
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            const Text('Demo OTP: 123456',
                style: TextStyle(color: AppConfig.primary, fontWeight: FontWeight.bold)),
            const SizedBox(height: 32),
            TextField(
              controller: _c,
              keyboardType: TextInputType.number,
              maxLength: 6,
              style: const TextStyle(fontSize: 24, letterSpacing: 8, fontWeight: FontWeight.bold),
              textAlign: TextAlign.center,
              decoration: const InputDecoration(
                counterText: '',
                hintText: '••••••',
              ),
              onChanged: (v) {
                if (v.length == 6) {
                  if (v == AppConfig.mockOtp) {
                    Repo.instance.setLoggedIn(true);
                    context.go('/app');
                  } else {
                    ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Invalid OTP')));
                    _c.clear();
                  }
                }
              },
            ),
            const SizedBox(height: 24),
            Center(
              child: _timer > 0
                  ? Text('Resend in ${_timer}s', style: const TextStyle(color: Colors.grey))
                  : TextButton(
                      onPressed: _startTimer,
                      child: const Text('Resend OTP'),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

  // ═════════════════════════════════════════════════════════════════
// 5. HOME SHELL (Bottom Navigation)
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
    HistoryScreen(),
    SizedBox(), // Center button placeholder
    RewardsScreen(),
    SettingsScreen(),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: _screens[_index],
      bottomNavigationBar: BottomAppBar(
        shape: const CircularNotchedRectangle(),
        notchMargin: 8,
        padding: EdgeInsets.zero,
        height: 70,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            _navItem(0, Icons.home_rounded, 'Home'),
            _navItem(1, Icons.history_rounded, 'History'),
            const SizedBox(width: 48), // Space for FAB
            _navItem(3, Icons.card_giftcard_rounded, 'Rewards'),
            _navItem(4, Icons.settings_rounded, 'Settings'),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => context.push('/scan'),
        backgroundColor: AppConfig.primary,
        child: const Icon(Icons.qr_code_scanner_rounded, color: Colors.white),
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
    );
  }

  Widget _navItem(int i, IconData icon, String label) {
    final selected = _index == i;
    return GestureDetector(
      onTap: () {
        Feedback.tap();
        setState(() => _index = i);
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon,
              color: selected ? AppConfig.primary : Colors.grey.shade400,
              size: 26),
          const SizedBox(height: 4),
          Text(label,
              style: TextStyle(
                  fontSize: 10,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? AppConfig.primary : Colors.grey.shade400)),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 6. HOME SCREEN
// ═════════════════════════════════════════════════════════════════
class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final balance = ref.watch(balanceP);
    final txns = ref.watch(txnsP);
    final user = Repo.instance.profile();
    final offers = Repo.instance.offers();
    final contacts = Repo.instance.contacts();

    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            expandedHeight: 220,
            pinned: true,
            flexibleSpace: FlexibleSpaceBar(
              background: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    colors: [AppConfig.primary, Color(0xFF0043A5)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
                child: SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(20.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text('Good Morning,',
                                    style: TextStyle(color: Colors.white70, fontSize: 13)),
                                Text(user['name'] ?? 'User',
                                    style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold)),
                              ],
                            ),
                            const CircleAvatar(
                              backgroundColor: Colors.white24,
                              child: Icon(Icons.person, color: Colors.white),
                            )
                          ],
                        ),
                        const Spacer(),
                        const Text('Wallet Balance',
                            style: TextStyle(color: Colors.white70, fontSize: 12)),
                        const SizedBox(height: 4),
                        Text(Fmt.money(balance),
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: 32,
                                fontWeight: FontWeight.w800)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          
          // Quick Actions
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(20.0),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _action(Icons.qr_code_scanner, 'Scan', () => context.push('/scan')),
                  _action(Icons.person_add_alt_1, 'To Contact', () => context.push('/pay-contact')),
                  _action(Icons.alternate_email, 'To UPI ID', () => context.push('/pay-upi')),
                  _action(Icons.account_balance, 'Bank', () => context.push('/banks')),
                ],
              ),
            ),
          ),

          // Offers Carousel
          SliverToBoxAdapter(
            child: SizedBox(
              height: 120,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: offers.length,
                itemBuilder: (_, i) {
                  final o = offers[i];
                  return Container(
                    width: 240,
                    margin: const EdgeInsets.only(right: 12),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Color(o['color'] as int).withOpacity(0.1),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Color(o['color'] as int).withOpacity(0.3)),
                    ),
                    child: Row(
                      children: [
                        Text(o['emoji'] ?? '🎁', style: const TextStyle(fontSize: 32)),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(o['title'] ?? '',
                                  style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: Color(o['color'] as int))),
                              Text(o['desc'] ?? '',
                                  style: const TextStyle(fontSize: 12, color: Colors.grey)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),

          // Recent Contacts
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(20, 24, 20, 12),
              child: Text('Send Again',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ),
          ),
          SliverToBoxAdapter(
            child: SizedBox(
              height: 90,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: contacts.length,
                itemBuilder: (_, i) {
                  final c = contacts[i];
                  return GestureDetector(
                    onTap: () => context.push('/amount', extra: c),
                    child: Container(
                      width: 70,
                      margin: const EdgeInsets.symmetric(horizontal: 6),
                      child: Column(
                        children: [
                          CircleAvatar(
                            radius: 26,
                            backgroundColor: Color(c['color'] as int).withOpacity(0.2),
                            child: Text(
                              c['name'].toString().substring(0, 1),
                              style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.bold,
                                  color: Color(c['color'] as int)),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(c['name'].toString().split(' ')[0],
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12)),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),

          // Recent Transactions
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Recent Transactions',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  TextButton(
                    onPressed: () => context.push('/history'),
                    child: const Text('View All'),
                  )
                ],
              ),
            ),
          ),
          SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, i) {
                if (i >= 3) return null; // Show only 3 on home
                final t = txns[i];
                final isCredit = t['type'] == 'credit';
                return ListTile(
                  leading: CircleAvatar(
                    backgroundColor:
                        (isCredit ? AppConfig.secondary : AppConfig.primary).withOpacity(0.1),
                    child: Icon(
                      isCredit ? Icons.arrow_downward : Icons.arrow_upward,
                      color: isCredit ? AppConfig.secondary : AppConfig.primary,
                    ),
                  ),
                  title: Text(t['payee'] ?? '',
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                  subtitle: Text(Fmt.relativeDate(DateTime.parse(t['createdAt'])),
                      style: const TextStyle(fontSize: 12)),
                  trailing: Text(
                    '${isCredit ? '+' : '-'}${Fmt.money(t['amount'])}',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: isCredit ? AppConfig.secondary : null,
                    ),
                  ),
                  onTap: () => context.push('/txn/${t['id']}'),
                );
              },
              childCount: txns.length > 3 ? 3 : txns.length,
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 100)),
        ],
      ),
    );
  }

  Widget _action(IconData icon, String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: () {
        Feedback.tap();
        onTap();
      },
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppConfig.primary.withOpacity(0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: AppConfig.primary, size: 28),
          ),
          const SizedBox(height: 8),
          Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
        ],
      ),
    );
  }
}

  // ═════════════════════════════════════════════════════════════════
// 7. SCAN SCREEN (Simulated for free build without native camera glitch)
// ═════════════════════════════════════════════════════════════════
class ScanScreen extends StatelessWidget {
  const ScanScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
        title: const Text('Scan QR Code'),
        elevation: 0,
      ),
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 250,
              height: 250,
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white54, width: 2),
                borderRadius: BorderRadius.circular(24),
              ),
              child: const Center(
                child: Icon(Icons.qr_code_scanner, size: 80, color: Colors.white54),
              ),
            ),
            const SizedBox(height: 40),
            const Text(
              'Align QR code within the frame',
              style: TextStyle(color: Colors.white, fontSize: 16),
            ),
            const SizedBox(height: 60),
            ElevatedButton.icon(
              onPressed: () {
                // Simulate a successful scan
                Feedback.success();
                context.push('/payee', extra: {
                  'name': 'Priya Patel',
                  'upi': 'priya@noxpay',
                  'color': 0xFF6C63FF,
                });
              },
              icon: const Icon(Icons.camera_alt),
              label: const Text('Simulate Scan Success'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppConfig.primary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
              ),
            )
          ],
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 8. PAYEE CONFIRM SCREEN
// ═════════════════════════════════════════════════════════════════
class PayeeConfirmScreen extends StatelessWidget {
  final Map<String, dynamic>? payee;
  const PayeeConfirmScreen({super.key, this.payee});

  @override
  Widget build(BuildContext context) {
    if (payee == null) {
      return const Scaffold(body: Center(child: Text('Invalid Payee')));
    }

    final color = Color(payee!['color'] as int? ?? 0xFF6C63FF);

    return Scaffold(
      appBar: AppBar(title: const Text('Confirm Payee')),
      body: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          children: [
            const SizedBox(height: 40),
            CircleAvatar(
              radius: 50,
              backgroundColor: color.withOpacity(0.2),
              child: Text(
                (payee!['name'] ?? 'U').toString().substring(0, 1),
                style: TextStyle(fontSize: 40, color: color, fontWeight: FontWeight.bold),
              ),
            ),
            const SizedBox(height: 24),
            Text(
              payee!['name'] ?? 'Unknown',
              style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            Text(
              payee!['upi'] ?? '',
              style: const TextStyle(fontSize: 16, color: Colors.grey),
            ),
            const Spacer(),
            AppButton(
              label: 'Proceed to Pay',
              onTap: () => context.push('/amount', extra: payee),
            ),
            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 9. AMOUNT SCREEN
// ═════════════════════════════════════════════════════════════════
class AmountScreen extends StatefulWidget {
  final Map<String, dynamic> payee;
  const AmountScreen({super.key, required this.payee});

  @override
  State<AmountScreen> createState() => _AmountScreenState();
}

class _AmountScreenState extends State<AmountScreen> {
  String _amount = '';
  final _noteC = TextEditingController();

  @override
  void dispose() {
    _noteC.dispose();
    super.dispose();
  }

  void _onKey(String val) {
    Feedback.tap();
    setState(() {
      if (val == '<') {
        if (_amount.isNotEmpty) _amount = _amount.substring(0, _amount.length - 1);
      } else if (val == '.') {
        if (!_amount.contains('.') && _amount.isNotEmpty) _amount += '.';
      } else {
        if (_amount.length < 7) _amount += val;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Paying ${widget.payee['name']}',
                style: const TextStyle(fontSize: 16)),
            Text(widget.payee['upi'] ?? '',
                style: const TextStyle(fontSize: 12, color: Colors.grey)),
          ],
        ),
      ),
      body: Column(
        children: [
          const SizedBox(height: 40),
          Center(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Text('₹', style: TextStyle(fontSize: 40, fontWeight: FontWeight.w600)),
                const SizedBox(width: 8),
                Text(
                  _amount.isEmpty ? '0' : _amount,
                  style: const TextStyle(fontSize: 56, fontWeight: FontWeight.w800),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 40),
            child: TextField(
              controller: _noteC,
              textAlign: TextAlign.center,
              decoration: const InputDecoration(
                hintText: 'Add a note (optional)',
                border: InputBorder.none,
                filled: false,
              ),
            ),
          ),
          const Spacer(),
          // Custom Keypad
          Container(
            color: Theme.of(context).cardColor,
            padding: const EdgeInsets.only(bottom: 20, top: 10),
            child: Column(
              children: [
                for (var row in [
                  ['1', '2', '3'],
                  ['4', '5', '6'],
                  ['7', '8', '9'],
                  ['.', '0', '<'],
                ])
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: row.map((k) {
                      return InkWell(
                        onTap: () => _onKey(k),
                        borderRadius: BorderRadius.circular(50),
                        child: Container(
                          width: 70,
                          height: 70,
                          alignment: Alignment.center,
                          child: k == '<'
                              ? const Icon(Icons.backspace_outlined)
                              : Text(k,
                                  style: const TextStyle(
                                      fontSize: 28, fontWeight: FontWeight.w600)),
                        ),
                      );
                    }).toList(),
                  ),
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: AppButton(
                    label: 'Pay Securely',
                    onTap: () {
                      final amt = double.tryParse(_amount) ?? 0;
                      if (amt <= 0) {
                        ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Enter valid amount')));
                        return;
                      }
                      if (amt > Repo.instance.balance()) {
                        ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Insufficient Balance')));
                        return;
                      }
                      context.push('/pin', extra: {
                        'payee': widget.payee,
                        'amount': amt,
                        'note': _noteC.text,
                      });
                    },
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
// 10. PIN SCREEN
// ═════════════════════════════════════════════════════════════════
class PinScreen extends StatefulWidget {
  final Map<String, dynamic> flow;
  const PinScreen({super.key, required this.flow});

  @override
  State<PinScreen> createState() => _PinScreenState();
}

class _PinScreenState extends State<PinScreen> {
  String _pin = '';
  bool _isCreating = false;
  bool _isConfirming = false;
  String _firstPin = '';
  String? _error;

  @override
  void initState() {
    super.initState();
    _checkPin();
  }

  Future<void> _checkPin() async {
    final hasPin = await SecurityService.instance.hasPin();
    setState(() {
      _isCreating = !hasPin;
    });
  }

  void _onKey(String val) {
    Feedback.tap();
    if (_pin.length >= 4) return;
    
    setState(() {
      _error = null;
      _pin += val;
    });

    if (_pin.length == 4) {
      Timer(const Duration(milliseconds: 200), _processPin);
    }
  }

  void _onDelete() {
    Feedback.tap();
    if (_pin.isNotEmpty) {
      setState(() => _pin = _pin.substring(0, _pin.length - 1));
    }
  }

  Future<void> _processPin() async {
    if (_isCreating) {
      if (!_isConfirming) {
        setState(() {
          _firstPin = _pin;
          _pin = '';
          _isConfirming = true;
        });
      } else {
        if (_pin == _firstPin) {
          await SecurityService.instance.setPin(_pin);
          Feedback.success();
          if (mounted) context.pushReplacement('/processing', extra: widget.flow);
        } else {
          Feedback.error();
          setState(() {
            _error = 'PINs do not match. Try again.';
            _pin = '';
            _isConfirming = false;
            _firstPin = '';
          });
        }
      }
    } else {
      final ok = await SecurityService.instance.verifyPin(_pin);
      if (ok) {
        Feedback.success();
        if (mounted) context.pushReplacement('/processing', extra: widget.flow);
      } else {
        Feedback.error();
        final lock = await SecurityService.instance.lockUntil();
        setState(() {
          _pin = '';
          _error = lock != null
              ? 'Locked for 30 seconds due to wrong attempts.'
              : 'Incorrect PIN. Try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = _isCreating
        ? (_isConfirming ? 'Confirm your PIN' : 'Create a new PIN')
        : 'Enter your PIN';

    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: Column(
        children: [
          const Spacer(),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 20),
              child: Text(_error!, style: const TextStyle(color: AppConfig.danger)),
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: List.generate(4, (i) {
              final filled = i < _pin.length;
              return Container(
                margin: const EdgeInsets.symmetric(horizontal: 12),
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: filled ? AppConfig.primary : Colors.transparent,
                  border: Border.all(color: AppConfig.primary, width: 2),
                ),
              );
            }),
          ),
          const SizedBox(height: 60),
          // Keypad
          Container(
            padding: const EdgeInsets.only(bottom: 20, top: 10),
            child: Column(
              children: [
                for (var row in [
                  ['1', '2', '3'],
                  ['4', '5', '6'],
                  ['7', '8', '9'],
                  ['', '0', '<'],
                ])
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: row.map((k) {
                      if (k.isEmpty) return const SizedBox(width: 70, height: 70);
                      return InkWell(
                        onTap: () => k == '<' ? _onDelete() : _onKey(k),
                        borderRadius: BorderRadius.circular(50),
                        child: Container(
                          width: 70,
                          height: 70,
                          alignment: Alignment.center,
                          child: k == '<'
                              ? const Icon(Icons.backspace_outlined)
                              : Text(k,
                                  style: const TextStyle(
                                      fontSize: 28, fontWeight: FontWeight.w600)),
                        ),
                      );
                    }).toList(),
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
// 11. PROCESSING SCREEN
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
    _processPayment();
  }

  Future<void> _processPayment() async {
    // Simulate network delay
    await Future.delayed(const Duration(seconds: 2));

    final payee = widget.flow['payee'] as Map<String, dynamic>;
    final amount = widget.flow['amount'] as double;
    final note = widget.flow['note'] as String? ?? '';

    final currentBalance = Repo.instance.balance();
    // 90% success rate for demo
    final isSuccess = Random().nextInt(100) < 90; 

    String status = isSuccess ? 'success' : 'failed';
    
    if (isSuccess) {
      await Repo.instance.setBalance(currentBalance - amount);
    }

    final txn = {
      'id': 'txn_${DateTime.now().millisecondsSinceEpoch}',
      'type': 'debit',
      'amount': amount,
      'payee': payee['name'] ?? 'Unknown',
      'upi': payee['upi'] ?? '',
      'note': note,
      'status': status,
      'createdAt': DateTime.now().toIso8601String(),
    };

    await Repo.instance.addTxn(txn);
    
    // Update providers
    final container = ProviderScope.containerOf(context);
    container.read(balanceP.notifier).state = Repo.instance.balance();
    container.read(txnsP.notifier).state = Repo.instance.allTxns();

    if (!mounted) return;
    
    context.pushReplacement('/result', extra: {
      'txn': txn,
      'success': isSuccess,
    });
  }

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(color: AppConfig.primary, strokeWidth: 5),
            SizedBox(height: 24),
            Text('Processing Payment...',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            SizedBox(height: 8),
            Text('Please do not press back or close the app.',
                style: TextStyle(fontSize: 12, color: Colors.grey)),
          ],
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 12. RESULT SCREEN (Success / Failure)
// ═════════════════════════════════════════════════════════════════
class ResultScreen extends StatelessWidget {
  final Map<String, dynamic> flow;
  const ResultScreen({super.key, required this.flow});

  @override
  Widget build(BuildContext context) {
    final txn = flow['txn'] as Map<String, dynamic>;
    final isSuccess = flow['success'] as bool;

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            children: [
              const Spacer(),
              Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: (isSuccess ? AppConfig.secondary : AppConfig.danger)
                      .withOpacity(0.1),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  isSuccess ? Icons.check_rounded : Icons.close_rounded,
                  size: 80,
                  color: isSuccess ? AppConfig.secondary : AppConfig.danger,
                ),
              ),
              const SizedBox(height: 32),
              Text(
                isSuccess ? 'Payment Successful' : 'Payment Failed',
                style: TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                    color: isSuccess ? AppConfig.secondary : AppConfig.danger),
              ),
              const SizedBox(height: 8),
              Text(
                Fmt.money(txn['amount']),
                style: const TextStyle(fontSize: 36, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              Text(
                'To ${txn['payee']}',
                style: const TextStyle(fontSize: 16, color: Colors.grey),
              ),
              const SizedBox(height: 32),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Theme.of(context).cardColor,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.grey.withOpacity(0.2)),
                ),
                child: Column(
                  children: [
                    _row('Transaction ID', txn['id'].toString().substring(0, 12)),
                    const Divider(height: 24),
                    _row('Date & Time', Fmt.dateLong(DateTime.parse(txn['createdAt']))),
                    const Divider(height: 24),
                    _row('Status', isSuccess ? 'Completed' : 'Failed'),
                  ],
                ),
              ),
              const Spacer(),
              AppButton(
                label: 'Back to Home',
                onTap: () => context.go('/app'),
              ),
              const SizedBox(height: 20),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(String label, String val) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: const TextStyle(color: Colors.grey)),
        Text(val, style: const TextStyle(fontWeight: FontWeight.w600)),
      ],
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 13. HISTORY SCREEN
// ═════════════════════════════════════════════════════════════════
class HistoryScreen extends ConsumerWidget {
  const HistoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final txns = ref.watch(txnsP);

    return Scaffold(
      appBar: AppBar(title: const Text('Transaction History')),
      body: txns.isEmpty
          ? const Center(child: Text('No transactions yet'))
          : ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: txns.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final t = txns[i];
                final isCredit = t['type'] == 'credit';
                final isFailed = t['status'] == 'failed';
                return ListTile(
                  onTap: () => context.push('/txn/${t['id']}'),
                  leading: CircleAvatar(
                    backgroundColor: (isFailed
                            ? AppConfig.danger
                            : isCredit
                                ? AppConfig.secondary
                                : AppConfig.primary)
                        .withOpacity(0.1),
                    child: Icon(
                      isFailed
                          ? Icons.close
                          : isCredit
                              ? Icons.arrow_downward
                              : Icons.arrow_upward,
                      color: isFailed
                          ? AppConfig.danger
                          : isCredit
                              ? AppConfig.secondary
                              : AppConfig.primary,
                    ),
                  ),
                  title: Text(t['payee'] ?? '',
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(Fmt.dateLong(DateTime.parse(t['createdAt'])),
                      style: const TextStyle(fontSize: 11)),
                  trailing: Text(
                    '${isCredit ? '+' : '-'}${Fmt.money(t['amount'])}',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                      color: isFailed
                          ? Colors.grey
                          : isCredit
                              ? AppConfig.secondary
                              : null,
                    ),
                  ),
                );
              },
            ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 14. TXN DETAIL SCREEN
// ═════════════════════════════════════════════════════════════════
class TxnDetailScreen extends StatelessWidget {
  final Map<String, dynamic> txn;
  const TxnDetailScreen({super.key, required this.txn});

  @override
  Widget build(BuildContext context) {
    final isCredit = txn['type'] == 'credit';
    final isFailed = txn['status'] == 'failed';
    final color = isFailed
        ? AppConfig.danger
        : isCredit
            ? AppConfig.secondary
            : AppConfig.primary;

    return Scaffold(
      appBar: AppBar(title: const Text('Transaction Details')),
      body: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          children: [
            const SizedBox(height: 20),
            CircleAvatar(
              radius: 40,
              backgroundColor: color.withOpacity(0.1),
              child: Icon(
                isFailed
                    ? Icons.close
                    : isCredit
                        ? Icons.arrow_downward
                        : Icons.arrow_upward,
                color: color,
                size: 40,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              '${isCredit ? '+' : '-'}${Fmt.money(txn['amount'])}',
              style: TextStyle(
                  fontSize: 32, fontWeight: FontWeight.bold, color: color),
            ),
            Text(txn['payee'] ?? '',
                style: const TextStyle(fontSize: 16, color: Colors.grey)),
            const SizedBox(height: 32),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Theme.of(context).cardColor,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.grey.withOpacity(0.2)),
              ),
              child: Column(
                children: [
                  _row('Transaction ID', txn['id'] ?? ''),
                  const Divider(height: 24),
                  _row('UPI ID', txn['upi'] ?? ''),
                  const Divider(height: 24),
                  _row('Date', Fmt.dateLong(DateTime.parse(txn['createdAt']))),
                  if (txn['note'] != null && txn['note'].toString().isNotEmpty) ...[
                    const Divider(height: 24),
                    _row('Note', txn['note']),
                  ],
                  const Divider(height: 24),
                  _row('Status', isFailed ? 'Failed' : 'Success'),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(String l, String v) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l, style: const TextStyle(color: Colors.grey)),
        const SizedBox(width: 16),
        Expanded(
          child: Text(v,
              textAlign: TextAlign.right,
              style: const TextStyle(fontWeight: FontWeight.w600)),
        ),
      ],
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 15. RECEIVE SCREEN (My QR)
// ═════════════════════════════════════════════════════════════════
class ReceiveScreen extends StatelessWidget {
  const ReceiveScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final user = Repo.instance.profile();
    final upi = user['upi'] ?? 'user@noxpay';

    return Scaffold(
      appBar: AppBar(title: const Text('Receive Money')),
      body: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: Theme.of(context).cardColor,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: Colors.grey.withOpacity(0.2)),
              ),
              child: Column(
                children: [
                  QrImageView(
                    data: upi,
                    version: QrVersions.auto,
                    size: 200.0,
                    backgroundColor: Colors.white,
                  ),
                  const SizedBox(height: 16),
                  Text(user['name'] ?? 'User',
                      style: const TextStyle(
                          fontSize: 20, fontWeight: FontWeight.bold)),
                  Text(upi, style: const TextStyle(color: Colors.grey)),
                ],
              ),
            ),
            const SizedBox(height: 32),
            AppButton(
              label: 'Share UPI ID',
              icon: Icons.share,
              onTap: () {
                Share.share('Pay me on Nox Pay! My UPI ID: $upi');
              },
            ),
          ],
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 16. REWARDS SCREEN (Scratch Card)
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
    final state = Repo.instance.rewardState();

    return Scaffold(
      appBar: AppBar(title: const Text('Rewards')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                  colors: [AppConfig.primary, AppConfig.secondary]),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              children: [
                const Text('Total Cashback',
                    style: TextStyle(color: Colors.white70)),
                const SizedBox(height: 8),
                Text(Fmt.money(state['cashback'] ?? 0.0),
                    style: const TextStyle(
                        fontSize: 32,
                        fontWeight: FontWeight.bold,
                        color: Colors.white)),
              ],
            ),
          ),
          const SizedBox(height: 24),
          const Text('Scratch Card',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          GestureDetector(
            onTap: () {
              if (_scratched) return;
              Feedback.success();
              setState(() => _scratched = true);
            },
            child: Container(
              height: 140,
              decoration: BoxDecoration(
                color: _scratched
                    ? AppConfig.secondary.withOpacity(0.1)
                    : Colors.grey.shade300,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                    color: _scratched ? AppConfig.secondary : Colors.grey),
              ),
              child: Center(
                child: _scratched
                    ? const Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.celebration,
                              color: AppConfig.secondary, size: 40),
                          SizedBox(height: 8),
                          Text('You won ₹25!',
                              style: TextStyle(
                                  fontSize: 18, fontWeight: FontWeight.bold)),
                        ],
                      )
                    : const Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.touch_app, color: Colors.grey, size: 40),
                          SizedBox(height: 8),
                          Text('Tap to scratch',
                              style: TextStyle(color: Colors.grey)),
                        ],
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 17. SETTINGS SCREEN
// ═════════════════════════════════════════════════════════════════
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(themeModeP);
    final isDark = mode == ThemeMode.dark;
    final user = Repo.instance.profile();

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          ListTile(
            leading: const CircleAvatar(
              radius: 24,
              child: Icon(Icons.person),
            ),
            title: Text(user['name'] ?? 'User',
                style: const TextStyle(fontWeight: FontWeight.bold)),
            subtitle: Text(user['upi'] ?? ''),
            trailing: const DemoBadge(),
          ),
          const Divider(),
          SwitchListTile(
            secondary: const Icon(Icons.dark_mode),
            title: const Text('Dark Mode'),
            value: isDark,
            onChanged: (v) {
              Repo.instance.setDarkMode(v);
              ref.read(themeModeP.notifier).state =
                  v ? ThemeMode.dark : ThemeMode.light;
            },
          ),
          SwitchListTile(
            secondary: const Icon(Icons.volume_up),
            title: const Text('Sound Effects'),
            value: Repo.instance.soundOn,
            onChanged: (v) {
              Repo.instance.setSoundOn(v);
              (context as Element).markNeedsBuild();
            },
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.lock_outline),
            title: const Text('Reset PIN'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              await SecurityService.instance.clearPin();
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('PIN Reset Successful')));
            },
          ),
          ListTile(
            leading: const Icon(Icons.logout, color: AppConfig.danger),
            title: const Text('Logout',
                style: TextStyle(color: AppConfig.danger)),
            onTap: () {
              Repo.instance.setLoggedIn(false);
              context.go('/phone');
            },
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 18. DUMMY SCREENS (To prevent router errors)
// ═════════════════════════════════════════════════════════════════
class NotificationsScreen extends StatelessWidget {
  const NotificationsScreen({super.key});
  @override
  Widget build(BuildContext context) =>
      Scaffold(appBar: AppBar(title: const Text('Notifications')));
}

class BillsScreen extends StatelessWidget {
  const BillsScreen({super.key});
  @override
  Widget build(BuildContext context) =>
      Scaffold(appBar: AppBar(title: const Text('Bills & Recharge')));
}

class BanksScreen extends StatelessWidget {
  const BanksScreen({super.key});
  @override
  Widget build(BuildContext context) =>
      Scaffold(appBar: AppBar(title: const Text('Bank Accounts')));
}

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
          return ListTile(
            leading: CircleAvatar(
              backgroundColor: Color(c['color'] as int).withOpacity(0.2),
              child: Text(c['name'].toString().substring(0, 1),
                  style: TextStyle(color: Color(c['color'] as int))),
            ),
            title: Text(c['name']),
            subtitle: Text(c['upi']),
            onTap: () => context.push('/amount', extra: c),
          );
        },
      ),
    );
  }
}

class PayUpiScreen extends StatefulWidget {
  const PayUpiScreen({super.key});
  @override
  State<PayUpiScreen> createState() => _PayUpiScreenState();
}

class _PayUpiScreenState extends State<PayUpiScreen> {
  final _c = TextEditingController();
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Pay UPI ID')),
      body: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          children: [
            TextField(
              controller: _c,
              decoration: const InputDecoration(
                hintText: 'Enter UPI ID (e.g. name@bank)',
              ),
            ),
            const SizedBox(height: 24),
            AppButton(
              label: 'Verify & Pay',
              onTap: () {
                if (_c.text.contains('@')) {
                  context.push('/amount', extra: {
                    'name': _c.text.split('@').first,
                    'upi': _c.text,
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
