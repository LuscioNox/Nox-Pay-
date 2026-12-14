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
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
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
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isLight ? const Color(0xFFF1F5F9) : const Color(0xFF1E293B),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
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
        await _s.write(key: _lockK,
            value: DateTime.now().add(const Duration(seconds: 30)).toIso8601String());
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
  Box get _o => Hive.box('offers');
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
    await Hive.box('contacts').put('c3', {
      'id': 'c3', 'name': 'Ananya Iyer', 'phone': '9820033333',
      'upi': 'ananya@noxpay', 'color': 0xFFF6416C,
    });
    final now = DateTime.now();
    for (int i = 0; i < 6; i++) {
      await Hive.box('txns').put('tx$i', {
        'id': 'tx$i',
        'type': i % 2 == 0 ? 'debit' : 'credit',
        'amount': [100.0, 250.0, 500.0, 1200.0, 75.0, 300.0][i],
        'payee': ['Priya Patel', 'Rohit Verma', 'Swiggy', 'Amazon', 'Uber', 'Ananya Iyer'][i],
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
    await Hive.box('offers').put('o2', {
      'id': 'o2', 'title': '10% Cashback', 'desc': 'Pay electricity bill',
      'color': 0xFF00B8A9, 'emoji': '⚡',
    });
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
      GoRoute(path: '/scan', builder: (_, __) => const RealScanScreen()),
      GoRoute(path: '/check-balance', builder: (_, __) => const CheckBalanceScreen()),
      GoRoute(path: '/payee', builder: (_, st) => PayeeConfirmScreen(payee: st.extra as Map<String, dynamic>?)),
      GoRoute(path: '/amount', builder: (_, st) => AmountScreen(payee: st.extra as Map<String, dynamic>? ?? {})),
      GoRoute(path: '/pin', builder: (_, st) => PinScreen(flow: st.extra as Map<String, dynamic>? ?? {})),
      GoRoute(path: '/processing', builder: (_, st) => ProcessingScreen(flow: st.extra as Map<String, dynamic>? ?? {})),
      GoRoute(path: '/result', builder: (_, st) => PremiumResultScreen(flow: st.extra as Map<String, dynamic>? ?? {})),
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
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  final dir = await getApplicationDocumentsDirectory();
  Hive.init(dir.path);
  await Future.wait([
    Hive.openBox('users'), Hive.openBox('wallet'), Hive.openBox('txns'),
    Hive.openBox('contacts'), Hive.openBox('offers'), Hive.openBox('rewards'),
    Hive.openBox('settings'),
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

// ═════════════════════════════════════════════════════════════════
// 1. SPLASH SCREEN
// ═════════════════════════════════════════════════════════════════
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});
  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  @override
  void initState() {
    super.initState();
    Timer(const Duration(seconds: 2), _next);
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
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AppLogo(size: 120),
            const SizedBox(height: 24),
            Text(AppConfig.appName,
                style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            Text(AppConfig.tagline, style: const TextStyle(color: Colors.grey)),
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
                        style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800)),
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
              decoration: const InputDecoration(counterText: '', hintText: '••••••'),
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
    SizedBox(),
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
        height: 70,
        padding: EdgeInsets.zero,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            _nav(0, Icons.home_rounded, 'Home'),
            _nav(1, Icons.history_rounded, 'History'),
            const SizedBox(width: 48),
            _nav(3, Icons.card_giftcard_rounded, 'Rewards'),
            _nav(4, Icons.settings_rounded, 'Settings'),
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
          Icon(icon, color: sel ? AppConfig.primary : Colors.grey, size: 26),
          const SizedBox(height: 4),
          Text(label,
              style: TextStyle(
                  fontSize: 10,
                  color: sel ? AppConfig.primary : Colors.grey)),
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
    final bal = ref.watch(balanceP);
    final txns = ref.watch(txnsP);
    final user = Repo.instance.profile();
    final contacts = Repo.instance.contacts();
    final offers = Repo.instance.offers();

    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Hello,', style: TextStyle(color: Colors.grey)),
                    Text(user['name'] ?? 'User',
                        style: const TextStyle(
                            fontSize: 18, fontWeight: FontWeight.bold)),
                  ],
                ),
                const DemoBadge(),
              ],
            ),
            const SizedBox(height: 20),
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                    colors: [AppConfig.primary, Color(0xFF0043A5)]),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Wallet Balance',
                      style: TextStyle(color: Colors.white70)),
                  const SizedBox(height: 8),
                  Text(Fmt.money(bal),
                      style: const TextStyle(
                          fontSize: 32,
                          fontWeight: FontWeight.w800,
                          color: Colors.white)),
                ],
              ),
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _action(Icons.qr_code_scanner, 'Scan',
                    () => context.push('/scan')),
                _action(Icons.person_add, 'Contact',
                    () => context.push('/pay-contact')),
                _action(Icons.alternate_email, 'UPI',
                    () => context.push('/pay-upi')),
                _action(Icons.account_balance_wallet, 'Balance',
                    () => context.push('/check-balance')),
              ],
            ),
            const SizedBox(height: 20),
            if (offers.isNotEmpty)
              SizedBox(
                height: 90,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: offers.length,
                  itemBuilder: (_, i) {
                    final o = offers[i];
                    final c = Color(o['color'] as int? ?? 0xFF6C63FF);
                    return Container(
                      width: 220,
                      margin: const EdgeInsets.only(right: 12),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: c.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: c.withOpacity(0.3)),
                      ),
                      child: Row(
                        children: [
                          Text(o['emoji'] ?? '🎁',
                              style: const TextStyle(fontSize: 28)),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(o['title'] ?? '',
                                    style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        color: c)),
                                Text(o['desc'] ?? '',
                                    style: const TextStyle(
                                        fontSize: 11, color: Colors.grey)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            const SizedBox(height: 20),
            if (contacts.isNotEmpty) ...[
              const Text('Send Again',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              SizedBox(
                height: 80,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: contacts.length,
                  itemBuilder: (_, i) {
                    final c = contacts[i];
                    final col = Color(c['color'] as int? ?? 0xFF6C63FF);
                    return GestureDetector(
                      onTap: () => context.push('/amount', extra: c),
                      child: Container(
                        width: 70,
                        margin: const EdgeInsets.only(right: 10),
                        child: Column(
                          children: [
                            CircleAvatar(
                              radius: 24,
                              backgroundColor: col.withOpacity(0.2),
                              child: Text(
                                (c['name'] ?? 'U').toString()[0],
                                style: TextStyle(
                                    fontWeight: FontWeight.bold, color: col),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              (c['name'] ?? '').toString().split(' ')[0],
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 11),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
            const SizedBox(height: 20),
            const Text('Recent Transactions',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            ...txns.take(5).map((t) {
              final isCredit = t['type'] == 'credit';
              return ListTile(
                contentPadding: EdgeInsets.zero,
                leading: CircleAvatar(
                  backgroundColor:
                      (isCredit ? AppConfig.secondary : AppConfig.primary)
                          .withOpacity(0.1),
                  child: Icon(
                    isCredit ? Icons.arrow_downward : Icons.arrow_upward,
                    color: isCredit ? AppConfig.secondary : AppConfig.primary,
                  ),
                ),
                title: Text(t['payee'] ?? ''),
                subtitle: Text(Fmt.relativeDate(DateTime.parse(t['createdAt']))),
                trailing: Text(
                  '${isCredit ? '+' : '-'}${Fmt.money(t['amount'])}',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: isCredit ? AppConfig.secondary : null,
                  ),
                ),
              );
            }),
          ],
        ),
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
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppConfig.primary.withOpacity(0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: AppConfig.primary, size: 26),
          ),
          const SizedBox(height: 6),
          Text(label, style: const TextStyle(fontSize: 12)),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 7. REAL QR SCANNER (Camera + Permission Popup)
// ═════════════════════════════════════════════════════════════════
class RealScanScreen extends StatefulWidget {
  const RealScanScreen({super.key});
  @override
  State<RealScanScreen> createState() => _RealScanScreenState();
}

class _RealScanScreenState extends State<RealScanScreen> {
  bool _hasPermission = false;
  bool _checking = true;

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
                            final extra = <String, dynamic>{
                              'name': pn,
                              'upi': pa,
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
                              color: AppConfig.secondary, width: 3),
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
                              style:
                                  TextStyle(color: Colors.white, fontSize: 14)),
                          const SizedBox(height: 20),
                          TextButton.icon(
                            onPressed: () {
                              context.pushReplacement('/payee', extra: {
                                'name': 'Priya Patel',
                                'upi': 'priya@noxpay',
                                'color': 0xFF6C63FF,
                              });
                            },
                            icon: const Icon(Icons.camera_alt,
                                color: Colors.white),
                            label: const Text('Simulate Scan',
                                style: TextStyle(color: Colors.white)),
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
// 8. PAYEE CONFIRM SCREEN
// ═════════════════════════════════════════════════════════════════
class PayeeConfirmScreen extends StatelessWidget {
  final Map<String, dynamic>? payee;
  const PayeeConfirmScreen({super.key, this.payee});

  @override
  Widget build(BuildContext context) {
    if (payee == null) {
      return const Scaffold(body: Center(child: Text('Invalid')));
    }
    final color = Color(payee!['color'] as int? ?? 0xFF6C63FF);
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
                (payee!['name'] ?? 'U').toString()[0],
                style: TextStyle(
                    fontSize: 40, color: color, fontWeight: FontWeight.bold),
              ),
            ),
            const SizedBox(height: 24),
            Text(payee!['name'] ?? '',
                style:
                    const TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            Text(payee!['upi'] ?? '',
                style: const TextStyle(fontSize: 16, color: Colors.grey)),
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
// 9. AMOUNT SCREEN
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
          const SizedBox(height: 30),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Text('₹',
                  style: TextStyle(fontSize: 40, fontWeight: FontWeight.w600)),
              const SizedBox(width: 8),
              Text(_amt.isEmpty ? '0' : _amt,
                  style:
                      const TextStyle(fontSize: 56, fontWeight: FontWeight.w800)),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 16),
            child: TextField(
              controller: _noteC,
              textAlign: TextAlign.center,
              decoration:
                  const InputDecoration(hintText: 'Add a note (optional)'),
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
                          height: 60,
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
            padding: const EdgeInsets.all(20),
            child: AppButton(
              label: 'Pay Securely',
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
            _err = 'PINs do not match';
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
          _err = 'Incorrect PIN';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final title =
        _creating ? (_confirming ? 'Confirm PIN' : 'Create PIN') : 'Enter PIN';
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: Column(
        children: [
          const Spacer(),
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
    _run();
  }

  Future<void> _run() async {
    await Future.delayed(const Duration(seconds: 2));
    final payee = widget.flow['payee'] as Map<String, dynamic>;
    final amount = widget.flow['amount'] as double;
    final note = widget.flow['note'] as String? ?? '';
    final bal = Repo.instance.balance();
    final ok = Random().nextInt(100) < 95;
    if (ok) await Repo.instance.setBalance(bal - amount);
    final txn = {
      'id': 'T2605${DateTime.now().millisecondsSinceEpoch}',
      'type': 'debit',
      'amount': amount,
      'payee': payee['name'] ?? '',
      'upi': payee['upi'] ?? '',
      'note': note,
      'status': ok ? 'success' : 'failed',
      'createdAt': DateTime.now().toIso8601String(),
    };
    await Repo.instance.addTxn(txn);
    final c = ProviderScope.containerOf(context);
    c.read(balanceP.notifier).state = Repo.instance.balance();
    c.read(txnsP.notifier).state = Repo.instance.allTxns();
    if (!mounted) return;
    context.pushReplacement('/result', extra: {'txn': txn, 'success': ok});
  }

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 20),
            Text('Processing Payment...', style: TextStyle(fontSize: 18)),
          ],
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 12. PREMIUM RESULT SCREEN (PhonePe-Style Receipt)
// ═════════════════════════════════════════════════════════════════
class PremiumResultScreen extends StatefulWidget {
  final Map<String, dynamic> flow;
  const PremiumResultScreen({super.key, required this.flow});
  @override
  State<PremiumResultScreen> createState() => _PremiumResultScreenState();
}

class _PremiumResultScreenState extends State<PremiumResultScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 600))
      ..forward();
    Feedback.success();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.flow['txn'] as Map<String, dynamic>? ?? {};
    final ok = widget.flow['success'] as bool? ?? true;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final txnId = (t['id'] ?? '').toString();
    final utr = 'UTR${DateTime.now().millisecondsSinceEpoch % 1000000000}';
    final payeeName = (t['payee'] ?? 'Unknown').toString();
    final payeeUpi = (t['upi'] ?? '').toString();
    final amount = t['amount'] ?? 0;

    return Scaffold(
      backgroundColor: isDark ? const Color(0xFF1A1A1A) : Colors.white,
      body: SafeArea(
        child: Column(
          children: [
            // Green Header
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
              color: ok ? const Color(0xFF00875A) : AppConfig.danger,
              child: Row(
                children: [
                  GestureDetector(
                    onTap: () => context.go('/app'),
                    child: const Icon(Icons.arrow_back, color: Colors.white),
                  ),
                  const SizedBox(width: 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        ok ? 'Transaction Successful' : 'Transaction Failed',
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w600),
                      ),
                      Text(
                        Fmt.dateLong(DateTime.now()),
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 12),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 10),
                    const Text('Paid to',
                        style: TextStyle(fontSize: 14, color: Colors.grey)),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        CircleAvatar(
                          radius: 26,
                          backgroundColor: AppConfig.primary.withOpacity(0.15),
                          child: Text(
                            payeeName.isNotEmpty ? payeeName[0] : 'U',
                            style: const TextStyle(
                                fontSize: 22,
                                color: AppConfig.primary,
                                fontWeight: FontWeight.bold),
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
                              Text(payeeUpi,
                                  style: const TextStyle(
                                      fontSize: 12, color: Colors.grey)),
                            ],
                          ),
                        ),
                        Text(Fmt.money(amount),
                            style: const TextStyle(
                                fontSize: 18, fontWeight: FontWeight.bold)),
                      ],
                    ),
                    const SizedBox(height: 20),
                    const Divider(),
                    const SizedBox(height: 16),
                    const Text('Transfer Details',
                        style: TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 12),
                    _detailRow('Transaction ID',
                        txnId.length > 20 ? txnId.substring(0, 20) : txnId),
                    _detailRow('UTR', utr),
                    _detailRow('Debited from', 'HDFC Bank •••• 4521'),
                    const SizedBox(height: 20),
                    const Divider(),
                    const SizedBox(height: 20),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        _actionIcon(Icons.north_east, 'Send Again', () {
                          context.go('/app');
                        }),
                        _actionIcon(Icons.history, 'View History', () {
                          context.go('/app');
                        }),
                        _actionIcon(Icons.call_split, 'Split Expense', () {}),
                        _actionIcon(Icons.share, 'Share Receipt', () {
                          Share.share(
                              'Payment of ${Fmt.money(amount)} to $payeeName successful! UTR: $utr');
                        }),
                      ],
                    ),
                    const SizedBox(height: 24),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: isDark
                            ? Colors.white.withOpacity(0.05)
                            : const Color(0xFFF8F9FB),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.help_outline, size: 20),
                          SizedBox(width: 12),
                          Expanded(
                              child: Text('Contact Support',
                                  style: TextStyle(fontWeight: FontWeight.w500))),
                          Icon(Icons.chevron_right, size: 20),
                        ],
                      ),
                    ),
                    const SizedBox(height: 30),
                    const Center(
                      child: Column(
                        children: [
                          Text('Powered by',
                              style: TextStyle(
                                  fontSize: 11, color: Colors.grey)),
                          SizedBox(height: 4),
                          Text('UPI • Nox Pay',
                              style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: AppConfig.primary)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppConfig.primary,
                    minimumSize: const Size.fromHeight(50),
                  ),
                  onPressed: () => context.go('/app'),
                  child: const Text('DONE',
                      style: TextStyle(fontWeight: FontWeight.bold)),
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
              width: 130,
              child: Text(label,
                  style: const TextStyle(fontSize: 13, color: Colors.grey))),
          Expanded(
              child: Text(val,
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w500))),
        ],
      ),
    );
  }

  Widget _actionIcon(IconData icon, String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: AppConfig.primary.withOpacity(0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: AppConfig.primary, size: 22),
          ),
          const SizedBox(height: 6),
          Text(label, style: const TextStyle(fontSize: 11)),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 13. CHECK BALANCE SCREEN
