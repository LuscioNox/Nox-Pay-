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