// ═════════════════════════════════════════════════════════════════
class CheckBalanceScreen extends StatefulWidget {
  const CheckBalanceScreen({super.key});
  @override
  State<CheckBalanceScreen> createState() => _CheckBalanceScreenState();
}

class _CheckBalanceScreenState extends State<CheckBalanceScreen>
    with SingleTickerProviderStateMixin {
  bool _revealed = false;
  late AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 800))
      ..forward();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bal = Repo.instance.balance();
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: isDark ? const Color(0xFF1A1A1A) : Colors.white,
      appBar: AppBar(
        backgroundColor: isDark ? const Color(0xFF1A1A1A) : Colors.white,
        title: const Text('Check Balance'),
        elevation: 0,
      ),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            const SizedBox(height: 40),
            ScaleTransition(
              scale: CurvedAnimation(parent: _ctrl, curve: Curves.elasticOut),
              child: Container(
                width: 80,
                height: 80,
                decoration: BoxDecoration(
                  color: const Color(0xFF00875A).withOpacity(0.15),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.check,
                    color: Color(0xFF00875A), size: 50),
              ),
            ),
            const SizedBox(height: 20),
            const Text('Bank balance fetched successfully',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 30),
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: isDark
                    ? Colors.white.withOpacity(0.05)
                    : const Color(0xFFF8F9FB),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: AppConfig.primary.withOpacity(0.15),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Icon(Icons.account_balance,
                            size: 18, color: AppConfig.primary),
                      ),
                      const SizedBox(width: 10),
                      const Text('HDFC Bank - 4521',
                          style: TextStyle(fontWeight: FontWeight.w500)),
                    ],
                  ),
                  const SizedBox(height: 16),
                  const Text('Available Balance',
                      style: TextStyle(fontSize: 12, color: Colors.grey)),
                  const SizedBox(height: 8),
                  Text(_revealed ? Fmt.money(bal) : '₹ ••••••••',
                      style: const TextStyle(
                          fontSize: 32, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 16),
                  if (!_revealed)
                    TextButton(
                      onPressed: () {
                        Feedback.tap();
                        setState(() => _revealed = true);
                      },
                      child: const Text('Tap to Reveal Balance'),
                    ),
                ],
              ),
            ),
            const Spacer(),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: AppConfig.primary,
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
}

// ═════════════════════════════════════════════════════════════════
// 14. HISTORY SCREEN
// ═════════════════════════════════════════════════════════════════
class HistoryScreen extends ConsumerWidget {
  const HistoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final txns = ref.watch(txnsP);
    return Scaffold(
      appBar: AppBar(title: const Text('History')),
      body: txns.isEmpty
          ? const Center(child: Text('No transactions yet'))
          : ListView.builder(
              itemCount: txns.length,
              itemBuilder: (_, i) {
                final t = txns[i];
                final c = t['type'] == 'credit';
                final failed = t['status'] == 'failed';
                return ListTile(
                  leading: Icon(
                    failed
                        ? Icons.close
                        : c
                            ? Icons.arrow_downward
                            : Icons.arrow_upward,
                    color: failed
                        ? AppConfig.danger
                        : c
                            ? AppConfig.secondary
                            : AppConfig.primary,
                  ),
                  title: Text(t['payee'] ?? ''),
                  subtitle: Text(Fmt.dateLong(DateTime.parse(t['createdAt']))),
                  trailing: Text(
                    '${c ? '+' : '-'}${Fmt.money(t['amount'])}',
                    style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: failed ? Colors.grey : null),
                  ),
                );
              },
            ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 15. RECEIVE SCREEN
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
                      style: const TextStyle(
                          fontSize: 18, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 4),
                  Text(upi, style: const TextStyle(color: Colors.grey)),
                ],
              ),
            ),
            const SizedBox(height: 20),
            AppButton(
              label: 'Share UPI ID',
              icon: Icons.share,
              onTap: () => Share.share('Pay me on Nox Pay: $upi'),
            ),
          ],
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 16. REWARDS SCREEN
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
                  Text('Total Cashback',
                      style: TextStyle(color: Colors.white70)),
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
// 17. SETTINGS SCREEN
// ═════════════════════════════════════════════════════════════════
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(themeModeP);
    final user = Repo.instance.profile();
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          ListTile(
            leading: const CircleAvatar(child: Icon(Icons.person)),
            title: Text(user['name'] ?? ''),
            subtitle: Text(user['upi'] ?? ''),
            trailing: const DemoBadge(),
          ),
          const Divider(),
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
          ListTile(
            leading: const Icon(Icons.lock_outline),
            title: const Text('Reset PIN'),
            onTap: () async {
              await SecurityService.instance.clearPin();
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('PIN Reset')));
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
// 18. BILLS SCREEN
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
          _billTile(Icons.phone_android, 'Mobile Recharge'),
          _billTile(Icons.tv, 'DTH Recharge'),
          _billTile(Icons.bolt, 'Electricity'),
          _billTile(Icons.local_fire_department, 'Gas'),
          _billTile(Icons.water_drop, 'Water'),
          _billTile(Icons.directions_car, 'FASTag'),
        ],
      ),
    );
  }

  Widget _billTile(IconData icon, String title) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        leading: Icon(icon, color: AppConfig.primary),
        title: Text(title),
        trailing: const Icon(Icons.chevron_right),
        onTap: () {},
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 19. BANKS SCREEN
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
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════
// 20. PAY CONTACT SCREEN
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
          final col = Color(c['color'] as int? ?? 0xFF6C63FF);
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
// 21. PAY UPI SCREEN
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
// PHONEPE-STYLE UI UPGRADE
// ═════════════════════════════════════════════════════════════════

// ── HOME SHELL with PhonePe Bottom Nav ──────────────────────────
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});
  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  final _screens = const [
    HomeScreen(), HistoryScreen(), SizedBox(), RewardsScreen(), SettingsScreen(),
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
        color: Theme.of(context).cardColor,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            _nav(0, Icons.home_rounded, 'Home'),
            _nav(1, Icons.access_time_rounded, 'History'),
            const SizedBox(width: 48),
            _nav(3, Icons.card_giftcard_rounded, 'Rewards'),
            _nav(4, Icons.settings_rounded, 'Settings'),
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
      onTap: () { Feedback.tap(); setState(() => _index = i); },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: sel ? const Color(0xFF5F259F) : Colors.grey, size: 24),
          const SizedBox(height: 2),
          Text(label, style: TextStyle(
            fontSize: 11,
            fontWeight: sel ? FontWeight.w600 : FontWeight.w400,
            color: sel ? const Color(0xFF5F259F) : Colors.grey,
          )),
        ],
      ),
    );
  }
}

// ── HOME SCREEN with PhonePe Money Transfer Icons ───────────────
class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bal = ref.watch(balanceP);
    final txns = ref.watch(txnsP);
    final user = Repo.instance.profile();

    return Scaffold(
      backgroundColor: const Color(0xFFF7F7FA),
      body: SafeArea(
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            // Top Profile Bar
            Container(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
              color: Colors.white,
              child: Row(
                children: [
                  Container(
                    width: 40, height: 40,
                    decoration: BoxDecoration(
                      color: const Color(0xFF5F259F).withOpacity(0.1),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.person, color: Color(0xFF5F259F)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(user['name'] ?? 'User',
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                        Text(user['upi'] ?? '',
                            style: const TextStyle(fontSize: 12, color: Colors.grey)),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.help_outline, color: Colors.grey),
                    onPressed: () {},
                  ),
                ],
              ),
            ),

            // Wallet Balance Card (PhonePe style)
            Container(
              margin: const EdgeInsets.all(16),
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFF5F259F), Color(0xFF8B3DFF)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF5F259F).withOpacity(0.3),
                    blurRadius: 20, offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Wallet Balance',
                          style: TextStyle(color: Colors.white70, fontSize: 14)),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.2),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text('DEMO',
                            style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(Fmt.money(bal),
                      style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w800, color: Colors.white)),
                  const SizedBox(height: 4),
                  const Text('Tap to view details',
                      style: TextStyle(color: Colors.white70, fontSize: 11)),
                ],
              ),
            ),

            // Money Transfers (PhonePe-style purple circles)
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 16),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Money Transfers',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      _transferIcon(Icons.phone_android, 'To Mobile\nNumber', () => context.push('/pay-contact')),
                      _transferIcon(Icons.account_balance, 'To Bank &\nSelf A/c', () => context.push('/banks')),
                      _transferIcon(Icons.arrow_downward, 'Receive\nMoney', () => context.push('/receive')),
                      _transferIcon(Icons.currency_rupee, 'Check\nBalance', () => context.push('/check-balance')),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: 12),

            // Recharge & Bills Grid
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 16),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Recharge & Bills',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 16),
                  GridView.count(
                    crossAxisCount: 4,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 16,
                    childAspectRatio: 0.85,
                    children: [
                      _billIcon(Icons.phone_android, 'Mobile\nRecharge', Colors.blue),
                      _billIcon(Icons.credit_card, 'Credit Card\nBill', Colors.green),
                      _billIcon(Icons.bolt, 'Electricity\nBill', Colors.orange),
                      _billIcon(Icons.account_balance_wallet, 'Loan\nRepayment', Colors.red),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: 12),

            // Offers section
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(child: _offerCard('Refer & Earn', 'Get ₹200', Icons.card_giftcard, Colors.orange)),
                  const SizedBox(width: 8),
                  Expanded(child: _offerCard('Insurance', '20% Off', Icons.shield, Colors.green)),
                ],
              ),
            ),

            const SizedBox(height: 12),

            // Recent Transactions
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 16),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Recent Transactions',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 12),
                  ...txns.take(5).map((t) {
                    final isCredit = t['type'] == 'credit';
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Container(
                        width: 40, height: 40,
                        decoration: BoxDecoration(
                          color: (isCredit ? Colors.green : const Color(0xFF5F259F)).withOpacity(0.1),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          isCredit ? Icons.arrow_downward : Icons.arrow_upward,
                          color: isCredit ? Colors.green : const Color(0xFF5F259F),
                          size: 20,
                        ),
                      ),
                      title: Text(t['payee'] ?? '',
                          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                      subtitle: Text(Fmt.relativeDate(DateTime.parse(t['createdAt'])),
                          style: const TextStyle(fontSize: 11, color: Colors.grey)),
                      trailing: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text('${isCredit ? '+' : '-'}${Fmt.money(t['amount'])}',
                              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
                          Text('Debited from HDFC',
                              style: const TextStyle(fontSize: 10, color: Colors.grey)),
                        ],
                      ),
                    );
                  }),
                ],
              ),
            ),

            const SizedBox(height: 100),
          ],
        ),
      ),
    );
  }

  Widget _transferIcon(IconData icon, String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: () { Feedback.tap(); onTap(); },
      child: Column(
        children: [
          Container(
            width: 60, height: 60,
            decoration: BoxDecoration(
              color: const Color(0xFF5F259F).withOpacity(0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: const Color(0xFF5F259F), size: 28),
          ),
          const SizedBox(height: 8),
          Text(label, textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w500, height: 1.2)),
        ],
      ),
    );
  }

  Widget _billIcon(IconData icon, String label, Color color) {
    return GestureDetector(
      onTap: () => context.push('/bills'),
      child: Column(
        children: [
          Container(
            width: 48, height: 48,
            decoration: BoxDecoration(
              color: color.withOpacity(0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: color, size: 24),
          ),
          const SizedBox(height: 6),
          Text(label, textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 10, height: 1.2)),
        ],
      ),
    );
  }

  Widget _offerCard(String title, String subtitle, IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withOpacity(0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withOpacity(0.2)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 28),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: color)),
              Text(subtitle, style: const TextStyle(fontSize: 11, color: Colors.grey)),
            ],
          ),
        ],
      ),
    );
  }
}

// ── PHONEPE-STYLE RECEIPT SCREEN ────────────────────────────────
class PremiumResultScreen extends StatefulWidget {
  final Map<String, dynamic> flow;
  const PremiumResultScreen({super.key, required this.flow});
  @override
  State<PremiumResultScreen> createState() => _PremiumResultScreenState();
}

class _PremiumResultScreenState extends State<PremiumResultScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  late Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 600))..forward();
    _scale = CurvedAnimation(parent: _ctrl, curve: Curves.elasticOut);
    Feedback.success();
  }

  @override
  void dispose() { _ctrl.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    final t = widget.flow['txn'] as Map<String, dynamic>? ?? {};
    final ok = widget.flow['success'] as bool? ?? true;
    final txnId = (t['id'] ?? '').toString();
    final utr = 'UTR${DateTime.now().millisecondsSinceEpoch % 1000000000}';
    final payeeName = (t['payee'] ?? 'Unknown').toString();
    final payeeUpi = (t['upi'] ?? '').toString();
    final amount = t['amount'] ?? 0;

    return Scaffold(
      backgroundColor: const Color(0xFFF7F7FA),
      body: SafeArea(
        child: Column(
          children: [
            // Green Header (PhonePe style)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
              color: ok ? const Color(0xFF1A7F37) : AppConfig.danger,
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
                          style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600),
                        ),
                        Text(Fmt.dateLong(DateTime.now()),
                            style: const TextStyle(color: Colors.white70, fontSize: 11)),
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
                    // Paid to Section (white card)
                    Container(
                      margin: const EdgeInsets.all(12),
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Paid to', style: TextStyle(fontSize: 13, color: Colors.grey)),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Container(
                                width: 50, height: 50,
                                decoration: BoxDecoration(
                                  color: const Color(0xFF5F259F).withOpacity(0.15),
                                  shape: BoxShape.circle,
                                ),
                                child: Center(
                                  child: Text(
                                    payeeName.isNotEmpty ? payeeName[0] : 'U',
                                    style: const TextStyle(fontSize: 22, color: Color(0xFF5F259F), fontWeight: FontWeight.bold),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(payeeName,
                                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                                    Text(payeeUpi,
                                        style: const TextStyle(fontSize: 12, color: Colors.grey)),
                                  ],
                                ),
                              ),
                              Text(Fmt.money(amount),
                                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                            ],
                          ),
                        ],
                      ),
                    ),

                    // Transfer Details (expandable card)
                    Container(
                      margin: const EdgeInsets.symmetric(horizontal: 12),
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.receipt_long, size: 20, color: Colors.black54),
                              const SizedBox(width: 8),
                              const Expanded(
                                child: Text('Transfer Details',
                                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                              ),
                              Icon(Icons.expand_less, color: Colors.grey[600]),
                            ],
                          ),
                          const Divider(height: 24),
                          _detailRow('Transaction ID', txnId.length > 20 ? txnId.substring(0, 20) : txnId, copyable: true),
                          const SizedBox(height: 8),
                          _detailRow('UTR', utr, copyable: true),
                          const SizedBox(height: 8),
                          _detailRow('Debited from', 'HDFC Bank •••• 4521'),
                        ],
                      ),
                    ),

                    // Action icons row
                    Container(
                      margin: const EdgeInsets.all(12),
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceAround,
                        children: [
                          _receiptAction(Icons.north_east, 'Send Again', () => context.go('/app')),
                          _receiptAction(Icons.access_time, 'View History', () => context.go('/app')),
                          _receiptAction(Icons.call_split, 'Split Expense', () {}),
                          _receiptAction(Icons.share, 'Share Receipt', () {
                            Share.share('Payment of ${Fmt.money(amount)} to $payeeName successful! UTR: $utr');
                          }),
                        ],
                      ),
                    ),

                    // Support
                    Container(
                      margin: const EdgeInsets.symmetric(horizontal: 12),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.help_outline, size: 20),
                          SizedBox(width: 12),
                          Expanded(
                              child: Text('Contact Support',
                                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500))),
                          Icon(Icons.chevron_right, size: 20, color: Colors.grey),
                        ],
                      ),
                    ),

                    // Powered by
                    const Padding(
                      padding: EdgeInsets.all(20),
                      child: Column(
                        children: [
                          Text('Powered by',
                              style: TextStyle(fontSize: 10, color: Colors.grey)),
                          SizedBox(height: 4),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text('UPI', style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF5F259F), fontSize: 14)),
                              SizedBox(width: 6),
                              Text('Nox Pay', style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF1A7F37), fontSize: 14)),
                            ],
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 80),
                  ],
                ),
              ),
            ),

            // DONE button
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              color: Colors.white,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF5F259F),
                  minimumSize: const Size.fromHeight(50),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: () => context.go('/app'),
                child: const Text('DONE', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _detailRow(String label, String val, {bool copyable = false}) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 100,
          child: Text(label, style: const TextStyle(fontSize: 12, color: Colors.grey)),
        ),
        Expanded(
          child: Text(val, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
        ),
        if (copyable)
          const Icon(Icons.copy, size: 14, color: Colors.grey),
      ],
    );
  }

  Widget _receiptAction(IconData icon, String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        children: [
          Container(
            width: 48, height: 48,
            decoration: BoxDecoration(
              color: const Color(0xFF5F259F).withOpacity(0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: const Color(0xFF5F259F), size: 22),
          ),
          const SizedBox(height: 6),
          Text(label, style: const TextStyle(fontSize: 10)),
        ],
      ),
    );
  }
}

// ── CHECK BALANCE SCREEN (PhonePe style) ────────────────────────
class CheckBalanceScreen extends StatefulWidget {
  const CheckBalanceScreen({super.key});
  @override
  State<CheckBalanceScreen> createState() => _CheckBalanceScreenState();
}

class _CheckBalanceScreenState extends State<CheckBalanceScreen>
    with SingleTickerProviderStateMixin {
  bool _revealed = false;
  late AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 800))..forward();
  }

  @override
  void dispose() { _ctrl.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    final bal = Repo.instance.balance();

    return Scaffold(
      backgroundColor: const Color(0xFF0F0F1A),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    const SizedBox(height: 40),
                    ScaleTransition(
                      scale: CurvedAnimation(parent: _ctrl, curve: Curves.elasticOut),
                      child: Container(
                        width: 90, height: 90,
                        decoration: const BoxDecoration(
                          color: Color(0xFF1EA958),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.check, color: Colors.white, size: 50),
                      ),
                    ),
                    const SizedBox(height: 24),
                    const Text('Bank balance fetched successfully',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Colors.white)),
                    const SizedBox(height: 40),

                    // Bank Card
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1C1C2E),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Column(
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Container(
                                width: 32, height: 32,
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: const Icon(Icons.account_balance, size: 18, color: Color(0xFF5F259F)),
                              ),
                              const SizedBox(width: 10),
                              const Text('HDFC Bank - 4521',
                                  style: TextStyle(fontWeight: FontWeight.w500, color: Colors.white)),
                            ],
                          ),
                          const SizedBox(height: 16),
                          const Text('Available Balance',
                              style: TextStyle(fontSize: 12, color: Colors.white60)),
                          const SizedBox(height: 8),
                          Text(_revealed ? Fmt.money(bal) : '₹ ••••••••',
                              style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w800, color: Colors.white)),
                          const SizedBox(height: 12),
                          if (!_revealed)
                            TextButton(
                              onPressed: () { Feedback.tap(); setState(() => _revealed = true); },
                              child: const Text('Tap to Reveal Balance',
                                  style: TextStyle(color: Color(0xFF8B3DFF))),
                            ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 40),

                    // Sponsored Links
                    const Align(
                      alignment: Alignment.centerLeft,
                      child: Text('Sponsored Links',
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Colors.white)),
                    ),
                    const SizedBox(height: 16),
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
                            child: Text('Grow your money with Best SIP Funds. Start with just Rs. 100.',
                                style: TextStyle(color: Colors.white70, fontSize: 12)),
                          ),
                          Icon(Icons.chevron_right, color: Colors.white54),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // DONE button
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
                child: const Text('DONE', style: TextStyle(fontWeight: FontWeight.bold)),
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
          width: 48, height: 48,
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
            // Purple Header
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
                        style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600)),
                  ),
                  Icon(Icons.help_outline, color: Colors.white),
                ],
              ),
            ),

            // Filter row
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

            // Transaction list
            Expanded(
              child: txns.isEmpty
                  ? const Center(child: Text('No transactions yet'))
                  : ListView.builder(
                      padding: const EdgeInsets.all(12),
                      itemCount: txns.length,
                      itemBuilder: (_, i) {
                        final t = txns[i];
                        final failed = t['status'] == 'failed';
                        final isCredit = t['type'] == 'credit';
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
                                width: 44, height: 44,
                                decoration: BoxDecoration(
                                  color: const Color(0xFF5F259F).withOpacity(0.1),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  Icons.north_east,
                                  color: const Color(0xFF5F259F),
                                  size: 22,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('Paid to\n${t['payee'] ?? ''}',
                                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                                    const SizedBox(height: 4),
                                    Text(Fmt.relativeDate(DateTime.parse(t['createdAt'])),
                                        style: const TextStyle(fontSize: 11, color: Colors.grey)),
                                  ],
                                ),
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(Fmt.money(t['amount']),
                                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                                  const SizedBox(height: 4),
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        failed ? 'Failed' : 'Debited from',
                                        style: TextStyle(
                                          fontSize: 10,
                                          color: failed ? AppConfig.danger : Colors.grey,
                                        ),
                                      ),
                                      if (!failed) ...[
                                        const SizedBox(width: 4),
                                        Container(
                                          width: 14, height: 14,
                                          decoration: BoxDecoration(
                                            color: const Color(0xFF5F259F).withOpacity(0.15),
                                            borderRadius: BorderRadius.circular(3),
                                          ),
                                          child: const Icon(Icons.account_balance, size: 8, color: Color(0xFF5F259F)),
                                        ),
                                      ],
                                    ],
                                  ),
                                ],
                              ),
                            ],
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
        border: Border.all(color: active ? const Color(0xFF5F259F) : Colors.grey.shade300),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: TextStyle(
            fontSize: 12,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            color: active ? const Color(0xFF5F259F) : Colors.black87,
          )),
          const SizedBox(width: 4),
          Icon(Icons.arrow_drop_down, size: 16, color: active ? const Color(0xFF5F259F) : Colors.grey),
        ],
      ),
    );
  }
}
