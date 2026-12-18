// ===== features.dart — screens & logic =====
import 'core.dart';
import 'calendar_v2.dart';
import 'checks.dart';
import 'notifications.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:math_expressions/math_expressions.dart';
import 'package:provider/provider.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

// ---------- features/calculator/logic/calculator_logic.dart ----------


/// قالب‌بندی و پارس اعداد ماشین‌حساب (جدا از دقت داخلی double)
///
/// سیاست نمایش:
/// 1) NaN / Infinity → «خطا»
/// 2) عدد صحیح دقیق (در حد epsilon) و |x| < 1e15 → بدون اعشار
/// 3) |x| >= 1e12 یا 0 < |x| < 1e-6 → نماد علمی خوانا
/// 4) در غیر این صورت تا ۱۲ رقم اعشار با حذف صفرهای انتهایی
/// 5) حداکثر حدود ۱۵ رقم معنادار (سقف double)
class CalcNum {
  CalcNum._();

  /// ارقام فارسی/عربی → لاتین (برای فرمول دستی و پارس)
  static String toLatinDigits(String input) {
    const persian = '۰۱۲۳۴۵۶۷۸۹';
    const arabic = '٠١٢٣٤٥٦٧٨٩';
    final buf = StringBuffer();
    for (final unit in input.runes) {
      final c = String.fromCharCode(unit);
      final pi = persian.indexOf(c);
      if (pi >= 0) {
        buf.write(pi);
        continue;
      }
      final ai = arabic.indexOf(c);
      if (ai >= 0) {
        buf.write(ai);
        continue;
      }
      if (c == '٫') {
        buf.write('.');
        continue;
      }
      if (c == '٬' || c == '،' || c == ',') {
        continue; // جداکننده هزارگان لاتین/فارسی
      }
      buf.write(c);
    }
    return buf.toString();
  }

  static const double _intEps = 1e-10;
  static const double _sciHigh = 1e12;
  static const double _sciLow = 1e-6;

  /// جداکننده هزارگان (استاندارد نمایش اعداد در ایران)
  static String groupDigits(String raw) {
    if (raw.isEmpty) return raw;
    final neg = raw.startsWith('-');
    var body = neg ? raw.substring(1) : raw;
    // علمی را دست نزن
    if (body.contains('e') || body.contains('E')) return raw;
    String intPart;
    String? dec;
    if (body.contains('.')) {
      final p = body.split('.');
      intPart = p[0];
      dec = p.length > 1 ? p[1] : '';
    } else {
      intPart = body;
    }
    intPart = intPart.replaceAll(RegExp(r'[^0-9]'), '');
    if (intPart.isEmpty) intPart = '0';
    final buf = StringBuffer();
    for (var i = 0; i < intPart.length; i++) {
      if (i > 0 && (intPart.length - i) % 3 == 0) buf.write(',');
      buf.write(intPart[i]);
    }
    var out = buf.toString();
    if (dec != null) out = '$out.$dec';
    return neg ? '-$out' : out;
  }

  /// گروه‌بندی اعداد داخل یک عبارت برای نمایش (۱۰۰۰۰۰۰×۲ → ۱,۰۰۰,۰۰۰×۲)
  static String formatExpression(String expr) {
    if (expr.isEmpty) return expr;
    return expr.replaceAllMapped(RegExp(r'\d+\.?\d*'), (m) {
      return groupDigits(m[0]!);
    });
  }

  /// عدد برای موتور محاسبه (بدون ویرگول هزارگان)
  static String plainNumber(double value) {
    if (value.isNaN || value.isInfinite) return '0';
    if (value == 0) return '0';
    final nearest = value.roundToDouble();
    if (nearest != 0 &&
        (value - nearest).abs() < _intEps &&
        value.abs() < 1e15) {
      return nearest.toInt().toString();
    }
    var s = value.toStringAsFixed(12);
    if (s.contains('.')) {
      s = s.replaceAll(RegExp(r'0+$'), '');
      s = s.replaceAll(RegExp(r'\.$'), '');
    }
    return s;
  }

  static String format(double value) {
    if (value.isNaN || value.isInfinite) return 'خطا';

    if (value == 0) return '0';

    final abs = value.abs();

    final nearest = value.roundToDouble();
    if (nearest != 0 &&
        (value - nearest).abs() < _intEps &&
        abs < 1e15) {
      return groupDigits(nearest.toInt().toString());
    }

    if (abs >= _sciHigh || abs < _sciLow) {
      return _scientific(value);
    }

    var s = value.toStringAsFixed(12);
    if (s.contains('.')) {
      s = s.replaceAll(RegExp(r'0+$'), '');
      s = s.replaceAll(RegExp(r'\.$'), '');
    }
    return groupDigits(s);
  }

  static String _scientific(double value) {
    var s = value.toStringAsExponential(10);
    final parts = s.split('e');
    if (parts.length != 2) return s;
    var mant = parts[0];
    var exp = parts[1];
    if (mant.contains('.')) {
      mant = mant.replaceAll(RegExp(r'0+$'), '');
      mant = mant.replaceAll(RegExp(r'\.$'), '');
    }
    final sign = exp.startsWith('-') ? '-' : '+';
    final expNum = int.tryParse(exp.replaceAll('+', '').replaceAll('-', '')) ?? 0;
    return '${mant}e$sign$expNum';
  }

  /// پارس امن متن نمایشی (با یا بدون ویرگول) به double
  static double? parse(String text) {
    final t = CalcNum.toLatinDigits(text)
        .trim()
        .replaceAll(',', '')
        .replaceAll('٬', '')
        .replaceAll('،', '');
    if (t.isEmpty || t == 'خطا' || t.startsWith('خطا')) return null;
    return double.tryParse(t);
  }
}

class CalculatorLogic {
  /// موتور محاسبه — مرحله ۲ + ۳ (دقت و نمایش)
  ///
  /// قراردادها:
  /// - توان راست‌پیوند است (مثل کتابخانه): -2^2 → -4 ؛ (-2)^2 → 4
  /// - درصد: هر `n%` یعنی (n/100)؛ مثلاً 50% → 0.5 و 200×50% → 100
  /// - DEG: آرگومان sin/cos/tan به رادیان تبدیل می‌شود؛ خروجی asin/acos/atan به درجه
  /// - دقت داخلی: double (IEEE-754)؛ حدود ۱۵–۱۶ رقم معنادار — ادعای دقت دلخواه نمی‌شود
  /// - نمایش از دقت داخلی جدا است: گردکردن فقط در لایهٔ نمایش

  String _expression = '';
  String _result = '0';
  String _livePreview = '';
  String? _lastError;
  /// آخرین مقدار عددی با دقت کامل double (جدا از متن نمایشی)
  double? _lastValue;
  double _memory = 0;
  bool _isDegree = true;
  int _openParens = 0;
  bool _justEvaluated = false;
  final List<Map<String, String>> _history = [];
  static const _historyKey = 'calc_history_v1';

  String get expression => _expression;
  /// عبارت با جداکننده هزارگان برای UI
  String get expressionDisplay => CalcNum.formatExpression(_expression);
  String get result => _result;
  String get livePreview => _livePreview;
  String? get lastError => _lastError;
  String get memoryDisplay => _memory != 0 ? 'M' : '';
  String get angleMode => _isDegree ? 'DEG' : 'RAD';
  List<Map<String, String>> get history => List.unmodifiable(_history);

  void toggleAngleMode() {
    _isDegree = !_isDegree;
    _syncDisplay();
  }

  void memoryClear() => _memory = 0;

  void memoryRecall() {
    if (_memory == 0 && _memory != 0.0) return;
    // حتی اگر حافظه صفر باشد MR معمولاً صفر می‌گذارد — اینجا فقط غیرصفر
    if (_memory == 0) return;
    _appendToken(CalcNum.format(_memory));
  }

  void memoryAdd() {
    final v = _currentNumericResult();
    if (v != null) _memory += v;
  }

  void memorySubtract() {
    final v = _currentNumericResult();
    if (v != null) _memory -= v;
  }

  /// مقدار عددی فعلی — اولویت با _lastValue (دقت کامل)، نه متن نمایشی
  double? _currentNumericResult() {
    if (_lastValue != null && _lastValue!.isFinite) return _lastValue;
    if (_result.isNotEmpty &&
        _result != 'خطا' &&
        !_result.startsWith('خطا')) {
      final v = CalcNum.parse(_result);
      if (v != null && v.isFinite) return v;
    }
    return _evaluateRaw(_expression);
  }

  void toggleParen() {
    if (_openParens > 0 && !_needsOpenParen()) {
      _expression += ')';
      _openParens--;
    } else {
      _maybeImplicitMul();
      _expression += '(';
      _openParens++;
    }
    _syncDisplay();
  }

  bool _needsOpenParen() {
    if (_expression.isEmpty) return true;
    final last = _expression[_expression.length - 1];
    return _isOperator(last) || last == '(';
  }

  void input(String value) {
    _lastError = null;
    if (value == 'C') {
      clear();
      return;
    }
    if (value == '=') {
      calculate();
      return;
    }
    if (_justEvaluated) {
      final isDigit = RegExp(r'^[0-9]$').hasMatch(value) || value == '.';
      final isOp = _isOperator(value) || value == '%';
      if (isDigit) {
        _expression = '';
        _result = '0';
        _livePreview = '';
        _lastValue = null;
        _openParens = 0;
        _justEvaluated = false;
      } else if (isOp) {
        // ادامه روی نتیجه: 12 = سپس + 3
        _justEvaluated = false;
      } else {
        // توابع و غیره → شروع تازه
        _expression = '';
        _result = '0';
        _livePreview = '';
        _lastValue = null;
        _openParens = 0;
        _justEvaluated = false;
      }
    }
    if (value == '()') {
      toggleParen();
      return;
    }
    if (value == '+/-') {
      _toggleSign();
      return;
    }

    const functions = {
      'sin': 'sin(',
      'cos': 'cos(',
      'tan': 'tan(',
      'asin': 'asin(',
      'acos': 'acos(',
      'atan': 'atan(',
      'ln': 'ln(',
      'log': 'log(',
      '√': 'sqrt(',
      '∛': 'cbrt(',
      'abs': 'abs(',
      'exp': 'exp(',
    };

    if (functions.containsKey(value)) {
      // اگر عبارت با عدد یا ) تمام شده، تابع را روی همان مقدار اعمال کن
      // مثال: 27 سپس ∛ → cbrt(27)  نه  27×cbrt(
      if (_expression.isNotEmpty &&
          RegExp(r'[0-9)πe]$').hasMatch(_expression)) {
        final wrapped = _wrapLastOperand(functions[value]!);
        if (wrapped != null) {
          _expression = wrapped;
          _openParens = _countOpenParens(_expression);
          _syncDisplay();
          return;
        }
      }
      _maybeImplicitMul();
      _expression += functions[value]!;
      _openParens++;
      _syncDisplay();
      return;
    }

    if (value == 'x²') {
      _expression += '^2';
      _syncDisplay();
      return;
    }
    if (value == 'x³') {
      _expression += '^3';
      _syncDisplay();
      return;
    }
    if (value == '10ˣ') {
      _maybeImplicitMul();
      _expression += '10^(';
      _openParens++;
      _syncDisplay();
      return;
    }
    if (value == 'eˣ') {
      _maybeImplicitMul();
      _expression += 'exp(';
      _openParens++;
      _syncDisplay();
      return;
    }
    if (value == '1/x') {
      _maybeImplicitMul();
      _expression += '1/(';
      _openParens++;
      _syncDisplay();
      return;
    }
    if (value == 'n!') {
      _expression += '!';
      _syncDisplay();
      return;
    }
    if (value == 'π') {
      _maybeImplicitMul();
      _expression += 'π';
      _syncDisplay();
      return;
    }
    if (value == 'e') {
      _maybeImplicitMul();
      _expression += 'e';
      _syncDisplay();
      return;
    }
    if (value == '(') {
      _maybeImplicitMul();
      _expression += '(';
      _openParens++;
      _syncDisplay();
      return;
    }
    if (value == ')') {
      if (_openParens > 0) {
        _expression += ')';
        _openParens--;
        _syncDisplay();
      }
      return;
    }

    if (_isOperator(value)) {
      if (_expression.isEmpty) {
        if (value == '-') {
          _expression = '-';
          _syncDisplay();
        }
        return;
      }
      final last = _expression[_expression.length - 1];
      if (_isOperator(last)) {
        // اجازه منفی بعد از عملگر: 2×-3
        if (value == '-' && last != '-') {
          _expression += '-';
          _syncDisplay();
          return;
        }
        _expression = _expression.substring(0, _expression.length - 1) + value;
        _syncDisplay();
        return;
      }
      if (last == '(' && value != '-') return;
      _expression += value;
      _syncDisplay();
      return;
    }

    if (value == '.') {
      if (!_canAddDot()) return;
    }

    // رقم یا سایر کاراکترها
    if (RegExp(r'^[0-9]$').hasMatch(value)) {
      _maybeImplicitMulBeforeNumber();
    }
    _expression += value;
    _syncDisplay();
  }


  /// آخرین عدد یا پرانتز بسته را داخل تابع قرار می‌دهد: 27 + √ → sqrt(27)
  String? _wrapLastOperand(String funcWithParen) {
    final func = funcWithParen.endsWith('(')
        ? funcWithParen.substring(0, funcWithParen.length - 1)
        : funcWithParen;
    final s = _expression;
    if (s.endsWith(')')) {
      var depth = 0;
      for (var i = s.length - 1; i >= 0; i--) {
        if (s[i] == ')') depth++;
        if (s[i] == '(') {
          depth--;
          if (depth == 0) {
            final inner = s.substring(i);
            final before = s.substring(0, i);
            return '$before$func$inner)';
          }
        }
      }
    }
    final m = RegExp(r'([0-9]+\.?[0-9]*|π|e)$').firstMatch(s);
    if (m != null) {
      final before = s.substring(0, m.start);
      final token = m.group(1)!;
      return '$before$func($token)';
    }
    return null;
  }

  void _appendToken(String token) {
    _maybeImplicitMul();
    _expression += token;
    _syncDisplay();
  }

  void _maybeImplicitMul() {
    if (_expression.isEmpty) return;
    final last = _expression[_expression.length - 1];
    if (RegExp(r'[0-9)πe!]').hasMatch(last)) {
      _expression += '×';
    }
  }

  void _maybeImplicitMulBeforeNumber() {
    if (_expression.isEmpty) return;
    final last = _expression[_expression.length - 1];
    // 2π3 یا π2 یا e2 → ضرب ضمنی
    if (last == 'π' || last == 'e' || last == ')') {
      _expression += '×';
    }
  }

  bool _canAddDot() {
    final parts = _expression.split(RegExp(r'[+\-×÷*/^()%]'));
    final last = parts.isEmpty ? '' : parts.last;
    return !last.contains('.');
  }

  void _toggleSign() {
    if (_expression.isEmpty) {
      _expression = '-';
      _syncDisplay();
      return;
    }
    final match =
        RegExp(r'([+\-×÷*/^]?)(\d+\.?\d*)$').firstMatch(_expression);
    if (match != null) {
      final op = match.group(1) ?? '';
      final num = match.group(2)!;
      final start = match.start;
      if (op == '-' && start > 0) {
        final before = _expression[start - 1];
        if (_isOperator(before) || before == '(') {
          // منفی یک‌طرفه بعد از عملگر → حذف منفی
          _expression =
              '${_expression.substring(0, start)}$num';
        } else {
          _expression =
              '${_expression.substring(0, start)}+$num';
        }
      } else if (op == '+') {
        _expression = '${_expression.substring(0, start)}-$num';
      } else if (op.isEmpty && start == 0) {
        _expression = '-$_expression';
      } else {
        _expression = '${_expression.substring(0, start)}$op(-$num)';
      }
      _syncDisplay();
    }
  }

  void _syncDisplay() {
    if (_expression.isEmpty) {
      _result = '0';
      _livePreview = '';
      _lastError = null;
      return;
    }
    _tryLiveEval();
  }

  void _tryLiveEval() {
    if (!_looksComplete(_expression)) {
      _livePreview = '';
      return;
    }
    final value = _evaluateRaw(_expression);
    if (value == null) {
      _livePreview = '';
      return;
    }
    _livePreview = CalcNum.format(value);
  }

  /// آیا عبارت برای ارزیابی زنده به‌اندازه کافی کامل به نظر می‌رسد؟
  bool _looksComplete(String expr) {
    if (expr.isEmpty) return false;
    final t = expr.trim();
    final last = t[t.length - 1];
    if (_isOperator(last) || last == '(' || last == '^') return false;
    // پرانتز باز مانده
    if (_countOpenParens(t) > 0) return false;
    return true;
  }

  int _countOpenParens(String s) {
    var n = 0;
    for (final ch in s.split('')) {
      if (ch == '(') n++;
      if (ch == ')' && n > 0) n--;
    }
    return n;
  }

  // ─────────── ارزیابی ───────────

  double? _evaluateRaw(String formula) {
    if (formula.trim().isEmpty) return null;
    try {
      var expr = _prepareExpression(formula);
      if (expr == null) return null;

      final parser = Parser();
      final exp = parser.parse(expr);
      final cm = ContextModel();
      final value = exp.evaluate(EvaluationType.REAL, cm);
      if (value is! num) return null;
      final d = value.toDouble();
      if (d.isNaN || d.isInfinite) return null;
      return d;
    } catch (_) {
      return null;
    }
  }

  /// آماده‌سازی عبارت برای parser
  /// π و e به عدد واقعی تبدیل می‌شوند تا به bind کتابخانه وابسته نباشیم.
  String? _prepareExpression(String input) {
    var expr = CalcNum.toLatinDigits(input).trim();
    if (expr.isEmpty) return null;

    expr = expr
        .replaceAll('×', '*')
        .replaceAll('÷', '/')
        .replaceAll('٫', '.')
        .replaceAll('٪', '%');

    // π → عدد (قبل از هر پردازش دیگر)
    expr = expr.replaceAll('π', '(${math.pi})');

    // e تنها → عدد (نه exp و نه 1e-5)
    expr = _replaceStandaloneE(expr);

    expr = _insertImplicitMultiplication(expr);

    expr = expr.replaceAllMapped(
      RegExp(r'(\d+\.?\d*)%'),
      (m) => '(${m[1]}/100)',
    );

    expr = expr.replaceAll('√', 'sqrt');
    expr = expr.replaceAll('∛', 'cbrt');

    expr = _replaceFuncBalanced(expr, 'cbrt', (arg) => '(($arg)^(1/3))');

    // log پایه ۱۰ — در بعضی نسخه‌ها فقط ln هست
    expr = _replaceFuncBalanced(
      expr,
      'log',
      (arg) => '(ln($arg)/ln(10))',
    );
    // ln را دست نمی‌زنیم

    // math_expressions از arcsin/arccos/arctan استفاده می‌کند نه asin/acos/atan
    expr = _replaceFuncBalanced(expr, 'asin', (arg) => 'arcsin($arg)');
    expr = _replaceFuncBalanced(expr, 'acos', (arg) => 'arccos($arg)');
    expr = _replaceFuncBalanced(expr, 'atan', (arg) => 'arctan($arg)');

    expr = _replaceFactorials(expr);
    if (expr.contains('!')) return null;

    if (_isDegree) {
      expr = _applyDegreeMode(expr);
    }

    return expr;
  }

  /// جایگزینی e تنها با مقدار عددی e
  String _replaceStandaloneE(String expr) {
    final buf = StringBuffer();
    final eVal = '(${math.e})';
    for (var i = 0; i < expr.length; i++) {
      final ch = expr[i];
      if (ch == 'e' || ch == 'E') {
        final prev = i > 0 ? expr[i - 1] : '';
        final next = i + 1 < expr.length ? expr[i + 1] : '';
        final prevOk =
            prev.isEmpty || !RegExp(r'[a-zA-Z0-9_]').hasMatch(prev);
        final nextOk =
            next.isEmpty || !RegExp(r'[a-zA-Z0-9_(]').hasMatch(next);
        final sci = RegExp(r'[0-9.]').hasMatch(prev) &&
            (next == '+' ||
                next == '-' ||
                RegExp(r'[0-9]').hasMatch(next));
        if (prevOk && nextOk && !sci) {
          buf.write(eVal);
        } else {
          buf.write(ch);
        }
      } else {
        buf.write(ch);
      }
    }
    return buf.toString();
  }

  /// درج × ضمنی در جاهایی که کاربر ننوشته
  String _insertImplicitMultiplication(String expr) {
    // رقم یا ) یا pi یا e قبل از ( یا تابع یا ثابت
    var out = expr;
    // 2( → 2*(
    out = out.replaceAllMapped(RegExp(r'(\d)\s*\('), (m) => '${m[1]}*(');
    // )( → )*(
    out = out.replaceAllMapped(RegExp(r'\)\s*\('), (m) => ')*(');
    // 2sin( → 2*sin(
    out = out.replaceAllMapped(
      RegExp(
          r'(\d)\s*(sin|cos|tan|asin|acos|atan|ln|log|sqrt|cbrt|abs|exp)\s*\('),
      (m) => '${m[1]}*${m[2]}(',
    );
    // )sin( → )*sin(
    out = out.replaceAllMapped(
      RegExp(
          r'\)\s*(sin|cos|tan|asin|acos|atan|ln|log|sqrt|cbrt|abs|exp)\s*\('),
      (m) => ')*${m[1]}(',
    );
    // (pi)( → (pi)*(
    out = out.replaceAllMapped(RegExp(r'\)\s*\('), (m) => ')*(');
    return out;
  }

  /// جایگزینی func(...) با پرانتز متعادل
  String _replaceFuncBalanced(
    String expr,
    String func,
    String Function(String arg) transform,
  ) {
    final name = func;
    var i = 0;
    final buf = StringBuffer();
    while (i < expr.length) {
      if (i + name.length <= expr.length &&
          expr.substring(i, i + name.length) == name &&
          (i + name.length < expr.length && expr[i + name.length] == '(') &&
          (i == 0 || !RegExp(r'[a-zA-Z]').hasMatch(expr[i - 1]))) {
        final open = i + name.length; // index of '('
        final close = _findMatchingParen(expr, open);
        if (close < 0) {
          buf.write(expr[i]);
          i++;
          continue;
        }
        final arg = expr.substring(open + 1, close);
        // آرگومان تو در تو را هم پردازش کن
        final inner = _replaceFuncBalanced(arg, func, transform);
        buf.write(transform(inner));
        i = close + 1;
      } else {
        buf.write(expr[i]);
        i++;
      }
    }
    return buf.toString();
  }

  int _findMatchingParen(String s, int openIdx) {
    var depth = 0;
    for (var i = openIdx; i < s.length; i++) {
      if (s[i] == '(') depth++;
      if (s[i] == ')') {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }

  String _applyDegreeMode(String expr) {
    // اول معکوس‌ها (خروجی رادیان → درجه) — نام‌ها بعد از rename: arcsin/...
    for (final f in ['arcsin', 'arccos', 'arctan']) {
      expr = _replaceFuncBalanced(
        expr,
        f,
        (arg) => '(($f($arg))*180/${math.pi})',
      );
    }
    // بعد sin/cos/tan (آرگومان درجه → رادیان)
    // _replaceFuncBalanced با چک حرف قبلی، arcsin را با sin اشتباه نمی‌گیرد
    for (final f in ['sin', 'cos', 'tan']) {
      expr = _replaceFuncBalanced(
        expr,
        f,
        (arg) => '$f(($arg)*${math.pi}/180)',
      );
    }
    return expr;
  }

  String _replaceFactorials(String expr) {
    // ( … )!
    var out = expr;
    final parenFact = RegExp(r'\(([^()]+)\)!');
    while (parenFact.hasMatch(out)) {
      out = out.replaceFirstMapped(parenFact, (m) {
        final inner = m[1]!;
        final v = _evaluateRaw(inner);
        if (v == null || v < 0 || v != v.roundToDouble() || v > 170) {
          return 'NaN';
        }
        return _factorial(v.round()).toString();
      });
      if (out.contains('NaN')) return out;
    }
    // 12!
    out = out.replaceAllMapped(RegExp(r'(\d+)!'), (m) {
      final n = int.tryParse(m[1]!) ?? -1;
      if (n < 0 || n > 170) return 'NaN';
      return _factorial(n).toString();
    });
    return out;
  }

  double _factorial(int n) {
    if (n <= 1) return 1;
    var r = 1.0;
    for (var i = 2; i <= n; i++) {
      r *= i;
    }
    return r;
  }

  void calculate() {
    _lastError = null;
    if (_expression.trim().isEmpty) return;

    // بستن پرانتزهای باز برای راحتی کاربر
    var expr = _expression;
    final open = _countOpenParens(expr);
    if (open > 0) {
      expr = expr + (')' * open);
    }

    final value = _evaluateRaw(expr);
    if (value == null) {
      _lastError = _diagnoseError(expr);
      _result = _lastError ?? 'خطا';
      _livePreview = '';
      _lastValue = null;
      // عبارت ورودی حفظ می‌شود
      return;
    }

    final calculatedResult = CalcNum.format(value);
    // عبارت داخلی بدون جداکننده هزارگان تا بعد از = بشود ادامه داد (× ÷ + −)
    final plainExpr = CalcNum.plainNumber(value);
    _history.insert(0, {'exp': CalcNum.formatExpression(_expression), 'res': calculatedResult});
    if (_history.length > 100) _history.removeLast();
    _persistHistory();
    _lastValue = value; // دقت کامل برای ادامه محاسبه / حافظه
    _result = calculatedResult;
    _expression = plainExpr;
    _livePreview = '';
    _openParens = 0;
    _justEvaluated = true;
  }

  String _diagnoseError(String expr) {
    if (expr.contains('/0') || RegExp(r'/\s*0+(\.0+)?\b').hasMatch(expr)) {
      return 'خطا: تقسیم بر صفر';
    }
    if (expr.contains('NaN')) return 'خطا: دامنه نامعتبر';
    if (_countOpenParens(expr) != 0) return 'خطا: پرانتز نامتوازن';
    if (RegExp(r'log10\s*\(\s*0').hasMatch(expr) ||
        RegExp(r'log\s*\(\s*0').hasMatch(expr)) {
      return 'خطا: لگاریتم صفر';
    }
    return 'خطا';
  }

  void calculateFromKeyboard(String formula) {
    // ارقام فارسی/عربی → لاتین قبل از محاسبه
    final normalized = CalcNum.toLatinDigits(formula).trim();
    if (normalized.isEmpty) return;
    _expression = normalized;
    _openParens = _countOpenParens(_expression);
    calculate();
  }


  void backspace() {
    if (_expression.isEmpty) return;
    final last = _expression[_expression.length - 1];
    if (last == '(') _openParens = (_openParens - 1).clamp(0, 99);
    if (last == ')') _openParens++;
    _expression = _expression.substring(0, _expression.length - 1);
    _lastError = null;
    _syncDisplay();
  }

  bool _isOperator(String s) =>
      ['+', '-', '×', '÷', '*', '/', '^'].contains(s);

  void clear() {
    _expression = '';
    _result = '0';
    _livePreview = '';
    _lastError = null;
    _lastValue = null;
    _openParens = 0;
    _justEvaluated = false;
  }

  void clearHistory() {
    _history.clear();
    _persistHistory();
  }

  Future<void> loadHistory() async {
    try {
      final store = await LocalStore.instance;
      final raw = store.getString(_historyKey);
      if (raw == null || raw.isEmpty) return;
      final list = jsonDecode(raw);
      if (list is! List) return;
      _history
        ..clear()
        ..addAll(list.whereType<Map>().map((e) => {
              'exp': '${e['exp'] ?? ''}',
              'res': '${e['res'] ?? ''}',
            }));
    } catch (_) {}
  }

  Future<void> _persistHistory() async {
    try {
      final store = await LocalStore.instance;
      await store.setString(_historyKey, jsonEncode(_history));
    } catch (_) {}
  }
}

// ---------- features/calculator/presentation/widgets/calc_button.dart ----------
class CalcButton extends StatefulWidget {
  final String label;
  final VoidCallback onTap;
  final bool isOperator;
  final bool isEqual;
  final bool isScientific;
  final bool isMemory;

  const CalcButton({
    super.key,
    required this.label,
    required this.onTap,
    this.isOperator = false,
    this.isEqual = false,
    this.isScientific = false,
    this.isMemory = false,
  });

  @override
  State<CalcButton> createState() => _CalcButtonState();
}

class _CalcButtonState extends State<CalcButton>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 90),
      reverseDuration: const Duration(milliseconds: 140),
    );
    _scale = Tween<double>(begin: 1.0, end: 0.88).animate(
      CurvedAnimation(
        parent: _controller,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeOutBack,
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _press() {
    _controller.forward();
    // ویبره مستقیم + از Provider
    try {
      Feedback.forTap(context);
    } catch (_) {}
    try {
      if (widget.isEqual) {
        HapticFeedback.heavyImpact();
      } else {
        HapticFeedback.mediumImpact();
      }
      HapticFeedback.vibrate();
    } catch (_) {}
    try {
      SystemSound.play(SystemSoundType.click);
    } catch (_) {}
    try {
      final fb = Provider.of<FeedbackProvider>(context, listen: false);
      fb.playTap(strong: widget.isEqual);
    } catch (_) {}
  }

  void _release() {
    _controller.reverse();
    widget.onTap();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;

    Color bgColor;
    Color textColor;

    if (widget.isEqual) {
      bgColor = scheme.primary;
      textColor = scheme.onPrimary;
    } else if (widget.isOperator) {
      bgColor = scheme.secondary;
      textColor = scheme.onSecondary;
    } else if (widget.isMemory) {
      bgColor = isDark ? const Color(0xFF3A3A3A) : const Color(0xFFD0D0D0);
      textColor = isDark ? Colors.amber : Colors.brown;
    } else if (widget.isScientific) {
      bgColor = isDark ? const Color(0xFF2C2C2C) : const Color(0xFFE8E8E8);
      textColor = isDark ? Colors.white70 : Colors.black87;
    } else {
      bgColor = isDark ? const Color(0xFF1E1E1E) : Colors.white;
      textColor = isDark ? Colors.white : Colors.black87;
    }

    double uiScale = 1.0;
    try {
      uiScale = context.watch<CalcUiProvider>().scale;
    } catch (_) {}
    final base = widget.isScientific || widget.isMemory
        ? 18.0
        : (widget.isOperator || widget.isEqual ? 34.0 : 32.0);

    return ScaleTransition(
      scale: _scale,
      child: Material(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
        elevation: widget.isEqual ? 2 : 0,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTapDown: (_) => _press(),
          onTapUp: (_) => _release(),
          onTapCancel: () => _controller.reverse(),
          child: Container(
            margin: const EdgeInsets.all(0.5),
            alignment: Alignment.center,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 1),
                child: Text(
                  widget.label,
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: base * uiScale,
                    fontWeight: FontWeight.w800,
                    color: textColor,
                    height: 1.0,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------- features/converter/logic/unit_data.dart ----------
class UnitItem {
  final String id;
  final String name;
  final double toBase; // ضریب تبدیل به واحد پایه
  final double Function(double)? customToBase;
  final double Function(double)? customFromBase;

  const UnitItem(this.id, this.name, this.toBase, {this.customToBase, this.customFromBase});
}

class UnitCategory {
  final String id;
  final String name;
  final String emoji;
  final List<UnitItem> units;

  const UnitCategory(this.id, this.name, this.emoji, this.units);
}

class UnitData {
  static final categories = <UnitCategory>[
    UnitCategory('length', 'طول', '📏', [
      UnitItem('m', 'متر', 1),
      UnitItem('km', 'کیلومتر', 1000),
      UnitItem('cm', 'سانتی‌متر', 0.01),
      UnitItem('mm', 'میلی‌متر', 0.001),
      UnitItem('mi', 'مایل', 1609.344),
      UnitItem('yd', 'یارد', 0.9144),
      UnitItem('ft', 'فوت', 0.3048),
      UnitItem('in', 'اینچ', 0.0254),
    ]),
    UnitCategory('area', 'سطح', '⬜', [
      UnitItem('m2', 'متر مربع', 1),
      UnitItem('km2', 'کیلومتر مربع', 1e6),
      UnitItem('ha', 'هکتار', 10000),
      UnitItem('acre', 'جریب (Acre)', 4046.856),
      UnitItem('ft2', 'فوت مربع', 0.092903),
      UnitItem('cm2', 'سانتی‌متر مربع', 0.0001),
    ]),
    UnitCategory('volume', 'حجم', '🧪', [
      UnitItem('l', 'لیتر', 1),
      UnitItem('ml', 'میلی‌لیتر', 0.001),
      UnitItem('m3', 'متر مکعب', 1000),
      UnitItem('gal', 'گالن (US)', 3.78541),
      UnitItem('qt', 'کوارت', 0.946353),
      UnitItem('cup', 'فنجان', 0.236588),
    ]),
    UnitCategory('mass', 'جرم', '⚖️', [
      UnitItem('kg', 'کیلوگرم', 1),
      UnitItem('g', 'گرم', 0.001),
      UnitItem('mg', 'میلی‌گرم', 1e-6),
      UnitItem('t', 'تن', 1000),
      UnitItem('lb', 'پوند', 0.453592),
      UnitItem('oz', 'اونس', 0.0283495),
    ]),
    UnitCategory('temp', 'دما', '🌡️', [
      UnitItem('c', 'سلسیوس', 1,
          customToBase: (v) => v,
          customFromBase: (v) => v),
      UnitItem('f', 'فارنهایت', 1,
          customToBase: (v) => (v - 32) * 5 / 9,
          customFromBase: (v) => v * 9 / 5 + 32),
      UnitItem('k', 'کلوین', 1,
          customToBase: (v) => v - 273.15,
          customFromBase: (v) => v + 273.15),
    ]),
    UnitCategory('speed', 'سرعت', '🚀', [
      UnitItem('mps', 'متر بر ثانیه', 1),
      UnitItem('kmh', 'کیلومتر بر ساعت', 1 / 3.6),
      UnitItem('mph', 'مایل بر ساعت', 0.44704),
      UnitItem('knot', 'گره', 0.514444),
    ]),
    UnitCategory('time', 'زمان', '⏱️', [
      UnitItem('s', 'ثانیه', 1),
      UnitItem('min', 'دقیقه', 60),
      UnitItem('h', 'ساعت', 3600),
      UnitItem('day', 'روز', 86400),
      UnitItem('week', 'هفته', 604800),
      UnitItem('ms', 'میلی‌ثانیه', 0.001),
    ]),
    UnitCategory('data', 'داده', '💾', [
      UnitItem('b', 'بایت', 1),
      UnitItem('kb', 'کیلوبایت', 1024),
      UnitItem('mb', 'مگابایت', 1048576),
      UnitItem('gb', 'گیگابایت', 1073741824),
      UnitItem('tb', 'ترابایت', 1099511627776),
      UnitItem('bit', 'بیت', 0.125),
    ]),
    UnitCategory('pressure', 'فشار', '💨', [
      UnitItem('pa', 'پاسکال', 1),
      UnitItem('kpa', 'کیلوپاسکال', 1000),
      UnitItem('bar', 'بار', 100000),
      UnitItem('atm', 'اتمسفر', 101325),
      UnitItem('psi', 'PSI', 6894.76),
      UnitItem('mmhg', 'میلی‌متر جیوه', 133.322),
    ]),
    UnitCategory('energy', 'انرژی', '⚡', [
      UnitItem('j', 'ژول', 1),
      UnitItem('kj', 'کیلوژول', 1000),
      UnitItem('cal', 'کالری', 4.184),
      UnitItem('kcal', 'کیلوکالری', 4184),
      UnitItem('wh', 'وات‌ساعت', 3600),
      UnitItem('kwh', 'کیلووات‌ساعت', 3600000),
    ]),
    UnitCategory('angle', 'زاویه', '📐', [
      UnitItem('deg', 'درجه', 1),
      UnitItem('rad', 'رادیان', 57.2957795),
      UnitItem('grad', 'گراد', 0.9),
    ]),
  ];

  static double convert({
    required UnitCategory category,
    required UnitItem from,
    required UnitItem to,
    required double value,
  }) {
    if (from.id == to.id) return value;

    // دما واحد پایه = سلسیوس
    if (category.id == 'temp') {
      final celsius = from.customToBase != null
          ? from.customToBase!(value)
          : value;
      return to.customFromBase != null
          ? to.customFromBase!(celsius)
          : celsius;
    }

    final base = value * from.toBase;
    return base / to.toBase;
  }
}

// ---------- features/converter/presentation/converter_screen.dart ----------
class ConverterScreen extends StatefulWidget {
  const ConverterScreen({super.key});

  @override
  State<ConverterScreen> createState() => _ConverterScreenState();
}

class _ConverterScreenState extends State<ConverterScreen> {
  late UnitCategory _category;
  late UnitItem _from;
  late UnitItem _to;
  final _controller = TextEditingController(text: '1');
  double _result = 0;

  @override
  void initState() {
    super.initState();
    _category = UnitData.categories.first;
    _from = _category.units.first;
    _to = _category.units.length > 1
        ? _category.units[1]
        : _category.units.first;
    _recalc();
    _controller.addListener(_recalc);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _recalc() {
    final v = NumFmt.parse(_controller.text);
    setState(() {
      _result = UnitData.convert(
        category: _category,
        from: _from,
        to: _to,
        value: v,
      );
    });
  }

  void _swap() {
    setState(() {
      final t = _from;
      _from = _to;
      _to = t;
    });
    _recalc();
  }

  void _selectCategory(UnitCategory c) {
    setState(() {
      _category = c;
      _from = c.units.first;
      _to = c.units.length > 1 ? c.units[1] : c.units.first;
    });
    _recalc();
  }

  String _fmt(double v) {
    if (v.isNaN || v.isInfinite) return '—';
    if (v == 0) return '0';
    if (v.abs() >= 1e10 || (v.abs() < 1e-6 && v != 0)) {
      return v.toStringAsExponential(6);
    }
    var s = v.toStringAsFixed(8);
    s = s.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
    return s;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('مبدل واحد')),
      body: Column(
        children: [
          // دسته‌ها
          SizedBox(
            height: 52,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              itemCount: UnitData.categories.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, i) {
                final c = UnitData.categories[i];
                final selected = c.id == _category.id;
                return ChoiceChip(
                  label: Text(
                    '${c.emoji} ${c.name}',
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 13,
                      color: selected ? scheme.onPrimary : null,
                    ),
                  ),
                  selected: selected,
                  selectedColor: scheme.primary,
                  onSelected: (_) => _selectCategory(c),
                );
              },
            ),
          ),
          const Divider(height: 1),

          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                // از
                _unitCard(
                  title: 'از',
                  unit: _from,
                  units: _category.units,
                  onUnitChanged: (u) {
                    setState(() => _from = u);
                    _recalc();
                  },
                  child: TextField(
                    controller: _controller,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true, signed: true),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(r'[0-9.,\-۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩٫٬،]')),
                    ],
                    style: const TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                    ),
                    decoration: const InputDecoration(
                      border: InputBorder.none,
                      hintText: '0',
                    ),
                  ),
                ),

                // جابه‌جایی
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Center(
                    child: IconButton.filledTonal(
                      onPressed: _swap,
                      icon: const Icon(Icons.swap_vert, size: 28),
                      tooltip: 'جابه‌جایی',
                    ),
                  ),
                ),

                // به
                _unitCard(
                  title: 'به',
                  unit: _to,
                  units: _category.units,
                  onUnitChanged: (u) {
                    setState(() => _to = u);
                    _recalc();
                  },
                  child: Text(
                    _fmt(_result),
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                      color: scheme.primary,
                    ),
                  ),
                ),

                const SizedBox(height: 24),
                // جدول سریع همه واحدها
                Text(
                  'همهٔ واحدهای ${_category.name}',
                  style: const TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 8),
                ..._category.units.map((u) {
                  final v = NumFmt.parse(_controller.text);
                  final converted = UnitData.convert(
                    category: _category,
                    from: _from,
                    to: u,
                    value: v,
                  );
                  return Card(
                    margin: const EdgeInsets.only(bottom: 6),
                    child: ListTile(
                      dense: true,
                      title: Text(u.name,
                          style: const TextStyle(fontFamily: 'Vazirmatn')),
                      trailing: Text(
                        _fmt(converted),
                        style: const TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      onTap: () {
                        setState(() => _to = u);
                        _recalc();
                      },
                    ),
                  );
                }),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _unitCard({
    required String title,
    required UnitItem unit,
    required List<UnitItem> units,
    required ValueChanged<UnitItem> onUnitChanged,
    required Widget child,
  }) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(title,
                    style: const TextStyle(
                        fontFamily: 'Vazirmatn',
                        fontSize: 13,
                        color: Colors.grey)),
                const Spacer(),
                DropdownButton<UnitItem>(
                  value: unit,
                  underline: const SizedBox.shrink(),
                  items: units
                      .map((u) => DropdownMenuItem(
                            value: u,
                            child: Text(u.name,
                                style:
                                    const TextStyle(fontFamily: 'Vazirmatn')),
                          ))
                      .toList(),
                  onChanged: (u) {
                    if (u != null) onUnitChanged(u);
                  },
                ),
              ],
            ),
            const SizedBox(height: 4),
            child,
          ],
        ),
      ),
    );
  }
}

// ---------- features/compound/logic/compound_math.dart ----------
/// جمع و تفریق اعداد مرکب (مخصوص دانش‌آموزان)
/// مثال: ۲ ساعت و ۴۵ دقیقه + ۱ ساعت و ۳۰ دقیقه

class CompoundUnitDef {
  final String name;
  final int base; // نسبت به واحد کوچک‌تر بعدی (مثلاً دقیقه=60 ثانیه)
  const CompoundUnitDef(this.name, this.base);
}

class CompoundSystem {
  final String id;
  final String title;
  final String emoji;
  final List<CompoundUnitDef> units; // از بزرگ به کوچک

  const CompoundSystem({
    required this.id,
    required this.title,
    required this.emoji,
    required this.units,
  });

  /// تبدیل لیست مقادیر (هم‌اندازه units) به کوچک‌ترین واحد
  int toSmallest(List<int> values) {
    assert(values.length == units.length);
    var total = 0;
    for (var i = 0; i < values.length; i++) {
      total = total * units[i].base + values[i];
      // برای آخرین واحد base معمولاً ۱ است
    }
    // اصلاح: units[i].base یعنی «چند واحد کوچک‌تر در این واحد»
    // محاسبه صحیح از بزرگ به کوچک:
    return _toSmallestCorrect(values);
  }

  int _toSmallestCorrect(List<int> values) {
    // units: [ساعت base=60, دقیقه base=60, ثانیه base=1]
    // total_seconds = h*3600 + m*60 + s
    var total = 0;
    // اول ضریب‌ها را از کوچک به بزرگ بساز
    final factors = List<int>.filled(units.length, 1);
    for (var i = units.length - 2; i >= 0; i--) {
      factors[i] = factors[i + 1] * units[i].base;
    }
    // units[i].base = تعداد واحد i+1 در یک واحد i
    for (var i = 0; i < units.length; i++) {
      total += values[i] * factors[i];
    }
    return total;
  }

  List<int> fromSmallest(int total) {
    final result = List<int>.filled(units.length, 0);
    final factors = List<int>.filled(units.length, 1);
    for (var i = units.length - 2; i >= 0; i--) {
      factors[i] = factors[i + 1] * units[i].base;
    }
    var remaining = total;
    if (remaining < 0) remaining = -remaining;
    for (var i = 0; i < units.length; i++) {
      result[i] = remaining ~/ factors[i];
      remaining %= factors[i];
    }
    return result;
  }

  bool isNegative(int total) => total < 0;

  /// جمع
  CompoundResult add(List<int> a, List<int> b) {
    final sum = toSmallest(a) + toSmallest(b);
    return CompoundResult(
      values: fromSmallest(sum),
      negative: sum < 0,
      totalSmallest: sum,
    );
  }

  /// تفریق a - b
  CompoundResult subtract(List<int> a, List<int> b) {
    final diff = toSmallest(a) - toSmallest(b);
    return CompoundResult(
      values: fromSmallest(diff),
      negative: diff < 0,
      totalSmallest: diff,
    );
  }

  String format(List<int> values, {bool negative = false}) {
    final parts = <String>[];
    for (var i = 0; i < units.length; i++) {
      if (values[i] != 0 || i == units.length - 1) {
        parts.add('${values[i]} ${units[i].name}');
      }
    }
    final s = parts.join(' و ');
    return negative ? '− $s' : s;
  }
}

class CompoundResult {
  final List<int> values;
  final bool negative;
  final int totalSmallest;
  const CompoundResult({
    required this.values,
    required this.negative,
    required this.totalSmallest,
  });
}

class CompoundSystems {
  static final all = <CompoundSystem>[
    CompoundSystem(
      id: 'time',
      title: 'زمان',
      emoji: '⏱️',
      units: const [
        CompoundUnitDef('ساعت', 60),
        CompoundUnitDef('دقیقه', 60),
        CompoundUnitDef('ثانیه', 1),
      ],
    ),
    CompoundSystem(
      id: 'length',
      title: 'طول',
      emoji: '📏',
      units: const [
        CompoundUnitDef('متر', 100),
        CompoundUnitDef('سانتی‌متر', 10),
        CompoundUnitDef('میلی‌متر', 1),
      ],
    ),
    CompoundSystem(
      id: 'length_km',
      title: 'طول (کیلومتر)',
      emoji: '🛣️',
      units: const [
        CompoundUnitDef('کیلومتر', 1000),
        CompoundUnitDef('متر', 100),
        CompoundUnitDef('سانتی‌متر', 1),
      ],
    ),
    CompoundSystem(
      id: 'weight',
      title: 'وزن',
      emoji: '⚖️',
      units: const [
        CompoundUnitDef('کیلوگرم', 1000),
        CompoundUnitDef('گرم', 1000),
        CompoundUnitDef('میلی‌گرم', 1),
      ],
    ),
    CompoundSystem(
      id: 'angle',
      title: 'زاویه',
      emoji: '📐',
      units: const [
        CompoundUnitDef('درجه', 60),
        CompoundUnitDef('دقیقه', 60),
        CompoundUnitDef('ثانیه', 1),
      ],
    ),
    CompoundSystem(
      id: 'day_time',
      title: 'روز و ساعت',
      emoji: '📅',
      units: const [
        CompoundUnitDef('روز', 24),
        CompoundUnitDef('ساعت', 60),
        CompoundUnitDef('دقیقه', 1),
      ],
    ),
  ];
}


// ---------- اختلاف دو تاریخ (سال / ماه / روز) ----------
class DateDiffResult {
  final DateTime from;
  final DateTime to;
  final int years;
  final int months;
  final int days;
  final int totalDays;
  /// true اگر تاریخ دوم بعد از اول باشد (آینده نسبت به اول)
  final bool forward;

  const DateDiffResult({
    required this.from,
    required this.to,
    required this.years,
    required this.months,
    required this.days,
    required this.totalDays,
    required this.forward,
  });

  bool get isSameDay => totalDays == 0;

  String get durationLabel {
    if (isSameDay) return 'همان روز';
    final parts = <String>[];
    if (years > 0) parts.add('$years سال');
    if (months > 0) parts.add('$months ماه');
    if (days > 0 || parts.isEmpty) parts.add('$days روز');
    return parts.join(' و ');
  }
}

class DateDiffLogic {
  DateDiffLogic._();

  static DateTime dateOnly(DateTime d) =>
      DateTime(d.year, d.month, d.day, 12);

  /// اختلاف تقویمی سال/ماه/روز + مجموع روزها
  static DateDiffResult between(DateTime a, DateTime b) {
    var from = dateOnly(a);
    var to = dateOnly(b);
    var forward = !to.isBefore(from);
    if (!forward) {
      final t = from;
      from = to;
      to = t;
    }

    var years = to.year - from.year;
    var months = to.month - from.month;
    var days = to.day - from.day;

    if (days < 0) {
      months -= 1;
      final prevMonth = DateTime(to.year, to.month, 0); // آخرین روز ماه قبل
      days += prevMonth.day;
    }
    if (months < 0) {
      years -= 1;
      months += 12;
    }

    final totalDays = to.difference(from).inDays;
    return DateDiffResult(
      from: dateOnly(a),
      to: dateOnly(b),
      years: years,
      months: months,
      days: days,
      totalDays: totalDays,
      forward: forward,
    );
  }

  static String formatJalali(DateTime d) {
    final j = Jalali.fromDateTime(d);
    return '${j.day} ${j.monthName} ${j.year}';
  }

  static String formatGregorian(DateTime d) {
    const months = [
      'ژانویه',
      'فوریه',
      'مارس',
      'آوریل',
      'مه',
      'ژوئن',
      'ژوئیه',
      'اوت',
      'سپتامبر',
      'اکتبر',
      'نوامبر',
      'دسامبر',
    ];
    return '${d.day} ${months[d.month - 1]} ${d.year}';
  }

  static String formatHijri(DateTime d) {
    final h = HijriDate.fromGregorian(d);
    return '${h.day} ${h.monthName} ${h.year}';
  }

  static String multiCalendarLine(DateTime d) {
    return 'شمسی: ${formatJalali(d)}\n'
        'میلادی: ${formatGregorian(d)}\n'
        'قمری: ${formatHijri(d)}';
  }
}

// ---------- features/compound/presentation/compound_screen.dart ----------
class CompoundScreen extends StatefulWidget {
  const CompoundScreen({super.key});

  @override
  State<CompoundScreen> createState() => _CompoundScreenState();
}

class _CompoundScreenState extends State<CompoundScreen> {
  /// 0 = جمع/تفریق مرکب ، 1 = اختلاف تاریخ
  int _mode = 0;

  late CompoundSystem _system;
  bool _isAdd = true;

  late List<TextEditingController> _a;
  late List<TextEditingController> _b;
  CompoundResult? _result;
  String? _error;

  // ---- اختلاف تاریخ ----
  /// jalali | gregorian | hijri
  String _calType = 'jalali';
  final _fromY = TextEditingController();
  final _fromM = TextEditingController();
  final _fromD = TextEditingController();
  final _toY = TextEditingController();
  final _toM = TextEditingController();
  final _toD = TextEditingController();
  DateDiffResult? _dateDiff;
  String? _dateError;

  static const _gMonths = [
    'ژانویه',
    'فوریه',
    'مارس',
    'آوریل',
    'مه',
    'ژوئن',
    'ژوئیه',
    'اوت',
    'سپتامبر',
    'اکتبر',
    'نوامبر',
    'دسامبر',
  ];

  @override
  void initState() {
    super.initState();
    _system = CompoundSystems.all.first;
    _initControllers();
    _seedDateDefaults();
  }

  void _seedDateDefaults() {
    final now = DateTime.now();
    final j = Jalali.fromDateTime(now);
    _fromY.text = '1385';
    _fromM.text = '1';
    _fromD.text = '24';
    _toY.text = '${j.year}';
    _toM.text = '${j.month}';
    _toD.text = '${j.day}';
  }

  void _initControllers() {
    _a = List.generate(
        _system.units.length, (_) => TextEditingController(text: '0'));
    _b = List.generate(
        _system.units.length, (_) => TextEditingController(text: '0'));
    _result = null;
    _error = null;
  }

  @override
  void dispose() {
    for (final c in [..._a, ..._b]) {
      c.dispose();
    }
    for (final c in [_fromY, _fromM, _fromD, _toY, _toM, _toD]) {
      c.dispose();
    }
    super.dispose();
  }

  void _changeSystem(CompoundSystem s) {
    for (final c in [..._a, ..._b]) {
      c.dispose();
    }
    setState(() {
      _system = s;
      _initControllers();
    });
  }

  List<int> _read(List<TextEditingController> ctrls) {
    return ctrls.map((c) {
      final v = NumFmt.parse(c.text).round();
      return v < 0 ? 0 : v;
    }).toList();
  }

  void _calculate() {
    try {
      final a = _read(_a);
      final b = _read(_b);
      final res = _isAdd ? _system.add(a, b) : _system.subtract(a, b);
      setState(() {
        _result = res;
        _error = null;
      });
    } catch (e) {
      setState(() {
        _result = null;
        _error = 'خطا در محاسبه';
      });
    }
  }

  void _clear() {
    if (_mode == 0) {
      for (final c in [..._a, ..._b]) {
        c.text = '0';
      }
      setState(() {
        _result = null;
        _error = null;
      });
    } else {
      _seedDateDefaults();
      setState(() {
        _dateDiff = null;
        _dateError = null;
      });
    }
  }

  DateTime? _parseDate(String y, String m, String d) {
    final yi = NumFmt.parse(y).round();
    final mi = NumFmt.parse(m).round();
    final di = NumFmt.parse(d).round();
    if (yi <= 0 || mi < 1 || mi > 12 || di < 1 || di > 31) return null;
    try {
      if (_calType == 'jalali') {
        final j = Jalali(yi, mi, di);
        if (di > j.monthLength) return null;
        return j.toDateTime();
      }
      if (_calType == 'hijri') {
        if (di > 30) return null;
        return HijriDate(yi, mi, di).toDateTime();
      }
      // gregorian
      return DateTime(yi, mi, di, 12);
    } catch (_) {
      return null;
    }
  }

  void _calcDateDiff() {
    final from = _parseDate(_fromY.text, _fromM.text, _fromD.text);
    final to = _parseDate(_toY.text, _toM.text, _toD.text);
    if (from == null || to == null) {
      setState(() {
        _dateDiff = null;
        _dateError = 'تاریخ‌ها را درست وارد کنید (سال / ماه / روز).';
      });
      return;
    }
    setState(() {
      _dateError = null;
      _dateDiff = DateDiffLogic.between(from, to);
    });
  }

  void _setCalType(String t) {
    if (t == _calType) return;
    // تبدیل تقریبی مقادیر فعلی به تقویم جدید تا فیلدها خالی نشوند
    final from = _parseDate(_fromY.text, _fromM.text, _fromD.text);
    final to = _parseDate(_toY.text, _toM.text, _toD.text);
    setState(() {
      _calType = t;
      if (from != null) _fillDateCtrls(from, _fromY, _fromM, _fromD);
      if (to != null) _fillDateCtrls(to, _toY, _toM, _toD);
      _dateDiff = null;
      _dateError = null;
    });
  }

  void _fillDateCtrls(
    DateTime dt,
    TextEditingController y,
    TextEditingController m,
    TextEditingController d,
  ) {
    if (_calType == 'jalali') {
      final j = Jalali.fromDateTime(dt);
      y.text = '${j.year}';
      m.text = '${j.month}';
      d.text = '${j.day}';
    } else if (_calType == 'hijri') {
      final h = HijriDate.fromGregorian(dt);
      y.text = '${h.year}';
      m.text = '${h.month}';
      d.text = '${h.day}';
    } else {
      y.text = '${dt.year}';
      m.text = '${dt.month}';
      d.text = '${dt.day}';
    }
  }

  List<String> get _monthNames {
    if (_calType == 'jalali') return Jalali.monthNames;
    if (_calType == 'hijri') return HijriDate.monthNames;
    return _gMonths;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(_mode == 0 ? 'جمع و تفریق مرکب' : 'اختلاف تاریخ'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _clear,
            tooltip: 'پاک کردن',
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(
                value: 0,
                label: Text('اعداد مرکب',
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13)),
                icon: Icon(Icons.functions, size: 18),
              ),
              ButtonSegment(
                value: 1,
                label: Text('اختلاف تاریخ',
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13)),
                icon: Icon(Icons.date_range, size: 18),
              ),
            ],
            selected: {_mode},
            onSelectionChanged: (s) {
              setState(() => _mode = s.first);
            },
          ),
          const SizedBox(height: 14),
          if (_mode == 0) ..._buildCompoundBody(scheme) else ..._buildDateDiffBody(scheme),
        ],
      ),
    );
  }

  List<Widget> _buildCompoundBody(ColorScheme scheme) {
    return [
      Card(
        color: scheme.primaryContainer.withValues(alpha: 0.35),
        child: const Padding(
          padding: EdgeInsets.all(12),
          child: Text(
            'اعداد مرکب از چند واحد ساخته می‌شوند؛ مثل ۲ ساعت و ۳۰ دقیقه. اینجا مثل درس ریاضی مدرسه جمع و تفریق می‌کنی و نتیجه با واحدهای درست نشان داده می‌شود.',
            style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13, height: 1.5),
          ),
        ),
      ),
      const SizedBox(height: 12),
      SizedBox(
        height: 48,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: CompoundSystems.all.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (context, i) {
            final s = CompoundSystems.all[i];
            final selected = s.id == _system.id;
            return ChoiceChip(
              label: Text('${s.emoji} ${s.title}',
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 13,
                    color: selected ? scheme.onPrimary : null,
                  )),
              selected: selected,
              selectedColor: scheme.primary,
              onSelected: (_) => _changeSystem(s),
            );
          },
        ),
      ),
      const SizedBox(height: 16),
      _numberCard('عدد اول', _a, scheme),
      const SizedBox(height: 12),
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          ChoiceChip(
            label: const Text('＋  جمع',
                style: TextStyle(fontFamily: 'Vazirmatn')),
            selected: _isAdd,
            selectedColor: scheme.primary,
            labelStyle: TextStyle(
              color: _isAdd ? scheme.onPrimary : null,
              fontFamily: 'Vazirmatn',
            ),
            onSelected: (_) => setState(() => _isAdd = true),
          ),
          const SizedBox(width: 12),
          ChoiceChip(
            label: const Text('−  تفریق',
                style: TextStyle(fontFamily: 'Vazirmatn')),
            selected: !_isAdd,
            selectedColor: scheme.primary,
            labelStyle: TextStyle(
              color: !_isAdd ? scheme.onPrimary : null,
              fontFamily: 'Vazirmatn',
            ),
            onSelected: (_) => setState(() => _isAdd = false),
          ),
        ],
      ),
      const SizedBox(height: 12),
      _numberCard('عدد دوم', _b, scheme),
      const SizedBox(height: 16),
      FilledButton.icon(
        onPressed: _calculate,
        icon: const Icon(Icons.calculate_outlined),
        label: const Text('محاسبه',
            style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 16)),
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(48),
        ),
      ),
      if (_error != null) ...[
        const SizedBox(height: 12),
        Text(_error!,
            textAlign: TextAlign.center,
            style: TextStyle(
                fontFamily: 'Vazirmatn', color: scheme.error)),
      ],
      if (_result != null) ...[
        const SizedBox(height: 16),
        Card(
          color: scheme.secondaryContainer.withValues(alpha: 0.45),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Text(
                  _isAdd ? 'نتیجه جمع' : 'نتیجه تفریق',
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 13,
                    color: scheme.onSurface.withValues(alpha: 0.65),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _system.format(_result!.values, negative: _result!.negative),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: scheme.primary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
      const SizedBox(height: 12),
      Text(
        _exampleHint(),
        style: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: 12,
          color: scheme.onSurface.withValues(alpha: 0.5),
        ),
      ),
    ];
  }

  List<Widget> _buildDateDiffBody(ColorScheme scheme) {
    return [
      Card(
        color: scheme.primaryContainer.withValues(alpha: 0.35),
        child: const Padding(
          padding: EdgeInsets.all(12),
          child: Text(
            'دو تاریخ را وارد کنید تا اختلاف به‌صورت سال، ماه و روز محاسبه شود. ورودی می‌تواند شمسی، میلادی یا قمری باشد؛ گزارش هر سه تقویم را نشان می‌دهد.',
            style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13, height: 1.5),
          ),
        ),
      ),
      const SizedBox(height: 12),
      Text(
        'نوع تقویم ورودی',
        style: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface.withValues(alpha: 0.75),
        ),
      ),
      const SizedBox(height: 8),
      SegmentedButton<String>(
        segments: const [
          ButtonSegment(
              value: 'jalali',
              label: Text('شمسی',
                  style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 12))),
          ButtonSegment(
              value: 'gregorian',
              label: Text('میلادی',
                  style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 12))),
          ButtonSegment(
              value: 'hijri',
              label: Text('قمری',
                  style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 12))),
        ],
        selected: {_calType},
        onSelectionChanged: (s) => _setCalType(s.first),
      ),
      const SizedBox(height: 16),
      _dateCard('تاریخ اول (مبدأ)', _fromY, _fromM, _fromD, scheme),
      const SizedBox(height: 12),
      _dateCard('تاریخ دوم (مقصد)', _toY, _toM, _toD, scheme),
      const SizedBox(height: 16),
      FilledButton.icon(
        onPressed: _calcDateDiff,
        icon: const Icon(Icons.timeline),
        label: const Text('محاسبه اختلاف',
            style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 16)),
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(48),
        ),
      ),
      if (_dateError != null) ...[
        const SizedBox(height: 12),
        Text(
          _dateError!,
          textAlign: TextAlign.center,
          style: TextStyle(fontFamily: 'Vazirmatn', color: scheme.error),
        ),
      ],
      if (_dateDiff != null) ...[
        const SizedBox(height: 16),
        _dateDiffReport(scheme, _dateDiff!),
      ],
    ];
  }

  Widget _dateCard(
    String title,
    TextEditingController y,
    TextEditingController m,
    TextEditingController d,
    ColorScheme scheme,
  ) {
    final months = _monthNames;
    final mi = NumFmt.parse(m.text).round().clamp(1, 12);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title,
                style: const TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontWeight: FontWeight.bold,
                    fontSize: 14)),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: TextField(
                    controller: d,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(
                          RegExp(r'[0-9۰-۹٠-٩]')),
                    ],
                    style: const TextStyle(fontFamily: 'Vazirmatn'),
                    decoration: const InputDecoration(
                      labelText: 'روز',
                      labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 5,
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: 'ماه',
                      labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                      border: OutlineInputBorder(),
                      isDense: true,
                      contentPadding:
                          EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<int>(
                        value: mi,
                        isExpanded: true,
                        style: TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontSize: 13,
                          color: scheme.onSurface,
                        ),
                        items: [
                          for (var i = 0; i < 12; i++)
                            DropdownMenuItem(
                              value: i + 1,
                              child: Text(months[i],
                                  style: const TextStyle(
                                      fontFamily: 'Vazirmatn')),
                            ),
                        ],
                        onChanged: (v) {
                          if (v == null) return;
                          setState(() => m.text = '$v');
                        },
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 4,
                  child: TextField(
                    controller: y,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(
                          RegExp(r'[0-9۰-۹٠-٩]')),
                    ],
                    style: const TextStyle(fontFamily: 'Vazirmatn'),
                    decoration: const InputDecoration(
                      labelText: 'سال',
                      labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _dateDiffReport(ColorScheme scheme, DateDiffResult r) {
    final direction = r.isSameDay
        ? 'هر دو تاریخ یک روز هستند'
        : (r.forward
            ? 'از تاریخ اول تا دوم این مدت گذشته / فاصله است'
            : 'تاریخ دوم قبل از تاریخ اول است (فاصله به عقب)');

    return Card(
      elevation: 0,
      color: scheme.secondaryContainer.withValues(alpha: 0.4),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'نتیجه اختلاف',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 13,
                color: scheme.onSurface.withValues(alpha: 0.65),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              r.durationLabel,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 24,
                fontWeight: FontWeight.w900,
                color: scheme.primary,
                height: 1.3,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'مجموع: ${r.totalDays} روز',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface.withValues(alpha: 0.8),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              direction,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 12,
                color: scheme.onSurface.withValues(alpha: 0.55),
              ),
            ),
            const SizedBox(height: 14),
            _calBlock(scheme, 'تاریخ اول', r.from),
            const SizedBox(height: 10),
            _calBlock(scheme, 'تاریخ دوم', r.to),
            const SizedBox(height: 8),
            Text(
              'نگه‌داشتن روی متن = کپی',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 11,
                color: scheme.onSurface.withValues(alpha: 0.4),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _calBlock(ColorScheme scheme, String title, DateTime d) {
    final text =
        '$title\n${DateDiffLogic.multiCalendarLine(d)}';
    return GestureDetector(
      onLongPress: () async {
        await Clipboard.setData(ClipboardData(text: text));
        if (!mounted) return;
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('کپی شد',
                style: TextStyle(fontFamily: 'Vazirmatn')),
            duration: Duration(seconds: 1),
          ),
        );
      },
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: TextStyle(
                  fontFamily: 'Vazirmatn',
                  fontWeight: FontWeight.w800,
                  fontSize: 13,
                  color: scheme.primary,
                )),
            const SizedBox(height: 6),
            Text('شمسی: ${DateDiffLogic.formatJalali(d)}',
                style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 13)),
            Text('میلادی: ${DateDiffLogic.formatGregorian(d)}',
                style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 13)),
            Text('قمری: ${DateDiffLogic.formatHijri(d)}',
                style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 13)),
          ],
        ),
      ),
    );
  }

  String _exampleHint() {
    switch (_system.id) {
      case 'time':
        return 'مثال: ۲ ساعت ۴۵ دقیقه + ۱ ساعت ۲۰ دقیقه = ۴ ساعت و ۵ دقیقه';
      case 'length':
        return 'مثال: ۳ متر ۴۰ سانتی‌متر + ۲ متر ۷۰ سانتی‌متر = ۶ متر و ۱۰ سانتی‌متر';
      case 'angle':
        return 'مثال: ۴۵ درجه ۳۰ دقیقه + ۲۰ درجه ۴۰ دقیقه';
      default:
        return 'مقادیر را وارد کن و محاسبه را بزن';
    }
  }

  Widget _numberCard(
      String title, List<TextEditingController> ctrls, ColorScheme scheme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title,
                style: const TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontWeight: FontWeight.bold,
                    fontSize: 14)),
            const SizedBox(height: 10),
            Row(
              children: [
                for (var i = 0; i < _system.units.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: ctrls[i],
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(
                            RegExp(r'[0-9۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩]')),
                      ],
                      textAlign: TextAlign.center,
                      onTap: () {
                        final c = ctrls[i];
                        if (c.text == '0' ||
                            c.text == '۰' ||
                            c.text == '٠') {
                          c.clear();
                        }
                      },
                      style: const TextStyle(fontFamily: 'Vazirmatn'),
                      decoration: InputDecoration(
                        labelText: _system.units[i].name,
                        labelStyle: const TextStyle(fontFamily: 'Vazirmatn'),
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ---------- features/finance/logic/finance_logic.dart ----------
class FinanceLogic {
  /// محاسبه قسط ماهانه وام (فرمول amortization)
  /// [principal] مبلغ وام
  /// [annualRatePercent] نرخ سود سالانه به درصد
  /// [months] تعداد اقساط
  static double loanInstallment({
    required double principal,
    required double annualRatePercent,
    required int months,
  }) {
    if (principal <= 0 || months <= 0) return 0;
    if (annualRatePercent <= 0) return principal / months;

    final r = annualRatePercent / 100 / 12;
    final factor = math.pow(1 + r, months);
    return principal * r * factor / (factor - 1);
  }

  /// مجموع پرداختی و سود وام
  static Map<String, double> loanSummary({
    required double principal,
    required double annualRatePercent,
    required int months,
  }) {
    final installment = loanInstallment(
      principal: principal,
      annualRatePercent: annualRatePercent,
      months: months,
    );
    final total = installment * months;
    final interest = total - principal;
    return {
      'installment': installment,
      'total': total,
      'interest': interest,
    };
  }

  /// جدول اقساط (همان قسط ماهانه loanInstallment)
  /// هر ردیف: month, payment, interest, principal, balance
  static List<Map<String, double>> loanSchedule({
    required double principal,
    required double annualRatePercent,
    required int months,
  }) {
    if (principal <= 0 || months <= 0) return const [];
    final pmt = loanInstallment(
      principal: principal,
      annualRatePercent: annualRatePercent,
      months: months,
    );
    if (pmt <= 0) return const [];

    final r = annualRatePercent <= 0 ? 0.0 : annualRatePercent / 100 / 12;
    var balance = principal;
    final rows = <Map<String, double>>[];

    for (var m = 1; m <= months; m++) {
      final interest = balance * r;
      var principalPart = pmt - interest;
      var payment = pmt;

      // ماه آخر: تسویه مانده برای خطای گرد کردن
      if (m == months || principalPart > balance) {
        principalPart = balance;
        payment = principalPart + interest;
        balance = 0;
      } else {
        balance -= principalPart;
        if (balance < 0.5) balance = 0; // نزدیک صفر
      }

      rows.add({
        'month': m.toDouble(),
        'payment': payment,
        'interest': interest,
        'principal': principalPart,
        'balance': balance < 0 ? 0 : balance,
      });
      if (balance <= 0) break;
    }
    return rows;
  }

  /// نرخ سود سالانهٔ تقریبی از روی مبلغ وام، قسط ماهانه و تعداد اقساط
  /// (حل عددی فرمول قسط ثابت). اگر قسط × ماه ≤ اصل وام → ۰٪.
  static double? loanRateFromPayment({
    required double principal,
    required double monthlyPayment,
    required int months,
  }) {
    if (principal <= 0 || monthlyPayment <= 0 || months <= 0) return null;
    final total = monthlyPayment * months;
    if (total <= principal + 1e-6) return 0;
    // حد بالای منطقی: اگر قسط خیلی کم باشد ممکن است همگرا نشود
    if (monthlyPayment * months < principal) return null;

    double r = 0.01; // نرخ ماهانه اولیه ۱٪
    for (var i = 0; i < 80; i++) {
      final a = math.pow(1 + r, months).toDouble();
      if ((a - 1).abs() < 1e-14) {
        r = 1e-6;
        continue;
      }
      final f = principal * r * a / (a - 1) - monthlyPayment;
      final da = months * math.pow(1 + r, months - 1).toDouble();
      final num = (a + r * da) * (a - 1) - r * a * da;
      final den = (a - 1) * (a - 1);
      final df = principal * num / den;
      if (df.abs() < 1e-14) break;
      final next = r - f / df;
      if (!next.isFinite || next <= -0.99) {
        r = 0.0001;
        continue;
      }
      if ((next - r).abs() < 1e-12) {
        r = next;
        break;
      }
      r = next;
    }
    if (r < 0) r = 0;
    return r * 12 * 100; // سالانه به درصد
  }

  /// سود مرکب سپرده
  /// [principal] مبلغ اولیه
  /// [annualRatePercent] نرخ سالانه
  /// [years] مدت به سال
  /// [compoundsPerYear] تعداد مرکب در سال (۱۲ = ماهانه)
  static double compoundInterest({
    required double principal,
    required double annualRatePercent,
    required double years,
    int compoundsPerYear = 12,
  }) {
    if (principal <= 0 || years <= 0) return principal;
    final r = annualRatePercent / 100;
    return principal *
        math.pow(1 + r / compoundsPerYear, compoundsPerYear * years);
  }

  /// مالیات بر ارزش افزوده
  /// [amount] مبلغ قبل از مالیات
  /// [vatPercent] درصد مالیات (پیش‌فرض ۱۰ — نرخ رایج ۱۴۰۳/۱۴۰۴)
  static Map<String, double> vat({
    required double amount,
    double vatPercent = 10,
  }) {
    final tax = amount * vatPercent / 100;
    return {
      'tax': tax,
      'total': amount + tax,
      'net': amount,
    };
  }

  /// مبلغ بدون مالیات از مبلغ نهایی
  static Map<String, double> reverseVat({
    required double totalWithVat,
    double vatPercent = 10,
  }) {
    final net = totalWithVat / (1 + vatPercent / 100);
    final tax = totalWithVat - net;
    return {
      'tax': tax,
      'total': totalWithVat,
      'net': net,
    };
  }

  /// درصد تغییر
  static double percentChange({
    required double from,
    required double to,
  }) {
    if (from == 0) return 0;
    return ((to - from) / from) * 100;
  }

  /// سود و زیان فروش (مبنای درصد: قیمت خرید)
  static Map<String, double> profitLoss({
    required double buy,
    required double sell,
  }) {
    final amount = sell - buy;
    double pct = 0;
    if (buy != 0) {
      pct = (amount / buy) * 100;
    }
    return {
      'amount': amount,
      'percent': pct,
      'buy': buy,
      'sell': sell,
    };
  }

  /// تخفیف و درصد از مبلغ
  /// [price] مبلغ پایه، [percent] درصد
  static Map<String, double> discount({
    required double price,
    required double percent,
  }) {
    if (price < 0) {
      return {'portion': 0, 'discount': 0, 'finalPrice': 0};
    }
    final portion = price * percent / 100;
    final finalPrice = price - portion;
    return {
      'portion': portion,
      'discount': portion,
      'finalPrice': finalPrice,
    };
  }

  /// چند درصد از عدد
  static double percentOf({
    required double value,
    required double percent,
  }) {
    return value * percent / 100;
  }

  /// سود سپرده ساده (روزانه / ۳۰ روز / ۳۱ روز / سالانه)
  static Map<String, double> depositSimple({
    required double principal,
    required double annualRatePercent,
  }) {
    if (principal <= 0 || annualRatePercent < 0) {
      return {'daily': 0, 'd30': 0, 'd31': 0, 'yearly': 0};
    }
    final yearly = principal * annualRatePercent / 100;
    final daily = yearly / 365;
    return {
      'daily': daily,
      'd30': daily * 30,
      'd31': daily * 31,
      'yearly': yearly,
    };
  }

  /// محاسبه قیمت طلا (ایران — مالیات فقط روی اجرت و سود)
  static Map<String, double> goldPrice({
    required double pricePerGram,
    required double weightGram,
    required double wagePercent,
    required double profitPercent,
    required double taxPercent,
  }) {
    final raw = pricePerGram * weightGram;
    final wage = raw * wagePercent / 100;
    final profit = raw * profitPercent / 100;
    final tax = (wage + profit) * taxPercent / 100;
    final total = raw + wage + profit + tax;
    return {
      'raw': raw,
      'wage': wage,
      'profit': profit,
      'tax': tax,
      'total': total,
    };
  }
}

// ---------- features/finance/presentation/finance_screen.dart ----------


/// فرمت‌دهنده ورودی عددی با جداکننده هزارگان
class GroupedNumberFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    final text = NumFmt.groupTyping(newValue.text);
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}


/// تبدیل عدد به حروف فارسی (صحیح و اعشار محدود)
class PersianWords {
  PersianWords._();

  static const _ones = [
    'صفر',
    'یک',
    'دو',
    'سه',
    'چهار',
    'پنج',
    'شش',
    'هفت',
    'هشت',
    'نه',
  ];
  static const _teens = [
    'ده',
    'یازده',
    'دوازده',
    'سیزده',
    'چهارده',
    'پانزده',
    'شانزده',
    'هفده',
    'هجده',
    'نوزده',
  ];
  static const _tens = [
    '',
    '',
    'بیست',
    'سی',
    'چهل',
    'پنجاه',
    'شصت',
    'هفتاد',
    'هشتاد',
    'نود',
  ];
  static const _hundreds = [
    '',
    'یکصد',
    'دویست',
    'سیصد',
    'چهارصد',
    'پانصد',
    'ششصد',
    'هفتصد',
    'هشتصد',
    'نهصد',
  ];
  static const _scales = ['', 'هزار', 'میلیون', 'میلیارد', 'تریلیون'];

  static String _underThousand(int n) {
    if (n <= 0) return '';
    if (n < 10) return _ones[n];
    if (n < 20) return _teens[n - 10];
    if (n < 100) {
      final t = n ~/ 10;
      final o = n % 10;
      if (o == 0) return _tens[t];
      return '${_tens[t]} و ${_ones[o]}';
    }
    final h = n ~/ 100;
    final rest = n % 100;
    if (rest == 0) return _hundreds[h];
    return '${_hundreds[h]} و ${_underThousand(rest)}';
  }

  static String _integer(int n) {
    if (n == 0) return _ones[0];
    if (n < 0) return 'منفی ${_integer(-n)}';
    final parts = <String>[];
    var scale = 0;
    var x = n;
    while (x > 0 && scale < _scales.length) {
      final chunk = x % 1000;
      if (chunk != 0) {
        final words = _underThousand(chunk);
        final scaleName = _scales[scale];
        parts.add(scaleName.isEmpty ? words : '$words $scaleName');
      }
      x ~/= 1000;
      scale++;
    }
    return parts.reversed.join(' و ');
  }

  /// تبدیل رشته ورودی (با ارقام فارسی/عربی) به حروف.
  /// اعشار: بخش صحیح + «ممیز» + خواندن ارقام اعشار.
  /// [asToman] در صورت true، «تومان» به انتها اضافه می‌شود (فقط برای عدد صحیح یا با اعشار).
  static String convert(String raw, {bool asToman = false}) {
    final latin = NumFmt.toLatinDigits(raw).trim();
    if (latin.isEmpty) return '';
    var s = latin.replaceAll(',', '').replaceAll('،', '').replaceAll('٬', '');
    if (s == '-' || s == '.' || s == '-.') return '';
    final neg = s.startsWith('-');
    if (neg) s = s.substring(1);
    if (!RegExp(r'^\d+(\.\d+)?$').hasMatch(s)) {
      return 'ورودی نامعتبر';
    }
    final parts = s.split('.');
    final intPart = int.tryParse(parts[0]) ?? 0;
    var out = _integer(intPart);
    if (parts.length > 1 && parts[1].isNotEmpty) {
      final decDigits = parts[1].replaceAll(RegExp(r'0+$'), '');
      if (decDigits.isNotEmpty) {
        final decWords = decDigits.split('').map((d) {
          final i = int.tryParse(d) ?? 0;
          return _ones[i];
        }).join(' و ');
        out = '$out ممیز $decWords';
      }
    }
    if (neg) out = 'منفی $out';
    if (asToman) out = '$out تومان';
    return out;
  }
}

class FinanceScreen extends StatefulWidget {
  const FinanceScreen({super.key});

  @override
  State<FinanceScreen> createState() => _FinanceScreenState();
}

class _FinanceScreenState extends State<FinanceScreen> {
  bool _moreOpen = false;

  void _openTool(BuildContext context, String title, Widget body) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (ctx) => Scaffold(
          appBar: AppBar(title: Text(title)),
          body: body,
        ),
      ),
    );
  }

  Widget _sectionTitle(BuildContext context, String text) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10, top: 4),
      child: Text(
        text,
        style: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: 15,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface.withValues(alpha: 0.85),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = scheme.surfaceContainerLowest;

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        title: const Text('ابزارهای مالی'),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: 'جست‌وجوی سراسری',
            icon: const Icon(Icons.search),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const GlobalSearchPage()),
              );
            },
          ),
          IconButton(
            tooltip: 'نمای کلی مالی',
            icon: const Icon(Icons.dashboard_outlined),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const OverviewScreen()),
              );
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          Text(
            'محاسبات مالی، ساده و سریع',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: 'Vazirmatn',
              fontSize: 13,
              color: scheme.onSurface.withValues(alpha: 0.55),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const OverviewScreen()),
                    );
                  },
                  icon: const Icon(Icons.dashboard_outlined, size: 18),
                  label: const Text('نمای کلی', style: TextStyle(fontFamily: 'Vazirmatn')),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const RemindersHubScreen()),
                    );
                  },
                  icon: const Icon(Icons.notifications_active_outlined, size: 18),
                  label: const Text('یادآوری‌ها', style: TextStyle(fontFamily: 'Vazirmatn')),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _sectionTitle(context, 'ابزارهای اصلی'),
          // ارتفاع ثابت تا در ListView خطای unbounded ارتفاع ندهد
          SizedBox(
            height: 140,
            child: Row(
              children: [
                Expanded(
                  child: _FinanceHeroCard(
                    icon: Icons.handshake_outlined,
                    title: 'تسهیلات من',
                    subtitle: 'اقساط، یادآوری و مدیریت وام',
                    onTap: () => _openTool(
                      context,
                      'تسهیلات من',
                      const _LoanTab(),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _FinanceHeroCard(
                    icon: Icons.receipt_long_outlined,
                    title: 'چک‌های من',
                    subtitle: 'ثبت، یادآوری و پیگیری چک',
                    onTap: () => _openTool(
                      context,
                      'چک‌های من',
                      const ChecksScreen(),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          _sectionTitle(context, 'محاسبات سریع'),
          _FinanceListGroup(
            children: [
              _FinanceListRow(
                icon: Icons.monetization_on_outlined,
                title: 'محاسبه طلا',
                subtitle: 'نرخ روز، وزن، اجرت و مالیات',
                enabled: true,
                onTap: () => _openTool(
                  context,
                  'محاسبه طلا',
                  const _GoldTab(),
                ),
              ),
              _FinanceListRow(
                icon: Icons.account_balance_outlined,
                title: 'سود سپرده',
                subtitle: 'سود روزانه، ماهانه و سالانه',
                enabled: true,
                onTap: () => _openTool(
                  context,
                  'سود سپرده',
                  const _DepositTab(),
                ),
              ),
              _FinanceListRow(
                icon: Icons.percent,
                title: 'تخفیف و درصد',
                subtitle: 'محاسبه مبلغ و درصد تخفیف',
                enabled: true,
                onTap: () => _openTool(
                  context,
                  'تخفیف و درصد',
                  const _DiscountTab(),
                ),
              ),
              _FinanceListRow(
                icon: Icons.show_chart,
                title: 'سود و زیان فروش',
                subtitle: 'محاسبه سود معامله و حاشیه سود',
                enabled: true,
                onTap: () => _openTool(
                  context,
                  'سود و زیان فروش',
                  const _ProfitLossTab(),
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),
          _sectionTitle(context, 'ابزارهای کمکی'),
          _FinanceListGroup(
            children: [
              _FinanceListRow(
                icon: Icons.translate,
                title: 'تبدیل عدد به حروف',
                subtitle: 'تبدیل مبلغ عددی به نوشتار فارسی',
                enabled: true,
                onTap: () => _openTool(
                  context,
                  'تبدیل عدد به حروف',
                  const _NumberWordsTab(),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Material(
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => setState(() => _moreOpen = !_moreOpen),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Icon(Icons.tune,
                            size: 22,
                            color: scheme.onSurface.withValues(alpha: 0.55)),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Text(
                            'گزینه‌های بیشتر',
                            style: TextStyle(
                              fontFamily: 'Vazirmatn',
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Icon(
                          _moreOpen
                              ? Icons.keyboard_arrow_up
                              : Icons.keyboard_arrow_down,
                          color: scheme.onSurface.withValues(alpha: 0.45),
                        ),
                      ],
                    ),
                    if (!_moreOpen) ...[
                      const SizedBox(height: 4),
                      Align(
                        alignment: Alignment.centerRight,
                        child: Text(
                          'ابزارها و تنظیمات پیشرفته در بخش جمع‌شونده',
                          style: TextStyle(
                            fontFamily: 'Vazirmatn',
                            fontSize: 12,
                            color: scheme.onSurface.withValues(alpha: 0.45),
                          ),
                        ),
                      ),
                    ],
                    if (_moreOpen) ...[
                      const SizedBox(height: 12),
                      _FinanceListGroup(
                        children: [
                          _FinanceListRow(
                            icon: Icons.receipt_long_outlined,
                            title: 'مالیات بر ارزش افزوده',
                            subtitle: 'محاسبه مالیات و مبلغ نهایی از روی مبلغ خالص',
                            enabled: true,
                            onTap: () => _openTool(
                              context,
                              'مالیات بر ارزش افزوده',
                              const _VatTab(),
                            ),
                          ),
                          _FinanceListRow(
                            icon: Icons.swap_horiz,
                            title: 'برداشتن مالیات از مبلغ',
                            subtitle: 'استخراج مبلغ خالص از قیمت نهایی با مالیات',
                            enabled: true,
                            onTap: () => _openTool(
                              context,
                              'برداشتن مالیات از مبلغ',
                              const _ReverseVatTab(),
                            ),
                          ),
                        ],
                      ),
                    ],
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


/// کارت بزرگ ابزار اصلی (دو ستونه)
class _FinanceHeroCard extends StatelessWidget {
  const _FinanceHeroCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      elevation: 0,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          height: double.infinity,
          padding: const EdgeInsets.fromLTRB(14, 16, 14, 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.4),
            ),
            gradient: LinearGradient(
              begin: Alignment.topRight,
              end: Alignment.bottomLeft,
              colors: [
                scheme.primary.withValues(alpha: 0.08),
                scheme.surface,
              ],
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, size: 28, color: scheme.primary),
              ),
              const Spacer(),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: 'Vazirmatn',
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: 'Vazirmatn',
                  fontSize: 12,
                  height: 1.3,
                  color: scheme.onSurface.withValues(alpha: 0.55),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FinanceListGroup extends StatelessWidget {
  const _FinanceListGroup({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                indent: 16,
                endIndent: 16,
                color: scheme.outlineVariant.withValues(alpha: 0.4),
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _FinanceListRow extends StatelessWidget {
  const _FinanceListRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.enabled = true,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = scheme.onSurface.withValues(alpha: enabled ? 0.9 : 0.55);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Icon(
              Icons.chevron_left,
              color: scheme.onSurface.withValues(alpha: 0.3),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                      color: muted,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    enabled ? subtitle : '$subtitle — به‌زودی',
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 11.5,
                      color: scheme.onSurface.withValues(alpha: 0.45),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Icon(icon, color: scheme.primary.withValues(alpha: 0.85), size: 22),
          ],
        ),
      ),
    );
  }
}

// ---------- سود سپرده (ساده روزانه) ----------

class _DepositTab extends StatefulWidget {
  const _DepositTab();

  @override
  State<_DepositTab> createState() => _DepositTabState();
}

class _DepositTabState extends State<_DepositTab> {
  final _principal = TextEditingController();
  final _rate = TextEditingController();
  Map<String, double> _r = const {
    'daily': 0,
    'd30': 0,
    'd31': 0,
    'yearly': 0,
  };

  void _recalc() {
    if (!mounted) return;
    final principalEntered = NumFmt.parse(_principal.text);
    final principal = CurrencyProvider.bound?.fromInput(principalEntered) ??
        principalEntered;
    setState(() {
      _r = FinanceLogic.depositSimple(
        principal: principal,
        annualRatePercent: NumFmt.parse(_rate.text),
      );
    });
  }

  @override
  void dispose() {
    _principal.dispose();
    _rate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    context.watch<CurrencyProvider>();
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        Text(
          'سود ساده سپرده را به‌صورت روزانه، ماهانه و سالانه بر اساس مبلغ و نرخ سالانه محاسبه می‌کند.',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 12.5,
            height: 1.45,
            color: scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
        const SizedBox(height: 16),
        _field(_principal, 'مبلغ سرمایه‌گذاری', Icons.savings_outlined,
            onChanged: _recalc),
        const SizedBox(height: 14),
        _field(_rate, 'نرخ سود (درصد)', Icons.percent, onChanged: _recalc),
        if (NumFmt.parse(_principal.text) > 0) ...[
        const SizedBox(height: 20),
        // نتیجه اصلی — سود سالانه
        Card(
          elevation: 1,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: scheme.primary.withValues(alpha: 0.22),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
            child: Column(
              children: [
                Text(
                  'سود سالانه',
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 13,
                    color: scheme.onSurface.withValues(alpha: 0.65),
                  ),
                ),
                const SizedBox(height: 8),
                _copyableMoney(
                  context,
                  _r['yearly']!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    color: scheme.primary,
                    height: 1.2,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'جزئیات سود',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
        const SizedBox(height: 8),
        Card(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              ListTile(
                dense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                title: const Text(
                  'سود روزانه',
                  style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 14),
                ),
                trailing: _copyableMoney(
                  context,
                  _r['daily']!,
                  style: const TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                dense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                title: const Text(
                  'سود ماه ۳۰ روزه',
                  style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 14),
                ),
                trailing: _copyableMoney(
                  context,
                  _r['d30']!,
                  style: const TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                dense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                title: const Text(
                  'سود ماه ۳۱ روزه',
                  style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 14),
                ),
                trailing: _copyableMoney(
                  context,
                  _r['d31']!,
                  style: const TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
        ],
      ],
    );
  }
}

// ---------- تسهیلات ----------
class _LoanTab extends StatefulWidget {
  const _LoanTab();

  @override
  State<_LoanTab> createState() => _LoanTabState();
}

class _LoanTabState extends State<_LoanTab> {
  /// 0 محاسبه قسط | 1 کشف نرخ | 2 پیگیری وام من
  int _mode = 2;

  // --- محاسبه قسط ---
  final _principal = TextEditingController();
  final _rate = TextEditingController(text: '18');
  final _months = TextEditingController(text: '12');
  Map<String, double>? _result;
  List<Map<String, double>> _schedule = const [];
  String? _message;

  // --- کشف نرخ ---
  final _revPrincipal = TextEditingController();
  final _revPayment = TextEditingController();
  final _revMonths = TextEditingController(text: '60');
  double? _discoveredRate;
  String? _revMessage;

  // --- پیگیری ---
  final List<_TrackedLoan> _loans = [];
  static const _loansKey = 'tracked_loans_v1';

  @override
  void initState() {
    super.initState();
    _loadLoans();
  }

  Future<void> _loadLoans() async {
    try {
      final s = await LocalStore.instance;
      final raw = s.getString(_loansKey);
      if (raw == null || raw.isEmpty) return;
      final list = jsonDecode(raw) as List;
      setState(() {
        _loans
          ..clear()
          ..addAll(list.map((e) => _TrackedLoan.fromJson(e as Map<String, dynamic>)));
      });
    } catch (_) {}
  }

  Future<void> _saveLoans() async {
    final s = await LocalStore.instance;
    await s.setString(
        _loansKey, jsonEncode(_loans.map((e) => e.toJson()).toList()));
  }

  /// تاریخ پرداخت قسط بر اساس تقویم شمسی (روز پرداخت = روز شمسی ماه)
  DateTime _jalaliPaymentDateTime(Jalali baseMonth, int paymentDay, int monthOffset) {
    var y = baseMonth.year;
    var m = baseMonth.month + monthOffset;
    while (m > 12) {
      m -= 12;
      y++;
    }
    while (m < 1) {
      m += 12;
      y--;
    }
    final len = Jalali(y, m, 1).monthLength;
    final d = paymentDay.clamp(1, len);
    return Jalali(y, m, d).toDateTime();
  }

  /// اولین قسط شمسی: روز [paymentDay] در ماه شروع یا ماه بعد اگر از تاریخ شروع گذشته باشد
  DateTime _firstJalaliPayment(DateTime start, int paymentDay) {
    final startJ = Jalali.fromDateTime(start);
    final len = startJ.monthLength;
    final day = paymentDay.clamp(1, len);
    if (startJ.day <= day) {
      return Jalali(startJ.year, startJ.month, day).toDateTime();
    }
    return _jalaliPaymentDateTime(startJ, paymentDay, 1);
  }

  Future<void> _removeLoanCalendarEvents(String loanId) async {
    try {
      final cal = CalendarStore();
      await cal.load();
      final ids = cal.events
          .where((e) =>
              e.id.contains('loan_ev_${loanId}') ||
              e.id.contains('loan_ev_before_${loanId}'))
          .map((e) => e.id)
          .toList();
      for (final id in ids) {
        await cal.removeEvent(id);
      }
    } catch (_) {}
  }

  Future<int> _syncLoanToCalendar(_TrackedLoan loan) async {
    final cal = CalendarStore();
    await cal.load();
    final startJ = Jalali.fromDateTime(loan.start);
    final firstDt = _firstJalaliPayment(loan.start, loan.paymentDay);
    final firstJ = Jalali.fromDateTime(firstDt);
    final baseOffset =
        (firstJ.year - startJ.year) * 12 + (firstJ.month - startJ.month);

    final prefix = 'loan_ev_${loan.id}';
    final beforePrefix = 'loan_ev_before_${loan.id}';
    final created = <CalEvent>[];

    for (var i = 0; i < loan.months; i++) {
      final payDay =
          _jalaliPaymentDateTime(startJ, loan.paymentDay, baseOffset + i);
      final jPay = Jalali.fromDateTime(payDay);
      created.add(CalEvent(
        id: '${prefix}_$i',
        title: 'قسط: ${loan.title}',
        note:
            'قسط ${i + 1} از ${loan.months}\n'
            'مبلغ: ${_money(loan.monthlyPayment)}\n'
            'تاریخ: ${jPay.day} ${jPay.monthName} ${jPay.year}',
        start: DateTime(payDay.year, payDay.month, payDay.day, 9, 0),
        allDay: true,
        categoryId: 'c_finance',
        colorValue: 0xFFFFA726,
        recurrence: 'none',
        reminderMinutes: 0,
      ));
      if (loan.remindDayBefore) {
        final before = payDay.subtract(const Duration(days: 1));
        created.add(CalEvent(
          id: '${beforePrefix}_$i',
          title: 'فردا قسط: ${loan.title}',
          note: 'یادآوری یک روز قبل از قسط ${i + 1}',
          start: DateTime(before.year, before.month, before.day, 9, 0),
          allDay: true,
          categoryId: 'c_finance',
          colorValue: 0xFFFFB74D,
          recurrence: 'none',
          reminderMinutes: 0,
        ));
      }
    }

    cal.events.removeWhere((e) =>
        e.id.startsWith('$prefix') || e.id.startsWith('$beforePrefix'));
    cal.events.addAll(created);
    final s = await LocalStore.instance;
    await s.setString(
      'cal_events_v1',
      jsonEncode(cal.events.map((e) => e.toJson()).toList()),
    );
    cal.revision.value++;

    // اعلان سیستم‌عامل برای اقساط آینده (پرداخت‌نشده)
    var scheduled = 0;
    var skippedPast = 0;
    var permissionOk = false;
    try {
      permissionOk = await AppNotifications.instance
          .ensurePermissionForReminders(context: mounted ? context : null);
      if (!permissionOk) {
        debugPrint('loan notif: notification permission denied');
      }
      final allDates = <DateTime>[
        for (var i = 0; i < loan.months; i++) loan.dueDateForIndex(i),
      ];
      final hour = loan.reminderHour.clamp(0, 23);
      final days = loan.reminderDays.isNotEmpty
          ? List<int>.from(loan.reminderDays)
          : <int>[
              if (loan.remindSameDay) 0,
              if (loan.remindDayBefore) 1,
            ];
      // لغو اعلان‌های قبلی (فقط اقساط پرداخت‌نشده + آفست‌های لازم)
      final cancelDays = <int>{0, 1, 3, 7, 14, ...days};
      for (var i = 0; i < loan.months; i++) {
        if (loan.isPaid(i) && i > 0) continue;
        for (final d in cancelDays) {
          await AppNotifications.instance
              .cancel(AppNotifications.loanNotifId(loan.id, i, daysBefore: d));
        }
      }
      if (permissionOk && days.isNotEmpty) {
        final now = DateTime.now();
        final jToday = Jalali.fromDateTime(DateTime.now());
        for (var i = 0; i < allDates.length; i++) {
          if (loan.isPaid(i)) continue;
          final day = allDates[i];
          final jDue = Jalali.fromDateTime(day);
          final isDueToday = jDue.year == jToday.year &&
              jDue.month == jToday.month &&
              jDue.day == jToday.day;
          for (final d in days) {
            // سررسید را با اجزای شمسی → میلادی پایدار می‌سازیم
            final dueG = jDue.toDateTime();
            var when = DateTime(dueG.year, dueG.month, dueG.day, hour, 0)
                .subtract(Duration(days: d));
            final remain = d == 0
                ? 'امروز موعد قسط ${i + 1}'
                : d == 1
                    ? 'فردا موعد قسط ${i + 1}'
                    : '$d روز تا قسط ${i + 1}';
            // اگر زمان گذشته:
            // - قسط امروز + همان‌روز: ۹۰ثانیه بعد (یادآوری فوری)
            // - وگرنه رد کن
            if (!when.isAfter(now.add(const Duration(seconds: 15)))) {
              if (d == 0 && isDueToday) {
                when = now.add(const Duration(seconds: 90));
              } else {
                skippedPast++;
                continue;
              }
            }
            final done = await AppNotifications.instance.schedule(
              id: AppNotifications.loanNotifId(loan.id, i, daysBefore: d),
              title: 'قسط: ${loan.title}',
              body:
                  '$remain · ${_money(loan.monthlyPayment)}',
              when: when,
              payload: 'loan:${loan.id}:$i',
            );
            if (done) {
              scheduled++;
            } else {
              skippedPast++;
            }
          }
        }
      }
      // اگر هیچ اعلان آینده ثبت نشد ولی مجوز هست، یک تست فوری + ۹۰ثانیه بعد
      if (permissionOk && scheduled == 0 && days.isNotEmpty) {
        final testWhen = DateTime.now().add(const Duration(seconds: 90));
        final okSched = await AppNotifications.instance.schedule(
          id: AppNotifications.loanNotifId(loan.id, 0, daysBefore: 0),
          title: 'قسط: ${loan.title}',
          body:
              'یادآوری آزمایشی · ${_money(loan.monthlyPayment)}',
          when: testWhen,
          payload: 'loan:${loan.id}:0',
        );
        if (okSched) {
          scheduled = 1;
        } else {
          // حداقل کانال اعلان را تست کن
          await AppNotifications.instance.showNow(
            id: AppNotifications.loanNotifId(loan.id, 0, daysBefore: 0),
            title: 'قسط: ${loan.title}',
            body: 'اعلان آزمایشی — اگر این را می‌بینید کانال اعلان فعال است.',
            payload: 'loan:${loan.id}:0',
          );
        }
      }
      debugPrint('loan notif scheduled: $scheduled past: $skippedPast ok: $permissionOk');
    } catch (e) {
      debugPrint('loan notif: $e');
    }

    if (mounted) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (messenger != null) {
        if (scheduled > 0) {
          messenger.showSnackBar(SnackBar(
            content: Text(
              scheduled == 1
                  ? 'آلارم ثبت شد (اگر ساعت گذشته بود، حدود ۱٫۵ دقیقه دیگر اعلام می‌شود)'
                  : 'آلارم: $scheduled اعلان زمان‌بندی شد',
              style: const TextStyle(fontFamily: 'Vazirmatn'),
            ),
            duration: const Duration(seconds: 4),
          ));
        } else if (!permissionOk && loan.reminderDays.isNotEmpty) {
          messenger.showSnackBar(const SnackBar(
            content: Text(
              'اجازه اعلان داده نشد. از تنظیمات گوشی → برنامه‌ها → حسابگر من → اعلان‌ها را روشن کنید.',
              style: TextStyle(fontFamily: 'Vazirmatn'),
            ),
            duration: Duration(seconds: 5),
          ));
        } else if (loan.reminderDays.isNotEmpty) {
          final err = AppNotifications.instance.lastScheduleError;
          final msg = !permissionOk
              ? 'مجوز اعلان لازم است (تنظیمات گوشی → حسابگر من → اعلان‌ها).'
              : (err != null && err.isNotEmpty)
                  ? 'ثبت آلارم ناموفق: $err'
                  : 'ثبت آلارم ناموفق. ساعت آینده انتخاب کنید و دوباره ذخیره کنید.';
          messenger.showSnackBar(SnackBar(
            content: Text(msg, style: const TextStyle(fontFamily: 'Vazirmatn')),
            duration: const Duration(seconds: 6),
          ));
        }
      }
    }
    return created.length;
  }


  double _rateFor(double principal, double pay, int months) {
    final r = FinanceLogic.loanRateFromPayment(
      principal: principal,
      monthlyPayment: pay,
      months: months,
    );
    return r ?? -1;
  }

  String _rateLabel(double r) {
    if (r < 0) return 'نامشخص';
    if (r < 0.05) return '۰٪ (جمع اقساط ≤ اصل وام)';
    return '${r.toStringAsFixed(1)}٪';
  }

  /// جمع همهٔ اقساط سررسید این ماه (پرداخت‌شده + نشده)
  double get _thisMonthInstallmentsDue {
    final jNow = Jalali.fromDateTime(DateTime.now());
    double sum = 0;
    for (final loan in _loans) {
      final idx = loan.installmentIndexForJalaliMonth(jNow);
      if (idx == null) continue;
      sum += loan.monthlyPayment;
    }
    return sum;
  }

  /// اقساط این ماه که پرداخت شده‌اند
  double get _thisMonthInstallmentsPaid {
    final jNow = Jalali.fromDateTime(DateTime.now());
    double sum = 0;
    for (final loan in _loans) {
      final idx = loan.installmentIndexForJalaliMonth(jNow);
      if (idx == null) continue;
      if (!loan.isPaid(idx)) continue;
      sum += loan.monthlyPayment;
    }
    return sum;
  }

  /// تعداد اقساطی که تاریخ سررسیدشان گذشته و هنوز پرداخت نشده‌اند.
  int get _overdueInstallmentCount {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    var count = 0;
    for (final loan in _loans) {
      for (var i = 0; i < loan.months; i++) {
        if (loan.isPaid(i)) continue;
        final due = loan.dueDateForIndex(i);
        final dueDay = DateTime(due.year, due.month, due.day);
        if (dueDay.isBefore(today)) count++;
      }
    }
    return count;
  }

  /// مجموع مبلغ اقساط سررسیدگذشته و پرداخت‌نشده.
  double get _overdueInstallmentAmount {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    var amount = 0.0;
    for (final loan in _loans) {
      for (var i = 0; i < loan.months; i++) {
        if (loan.isPaid(i)) continue;
        final due = loan.dueDateForIndex(i);
        final dueDay = DateTime(due.year, due.month, due.day);
        if (dueDay.isBefore(today)) amount += loan.monthlyPayment;
      }
    }
    return amount;
  }

  /// باقی‌مانده اقساط این ماه (هنوز پرداخت‌نشده)
  double get _thisMonthInstallmentsTotal {
    final jNow = Jalali.fromDateTime(DateTime.now());
    double sum = 0;
    for (final loan in _loans) {
      final idx = loan.installmentIndexForJalaliMonth(jNow);
      if (idx == null) continue;
      if (loan.isPaid(idx)) continue;
      sum += loan.monthlyPayment;
    }
    return sum;
  }

  Future<void> _togglePaid(_TrackedLoan loan, int index, {bool quiet = false}) async {
    final wasPaid = loan.isPaid(index);

    if (!wasPaid) {
      // تأیید پرداخت
      if (!quiet && mounted) {
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('ثبت پرداخت قسط؟',
                style: TextStyle(fontFamily: 'Vazirmatn')),
            content: Text(
              'قسط ${index + 1} از «${loan.title}» به‌عنوان پرداخت‌شده علامت بخورد؟',
              style: const TextStyle(fontFamily: 'Vazirmatn'),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('انصراف',
                      style: TextStyle(fontFamily: 'Vazirmatn'))),
              FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('پرداخت شد',
                      style: TextStyle(fontFamily: 'Vazirmatn'))),
            ],
          ),
        );
        if (ok != true) return;
      }
    } else {
      if (!quiet && mounted) {
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('برگشت پرداخت؟',
                style: TextStyle(fontFamily: 'Vazirmatn')),
            content: const Text(
              'این قسط دوباره پرداخت‌نشده شود؟',
              style: TextStyle(fontFamily: 'Vazirmatn'),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('انصراف',
                      style: TextStyle(fontFamily: 'Vazirmatn'))),
              FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('بله',
                      style: TextStyle(fontFamily: 'Vazirmatn'))),
            ],
          ),
        );
        if (ok != true) return;
      }
    }

    final next = Set<int>.from(loan.paidIndices);
    if (wasPaid) {
      next.remove(index);
    } else {
      next.add(index);
    }
    final updated = loan.copyWith(paidIndices: next);
    final i = _loans.indexWhere((e) => e.id == loan.id);
    if (i < 0) return;
    setState(() => _loans[i] = updated);
    await _saveLoans();

    // اعلان این قسط را با وضعیت جدید همگام کن
    try {
      await _syncLoanToCalendar(updated);
    } catch (e) {
      debugPrint('toggle sync: $e');
    }

    // ثبت هزینه فقط با تأیید صریح (نه silent)
    if (!wasPaid && mounted) {
      final expId = 'loan_installment_${loan.id}_$index';
      bool wantExpense = loan.autoAddExpenses;
      if (!quiet) {
        final ask = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('ثبت در هزینه‌ها؟',
                style: TextStyle(fontFamily: 'Vazirmatn')),
            content: Text(
              'آیا می‌خواهید قسط ${index + 1} '
              '(${_money(loan.monthlyPayment)}) '
              'در بخش هزینه‌ها هم ثبت شود؟',
              style: const TextStyle(fontFamily: 'Vazirmatn'),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('خیر',
                      style: TextStyle(fontFamily: 'Vazirmatn'))),
              FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('بله، ثبت هزینه',
                      style: TextStyle(fontFamily: 'Vazirmatn'))),
            ],
          ),
        );
        wantExpense = ask == true;
      }
      if (wantExpense) {
        try {
          final store = ExpenseStore();
          await store.load();
          final exists = store.items.any((e) => e.id == expId);
          if (!exists) {
            await store.add(Expense(
              id: expId,
              title: 'قسط ${index + 1}: ${loan.title}',
              amount: loan.monthlyPayment,
              category: 'مسکن',
              date: DateTime.now(),
              note: 'از بخش تسهیلات · ref:${loan.id}:$index',
              isIncome: false,
            ));
          }
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('قسط در هزینه‌ها ثبت شد',
                  style: TextStyle(fontFamily: 'Vazirmatn')),
            ));
          }
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text('وضعیت قسط ذخیره شد؛ ثبت هزینه ناموفق: $e',
                  style: const TextStyle(fontFamily: 'Vazirmatn')),
            ));
          }
        }
      }
    } else if (wasPaid && mounted && !quiet) {
      // برگشت پرداخت — هزینه را خودکار حذف نکن
      final expId = 'loan_installment_${loan.id}_$index';
      final oldId = 'loan_pay_${loan.id}_$index';
      try {
        final store = ExpenseStore();
        await store.load();
        final hit = store.items.where((e) => e.id == expId || e.id == oldId);
        if (hit.isNotEmpty) {
          final del = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('هزینه مرتبط',
                  style: TextStyle(fontFamily: 'Vazirmatn')),
              content: const Text(
                'برای این قسط هزینه ثبت شده. حذف شود؟',
                style: TextStyle(fontFamily: 'Vazirmatn'),
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('بماند',
                        style: TextStyle(fontFamily: 'Vazirmatn'))),
                FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('حذف هزینه',
                        style: TextStyle(fontFamily: 'Vazirmatn'))),
              ],
            ),
          );
          if (del == true) {
            for (final e in hit) {
              await store.remove(e.id);
            }
          }
        }
      } catch (e) {
        debugPrint('unpay expense: $e');
      }
    }
  }

  Future<void> _toggleThisMonthPaid(_TrackedLoan loan) async {
    final jNow = Jalali.fromDateTime(DateTime.now());
    final idx = loan.installmentIndexForJalaliMonth(jNow);
    if (idx == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('این ماه در بازه اقساط این تسهیلات نیست',
            style: TextStyle(fontFamily: 'Vazirmatn')),
      ));
      return;
    }
    await _togglePaid(loan, idx);
  }

  List<_TrackedLoan> get _upcomingDues {
    final now = DateTime.now();
    final out = <_TrackedLoan>[];
    for (final loan in _loans) {
      final idx = loan.installmentIndexForJalaliMonth(Jalali.fromDateTime(now));
      if (idx == null || loan.isPaid(idx)) continue;
      out.add(loan);
    }
    return out;
  }

  /// اقساط پرداخت‌نشده تا ۷ روز آینده (بر اساس روز پرداخت شمسی)
  List<Map<String, dynamic>> get _duesNext7Days {
    final now = DateTime.now();
    final list = <Map<String, dynamic>>[];
    for (final loan in _loans) {
      final startJ = Jalali.fromDateTime(loan.start);
      final firstDt = _firstJalaliPayment(loan.start, loan.paymentDay);
      final firstJ = Jalali.fromDateTime(firstDt);
      final baseOffset =
          (firstJ.year - startJ.year) * 12 + (firstJ.month - startJ.month);
      for (var i = 0; i < loan.months; i++) {
        if (loan.isPaid(i)) continue;
        final payDt =
            _jalaliPaymentDateTime(startJ, loan.paymentDay, baseOffset + i);
        final diff = DateTime(payDt.year, payDt.month, payDt.day)
            .difference(DateTime(now.year, now.month, now.day))
            .inDays;
        if (diff < 0 || diff > 7) continue;
        final j = Jalali.fromDateTime(payDt);
        list.add({
          'loan': loan,
          'index': i,
          'date': payDt,
          'label':
              '${loan.title} · قسط ${i + 1} · ${j.day} ${j.monthName} (${diff == 0 ? 'امروز' : diff == 1 ? 'فردا' : '$diff روز دیگر'})',
          'amount': loan.monthlyPayment,
        });
      }
    }
    list.sort((a, b) => (a['date'] as DateTime).compareTo(b['date'] as DateTime));
    return list;
  }


  List<Widget> _buildSortedInstallmentTiles({
    required _TrackedLoan current,
    required BuildContext ctx,
    required void Function(void Function()) setL,
  }) {
    final rows = <Map<String, dynamic>>[];
    for (var i = 0; i < current.months; i++) {
      final payDt = current.dueDateForIndex(i);
      rows.add({'i': i, 'date': payDt, 'paid': current.isPaid(i)});
    }
    int cmp(Map<String, dynamic> a, Map<String, dynamic> b) {
      final ap = a['paid'] == true;
      final bp = b['paid'] == true;
      if (ap != bp) return ap ? 1 : -1;
      return (a['date'] as DateTime).compareTo(b['date'] as DateTime);
    }
    rows.sort(cmp);
    final unpaid = rows.where((e) => e['paid'] != true).toList();
    final paid = rows.where((e) => e['paid'] == true).toList();
    final scheme = Theme.of(ctx).colorScheme;
    final out = <Widget>[];
    if (unpaid.isNotEmpty) {
      out.add(Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
        child: Text(
          'پرداخت‌نشده · ${unpaid.length}',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontWeight: FontWeight.w800,
            fontSize: 13,
            color: scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
      ));
      for (final row in unpaid) {
        out.add(_installmentPayTile(current, row, ctx, setL));
      }
    }
    if (paid.isNotEmpty) {
      out.add(Padding(
        padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
        child: Text(
          'پرداخت‌شده · ${paid.length}',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontWeight: FontWeight.w800,
            fontSize: 13,
            color: scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
      ));
      for (final row in paid) {
        out.add(_installmentPayTile(current, row, ctx, setL));
      }
    }
    return out;
  }

  Widget _installmentPayTile(
    _TrackedLoan current,
    Map<String, dynamic> row,
    BuildContext ctx,
    void Function(void Function()) setL,
  ) {
    final i = row['i'] as int;
    final payDt = row['date'] as DateTime;
    final isPaid = row['paid'] as bool;
    final j = Jalali.fromDateTime(payDt);
    final dateLabel = '${j.day} ${j.monthName} ${j.year}';
    final scheme = Theme.of(ctx).colorScheme;
    return Card(
      key: ValueKey('inst_${current.id}_$i'),
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      color: isPaid
          ? scheme.surfaceContainerHighest.withValues(alpha: 0.45)
          : scheme.primaryContainer.withValues(alpha: 0.28),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 14,
                  backgroundColor:
                      isPaid ? scheme.outlineVariant : scheme.primary,
                  child: Text(
                    '${i + 1}',
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: isPaid ? scheme.onSurface : scheme.onPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'قسط ${i + 1}',
                        style: TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontWeight: FontWeight.w800,
                          decoration:
                              isPaid ? TextDecoration.lineThrough : null,
                        ),
                      ),
                      Text(
                        '$dateLabel · ${_money(current.monthlyPayment)}',
                        style: TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontSize: 12,
                          color: scheme.onSurface.withValues(alpha: 0.6),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (!isPaid)
              FilledButton.tonalIcon(
                onPressed: () async {
                  await _togglePaid(current, i);
                  setL(() {});
                  setState(() {});
                },
                icon: const Icon(Icons.check_circle_outline),
                label: const Text('پرداخت شد',
                    style: TextStyle(fontFamily: 'Vazirmatn')),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(42),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
              )
            else
              OutlinedButton.icon(
                onPressed: () async {
                  await _togglePaid(current, i);
                  setL(() {});
                  setState(() {});
                },
                icon: const Icon(Icons.undo, size: 18),
                label: const Text('برگشت به پرداخت‌نشده',
                    style: TextStyle(fontFamily: 'Vazirmatn')),
              ),
          ],
        ),
      ),
    );
  }

  void _showInstallmentSheet(_TrackedLoan loan) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(builder: (ctx, setL) {
          final current = _loans.firstWhere(
            (e) => e.id == loan.id,
            orElse: () => loan,
          );
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.65,
            minChildSize: 0.4,
            maxChildSize: 0.92,
            builder: (_, sc) {
              return ListView(
                controller: sc,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                children: [
                  Text(
                    'اقساط: ${current.title}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontWeight: FontWeight.w800,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'پرداخت‌شده ${current.paidCount} از ${current.months} · '
                    'مانده ${_money(current.remainingToPay)}',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 12.5,
                      color: Theme.of(ctx)
                          .colorScheme
                          .onSurface
                          .withValues(alpha: 0.55),
                    ),
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(
                      value: current.progress,
                      minHeight: 8,
                    ),
                  ),
                  const SizedBox(height: 12),
..._buildSortedInstallmentTiles(
                    current: current,
                    ctx: ctx,
                    setL: setL,
                  )

                ],
              );
            },
          );
        });
      },
    );
  }


  void _calc() {
    if (!mounted) return;
    final principal = NumFmt.parse(_principal.text);
    final months = NumFmt.parse(_months.text).round();
    final rate = NumFmt.parse(_rate.text);

    if (principal <= 0) {
      setState(() {
        _result = null;
        _schedule = const [];
        _message = 'مبلغ وام را به‌درستی وارد کنید.';
      });
      return;
    }
    if (months <= 0) {
      setState(() {
        _result = null;
        _schedule = const [];
        _message = 'مدت بازپرداخت باید حداقل ۱ ماه باشد.';
      });
      return;
    }
    if (rate < 0) {
      setState(() {
        _result = null;
        _schedule = const [];
        _message = 'نرخ سود نمی‌تواند منفی باشد.';
      });
      return;
    }

    setState(() {
      _message = null;
      _result = FinanceLogic.loanSummary(
        principal: principal,
        annualRatePercent: rate,
        months: months,
      );
      _schedule = FinanceLogic.loanSchedule(
        principal: principal,
        annualRatePercent: rate,
        months: months,
      );
    });
  }

  void _calcRate() {
    final p = NumFmt.parse(_revPrincipal.text);
    final pay = NumFmt.parse(_revPayment.text);
    final n = NumFmt.parse(_revMonths.text).round();
    if (p <= 0 || pay <= 0 || n <= 0) {
      setState(() {
        _discoveredRate = null;
        _revMessage = 'مبلغ وام، قسط ماهانه و تعداد اقساط را درست وارد کنید.';
      });
      return;
    }
    if (pay * n < p) {
      setState(() {
        _discoveredRate = null;
        _revMessage =
            'جمع اقساط از مبلغ وام کمتر است؛ با این اعداد نرخ معنادار نیست.';
      });
      return;
    }
    final rate = FinanceLogic.loanRateFromPayment(
      principal: p,
      monthlyPayment: pay,
      months: n,
    );
    setState(() {
      if (rate == null) {
        _discoveredRate = null;
        _revMessage = 'محاسبه ممکن نشد؛ اعداد را بررسی کنید.';
      } else {
        _discoveredRate = rate;
        _revMessage = null;
      }
    });
  }

  void _invalidateResult() {
    if (_result == null && _message == null && _schedule.isEmpty) return;
    if (!mounted) return;
    setState(() {
      _result = null;
      _schedule = const [];
      _message = null;
    });
  }

  @override
  void dispose() {
    _principal.dispose();
    _rate.dispose();
    _months.dispose();
    _revPrincipal.dispose();
    _revPayment.dispose();
    _revMonths.dispose();
    super.dispose();
  }

  Future<void> _addTrackedLoan() async {
    // remDays/remHour در دیالوگ محلی تعریف می‌شوند
    final titleC = TextEditingController();
    final amountC = TextEditingController();
    final payC = TextEditingController();
    final monthsC = TextEditingController();
    final dayC = TextEditingController();
    final noteC = TextEditingController();
    final paidAlreadyC = TextEditingController();
    final bankC = TextEditingController();
    var remindDay = true;
    var remindBefore = true;
    final remDays = <int>{0, 1};
    var remHour = 9;
    var autoExpense = false;
    DateTime start = DateTime.now();

    Future<bool> confirmLeave() async {
      final dirty = titleC.text.trim().isNotEmpty ||
          amountC.text.trim().isNotEmpty ||
          payC.text.trim().isNotEmpty ||
          monthsC.text.trim().isNotEmpty ||
          bankC.text.trim().isNotEmpty ||
          noteC.text.trim().isNotEmpty;
      if (!dirty) return true;
      final r = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('خروج از فرم؟',
              style: TextStyle(fontFamily: 'Vazirmatn')),
          content: const Text(
            'اطلاعات واردشده ذخیره نشده. خارج شوید؟',
            style: TextStyle(fontFamily: 'Vazirmatn'),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: const Text('ماندن',
                    style: TextStyle(fontFamily: 'Vazirmatn'))),
            FilledButton(
                onPressed: () => Navigator.pop(d, true),
                child: const Text('خروج',
                    style: TextStyle(fontFamily: 'Vazirmatn'))),
          ],
        ),
      );
      return r == true;
    }

    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(builder: (ctx, setL) {
          final j = Jalali.fromDateTime(start);
          return PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) async {
              if (didPop) return;
              if (await confirmLeave()) {
                if (ctx.mounted) Navigator.pop(ctx, false);
              }
            },
            child: Padding(
            padding: EdgeInsets.fromLTRB(
                16, 16, 16, 16 + MediaQuery.of(ctx).viewInsets.bottom),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'ثبت تسهیلات برای پیگیری',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontWeight: FontWeight.w800,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: titleC,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontFamily: 'Vazirmatn'),
                    decoration: const InputDecoration(
                      labelText: 'عنوان (مثلاً وام بانک ملی)',
                      labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: bankC,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontFamily: 'Vazirmatn'),
                    onChanged: (_) => setL(() {}),
                    decoration: InputDecoration(
                      labelText: 'نام بانک (اختیاری)',
                      labelStyle: const TextStyle(fontFamily: 'Vazirmatn'),
                      border: const OutlineInputBorder(),
                      prefixIcon: Padding(
                        padding: const EdgeInsets.all(10),
                        child: BankVisual.logo(bankC.text, size: 28),
                      ),
                      prefixIconConstraints:
                          const BoxConstraints(minWidth: 48, minHeight: 40),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: amountC,
                    textAlign: TextAlign.center,
                    keyboardType: TextInputType.number,
                    inputFormatters: [GroupedNumberFormatter()],
                    style: const TextStyle(fontFamily: 'Vazirmatn'),
                    decoration: InputDecoration(
                      labelText: 'مبلغ کل وام (${_moneyUnit()})',
                      labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: payC,
                    textAlign: TextAlign.center,
                    keyboardType: TextInputType.number,
                    inputFormatters: [GroupedNumberFormatter()],
                    style: const TextStyle(fontFamily: 'Vazirmatn'),
                    decoration: InputDecoration(
                      labelText: 'قسط هر ماه (${_moneyUnit()})',
                      labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: monthsC,
                          textAlign: TextAlign.center,
                          keyboardType: TextInputType.number,
                          style: const TextStyle(fontFamily: 'Vazirmatn'),
                          decoration: const InputDecoration(
                            labelText: 'تعداد اقساط',
                            labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: dayC,
                          textAlign: TextAlign.center,
                          keyboardType: TextInputType.number,
                          style: const TextStyle(fontFamily: 'Vazirmatn'),
                          decoration: const InputDecoration(
                            labelText: 'روز پرداخت (۱–۳۱)',
                            labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                    ],
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      'شروع از: ${j.day} ${j.monthName} ${j.year}',
                      style: const TextStyle(fontFamily: 'Vazirmatn'),
                    ),
                    trailing: TextButton(
                      child: const Text('تاریخ',
                          style: TextStyle(fontFamily: 'Vazirmatn')),
                      onPressed: () async {
                        final p = await showJalaliDatePicker(
                            context: ctx, initial: j);
                        if (p != null) setL(() => start = p.toDateTime());
                      },
                    ),
                  ),
                  TextField(
                    controller: noteC,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    style: const TextStyle(fontFamily: 'Vazirmatn'),
                    decoration: const InputDecoration(
                      labelText: 'یادداشت (اختیاری)',
                      labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: paidAlreadyC,
                    textAlign: TextAlign.center,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(fontFamily: 'Vazirmatn'),
                    decoration: const InputDecoration(
                      labelText: 'چند قسط قبلاً پرداخت شده؟',
                      helperText: 'اگر از قبل وام گرفته‌اید، تعداد اقساط پرداخت‌شده را بنویسید',
                      helperStyle: TextStyle(fontFamily: 'Vazirmatn', fontSize: 11),
                      labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('ثبت خودکار اقساط در هزینه‌ها',
                        style: TextStyle(fontFamily: 'Vazirmatn')),
                    subtitle: const Text(
                      'با علامت «پرداخت شد»، هزینه هم ثبت شود',
                      style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 11),
                    ),
                    value: autoExpense,
                    onChanged: (v) => setL(() => autoExpense = v),
                  ),
                  const Text('آلارم قسط (اعلان سیستم)',
                      style: TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final d in [0, 1, 3, 7])
                        FilterChip(
                          label: Text(
                            d == 0
                                ? 'همان روز'
                                : d == 1
                                    ? '۱ روز قبل'
                                    : '$d روز قبل',
                            style: const TextStyle(fontFamily: 'Vazirmatn'),
                          ),
                          selected: remDays.contains(d),
                          onSelected: (sel) => setL(() {
                            if (sel) {
                              remDays.add(d);
                            } else {
                              remDays.remove(d);
                            }
                            remindDay = remDays.contains(0);
                            remindBefore = remDays.contains(1);
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const Text('ساعت آلارم:',
                          style: TextStyle(fontFamily: 'Vazirmatn')),
                      const SizedBox(width: 12),
                      DropdownButton<int>(
                        value: remHour,
                        items: [
                          for (var h = 7; h <= 22; h++)
                            DropdownMenuItem(
                              value: h,
                              child: Text(
                                '${h.toString().padLeft(2, '0')}:00',
                                style: const TextStyle(fontFamily: 'Vazirmatn'),
                              ),
                            ),
                        ],
                        onChanged: (v) {
                          if (v != null) setL(() => remHour = v);
                        },
                      ),
                    ],
                  ),
                  Text(
                    'اعلان واقعی گوشی در ساعت انتخاب‌شده (نیاز به مجوز اعلان).',
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 11,
                      color: Theme.of(ctx)
                          .colorScheme
                          .onSurface
                          .withValues(alpha: 0.5),
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('ذخیره و افزودن به تقویم',
                        style: TextStyle(fontFamily: 'Vazirmatn')),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: () async {
                      if (await confirmLeave()) {
                        if (ctx.mounted) Navigator.pop(ctx, false);
                      }
                    },
                    child: const Text('انصراف',
                        style: TextStyle(fontFamily: 'Vazirmatn')),
                  ),
                ],
              ),
            ),
            ),
          );
        });
      },
    );

    if (ok != true) {
      titleC.dispose();
      amountC.dispose();
      payC.dispose();
      monthsC.dispose();
      dayC.dispose();
      noteC.dispose();
      paidAlreadyC.dispose();
      bankC.dispose();
      return;
    }

    final title = titleC.text.trim().isEmpty
        ? 'قسط وام'
        : titleC.text.trim();
    final amount = CurrencyProvider.bound?.fromInput(NumFmt.parse(amountC.text)) ??
        NumFmt.parse(amountC.text);
    final pay = CurrencyProvider.bound?.fromInput(NumFmt.parse(payC.text)) ??
        NumFmt.parse(payC.text);
    final monthsRaw = NumFmt.parse(monthsC.text).round();
    final dayRaw = NumFmt.parse(dayC.text).round();
    final months = (monthsRaw <= 0 ? 12 : monthsRaw).clamp(1, 600);
    final day = (dayRaw <= 0 ? 1 : dayRaw).clamp(1, 31);
    final note = noteC.text.trim().isEmpty ? null : noteC.text.trim();
    final paidAlready =
        NumFmt.parse(paidAlreadyC.text).round().clamp(0, 600);
    titleC.dispose();
    amountC.dispose();
    payC.dispose();
    monthsC.dispose();
    dayC.dispose();
    noteC.dispose();
    paidAlreadyC.dispose();
    final bankName = bankC.text.trim();
    bankC.dispose();

    if (amount <= 0 || pay <= 0) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('مبلغ و قسط را درست وارد کنید',
            style: TextStyle(fontFamily: 'Vazirmatn')),
      ));
      return;
    }

    final rate = _rateFor(amount, pay, months);

    final paidSet = <int>{
      for (var i = 0; i < paidAlready.clamp(0, months); i++) i,
    };
    final loan = _TrackedLoan(
      id: 'loan_${DateTime.now().millisecondsSinceEpoch}',
      title: title,
      principal: amount,
      monthlyPayment: pay,
      months: months,
      paymentDay: day,
      start: start,
      ratePercent: rate,
      remindSameDay: remindDay,
      remindDayBefore: remindBefore,
      reminderDays: remDays.toList()..sort(),
      reminderHour: remHour,
      note: note,
      paidIndices: paidSet,
      autoAddExpenses: autoExpense,
      bankName: bankName.isEmpty ? null : bankName,
    );

    var calCount = 0;
    String? calErr;
    try {
      calCount = await _syncLoanToCalendar(loan);
    } catch (e) {
      calErr = '$e';
    }

    setState(() => _loans.add(loan));
    await _saveLoans();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(
        calErr == null
            ? 'ثبت شد · $calCount رویداد به تقویم اضافه شد'
            : 'وام ذخیره شد؛ خطای تقویم: $calErr',
        style: const TextStyle(fontFamily: 'Vazirmatn'),
      ),
      duration: const Duration(seconds: 4),
    ));
  }

  Future<void> _editTrackedLoan(_TrackedLoan existing) async {
    final titleC = TextEditingController(text: existing.title);
    final amountC = TextEditingController(
        text: CurrencyProvider.bound?.formatAmount(existing.principal) ??
            NumFmt.format(existing.principal.round()));
    final payC = TextEditingController(
        text: CurrencyProvider.bound?.formatAmount(existing.monthlyPayment) ??
            NumFmt.format(existing.monthlyPayment.round()));
    final monthsC = TextEditingController(text: '${existing.months}');
    final dayC = TextEditingController(text: '${existing.paymentDay}');
    final paidAlreadyC =
        TextEditingController(text: '${existing.paidCount}');
    final bankC = TextEditingController(text: existing.bankName ?? '');
    var remindDay = existing.remindSameDay;
    var remindBefore = existing.remindDayBefore;
    final remDays = <int>{
      ...existing.reminderDays,
      if (existing.remindSameDay) 0,
      if (existing.remindDayBefore) 1,
    };
    var remHour = existing.reminderHour.clamp(7, 22);
    var autoExpense = existing.autoAddExpenses;
    var start = existing.start;

    Future<bool> confirmLeave() async {
      final r = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('خروج از ویرایش؟',
              style: TextStyle(fontFamily: 'Vazirmatn')),
          content: const Text(
            'تغییرات ذخیره نشده‌اند. خارج شوید؟',
            style: TextStyle(fontFamily: 'Vazirmatn'),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: const Text('ماندن',
                    style: TextStyle(fontFamily: 'Vazirmatn'))),
            FilledButton(
                onPressed: () => Navigator.pop(d, true),
                child: const Text('خروج',
                    style: TextStyle(fontFamily: 'Vazirmatn'))),
          ],
        ),
      );
      return r == true;
    }

    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(builder: (ctx, setL) {
          final jStart = Jalali.fromDateTime(start);
          return PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) async {
              if (didPop) return;
              if (await confirmLeave()) {
                if (ctx.mounted) Navigator.pop(ctx, false);
              }
            },
            child: Padding(
            padding: EdgeInsets.fromLTRB(
                16, 16, 16, 16 + MediaQuery.of(ctx).viewInsets.bottom),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('ویرایش تسهیلات',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontWeight: FontWeight.w800,
                          fontSize: 16)),
                  const SizedBox(height: 12),
                  TextField(
                    controller: titleC,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontFamily: 'Vazirmatn'),
                    decoration: const InputDecoration(
                        labelText: 'عنوان', border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: bankC,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontFamily: 'Vazirmatn'),
                    onChanged: (_) => setL(() {}),
                    decoration: InputDecoration(
                      labelText: 'نام بانک (اختیاری)',
                      labelStyle: const TextStyle(fontFamily: 'Vazirmatn'),
                      border: const OutlineInputBorder(),
                      prefixIcon: Padding(
                        padding: const EdgeInsets.all(10),
                        child: BankVisual.logo(bankC.text, size: 28),
                      ),
                      prefixIconConstraints:
                          const BoxConstraints(minWidth: 48, minHeight: 40),
                    ),
                  ),
                  const SizedBox(height: 10),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      'تاریخ شروع / اولین قسط: ${jStart.day} ${jStart.monthName} ${jStart.year}',
                      style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 14),
                    ),
                    subtitle: const Text(
                      'با تغییر تاریخ، اقساط بعدی بر اساس آن جابه‌جا می‌شوند',
                      style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 11),
                    ),
                    trailing: TextButton(
                      child: const Text('تغییر',
                          style: TextStyle(fontFamily: 'Vazirmatn')),
                      onPressed: () async {
                        final p = await showJalaliDatePicker(
                            context: ctx, initial: jStart);
                        if (p != null) setL(() => start = p.toDateTime());
                      },
                    ),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: amountC,
                    textAlign: TextAlign.center,
                    keyboardType: TextInputType.number,
                    inputFormatters: [GroupedNumberFormatter()],
                    style: const TextStyle(fontFamily: 'Vazirmatn'),
                    decoration: InputDecoration(
                        labelText: 'مبلغ کل وام (${_moneyUnit()})',
                        border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: payC,
                    textAlign: TextAlign.center,
                    keyboardType: TextInputType.number,
                    inputFormatters: [GroupedNumberFormatter()],
                    style: const TextStyle(fontFamily: 'Vazirmatn'),
                    decoration: InputDecoration(
                        labelText: 'قسط هر ماه (${_moneyUnit()})',
                        border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(
                        child: TextField(
                      controller: monthsC,
                      textAlign: TextAlign.center,
                      keyboardType: TextInputType.number,
                      style: const TextStyle(fontFamily: 'Vazirmatn'),
                      decoration: const InputDecoration(
                          labelText: 'تعداد اقساط',
                          border: OutlineInputBorder()),
                    )),
                    const SizedBox(width: 8),
                    Expanded(
                        child: TextField(
                      controller: dayC,
                      textAlign: TextAlign.center,
                      keyboardType: TextInputType.number,
                      style: const TextStyle(fontFamily: 'Vazirmatn'),
                      decoration: const InputDecoration(
                          labelText: 'روز پرداخت',
                          border: OutlineInputBorder()),
                    )),
                  ]),
                  const SizedBox(height: 10),
                  TextField(
                    controller: paidAlreadyC,
                    textAlign: TextAlign.center,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(fontFamily: 'Vazirmatn'),
                    decoration: const InputDecoration(
                      labelText: 'تعداد اقساط پرداخت‌شده',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('ثبت خودکار در هزینه‌ها',
                        style: TextStyle(fontFamily: 'Vazirmatn')),
                    value: autoExpense,
                    onChanged: (v) => setL(() => autoExpense = v),
                  ),
                  const Text('آلارم قسط (اعلان سیستم)',
                      style: TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final d in [0, 1, 3, 7])
                        FilterChip(
                          label: Text(
                            d == 0
                                ? 'همان روز'
                                : d == 1
                                    ? '۱ روز قبل'
                                    : '$d روز قبل',
                            style: const TextStyle(fontFamily: 'Vazirmatn'),
                          ),
                          selected: remDays.contains(d),
                          onSelected: (sel) => setL(() {
                            if (sel) {
                              remDays.add(d);
                            } else {
                              remDays.remove(d);
                            }
                            remindDay = remDays.contains(0);
                            remindBefore = remDays.contains(1);
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const Text('ساعت آلارم:',
                          style: TextStyle(fontFamily: 'Vazirmatn')),
                      const SizedBox(width: 12),
                      DropdownButton<int>(
                        value: remHour,
                        items: [
                          for (var h = 7; h <= 22; h++)
                            DropdownMenuItem(
                              value: h,
                              child: Text(
                                '${h.toString().padLeft(2, '0')}:00',
                                style:
                                    const TextStyle(fontFamily: 'Vazirmatn'),
                              ),
                            ),
                        ],
                        onChanged: (v) {
                          if (v != null) setL(() => remHour = v);
                        },
                      ),
                    ],
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('ذخیره تغییرات',
                        style: TextStyle(fontFamily: 'Vazirmatn')),
                  ),
                  TextButton(
                    onPressed: () async {
                      if (await confirmLeave()) {
                        if (ctx.mounted) Navigator.pop(ctx, false);
                      }
                    },
                    child: const Text('انصراف',
                        style: TextStyle(fontFamily: 'Vazirmatn')),
                  ),
                ],
              ),
            ),
            ),
          );
        });
      },
    );

    if (ok != true) {
      titleC.dispose();
      amountC.dispose();
      payC.dispose();
      monthsC.dispose();
      dayC.dispose();
      paidAlreadyC.dispose();
      bankC.dispose();
      return;
    }
    final amount = CurrencyProvider.bound?.fromInput(NumFmt.parse(amountC.text)) ??
        NumFmt.parse(amountC.text);
    final pay = CurrencyProvider.bound?.fromInput(NumFmt.parse(payC.text)) ??
        NumFmt.parse(payC.text);
    final months = NumFmt.parse(monthsC.text).round().clamp(1, 600);
    final day = NumFmt.parse(dayC.text).round().clamp(1, 31);
    final paidN =
        NumFmt.parse(paidAlreadyC.text).round().clamp(0, months);
    final title =
        titleC.text.trim().isEmpty ? existing.title : titleC.text.trim();
    titleC.dispose();
    amountC.dispose();
    payC.dispose();
    monthsC.dispose();
    dayC.dispose();
    paidAlreadyC.dispose();
    final bankName = bankC.text.trim();
    bankC.dispose();

    final p = amount > 0 ? amount : existing.principal;
    final pm = pay > 0 ? pay : existing.monthlyPayment;
    final paidSet = <int>{for (var i = 0; i < paidN; i++) i};
    final updated = _TrackedLoan(
      id: existing.id,
      title: title,
      principal: p,
      monthlyPayment: pm,
      months: months,
      paymentDay: day,
      start: start,
      ratePercent: _rateFor(p, pm, months),
      remindSameDay: remindDay,
      remindDayBefore: remindBefore,
      reminderDays: remDays.toList()..sort(),
      reminderHour: remHour,
      paidIndices: paidSet,
      note: existing.note,
      autoAddExpenses: autoExpense,
      bankName: bankName.isEmpty ? null : bankName,
    );
    var calCount = 0;
    try {
      calCount = await _syncLoanToCalendar(updated);
    } catch (_) {}
    final idx = _loans.indexWhere((e) => e.id == existing.id);
    if (idx >= 0) setState(() => _loans[idx] = updated);
    await _saveLoans();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('به‌روز شد · $calCount رویداد تقویم',
          style: const TextStyle(fontFamily: 'Vazirmatn')),
    ));
  }

  @override
  Widget build(BuildContext context) {
    // تا با تغییر تومان/ریال کارت‌ها و داشبورد تازه شوند
    context.watch<CurrencyProvider>();
    final scheme = Theme.of(context).colorScheme;

    Widget sectionTitle(String text) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(
          text,
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        Center(
          child: SegmentedButton<int>(
            segments: const [
              ButtonSegment(
                  value: 0,
                  label: Text('محاسبه قسط',
                      style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 11))),
              ButtonSegment(
                  value: 1,
                  label: Text('نرخ واقعی',
                      style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 11))),
              ButtonSegment(
                  value: 2,
                  label: Text('وام‌های من',
                      style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 11))),
            ],
            selected: {_mode},
            onSelectionChanged: (s) => setState(() => _mode = s.first),
          ),
        ),
        const SizedBox(height: 16),
        if (_mode == 0) ..._buildInstallment(scheme, sectionTitle),
        if (_mode == 1) ..._buildDiscoverRate(scheme, sectionTitle),
        if (_mode == 2) ..._buildMyLoans(scheme, sectionTitle),
      ],
    );
  }

  List<Widget> _buildInstallment(
      ColorScheme scheme, Widget Function(String) sectionTitle) {
    final hasResult = _result != null &&
        NumFmt.parse(_principal.text) > 0 &&
        NumFmt.parse(_months.text) > 0;
    return [
      Text(
        'با دانستن مبلغ وام، نرخ سود و مدت، قسط ماهانه و جدول بازپرداخت را ببینید.',
        style: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: 12.5,
          height: 1.45,
          color: scheme.onSurface.withValues(alpha: 0.55),
        ),
      ),
      const SizedBox(height: 16),
      sectionTitle('اطلاعات وام'),
      _field(_principal, 'مبلغ وام (${_moneyUnit()})', Icons.payments_outlined,
          onChanged: (_) => _invalidateResult()),
      const SizedBox(height: 12),
      _field(_rate, 'نرخ سود سالانه (%)', Icons.percent,
          onChanged: (_) => _invalidateResult()),
      const SizedBox(height: 12),
      _field(_months, 'مدت بازپرداخت (ماه)', Icons.calendar_today_outlined,
          integer: true, onChanged: (_) => _invalidateResult()),
      const SizedBox(height: 20),
      FilledButton.icon(
        onPressed: _calc,
        icon: const Icon(Icons.calculate_outlined),
        label: const Text('محاسبه قسط',
            style: TextStyle(fontFamily: 'Vazirmatn')),
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(50),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      if (_message != null) ...[
        const SizedBox(height: 12),
        Text(
          _message!,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 13,
            color: scheme.error,
          ),
        ),
      ],
      if (hasResult) ...[
        const SizedBox(height: 20),
        sectionTitle('نتیجه'),
        Card(
          elevation: 0,
          color: scheme.primaryContainer.withValues(alpha: 0.35),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Text('قسط ماهانه',
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 13,
                      color: scheme.onSurface.withValues(alpha: 0.6),
                    )),
                const SizedBox(height: 6),
                Text(
                  _moneyAmount(_result!['installment']!),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 28,
                    fontWeight: FontWeight.w900,
                    color: scheme.primary,
                  ),
                ),
                Text(
                      _moneyUnit(),
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 12,
                      color: scheme.onSurface.withValues(alpha: 0.5),
                    )),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    children: [
                      Text('مجموع پرداختی',
                          style: TextStyle(
                              fontFamily: 'Vazirmatn',
                              fontSize: 11,
                              color: scheme.onSurface.withValues(alpha: 0.55))),
                      const SizedBox(height: 4),
                      Text(_moneyAmount(_result!['total']!),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              fontFamily: 'Vazirmatn',
                              fontWeight: FontWeight.w800,
                              fontSize: 15)),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    children: [
                      Text('کل سود',
                          style: TextStyle(
                              fontFamily: 'Vazirmatn',
                              fontSize: 11,
                              color: scheme.onSurface.withValues(alpha: 0.55))),
                      const SizedBox(height: 4),
                      Text(_moneyAmount(_result!['interest']!),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              fontFamily: 'Vazirmatn',
                              fontWeight: FontWeight.w800,
                              fontSize: 15)),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
        if (_schedule.isNotEmpty) ...[
          const SizedBox(height: 16),
          sectionTitle('جدول اقساط'),
          Card(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Row(
                    children: [
                      _schedHead(context, 'ماه', flex: 1),
                      _schedHead(context, 'قسط', flex: 3),
                      _schedHead(context, 'سود', flex: 3),
                      _schedHead(context, 'اصل', flex: 3),
                      _schedHead(context, 'مانده', flex: 3),
                    ],
                  ),
                ),
                const Divider(height: 1),
                for (var i = 0; i < _schedule.length; i++)
                  ColoredBox(
                    color: i.isEven
                        ? scheme.surfaceContainerHighest.withValues(alpha: 0.35)
                        : scheme.surface.withValues(alpha: 0.0),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      child: Row(
                        children: [
                          _schedCell(
                            context,
                            _schedule[i]['month']!.round().toString(),
                            flex: 1,
                            bold: true,
                          ),
                          _schedCell(
                            context,
                            _moneyAmount(_schedule[i]['payment']!),
                            flex: 3,
                          ),
                          _schedCell(
                            context,
                            _moneyAmount(_schedule[i]['interest']!),
                            flex: 3,
                          ),
                          _schedCell(
                            context,
                            _moneyAmount(_schedule[i]['principal']!),
                            flex: 3,
                          ),
                          _schedCell(
                            context,
                            _moneyAmount(_schedule[i]['balance']!),
                            flex: 3,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    ];
  }

  List<Widget> _buildDiscoverRate(
      ColorScheme scheme, Widget Function(String) sectionTitle) {
    return [
      Text(
        'اگر مبلغ وام، قسط ماهانه و تعداد اقساط را می‌دانید، نرخ سود تقریبی سالانه را پیدا کنید.',
        style: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: 12.5,
          height: 1.45,
          color: scheme.onSurface.withValues(alpha: 0.55),
        ),
      ),
      const SizedBox(height: 16),
      sectionTitle('اعدادی که دارید'),
      _field(_revPrincipal, 'مبلغ وام دریافتی (${_moneyUnit()})', Icons.payments_outlined),
      const SizedBox(height: 12),
      _field(_revPayment, 'قسط هر ماه (${_moneyUnit()})', Icons.price_change_outlined),
      const SizedBox(height: 12),
      _field(_revMonths, 'تعداد ماه‌های بازپرداخت', Icons.calendar_month_outlined,
          integer: true),
      const SizedBox(height: 20),
      FilledButton.icon(
        onPressed: _calcRate,
        icon: const Icon(Icons.search_rounded),
        label: const Text('محاسبه نرخ سود',
            style: TextStyle(fontFamily: 'Vazirmatn')),
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(50),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      if (_revMessage != null) ...[
        const SizedBox(height: 12),
        Text(_revMessage!,
            textAlign: TextAlign.center,
            style: TextStyle(
                fontFamily: 'Vazirmatn', fontSize: 13, color: scheme.error)),
      ],
      if (_discoveredRate != null) ...[
        const SizedBox(height: 20),
        Card(
          elevation: 0,
          color: scheme.tertiaryContainer.withValues(alpha: 0.4),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              children: [
                Text('نرخ سود تقریبی سالانه',
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 13,
                      color: scheme.onSurface.withValues(alpha: 0.6),
                    )),
                const SizedBox(height: 8),
                Text(
                  '${_discoveredRate!.toStringAsFixed(2)}٪',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 32,
                    fontWeight: FontWeight.w900,
                    color: scheme.tertiary,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'بر اساس قسط ثابت ماهانه؛ ممکن است با نرخ اعلامی بانک کمی فرق داشته باشد.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 11.5,
                    height: 1.4,
                    color: scheme.onSurface.withValues(alpha: 0.5),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ];
  }

  List<Widget> _buildMyLoans(
      ColorScheme scheme, Widget Function(String) sectionTitle) {
    final monthDue = _thisMonthInstallmentsDue;
    final monthPaid = _thisMonthInstallmentsPaid;
    final monthTotal = _thisMonthInstallmentsTotal; // باقی‌مانده
    final overdueCount = _overdueInstallmentCount;
    final overdueAmount = _overdueInstallmentAmount;
    final jNow = Jalali.fromDateTime(DateTime.now());
    final sortedLoans = [..._loans]
      ..sort((a, b) {
        // پرداخت‌نشده‌های باقی‌مانده اول
        final aLeft = a.remainingCount;
        final bLeft = b.remainingCount;
        final aDone = aLeft <= 0;
        final bDone = bLeft <= 0;
        if (aDone != bDone) return aDone ? 1 : -1;
        // قسط این ماه پرداخت‌نشده اول‌تر
        final aIdx = a.installmentIndexForJalaliMonth(jNow);
        final bIdx = b.installmentIndexForJalaliMonth(jNow);
        final aUnpaidMonth =
            aIdx != null && !a.isPaid(aIdx);
        final bUnpaidMonth =
            bIdx != null && !b.isPaid(bIdx);
        if (aUnpaidMonth != bUnpaidMonth) {
          return aUnpaidMonth ? -1 : 1;
        }
        // بعد بر اساس نزدیک‌ترین سررسید پرداخت‌نشده
        DateTime? nextDue(_TrackedLoan L) {
          for (var i = 0; i < L.months; i++) {
            if (!L.isPaid(i)) return L.dueDateForIndex(i);
          }
          return null;
        }
        final ad = nextDue(a);
        final bd = nextDue(b);
        if (ad != null && bd != null) return ad.compareTo(bd);
        if (ad != null) return -1;
        if (bd != null) return 1;
        return a.paymentDay.compareTo(b.paymentDay);
      });
    // آمار کلی
    final totalPrincipal =
        _loans.fold<double>(0, (s, e) => s + e.principal);
    final totalPaid =
        _loans.fold<double>(0, (s, e) => s + e.paidAmount);
    final totalRemain =
        _loans.fold<double>(0, (s, e) => s + e.remainingToPay);
    final totalInterest =
        _loans.fold<double>(0, (s, e) => s + e.totalInterest);
    final activeCount = _loans.where((e) => e.remainingCount > 0).length;
    final doneCount = _loans.where((e) => e.remainingCount == 0).length;

    // نزدیک‌ترین سررسید پرداخت‌نشده
    DateTime? nearestNextDue;
    for (final loan in _loans) {
      for (var i = 0; i < loan.months; i++) {
        if (loan.isPaid(i)) continue;
        final d = loan.dueDateForIndex(i);
        final dayOnly = DateTime(d.year, d.month, d.day);
        if (nearestNextDue == null || dayOnly.isBefore(nearestNextDue)) {
          nearestNextDue = dayOnly;
        }
      }
    }
    String? nearestNextLabel;
    if (nearestNextDue != null) {
      final nj = Jalali.fromDateTime(nearestNextDue);
      nearestNextLabel = '${nj.day} ${nj.monthName} ${nj.year}';
    }

    return [
      if (_loans.isNotEmpty) ...[
        // —— داشبورد آمار ——
        Row(
          children: [
            Expanded(
              child: _dashMini(
                scheme,
                icon: Icons.folder_open_outlined,
                label: 'تعداد',
                value: '${_loans.length}',
                bg: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _dashMini(
                scheme,
                icon: Icons.play_circle_outline,
                label: 'فعال',
                value: '$activeCount',
                bg: const Color(0xFFE3F2FD),
                accent: const Color(0xFF1565C0),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _dashMini(
                scheme,
                icon: Icons.verified_outlined,
                label: 'تسویه',
                value: '$doneCount',
                bg: const Color(0xFFE8F5E9),
                accent: const Color(0xFF2E7D32),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        // مانده کل — برجسته
        _dashBig(
          scheme,
          icon: Icons.account_balance_wallet_outlined,
          label: 'مانده کلی اقساط',
          amount: totalRemain,
          bg: const Color(0xFFFFF3E0),
          accent: const Color(0xFFE65100),
          emphasize: true,
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _dashBig(
                scheme,
                icon: Icons.savings_outlined,
                label: 'مجموع اصل تسهیلات',
                amount: totalPrincipal,
                bg: scheme.primaryContainer.withValues(alpha: 0.35),
                accent: scheme.primary,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _dashBig(
                scheme,
                icon: Icons.trending_up,
                label: 'مجموع سود تسهیلات',
                amount: totalInterest,
                bg: const Color(0xFFF3E5F5),
                accent: const Color(0xFF7B1FA2),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _dashBig(
          scheme,
          icon: Icons.check_circle_outline,
          label: 'پرداخت‌شده تاکنون',
          amount: totalPaid,
          bg: const Color(0xFFE8F5E9),
          accent: const Color(0xFF2E7D32),
        ),
        const SizedBox(height: 12),
      ] else
        Text(
          'تسهیلات را ثبت کنید تا اقساط در تقویم بیاید و آمار کلی را ببینید.',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 12.5,
            height: 1.45,
            color: scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
      const SizedBox(height: 4),
      // —— اقساط این ماه: جمع / پرداخت‌شده / باقی‌مانده ——
      Builder(builder: (context) {
        final due = monthDue;
        final paid = monthPaid;
        final remain = monthTotal;
        final allClear = due > 0 && remain <= 0;
        final accent = allClear
            ? const Color(0xFF2E7D32)
            : const Color(0xFFE65100);
        final bg = allClear
            ? const Color(0xFFE8F5E9)
            : const Color(0xFFFFF8E1);
        Widget line(String label, String value, {bool bold = false, Color? valueColor}) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: bold ? 14 : 13,
                      fontWeight: bold ? FontWeight.w800 : FontWeight.w500,
                      color: scheme.onSurface.withValues(alpha: bold ? 0.9 : 0.65),
                    ),
                  ),
                ),
                Text(
                  value,
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: bold ? 18 : 14,
                    fontWeight: bold ? FontWeight.w900 : FontWeight.w700,
                    color: valueColor ?? (bold ? accent : scheme.onSurface),
                  ),
                ),
              ],
            ),
          );
        }
        return Card(
          elevation: 0,
          color: bg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: accent.withValues(alpha: 0.18)),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: due <= 0
                ? Column(
                    children: [
                      Icon(Icons.event_busy_outlined,
                          color: scheme.onSurface.withValues(alpha: 0.35),
                          size: 28),
                      const SizedBox(height: 8),
                      Text(
                        'این ماه قسطی در سررسید نیست',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface.withValues(alpha: 0.55),
                        ),
                      ),
                      if (nearestNextLabel != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          'نزدیک‌ترین قسط: $nearestNextLabel',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontFamily: 'Vazirmatn',
                            fontSize: 12.5,
                            color: scheme.onSurface.withValues(alpha: 0.45),
                          ),
                        ),
                      ],
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: accent.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(Icons.calendar_month_rounded,
                                size: 20, color: accent),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'اقساط این ماه',
                              style: TextStyle(
                                fontFamily: 'Vazirmatn',
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                                color: accent,
                              ),
                            ),
                          ),
                          if (allClear)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: const Color(0xFF2E7D32)
                                    .withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: const Text(
                                'تسویه شد',
                                style: TextStyle(
                                  fontFamily: 'Vazirmatn',
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFF2E7D32),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      line('مجموع اقساط این ماه', _money(due)),
                      line('پرداخت‌شده تاکنون', _money(paid),
                          valueColor: const Color(0xFF2E7D32)),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Divider(
                          height: 1,
                          color: accent.withValues(alpha: 0.2),
                        ),
                      ),
                      line(
                        'باقی‌مانده این ماه',
                        _money(remain),
                        bold: true,
                        valueColor: remain > 0
                            ? const Color(0xFFE65100)
                            : const Color(0xFF2E7D32),
                      ),
                      if (allClear && nearestNextLabel != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          'نزدیک‌ترین قسط بعدی: $nearestNextLabel',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontFamily: 'Vazirmatn',
                            fontSize: 12,
                            color: scheme.onSurface.withValues(alpha: 0.5),
                          ),
                        ),
                      ],
                    ],
                  ),
          ),
        );
      }),

      // —— اقساط معوق (سررسید گذشته و پرداخت‌نشده) ——
      if (overdueCount > 0) ...[
        const SizedBox(height: 10),
        Card(
          elevation: 0,
          color: const Color(0xFFFFEBEE),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: const Color(0xFFC62828).withValues(alpha: 0.25)),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: const Color(0xFFC62828).withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(Icons.warning_amber_rounded,
                          color: Color(0xFFC62828), size: 22),
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'اقساط معوق',
                        style: TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontWeight: FontWeight.w900,
                          fontSize: 15,
                          color: Color(0xFFB71C1C),
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0xFFC62828).withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        '$overdueCount قسط',
                        style: const TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontWeight: FontWeight.w800,
                          fontSize: 12,
                          color: Color(0xFFC62828),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  _money(overdueAmount),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontWeight: FontWeight.w900,
                    fontSize: 22,
                    color: Color(0xFFC62828),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'مبلغ اقساطی که سررسیدشان گذشته و هنوز پرداخت نشده',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 12,
                    color: scheme.onSurface.withValues(alpha: 0.55),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],

      if (_duesNext7Days.isNotEmpty) ...[
        Card(
          elevation: 0,
          color: scheme.errorContainer.withValues(alpha: 0.35),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.notification_important_outlined,
                        color: scheme.error, size: 20),
                    const SizedBox(width: 8),
                    Text(
                      'یادآوری ۷ روز آینده',
                      style: TextStyle(
                        fontFamily: 'Vazirmatn',
                        fontWeight: FontWeight.w800,
                        color: scheme.error,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final d in _duesNext7Days.take(6))
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '• ${d['label']} — ${_moneyAmount((d['amount'] as double))}',
                      style: const TextStyle(
                          fontFamily: 'Vazirmatn', fontSize: 12.5),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
      ],
      if (_upcomingDues.isNotEmpty) ...[
        const SizedBox(height: 10),
        Card(
          elevation: 0,
          color: scheme.tertiaryContainer.withValues(alpha: 0.35),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'سررسید این ماه (پرداخت‌نشده)',
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface.withValues(alpha: 0.75),
                  ),
                ),
                const SizedBox(height: 6),
                for (final u in _upcomingDues)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '• ${u.title}: ${_money(u.monthlyPayment)} (روز ${u.paymentDay})',
                      style: const TextStyle(
                          fontFamily: 'Vazirmatn', fontSize: 13),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
      const SizedBox(height: 14),
      FilledButton.icon(
        onPressed: _addTrackedLoan,
        icon: const Icon(Icons.add_rounded),
        label: const Text('ثبت تسهیلات جدید',
            style: TextStyle(fontFamily: 'Vazirmatn')),
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(50),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      const SizedBox(height: 16),
      if (_loans.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Column(
            children: [
              Icon(Icons.account_balance_outlined,
                  size: 40,
                  color: scheme.onSurface.withValues(alpha: 0.28)),
              const SizedBox(height: 8),
              Text(
                'هنوز تسهیلاتی ثبت نشده',
                style: TextStyle(
                  fontFamily: 'Vazirmatn',
                  color: scheme.onSurface.withValues(alpha: 0.5),
                ),
              ),
            ],
          ),
        )

      else
        for (final loan in sortedLoans)
          Card(
            margin: const EdgeInsets.only(bottom: 12),
            elevation: 0,
            color: loan.remainingCount <= 0
                ? scheme.surfaceContainerHighest.withValues(alpha: 0.35)
                : scheme.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(
                color: scheme.outlineVariant.withValues(alpha: 0.35),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // هدر: عنوان + لوگو + حذف
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      BankVisual.logo(loan.bankName, size: 40),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              loan.title,
                              style: const TextStyle(
                                fontFamily: 'Vazirmatn',
                                fontWeight: FontWeight.w800,
                                fontSize: 15,
                              ),
                            ),
                            if (loan.bankName != null &&
                                loan.bankName!.trim().isNotEmpty)
                              Text(
                                'بانک ${loan.bankName}',
                                style: TextStyle(
                                  fontFamily: 'Vazirmatn',
                                  fontSize: 12,
                                  color: scheme.onSurface
                                      .withValues(alpha: 0.55),
                                ),
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'حذف',
                        visualDensity: VisualDensity.compact,
                        onPressed: () async {
                          final conf = await showDialog<bool>(
                            context: context,
                            builder: (d) => AlertDialog(
                              title: const Text('حذف تسهیلات؟',
                                  style:
                                      TextStyle(fontFamily: 'Vazirmatn')),
                              content: Text(
                                '«${loan.title}» و یادآوری‌های تقویم آن حذف می‌شود. این کار برگشت‌پذیر نیست.',
                                style: const TextStyle(
                                    fontFamily: 'Vazirmatn'),
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () =>
                                      Navigator.pop(d, false),
                                  child: const Text('انصراف',
                                      style: TextStyle(
                                          fontFamily: 'Vazirmatn')),
                                ),
                                FilledButton(
                                  onPressed: () =>
                                      Navigator.pop(d, true),
                                  style: FilledButton.styleFrom(
                                      backgroundColor: Colors.red),
                                  child: const Text('حذف',
                                      style: TextStyle(
                                          fontFamily: 'Vazirmatn')),
                                ),
                              ],
                            ),
                          );
                          if (conf != true) return;
                          await _removeLoanCalendarEvents(loan.id);
                          setState(() => _loans
                              .removeWhere((e) => e.id == loan.id));
                          await _saveLoans();
                        },
                        icon: Icon(Icons.delete_outline,
                            color: Colors.red.shade400, size: 22),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  // دو ستون: قسط ماهانه | مانده
                  Row(
                    children: [
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              vertical: 12, horizontal: 10),
                          decoration: BoxDecoration(
                            color: scheme.primaryContainer
                                .withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Column(
                            children: [
                              Text(
                                'قسط ماهانه',
                                style: TextStyle(
                                  fontFamily: 'Vazirmatn',
                                  fontSize: 11,
                                  color: scheme.onSurface
                                      .withValues(alpha: 0.55),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                _moneyAmount(loan.monthlyPayment),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontFamily: 'Vazirmatn',
                                  fontSize: 18,
                                  fontWeight: FontWeight.w900,
                                  color: scheme.primary,
                                ),
                              ),
                              Text(
                      _moneyUnit(),
                                style: TextStyle(
                                  fontFamily: 'Vazirmatn',
                                  fontSize: 10,
                                  color: scheme.onSurface
                                      .withValues(alpha: 0.45),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              vertical: 12, horizontal: 10),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFF3E0),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Column(
                            children: [
                              Text(
                                'مانده بدهی',
                                style: TextStyle(
                                  fontFamily: 'Vazirmatn',
                                  fontSize: 11,
                                  color: Colors.orange.shade900
                                      .withValues(alpha: 0.7),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                _moneyAmount(loan.remainingToPay),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontFamily: 'Vazirmatn',
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.orange.shade900,
                                ),
                              ),
                              Text(
                      _moneyUnit(),
                                style: TextStyle(
                                  fontFamily: 'Vazirmatn',
                                  fontSize: 10,
                                  color: Colors.orange.shade800
                                      .withValues(alpha: 0.55),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  // چیپ‌ها
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _loanChip(scheme, Icons.payments_outlined,
                          'اصل ${_moneyAmount(loan.principal)}'),
                      _loanChip(scheme, Icons.calendar_today_outlined,
                          'روز ${loan.paymentDay} هر ماه'),
                      _loanChip(scheme, Icons.percent,
                          'نرخ ${_rateLabel(loan.ratePercent)}'),
                      if (loan.note != null && loan.note!.isNotEmpty)
                        _loanChip(scheme, Icons.notes, loan.note!),
                    ],
                  ),
                  const SizedBox(height: 10),
                  // پیشرفت
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Column(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: LinearProgressIndicator(
                            value: loan.progress,
                            minHeight: 8,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Text(
                              'پرداخت ${loan.paidCount} از ${loan.months}',
                              style: TextStyle(
                                fontFamily: 'Vazirmatn',
                                fontSize: 11.5,
                                color: scheme.onSurface
                                    .withValues(alpha: 0.55),
                              ),
                            ),
                            const Spacer(),
                            Text(
                              '${(loan.progress * 100).round()}٪ تسویه',
                              style: TextStyle(
                                fontFamily: 'Vazirmatn',
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: scheme.primary,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  // دکمه پرداخت این ماه
                  Builder(builder: (ctx) {
                    final jNow = Jalali.fromDateTime(DateTime.now());
                    final idx =
                        loan.installmentIndexForJalaliMonth(jNow);
                    if (idx == null) {
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          'این ماه در بازه اقساط نیست',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontFamily: 'Vazirmatn',
                            fontSize: 12,
                            color: scheme.onSurface
                                .withValues(alpha: 0.45),
                          ),
                        ),
                      );
                    }
                    final paid = loan.isPaid(idx);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: paid
                          ? OutlinedButton.icon(
                              onPressed: () =>
                                  _toggleThisMonthPaid(loan),
                              icon: const Icon(Icons.check_circle,
                                  size: 20),
                              label: const Text(
                                'پرداخت شده — برای برگشت بزنید',
                                style:
                                    TextStyle(fontFamily: 'Vazirmatn'),
                              ),
                              style: OutlinedButton.styleFrom(
                                minimumSize:
                                    const Size.fromHeight(46),
                                foregroundColor: scheme.primary,
                                side: BorderSide(
                                    color: scheme.primary),
                                shape: RoundedRectangleBorder(
                                  borderRadius:
                                      BorderRadius.circular(14),
                                ),
                              ),
                            )
                          : FilledButton.icon(
                              onPressed: () =>
                                  _toggleThisMonthPaid(loan),
                              icon: const Icon(Icons.check_circle),
                              label: const Text(
                                'قسط این ماه رو پرداخت کردم',
                                style: TextStyle(
                                  fontFamily: 'Vazirmatn',
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              style: FilledButton.styleFrom(
                                minimumSize:
                                    const Size.fromHeight(48),
                                shape: RoundedRectangleBorder(
                                  borderRadius:
                                      BorderRadius.circular(14),
                                ),
                              ),
                            ),
                    );
                  }),
                  // دکمه‌های عملیات (بدون حذف)
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () =>
                              _showInstallmentSheet(loan),
                          icon: const Icon(Icons.checklist_rtl,
                              size: 18),
                          label: const Text('اقساط',
                              style:
                                  TextStyle(fontFamily: 'Vazirmatn')),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                                vertical: 10),
                            shape: RoundedRectangleBorder(
                              borderRadius:
                                  BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => _editTrackedLoan(loan),
                          icon: const Icon(Icons.edit_outlined,
                              size: 18),
                          label: const Text('ویرایش',
                              style:
                                  TextStyle(fontFamily: 'Vazirmatn')),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                                vertical: 10),
                            shape: RoundedRectangleBorder(
                              borderRadius:
                                  BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
    ];
  }


  Widget _dashMini(
    ColorScheme scheme, {
    required IconData icon,
    required String label,
    required String value,
    required Color bg,
    Color? accent,
  }) {
    final a = accent ?? scheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        children: [
          Icon(icon, size: 18, color: a),
          const SizedBox(height: 4),
          Text(value,
              style: TextStyle(
                  fontFamily: 'Vazirmatn',
                  fontWeight: FontWeight.w900,
                  fontSize: 16,
                  color: a)),
          Text(label,
              style: TextStyle(
                  fontFamily: 'Vazirmatn',
                  fontSize: 11,
                  color: scheme.onSurface.withValues(alpha: 0.55))),
        ],
      ),
    );
  }

  Widget _dashBig(
    ColorScheme scheme, {
    required IconData icon,
    required String label,
    required double amount,
    required Color bg,
    required Color accent,
    bool emphasize = false,
  }) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
          vertical: emphasize ? 14 : 12, horizontal: 12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(icon, color: accent, size: emphasize ? 26 : 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: TextStyle(
                        fontFamily: 'Vazirmatn',
                        fontSize: 12,
                        color: accent.withValues(alpha: 0.85))),
                const SizedBox(height: 2),
                Text(
                  '${_money(amount)}',
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: emphasize ? 18 : 14,
                    fontWeight: FontWeight.w900,
                    color: accent,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _loanChip(ColorScheme scheme, IconData icon, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: scheme.primary),
          const SizedBox(width: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: Text(
              text,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 11,
                color: scheme.onSurface.withValues(alpha: 0.7),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _field(
    TextEditingController c,
    String label,
    IconData icon, {
    bool integer = false,
    void Function(String)? onChanged,
  }) {
    return TextField(
      controller: c,
      textAlign: TextAlign.center,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [
        if (!integer) GroupedNumberFormatter(),
      ],
      style: const TextStyle(
        fontFamily: 'Vazirmatn',
        fontSize: 16,
        fontWeight: FontWeight.w600,
      ),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(fontFamily: 'Vazirmatn'),
        prefixIcon: Icon(icon),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      ),
      onChanged: onChanged,
    );
  }

  Widget _schedHead(BuildContext context, String t, {int flex = 1}) {
    return Expanded(
      flex: flex,
      child: Text(
        t,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.55),
        ),
      ),
    );
  }

  Widget _schedCell(BuildContext context, String t,
      {int flex = 1, bool bold = false}) {
    return Expanded(
      flex: flex,
      child: Text(
        t,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: 11,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
    );
  }
}

class _TrackedLoan {
  final String id;
  final String title;
  final double principal;
  final double monthlyPayment;
  final int months;
  final int paymentDay;
  final DateTime start;
  final double ratePercent;
  final bool remindSameDay;
  final bool remindDayBefore;
  /// روزهای قبل از سررسید برای آلارم (۰=همان روز، ۱=یک روز قبل، ...)
  final List<int> reminderDays;
  /// ساعت آلارم محلی (۰–۲۳)، پیش‌فرض ۹ صبح
  final int reminderHour;
  final Set<int> paidIndices;
  final String? note;
  final bool autoAddExpenses;
  /// نام بانک (اختیاری) — مثل چک‌ها برای نمایش آیکون
  final String? bankName;

  _TrackedLoan({
    required this.id,
    required this.title,
    required this.principal,
    required this.monthlyPayment,
    required this.months,
    required this.paymentDay,
    required this.start,
    required this.ratePercent,
    required this.remindSameDay,
    required this.remindDayBefore,
    List<int>? reminderDays,
    this.reminderHour = 9,
    Set<int>? paidIndices,
    this.note,
    this.autoAddExpenses = false,
    this.bankName,
  })  : paidIndices = paidIndices ?? {},
        reminderDays = reminderDays ??
            [
              if (remindSameDay) 0,
              if (remindDayBefore) 1,
            ];

  int get paidCount => paidIndices.length;
  int get remainingCount => (months - paidCount).clamp(0, months);
  double get remainingToPay => remainingCount * monthlyPayment;
  double get progress => months <= 0 ? 0 : (paidCount / months).clamp(0.0, 1.0);
  double get totalContract => monthlyPayment * months;
  double get totalInterest => (totalContract - principal).clamp(0, double.infinity);
  double get paidAmount => paidCount * monthlyPayment;

  bool isPaid(int index) => paidIndices.contains(index);

  /// ایندکس قسط برای ماه جلالی — مرجع = اولین قسط واقعی (نه لزوماً ماه شروع)
  int? installmentIndexForJalaliMonth(Jalali month) {
    final first = firstPaymentDate;
    final firstJ = Jalali.fromDateTime(first);
    final monthsPassed =
        (month.year - firstJ.year) * 12 + (month.month - firstJ.month);
    if (monthsPassed < 0 || monthsPassed >= months) return null;
    return monthsPassed;
  }

  /// تاریخ اولین قسط بر اساس روز پرداخت شمسی
  DateTime get firstPaymentDate {
    final startJ = Jalali.fromDateTime(start);
    final len = startJ.monthLength;
    final day = paymentDay.clamp(1, len);
    if (startJ.day <= day) {
      return Jalali(startJ.year, startJ.month, day).toDateTime();
    }
    var y = startJ.year;
    var m = startJ.month + 1;
    if (m > 12) {
      m = 1;
      y++;
    }
    final len2 = Jalali(y, m, 1).monthLength;
    return Jalali(y, m, paymentDay.clamp(1, len2)).toDateTime();
  }

  /// سررسید قسط با شماره ۰-based
  DateTime dueDateForIndex(int index) {
    final firstJ = Jalali.fromDateTime(firstPaymentDate);
    var y = firstJ.year;
    var m = firstJ.month + index;
    while (m > 12) {
      m -= 12;
      y++;
    }
    final len = Jalali(y, m, 1).monthLength;
    return Jalali(y, m, paymentDay.clamp(1, len)).toDateTime();
  }

  _TrackedLoan copyWith({
    String? title,
    double? principal,
    double? monthlyPayment,
    int? months,
    int? paymentDay,
    DateTime? start,
    double? ratePercent,
    bool? remindSameDay,
    bool? remindDayBefore,
    List<int>? reminderDays,
    int? reminderHour,
    Set<int>? paidIndices,
    String? note,
    bool clearNote = false,
    bool? autoAddExpenses,
    String? bankName,
    bool clearBank = false,
  }) =>
      _TrackedLoan(
        id: id,
        title: title ?? this.title,
        principal: principal ?? this.principal,
        monthlyPayment: monthlyPayment ?? this.monthlyPayment,
        months: months ?? this.months,
        paymentDay: paymentDay ?? this.paymentDay,
        start: start ?? this.start,
        ratePercent: ratePercent ?? this.ratePercent,
        remindSameDay: remindSameDay ?? this.remindSameDay,
        remindDayBefore: remindDayBefore ?? this.remindDayBefore,
        reminderDays: reminderDays ?? this.reminderDays,
        reminderHour: reminderHour ?? this.reminderHour,
        paidIndices: paidIndices ?? this.paidIndices,
        note: clearNote ? null : (note ?? this.note),
        autoAddExpenses: autoAddExpenses ?? this.autoAddExpenses,
        bankName: clearBank ? null : (bankName ?? this.bankName),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'principal': principal,
        'monthlyPayment': monthlyPayment,
        'months': months,
        'paymentDay': paymentDay,
        'start': start.toIso8601String(),
        'ratePercent': ratePercent,
        'remindSameDay': remindSameDay,
        'remindDayBefore': remindDayBefore,
        'reminderDays': reminderDays,
        'reminderHour': reminderHour,
        'paidIndices': paidIndices.toList()..sort(),
        'note': note,
        'autoAddExpenses': autoAddExpenses,
        'bankName': bankName,
      };

  factory _TrackedLoan.fromJson(Map<String, dynamic> j) {
    final rawPaid = j['paidIndices'];
    final paid = <int>{};
    if (rawPaid is List) {
      for (final e in rawPaid) {
        if (e is num) paid.add(e.toInt());
      }
    }
    return _TrackedLoan(
      id: j['id'] as String,
      title: j['title'] as String,
      principal: (j['principal'] as num).toDouble(),
      monthlyPayment: (j['monthlyPayment'] as num).toDouble(),
      months: (j['months'] as num).toInt(),
      paymentDay: (j['paymentDay'] as num).toInt(),
      start: DateTime.tryParse(j['start'] as String? ?? '') ?? DateTime.now(),
      ratePercent: (j['ratePercent'] as num?)?.toDouble() ?? 0,
      remindSameDay: j['remindSameDay'] as bool? ?? true,
      remindDayBefore: j['remindDayBefore'] as bool? ?? true,
      reminderDays: () {
        final raw = j['reminderDays'];
        if (raw is List && raw.isNotEmpty) {
          return raw.map((e) => (e as num).toInt()).toList();
        }
        final days = <int>[];
        if (j['remindSameDay'] as bool? ?? true) days.add(0);
        if (j['remindDayBefore'] as bool? ?? true) days.add(1);
        return days;
      }(),
      reminderHour: (j['reminderHour'] as num?)?.toInt() ?? 9,
      paidIndices: paid,
      note: j['note'] as String?,
      autoAddExpenses: j['autoAddExpenses'] as bool? ?? false,
      bankName: j['bankName'] as String?,
    );
  }
}


// ---------- سود و زیان فروش ----------
class _ProfitLossTab extends StatefulWidget {
  const _ProfitLossTab();

  @override
  State<_ProfitLossTab> createState() => _ProfitLossTabState();
}

class _ProfitLossTabState extends State<_ProfitLossTab> {
  final _buy = TextEditingController();
  final _sell = TextEditingController();
  Map<String, double>? _r;
  String? _message;

  void _recalc() {
    if (!mounted) return;
    final buy = CurrencyProvider.bound?.fromInput(NumFmt.parse(_buy.text)) ??
        NumFmt.parse(_buy.text);
    final sell = CurrencyProvider.bound?.fromInput(NumFmt.parse(_sell.text)) ??
        NumFmt.parse(_sell.text);
    final hasInput = _buy.text.trim().isNotEmpty || _sell.text.trim().isNotEmpty;
    if (!hasInput) {
      setState(() {
        _r = null;
        _message = null;
      });
      return;
    }
    if (buy == 0 && _buy.text.trim().isNotEmpty) {
      // قیمت خرید صفر: درصد تعریف‌نشده
      setState(() {
        _r = {
          'amount': sell - buy,
          'percent': 0,
          'buy': buy,
          'sell': sell,
        };
        _message = 'با قیمت خرید صفر، درصد سود/زیان قابل تعریف نیست؛ فقط اختلاف مبلغ نشان داده می‌شود.';
      });
      return;
    }
    setState(() {
      _message = null;
      _r = FinanceLogic.profitLoss(buy: buy, sell: sell);
    });
  }

  @override
  void dispose() {
    _buy.dispose();
    _sell.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    context.watch<CurrencyProvider>();
    final scheme = Theme.of(context).colorScheme;
    final amount = _r?['amount'];
    final pct = _r?['percent'];

    Color amountColor = scheme.onSurface;
    String status = '';
    if (amount != null) {
      if (amount > 0) {
        amountColor = Colors.green.shade700;
        status = 'سود';
      } else if (amount < 0) {
        amountColor = scheme.error;
        status = 'زیان';
      } else {
        status = 'سربه‌سر';
      }
    }

    Widget sectionTitle(String text) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(
          text,
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        Text(
          'سود یا زیان معامله را از روی قیمت خرید و فروش حساب می‌کند. درصد نسبت به قیمت خرید است.',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 12.5,
            height: 1.45,
            color: scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
        const SizedBox(height: 16),
        sectionTitle('قیمت‌ها'),
        _field(_buy, 'قیمت خرید (${_moneyUnit()})', Icons.shopping_cart_outlined,
            onChanged: _recalc),
        const SizedBox(height: 12),
        _field(_sell, 'قیمت فروش (${_moneyUnit()})', Icons.point_of_sale_outlined,
            onChanged: _recalc),
        if (_message != null) ...[
          const SizedBox(height: 12),
          Text(
            _message!,
            style: TextStyle(
              fontFamily: 'Vazirmatn',
              fontSize: 12.5,
              height: 1.4,
              color: scheme.error,
            ),
          ),
        ],
        if (_r != null && amount != null) ...[
          const SizedBox(height: 20),
          Card(
            elevation: 1,
            margin: EdgeInsets.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(
                color: amountColor.withValues(alpha: 0.35),
              ),
            ),
            child: Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
              child: Column(
                children: [
                  Text(
                    status,
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 13,
                      color: amountColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  _copyableMoney(
                    context,
                    amount.abs(),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      color: amountColor,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          sectionTitle('جزئیات'),
          Card(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                ListTile(
                  dense: true,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                  title: const Text(
                    'اختلاف مبلغ',
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 14),
                  ),
                  trailing: _copyableText(
                    context,
                    '${amount >= 0 ? '+' : '−'}${_fmtDepositMoney(amount.abs())}',
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: amountColor,
                    ),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  dense: true,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                  title: const Text(
                    'درصد نسبت به خرید',
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 14),
                  ),
                  trailing: Text(
                    buyZeroLabel(pct, _r!['buy']!),
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: amountColor,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  String buyZeroLabel(double? pct, double buy) {
    if (buy == 0) return '—';
    if (pct == null) return '—';
    final sign = pct > 0 ? '+' : '';
    return '$sign${pct.toStringAsFixed(2)}٪';
  }
}

// ---------- تبدیل عدد به حروف + تومان/ریال ----------
class _NumberWordsTab extends StatefulWidget {
  const _NumberWordsTab();

  @override
  State<_NumberWordsTab> createState() => _NumberWordsTabState();
}

class _NumberWordsTabState extends State<_NumberWordsTab> {
  final _input = TextEditingController();
  /// true = ورودی تومان، false = ورودی ریال
  bool _inputIsToman = true;
  String _tomanNum = '';
  String _rialNum = '';
  String _tomanWords = '';
  String _rialWords = '';
  bool _invalid = false;

  void _recalc() {
    final raw = _input.text.trim();
    if (raw.isEmpty) {
      setState(() {
        _invalid = false;
        _tomanNum = '';
        _rialNum = '';
        _tomanWords = '';
        _rialWords = '';
      });
      return;
    }
    final n = NumFmt.parse(raw);
    if (n < 0 || (n == 0 && NumFmt.toLatinDigits(raw).replaceAll(RegExp(r'[^\d]'), '').isEmpty)) {
      // اجازه صفر
    }
    // ورودی نامعتبر؟
    final latin = NumFmt.toLatinDigits(raw).replaceAll(',', '').replaceAll('،', '').replaceAll('٬', '').trim();
    final cleaned = latin.replaceAll(RegExp(r'[^\d.]'), '');
    if (cleaned.isEmpty || !RegExp(r'^\d+(\.\d+)?$').hasMatch(cleaned)) {
      setState(() {
        _invalid = true;
        _tomanNum = '';
        _rialNum = '';
        _tomanWords = 'ورودی نامعتبر';
        _rialWords = 'ورودی نامعتبر';
      });
      return;
    }

    // تبدیل: ۱ تومان = ۱۰ ریال
    final double toman;
    final double rial;
    if (_inputIsToman) {
      toman = n;
      rial = n * 10;
    } else {
      rial = n;
      toman = n / 10;
    }

    final tomanRound = toman.round();
    final rialRound = rial.round();

    setState(() {
      _invalid = false;
      _tomanNum = NumFmt.format(tomanRound);
      _rialNum = NumFmt.format(rialRound);
      _tomanWords = PersianWords.convert('$tomanRound', asToman: true);
      // ریال: همان موتور حروف بدون پسوند تومان، سپس «ریال»
      final rialBase = PersianWords.convert('$rialRound', asToman: false);
      _rialWords = (rialBase.isEmpty || rialBase == 'ورودی نامعتبر')
          ? rialBase
          : (rialBase.endsWith('ریال') ? rialBase : '$rialBase ریال');
    });
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _copy(String text, String label) async {
    if (text.isEmpty || text == 'ورودی نامعتبر' || text == '—') return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$label کپی شد',
            style: const TextStyle(fontFamily: 'Vazirmatn')),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 1),
      ),
    );
  }

  Widget _sideCard({
    required ColorScheme scheme,
    required String title,
    required Color accent,
    required String number,
    required String words,
    required IconData icon,
  }) {
    final empty = number.isEmpty;
    return Card(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: accent.withValues(alpha: 0.28)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(icon, size: 20, color: accent),
                const SizedBox(width: 8),
                Text(
                  title,
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                    color: accent,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              'عدد',
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 12,
                color: scheme.onSurface.withValues(alpha: 0.55),
              ),
            ),
            const SizedBox(height: 4),
            SelectableText(
              empty ? '—' : number,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 22,
                fontWeight: FontWeight.w900,
                color: _invalid ? scheme.error : scheme.onSurface,
              ),
            ),
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: empty || _invalid
                    ? null
                    : () => _copy(number, 'عدد $title'),
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('کپی عدد',
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 12)),
              ),
            ),
            Divider(color: scheme.outlineVariant.withValues(alpha: 0.5)),
            Text(
              'به حروف',
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 12,
                color: scheme.onSurface.withValues(alpha: 0.55),
              ),
            ),
            const SizedBox(height: 6),
            SelectableText(
              empty ? '—' : words,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 16,
                fontWeight: FontWeight.w700,
                height: 1.55,
                color: _invalid ? scheme.error : scheme.onSurface,
              ),
            ),
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: empty || _invalid
                    ? null
                    : () => _copy(words, 'حروف $title'),
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('کپی حروف',
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 12)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        Text(
          'مبلغ را به تومان یا ریال وارد کنید. هر دو طرف هم‌زمان به‌صورت عدد و حروف نمایش داده می‌شوند و قابل کپی هستند.\n'
          '۱ تومان = ۱۰ ریال',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 12.5,
            height: 1.5,
            color: scheme.onSurface.withValues(alpha: 0.7),
          ),
        ),
        const SizedBox(height: 14),
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(
              value: true,
              label: Text('ورود تومان',
                  style: TextStyle(fontFamily: 'Vazirmatn')),
              icon: Icon(Icons.payments_outlined, size: 18),
            ),
            ButtonSegment(
              value: false,
              label: Text('ورود ریال',
                  style: TextStyle(fontFamily: 'Vazirmatn')),
              icon: Icon(Icons.currency_exchange, size: 18),
            ),
          ],
          selected: {_inputIsToman},
          onSelectionChanged: (s) {
            setState(() => _inputIsToman = s.first);
            _recalc();
          },
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _input,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(
              RegExp(r'[\d.,\-۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩٫٬،]'),
            ),
            GroupedNumberFormatter(),
          ],
          textAlign: TextAlign.center,
          onChanged: (_) => _recalc(),
          style: const TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 22,
            fontWeight: FontWeight.w700,
          ),
          decoration: InputDecoration(
            labelText: _inputIsToman ? 'مبلغ به تومان' : 'مبلغ به ریال',
            labelStyle: const TextStyle(fontFamily: 'Vazirmatn'),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            filled: true,
            prefixIcon: Icon(
              _inputIsToman ? Icons.payments_outlined : Icons.currency_exchange,
            ),
          ),
        ),
        const SizedBox(height: 16),
        _sideCard(
          scheme: scheme,
          title: 'تومان',
          accent: scheme.primary,
          number: _tomanNum,
          words: _tomanWords,
          icon: Icons.payments_outlined,
        ),
        const SizedBox(height: 12),
        _sideCard(
          scheme: scheme,
          title: 'ریال',
          accent: scheme.tertiary,
          number: _rialNum,
          words: _rialWords,
          icon: Icons.currency_exchange,
        ),
        const SizedBox(height: 12),
        Text(
          'نکته: در ایران معمولاً قیمت‌ها به تومان گفته می‌شود؛ در اسناد بانکی اغلب ریال نوشته می‌شود.',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 11.5,
            height: 1.45,
            color: scheme.onSurface.withValues(alpha: 0.5),
          ),
        ),
      ],
    );
  }
}

// ---------- مالیات ارزش افزوده ----------
class _VatTab extends StatefulWidget {
  const _VatTab();

  @override
  State<_VatTab> createState() => _VatTabState();
}

class _VatTabState extends State<_VatTab> {
  final _amount = TextEditingController();
  final _rate = TextEditingController(text: '10');
  Map<String, double> _r = const {'tax': 0, 'total': 0, 'net': 0};

  void _recalc() {
    if (!mounted) return;
    setState(() {
      _r = FinanceLogic.vat(
        amount: CurrencyProvider.bound?.fromInput(NumFmt.parse(_amount.text)) ??
            NumFmt.parse(_amount.text),
        vatPercent: NumFmt.parse(_rate.text),
      );
    });
  }

  @override
  void dispose() {
    _amount.dispose();
    _rate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    context.watch<CurrencyProvider>();
    final scheme = Theme.of(context).colorScheme;
    final has = NumFmt.parse(_amount.text) > 0;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        Text(
          'از روی مبلغ خالص (بدون مالیات)، مبلغ مالیات و مبلغ نهایی را حساب می‌کند. نرخ پیش‌فرض ۱۰٪ است.',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 12.5,
            height: 1.45,
            color: scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
        const SizedBox(height: 16),
        _field(_amount, 'مبلغ خالص (${_moneyUnit()})', Icons.payments_outlined,
            onChanged: _recalc),
        const SizedBox(height: 12),
        _field(_rate, 'نرخ مالیات (٪)', Icons.percent, onChanged: _recalc),
        if (has) ...[
          const SizedBox(height: 20),
          Card(
            elevation: 1,
            margin: EdgeInsets.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: scheme.primary.withValues(alpha: 0.22)),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
              child: Column(
                children: [
                  Text(
                    'مبلغ نهایی با مالیات',
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 13,
                      color: scheme.onSurface.withValues(alpha: 0.65),
                    ),
                  ),
                  const SizedBox(height: 8),
                  _copyableMoney(
                    context,
                    _r['total']!,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      color: scheme.primary,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                ListTile(
                  dense: true,
                  title: const Text('مالیات',
                      style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 14)),
                  trailing: _copyableMoney(context, _r['tax']!,
                      style: const TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontSize: 15,
                          fontWeight: FontWeight.w600)),
                ),
                const Divider(height: 1),
                ListTile(
                  dense: true,
                  title: const Text('مبلغ خالص',
                      style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 14)),
                  trailing: _copyableMoney(context, _r['net']!,
                      style: const TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontSize: 15,
                          fontWeight: FontWeight.w600)),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _ReverseVatTab extends StatefulWidget {
  const _ReverseVatTab();

  @override
  State<_ReverseVatTab> createState() => _ReverseVatTabState();
}

class _ReverseVatTabState extends State<_ReverseVatTab> {
  final _total = TextEditingController();
  final _rate = TextEditingController(text: '10');
  Map<String, double> _r = const {'tax': 0, 'total': 0, 'net': 0};

  void _recalc() {
    if (!mounted) return;
    final totalEntered = NumFmt.parse(_total.text);
    final total = CurrencyProvider.bound?.fromInput(totalEntered) ?? totalEntered;
    setState(() {
      _r = FinanceLogic.reverseVat(
        totalWithVat: total,
        vatPercent: NumFmt.parse(_rate.text),
      );
    });
  }

  @override
  void dispose() {
    _total.dispose();
    _rate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    context.watch<CurrencyProvider>();
    final scheme = Theme.of(context).colorScheme;
    final has = NumFmt.parse(_total.text) > 0;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        Text(
          'از روی مبلغ نهایی (با مالیات)، مبلغ خالص و سهم مالیات را جدا می‌کند.',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 12.5,
            height: 1.45,
            color: scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
        const SizedBox(height: 16),
        _field(_total, 'مبلغ نهایی با مالیات (${_moneyUnit()})', Icons.receipt_outlined,
            onChanged: _recalc),
        const SizedBox(height: 12),
        _field(_rate, 'نرخ مالیات (٪)', Icons.percent, onChanged: _recalc),
        if (has) ...[
          const SizedBox(height: 20),
          Card(
            elevation: 1,
            margin: EdgeInsets.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: scheme.primary.withValues(alpha: 0.22)),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
              child: Column(
                children: [
                  Text(
                    'مبلغ خالص',
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 13,
                      color: scheme.onSurface.withValues(alpha: 0.65),
                    ),
                  ),
                  const SizedBox(height: 8),
                  _copyableMoney(
                    context,
                    _r['net']!,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      color: scheme.primary,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              dense: true,
              title: const Text('سهم مالیات',
                  style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 14)),
              trailing: _copyableMoney(context, _r['tax']!,
                  style: const TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 15,
                      fontWeight: FontWeight.w600)),
            ),
          ),
        ],
      ],
    );
  }
}

// ---------- تخفیف و درصد ----------
class _DiscountTab extends StatefulWidget {
  const _DiscountTab();

  @override
  State<_DiscountTab> createState() => _DiscountTabState();
}

class _DiscountTabState extends State<_DiscountTab> {
  final _price = TextEditingController();
  final _percent = TextEditingController();
  final _from = TextEditingController();
  final _to = TextEditingController();
  Map<String, double> _r = const {
    'portion': 0,
    'discount': 0,
    'finalPrice': 0,
  };
  double? _changePct;

  void _recalc() {
    if (!mounted) return;
    setState(() {
      final priceEntered = NumFmt.parse(_price.text);
      final price = CurrencyProvider.bound?.fromInput(priceEntered) ??
          priceEntered;
      _r = FinanceLogic.discount(
        price: price,
        percent: NumFmt.parse(_percent.text),
      );
      final a = NumFmt.parse(_from.text);
      final b = NumFmt.parse(_to.text);
      if (a == 0 && _from.text.trim().isEmpty) {
        _changePct = null;
      } else {
        _changePct = FinanceLogic.percentChange(from: a, to: b);
      }
    });
  }

  @override
  void dispose() {
    _price.dispose();
    _percent.dispose();
    _from.dispose();
    _to.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    context.watch<CurrencyProvider>();
    final scheme = Theme.of(context).colorScheme;
    final hasPrice = NumFmt.parse(_price.text) > 0;

    Widget sectionTitle(String text) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(
          text,
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        Text(
          'مبلغ تخفیف، قیمت نهایی پس از تخفیف و درصد تغییر بین دو مقدار را محاسبه می‌کند.',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 12.5,
            height: 1.45,
            color: scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
        const SizedBox(height: 16),
        sectionTitle('تخفیف'),
        _field(_price, 'مبلغ / قیمت (${_moneyUnit()})', Icons.sell_outlined,
            onChanged: _recalc),
        const SizedBox(height: 12),
        _field(_percent, 'درصد تخفیف', Icons.percent, onChanged: _recalc),
        if (hasPrice) ...[
          const SizedBox(height: 20),
          Card(
            elevation: 1,
            margin: EdgeInsets.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(
                color: scheme.primary.withValues(alpha: 0.22),
              ),
            ),
            child: Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
              child: Column(
                children: [
                  Text(
                    'قیمت پس از تخفیف',
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 13,
                      color: scheme.onSurface.withValues(alpha: 0.65),
                    ),
                  ),
                  const SizedBox(height: 8),
                  _copyableMoney(
                    context,
                    _r['finalPrice']!,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      color: scheme.primary,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          sectionTitle('جزئیات'),
          Card(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                ListTile(
                  dense: true,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                  title: const Text(
                    'مبلغ تخفیف',
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 14),
                  ),
                  trailing: _copyableMoney(
                    context,
                    _r['discount']!,
                    style: const TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  dense: true,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                  title: const Text(
                    'مقدار درصد از مبلغ',
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 14),
                  ),
                  trailing: _copyableMoney(
                    context,
                    _r['portion']!,
                    style: const TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 22),
        sectionTitle('درصد تغییر (اختیاری)'),
        _field(_from, 'مقدار اولیه', Icons.looks_one_outlined,
            onChanged: _recalc),
        const SizedBox(height: 12),
        _field(_to, 'مقدار جدید', Icons.looks_two_outlined,
            onChanged: _recalc),
        if (_changePct != null &&
            (_from.text.trim().isNotEmpty || _to.text.trim().isNotEmpty)) ...[
          const SizedBox(height: 12),
          Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              title: const Text(
                'درصد تغییر',
                style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 14),
              ),
              trailing: Text(
                '${_changePct! >= 0 ? '+' : ''}${_changePct!.toStringAsFixed(2)}٪',
                style: TextStyle(
                  fontFamily: 'Vazirmatn',
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: _changePct! > 0
                      ? Colors.green.shade700
                      : (_changePct! < 0
                          ? scheme.error
                          : scheme.onSurface),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

// ---------- محاسبه طلا ----------
class _GoldTab extends StatefulWidget {
  const _GoldTab();

  @override
  State<_GoldTab> createState() => _GoldTabState();
}

class _GoldTabState extends State<_GoldTab> {
  final _price = TextEditingController();
  final _weight = TextEditingController();
  final _wage = TextEditingController(text: '10');
  final _profit = TextEditingController(text: '7');
  final _tax = TextEditingController(text: '10');
  Map<String, double> _r = const {
    'raw': 0,
    'wage': 0,
    'profit': 0,
    'tax': 0,
    'total': 0,
  };
  bool _loadingPrice = false;
  String? _priceMsg;

  void _recalc() {
    if (!mounted) return;
    final cur = CurrencyProvider.bound;
    final priceEntered = NumFmt.parse(_price.text);
    final priceToman =
        cur?.fromInput(priceEntered) ?? priceEntered;
    setState(() {
      _r = FinanceLogic.goldPrice(
        pricePerGram: priceToman,
        weightGram: NumFmt.parse(_weight.text),
        wagePercent: NumFmt.parse(_wage.text),
        profitPercent: NumFmt.parse(_profit.text),
        taxPercent: NumFmt.parse(_tax.text),
      );
    });
  }

  Future<void> _fetchGoldPrice() async {
    if (!mounted) return;
    if (_loadingPrice) return; // جلوگیری از درخواست موازی
    setState(() {
      _loadingPrice = true;
      _priceMsg = 'در حال دریافت نرخ...';
    });

    double? price;
    String? source;

    double? toToman(double v) {
      if (v >= 50000000) return v / 10; // ریال → تومان
      return v;
    }

    double? parseNum(dynamic raw) {
      if (raw == null) return null;
      final s = raw
          .toString()
          .replaceAll(RegExp(r'[^0-9.]'), '')
          .trim();
      final v = double.tryParse(s);
      if (v == null || v <= 0) return null;
      return toToman(v);
    }

    Future<String?> getBody(String url) async {
      try {
        final res = await http
            .get(
              Uri.parse(url),
              headers: {
                'Accept': '*/*',
                'User-Agent':
                    'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/120.0.0.0 Mobile Safari/537.36',
              },
            )
            .timeout(const Duration(seconds: 15));
        if (res.statusCode >= 200 && res.statusCode < 300) {
          return res.body;
        }
      } catch (_) {}
      return null;
    }

    double? parseIranMarket(String body) {
      try {
        final decoded = jsonDecode(body);
        if (decoded is! Map) return null;
        final list = decoded['data'];
        if (list is! List) return null;
        for (final item in list) {
          if (item is Map && item['symbol'] == 'GOLD_18K_IRR') {
            final v = item['price'];
            if (v is num && v > 100000) return v.toDouble();
          }
        }
      } catch (_) {}
      return null;
    }

    double? parseTgjuJson(String body) {
      try {
        final decoded = jsonDecode(body);
        if (decoded is! Map) return null;
        final current = decoded['current'];
        if (current is Map) {
          for (final key in ['geram18', 'tgju_gold_irg18']) {
            final item = current[key];
            if (item is Map) {
              final v = parseNum(item['p']);
              if (v != null && v > 100000) return v;
            }
          }
        }
        final direct = decoded['geram18'];
        if (direct is Map) {
          final v = parseNum(direct['p']);
          if (v != null && v > 100000) return v;
        }
      } catch (_) {}
      return null;
    }

    double? parseTgjuHtml(String body) {
      // price">272,231,000
      final re = RegExp(r'price">\s*([0-9,٬]{8,})');
      final m = re.firstMatch(body);
      if (m != null) {
        final v = parseNum(m.group(1));
        if (v != null && v > 100000) return v;
      }
      return null;
    }

    // ترتیب: CDNهایی که معمولاً در ایران بهتر باز می‌شوند
    final attempts = <(String, String, double? Function(String))>[
      (
        'jsdelivr',
        'https://cdn.jsdelivr.net/gh/iran-market/iran-market.github.io@main/data/popular.json',
        parseIranMarket
      ),
      (
        'fastly',
        'https://fastly.jsdelivr.net/gh/iran-market/iran-market.github.io@main/data/popular.json',
        parseIranMarket
      ),
      (
        'gcore',
        'https://gcore.jsdelivr.net/gh/iran-market/iran-market.github.io@main/data/popular.json',
        parseIranMarket
      ),
      (
        'githack',
        'https://raw.githack.com/iran-market/iran-market.github.io/main/data/popular.json',
        parseIranMarket
      ),
      (
        'github',
        'https://raw.githubusercontent.com/iran-market/iran-market.github.io/main/data/popular.json',
        parseIranMarket
      ),
      (
        'tgju-www',
        'https://www.tgju.org/profile/geram18',
        parseTgjuHtml
      ),
      (
        'tgju-api',
        'https://call1.tgju.org/ajax.json',
        parseTgjuJson
      ),
      (
        'tgju-api2',
        'https://call2.tgju.org/ajax.json',
        parseTgjuJson
      ),
    ];

    for (final a in attempts) {
      final body = await getBody(a.$2);
      if (body == null || body.isEmpty) continue;
      final v = a.$3(body);
      if (v != null && v > 100000) {
        price = v;
        source = a.$1;
        break;
      }
    }

    // اگر کاربر صفحه را بسته، هیچ setState نزن
    if (!mounted) return;

    final fetched = price;
    if (fetched != null && fetched > 0) {
      _price.text = CurrencyProvider.bound?.formatAmount(fetched) ?? NumFmt.format(fetched.round());
      _priceMsg =
          'طلای ۱۸ عیار: ${_money(fetched)} ($source)';
      _recalc();
      if (mounted) {
        setState(() => _loadingPrice = false);
      }
    } else {
      setState(() {
        _priceMsg =
            'دریافت نرخ آنلاین ممکن نشد. لطفاً قیمت را دستی وارد کنید.';
        _loadingPrice = false;
      });
    }
  }

  @override
  void dispose() {
    _price.dispose();
    _weight.dispose();
    _wage.dispose();
    _profit.dispose();
    _tax.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    context.watch<CurrencyProvider>();
    final scheme = Theme.of(context).colorScheme;
    final hasResult =
        NumFmt.parse(_price.text) > 0 && NumFmt.parse(_weight.text) > 0;

    Widget sectionTitle(String text) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(
          text,
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        Text(
          'قیمت نهایی طلا را با وزن، اجرت، سود فروشنده و مالیات (فقط روی اجرت و سود) محاسبه می‌کند. نرخ را آنلاین بگیرید یا دستی وارد کنید.',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 12.5,
            height: 1.45,
            color: scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
        const SizedBox(height: 16),
        sectionTitle('نرخ روز طلا'),
        TextField(
          controller: _price,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[\d.,۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩٫٬،]')),
            GroupedNumberFormatter(),
          ],
          onChanged: (_) => _recalc(),
          textAlign: TextAlign.center,
          style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 16),
          decoration: InputDecoration(
            labelText: 'قیمت هر گرم طلا (${_moneyUnit()})',
            labelStyle: const TextStyle(fontFamily: 'Vazirmatn'),
            border:
                OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            filled: true,
            prefixIcon: _loadingPrice
                ? const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : IconButton(
                    icon: const Icon(Icons.refresh),
                    tooltip: 'دریافت نرخ آنلاین',
                    onPressed: _loadingPrice ? null : _fetchGoldPrice,
                  ),
          ),
        ),
        if (_priceMsg != null) ...[
          const SizedBox(height: 6),
          Text(
            _priceMsg!,
            style: TextStyle(
              fontFamily: 'Vazirmatn',
              fontSize: 12,
              color: scheme.primary,
            ),
          ),
        ],
        const SizedBox(height: 18),
        sectionTitle('وزن'),
        _field(_weight, 'وزن طلا (گرم)', Icons.scale, onChanged: _recalc),
        const SizedBox(height: 18),
        sectionTitle('اجرت، سود و مالیات'),
        Row(
          children: [
            Expanded(
              child: _field(_wage, 'اجرت ساخت (٪)', Icons.build_outlined,
                  onChanged: _recalc),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _field(_profit, 'سود فروشنده (٪)', Icons.trending_up,
                  onChanged: _recalc),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _field(_tax, 'مالیات (٪)', Icons.receipt_long, onChanged: _recalc),
        if (hasResult) ...[
          const SizedBox(height: 22),
          Card(
            elevation: 1,
            margin: EdgeInsets.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(
                color: scheme.primary.withValues(alpha: 0.22),
              ),
            ),
            child: Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
              child: Column(
                children: [
                  Text(
                    'قیمت نهایی',
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 13,
                      color: scheme.onSurface.withValues(alpha: 0.65),
                    ),
                  ),
                  const SizedBox(height: 8),
                  _copyableMoney(
                    context,
                    _r['total']!,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      color: scheme.primary,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          sectionTitle('جزئیات قیمت'),
          Card(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                ListTile(
                  dense: true,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                  title: const Text(
                    'ارزش طلای خام',
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 14),
                  ),
                  trailing: _copyableMoney(
                    context,
                    _r['raw']!,
                    style: const TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  dense: true,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                  title: const Text(
                    'اجرت ساخت',
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 14),
                  ),
                  trailing: _copyableMoney(
                    context,
                    _r['wage']!,
                    style: const TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  dense: true,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                  title: const Text(
                    'سود فروشنده',
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 14),
                  ),
                  trailing: _copyableMoney(
                    context,
                    _r['profit']!,
                    style: const TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  dense: true,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                  title: const Text(
                    'مالیات',
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 14),
                  ),
                  trailing: _copyableMoney(
                    context,
                    _r['tax']!,
                    style: const TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

Widget _field(TextEditingController c, String label, IconData icon,
    {bool integer = false, VoidCallback? onChanged}) {
  return TextField(
    controller: c,
    keyboardType: TextInputType.numberWithOptions(decimal: !integer),
    inputFormatters: [
      FilteringTextInputFormatter.allow(RegExp(r'[\d.,۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩٫٬،]')),
      GroupedNumberFormatter(),
    ],
    onChanged: (_) {
      final g = NumFmt.groupTyping(c.text);
      if (g != c.text) {
        c.value = TextEditingValue(
          text: g,
          selection: TextSelection.collapsed(offset: g.length),
        );
      }
      onChanged?.call();
    },
    textAlign: TextAlign.center,
    style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 16),
    decoration: InputDecoration(
      labelText: label,
      labelStyle: const TextStyle(fontFamily: 'Vazirmatn'),
      prefixIcon: Icon(icon, color: AppColors.primary),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      filled: true,
    ),
  );
}

/// نمایش پولی نتایج سپرده: فقط برای UI؛ مقدار محاسبه را تغییر نمی‌دهد.
/// گرد کردن روی مقدار نمایشی انجام می‌شود؛ منطق محاسبه دست‌نخورده می‌ماند.
String _fmtDepositMoney(double v) {
  if (v.isNaN || v.isInfinite) return '—';
  final p = CurrencyProvider.bound;
  if (p != null) return p.formatMoney(v.round());
  return '${NumFmt.format(v.round())} تومان';
}

/// میان‌بر: مبلغ ذخیره‌شده (تومان) → متن با واحد فعلی
String _money(num tomanValue) {
  final p = CurrencyProvider.bound;
  if (p != null) return p.formatMoney(tomanValue);
  return '${NumFmt.format(tomanValue.round())} تومان';
}

String _moneyAmount(num tomanValue) {
  final p = CurrencyProvider.bound;
  if (p != null) return p.formatAmount(tomanValue);
  return NumFmt.format(tomanValue.round());
}

String _moneyUnit() => CurrencyProvider.bound?.unitLabel ?? 'تومان';


Future<void> _copyToClipboard(BuildContext context, String text) async {
  final cleaned = text.trim();
  if (cleaned.isEmpty || cleaned == '—') return;
  await Clipboard.setData(ClipboardData(text: cleaned));
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).hideCurrentSnackBar();
  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(
      content: Text(
        'کپی شد',
        style: TextStyle(fontFamily: 'Vazirmatn'),
      ),
      behavior: SnackBarBehavior.floating,
      duration: Duration(seconds: 1),
    ),
  );
}

/// فشار طولانی روی نتیجه برای کپی
Widget _copyableText(
  BuildContext context,
  String text, {
  TextStyle? style,
  TextAlign? textAlign,
  int? maxLines,
}) {
  return GestureDetector(
    onLongPress: () => _copyToClipboard(context, text),
    child: Text(
      text,
      style: style,
      textAlign: textAlign,
      maxLines: maxLines,
    ),
  );
}

Widget _copyableMoney(
  BuildContext context,
  double v, {
  TextStyle? style,
  TextAlign? textAlign,
}) {
  return _copyableText(
    context,
    _fmtDepositMoney(v),
    style: style,
    textAlign: textAlign,
  );
}

// ---------- features/expenses/logic/expense_model.dart ----------
/// دسته درآمد/هزینه با شناسه پایدار
class AppCategory {
  final String id;
  final String name;
  final bool isIncome;
  final bool archived;
  final bool builtIn;

  const AppCategory({
    required this.id,
    required this.name,
    required this.isIncome,
    this.archived = false,
    this.builtIn = false,
  });

  AppCategory copyWith({
    String? name,
    bool? archived,
  }) =>
      AppCategory(
        id: id,
        name: name ?? this.name,
        isIncome: isIncome,
        archived: archived ?? this.archived,
        builtIn: builtIn,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'isIncome': isIncome,
        'archived': archived,
        'builtIn': builtIn,
      };

  factory AppCategory.fromJson(Map<String, dynamic> json) => AppCategory(
        id: json['id'] as String,
        name: json['name'] as String,
        isIncome: json['isIncome'] as bool? ?? false,
        archived: json['archived'] as bool? ?? false,
        builtIn: json['builtIn'] as bool? ?? false,
      );
}

class CategoryStore {
  static const _key = 'categories_v1';

  static const List<AppCategory> defaults = [
    AppCategory(id: 'exp_food', name: 'خوراک', isIncome: false, builtIn: true),
    AppCategory(
        id: 'exp_transport', name: 'حمل‌ونقل', isIncome: false, builtIn: true),
    AppCategory(id: 'exp_home', name: 'مسکن', isIncome: false, builtIn: true),
    AppCategory(id: 'exp_bills', name: 'قبوض', isIncome: false, builtIn: true),
    AppCategory(
        id: 'exp_health', name: 'سلامت', isIncome: false, builtIn: true),
    AppCategory(
        id: 'exp_education', name: 'آموزش', isIncome: false, builtIn: true),
    AppCategory(id: 'exp_fun', name: 'تفریح', isIncome: false, builtIn: true),
    AppCategory(
        id: 'exp_clothes', name: 'پوشاک', isIncome: false, builtIn: true),
    AppCategory(id: 'exp_shop', name: 'خرید', isIncome: false, builtIn: true),
    AppCategory(id: 'exp_other', name: 'سایر', isIncome: false, builtIn: true),
    AppCategory(
        id: 'inc_salary', name: 'حقوق', isIncome: true, builtIn: true),
    AppCategory(id: 'inc_sale', name: 'فروش', isIncome: true, builtIn: true),
    AppCategory(id: 'inc_gift', name: 'هدیه', isIncome: true, builtIn: true),
    AppCategory(
        id: 'inc_profit', name: 'سود', isIncome: true, builtIn: true),
    AppCategory(
        id: 'inc_other', name: 'سایر درآمد', isIncome: true, builtIn: true),
  ];

  List<AppCategory> _items = List.from(defaults);
  String? lastError;

  List<AppCategory> get items => List.unmodifiable(_items);

  List<AppCategory> active({required bool income}) => _items
      .where((c) => c.isIncome == income && !c.archived)
      .toList();

  List<AppCategory> allForKind({required bool income}) =>
      _items.where((c) => c.isIncome == income).toList();

  AppCategory? byId(String id) {
    for (final c in _items) {
      if (c.id == id) return c;
    }
    return null;
  }

  /// نمایش نام از روی id یا نام قدیمی ذخیره‌شده
  String displayName(String stored) {
    final byId = this.byId(stored);
    if (byId != null) return byId.name;
    for (final c in _items) {
      if (c.name == stored) return c.name;
    }
    return stored;
  }

  /// نرمال‌سازی مقدار ذخیره‌شده به id در صورت امکان
  String resolveId(String stored, {required bool isIncome}) {
    final byId = this.byId(stored);
    if (byId != null) return byId.id;
    for (final c in _items) {
      if (c.isIncome == isIncome && c.name == stored) return c.id;
    }
    return stored;
  }

  Future<void> load() async {
    lastError = null;
    try {
      final store = await LocalStore.instance;
      final raw = store.getString(_key);
      if (raw == null || raw.isEmpty) {
        _items = List.from(defaults);
        await _save(); // seed
        return;
      }
      final list = jsonDecode(raw) as List;
      final parsed = list
          .map((e) {
            try {
              return AppCategory.fromJson(e as Map<String, dynamic>);
            } catch (_) {
              return null;
            }
          })
          .whereType<AppCategory>()
          .toList();
      // اطمینان از وجود پیش‌فرض‌ها
      final ids = parsed.map((e) => e.id).toSet();
      for (final d in defaults) {
        if (!ids.contains(d.id)) parsed.add(d);
      }
      _items = parsed;
    } catch (e) {
      debugPrint('CategoryStore load: $e');
      lastError = e.toString();
      _items = List.from(defaults);
      rethrow;
    }
  }

  Future<void> upsert(AppCategory cat) async {
    final snapshot = List<AppCategory>.from(_items);
    final i = _items.indexWhere((c) => c.id == cat.id);
    if (i >= 0) {
      _items[i] = cat;
    } else {
      _items.add(cat);
    }
    try {
      await _save();
    } catch (e) {
      _items = snapshot;
      rethrow;
    }
  }

  /// حذف فقط اگر استفاده نشده؛ وگرنه آرشیو
  Future<String> removeOrArchive(
    String id, {
    required bool Function(String idOrName) isUsed,
  }) async {
    final cat = byId(id);
    if (cat == null) return 'not_found';
    if (cat.builtIn) {
      // پیش‌فرض: فقط آرشیو
      if (isUsed(cat.id) || isUsed(cat.name)) {
        await upsert(cat.copyWith(archived: true));
        return 'archived';
      }
      await upsert(cat.copyWith(archived: true));
      return 'archived';
    }
    if (isUsed(cat.id) || isUsed(cat.name)) {
      await upsert(cat.copyWith(archived: true));
      return 'archived';
    }
    final snapshot = List<AppCategory>.from(_items);
    _items.removeWhere((c) => c.id == id);
    try {
      await _save();
      return 'deleted';
    } catch (e) {
      _items = snapshot;
      rethrow;
    }
  }

  Future<void> _save() async {
    final store = await LocalStore.instance;
    final raw = jsonEncode(_items.map((e) => e.toJson()).toList());
    await store.setString(_key, raw);
  }
}

class Expense {
  final String id;
  final String title;
  final double amount;
  final String category;
  final DateTime date;
  final String? note;
  final bool isIncome;

  Expense({
    required this.id,
    required this.title,
    required this.amount,
    required this.category,
    required this.date,
    this.note,
    this.isIncome = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'amount': amount,
        'category': category,
        'date': date.toIso8601String(),
        'note': note,
        'isIncome': isIncome,
      };

  factory Expense.fromJson(Map<String, dynamic> json) => Expense(
        id: json['id'] as String,
        title: json['title'] as String,
        amount: (json['amount'] as num).toDouble(),
        category: json['category'] as String? ?? 'سایر',
        date: DateTime.tryParse(json['date'] as String? ?? '') ?? DateTime.now(),
        note: json['note'] as String?,
        isIncome: json['isIncome'] as bool? ?? false,
      );

  static const expenseCategories = [
    'خوراک',
    'حمل‌ونقل',
    'مسکن',
    'قبوض',
    'سلامت',
    'آموزش',
    'تفریح',
    'پوشاک',
    'خرید',
    'سایر',
  ];

  static const incomeCategories = [
    'حقوق',
    'فروش',
    'هدیه',
    'سود',
    'سایر درآمد',
  ];
}

/// وضعیت بارگذاری هزینه‌ها — خطای خواندن با «خالی بودن» اشتباه نشود
enum ExpenseLoadStatus { notLoaded, loaded, empty, error }

class ExpenseStore {
  ExpenseStore._();
  static final ExpenseStore instance = ExpenseStore._();
  /// سازگاری با کدهای قبلی: ExpenseStore() همان instance مشترک است
  factory ExpenseStore() => instance;

  static const _key = 'expenses_v2';
  List<Expense> _items = [];
  ExpenseLoadStatus loadStatus = ExpenseLoadStatus.notLoaded;
  String? lastError;

  /// برای نوسازی UI هزینه‌ها بعد از ثبت از بخش چک‌ها
  final ValueNotifier<int> revision = ValueNotifier<int>(0);
  void _bump() {
    revision.value++;
  }

  List<Expense> get items => List.unmodifiable(_items);

  List<Expense> get expenses =>
      _items.where((e) => !e.isIncome).toList();
  List<Expense> get incomes =>
      _items.where((e) => e.isIncome).toList();

  double get totalExpense =>
      expenses.fold(0.0, (s, e) => s + e.amount);
  double get totalIncome =>
      incomes.fold(0.0, (s, e) => s + e.amount);
  double get balance => totalIncome - totalExpense;

  List<Expense> forMonth(int year, int month) => _items
      .where((e) => e.date.year == year && e.date.month == month)
      .toList();

  double expenseInMonth(int year, int month) => forMonth(year, month)
      .where((e) => !e.isIncome)
      .fold(0.0, (s, e) => s + e.amount);

  double incomeInMonth(int year, int month) => forMonth(year, month)
      .where((e) => e.isIncome)
      .fold(0.0, (s, e) => s + e.amount);

  Map<String, double> categoryTotals(
      {bool income = false, int? year, int? month}) {
    final map = <String, double>{};
    for (final e in _items) {
      if (e.isIncome != income) continue;
      if (year != null && e.date.year != year) continue;
      if (month != null && e.date.month != month) continue;
      map[e.category] = (map[e.category] ?? 0) + e.amount;
    }
    return map;
  }

  /// بارگذاری از دیسک. در صورت خطا، فهرست قبلی حافظه پاک نمی‌شود.
  Future<void> load() async {
    lastError = null;
    try {
      final store = await LocalStore.instance;
      final raw = store.getString(_key);
      if (raw == null || raw.isEmpty) {
        _items = [];
        loadStatus = ExpenseLoadStatus.empty;
        return;
      }
      final list = jsonDecode(raw) as List;
      final parsed = list
          .map((e) {
            try {
              return Expense.fromJson(e as Map<String, dynamic>);
            } catch (_) {
              return null;
            }
          })
          .whereType<Expense>()
          .toList()
        ..sort((a, b) => b.date.compareTo(a.date));
      _items = parsed;
      loadStatus = parsed.isEmpty
          ? ExpenseLoadStatus.empty
          : ExpenseLoadStatus.loaded;
    } catch (e) {
      debugPrint('ExpenseStore load: $e');
      lastError = e.toString();
      loadStatus = ExpenseLoadStatus.error;
      // _items را خالی نکن — اگر قبلاً داده در حافظه بود حفظ شود
      rethrow;
    }
  }

  Future<void> add(Expense expense) async {
    final snapshot = List<Expense>.from(_items);
    _items.insert(0, expense);
    try {
      await _save();
    } catch (e) {
      _items = snapshot;
      rethrow;
    }
  }

  /// جایگزینی اتمیک (ویرایش): در صورت شکست ذخیره، فهرست قبلی برمی‌گردد.
  Future<void> replace(Expense previous, Expense updated) async {
    final snapshot = List<Expense>.from(_items);
    final i = _items.indexWhere((e) => e.id == previous.id);
    if (i >= 0) {
      _items[i] = updated;
    } else {
      _items.insert(0, updated);
    }
    _items.sort((a, b) => b.date.compareTo(a.date));
    try {
      await _save();
    } catch (e) {
      _items = snapshot;
      rethrow;
    }
  }

  Future<void> remove(String id) async {
    final snapshot = List<Expense>.from(_items);
    _items.removeWhere((e) => e.id == id);
    try {
      await _save();
    } catch (e) {
      _items = snapshot;
      rethrow;
    }
  }

  Future<void> clear() async {
    final snapshot = List<Expense>.from(_items);
    _items = [];
    try {
      await _save();
      loadStatus = ExpenseLoadStatus.empty;
    } catch (e) {
      _items = snapshot;
      rethrow;
    }
  }

  Future<void> _save() async {
    final store = await LocalStore.instance;
    final raw = jsonEncode(_items.map((e) => e.toJson()).toList());
    await store.setString(_key, raw);
    lastError = null;
    _bump();
  }
}

// ---------- گزارش و تحلیل مالی ----------
class ReportLogic {
  ReportLogic._();

  static Jalali jalaliOf(Expense e) => Jalali.fromDateTime(e.date);

  static List<Expense> inJalaliMonth(
      List<Expense> items, int year, int month) {
    return items.where((e) {
      final j = jalaliOf(e);
      return j.year == year && j.month == month;
    }).toList();
  }

  static List<Expense> inJalaliYear(List<Expense> items, int year) {
    return items.where((e) => jalaliOf(e).year == year).toList();
  }

  static double sumIncome(List<Expense> items) =>
      items.where((e) => e.isIncome).fold(0.0, (s, e) => s + e.amount);

  static double sumExpense(List<Expense> items) =>
      items.where((e) => !e.isIncome).fold(0.0, (s, e) => s + e.amount);

  static double balance(List<Expense> items) =>
      sumIncome(items) - sumExpense(items);

  static Map<String, double> expenseByCategory(List<Expense> items) {
    final map = <String, double>{};
    for (final e in items) {
      if (e.isIncome) continue;
      map[e.category] = (map[e.category] ?? 0) + e.amount;
    }
    final entries = map.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return {for (final e in entries) e.key: e.value};
  }

  static String? topExpenseCategory(List<Expense> items) {
    final map = expenseByCategory(items);
    if (map.isEmpty) return null;
    return map.keys.first;
  }

  /// هزینه هر ماه جلالی در یک سال — کلید ۱..۱۲
  static Map<int, double> monthlyExpenses(List<Expense> yearItems) {
    final map = {for (var m = 1; m <= 12; m++) m: 0.0};
    for (final e in yearItems) {
      if (e.isIncome) continue;
      final m = jalaliOf(e).month;
      map[m] = (map[m] ?? 0) + e.amount;
    }
    return map;
  }

  static Map<int, double> monthlyIncomes(List<Expense> yearItems) {
    final map = {for (var m = 1; m <= 12; m++) m: 0.0};
    for (final e in yearItems) {
      if (!e.isIncome) continue;
      final m = jalaliOf(e).month;
      map[m] = (map[m] ?? 0) + e.amount;
    }
    return map;
  }

  /// پرهزینه‌ترین ماه جلالی در لیست؛ null اگر هزینه نباشد
  static int? costliestMonth(List<Expense> yearItems) {
    final map = monthlyExpenses(yearItems);
    var bestM = 0;
    var bestV = 0.0;
    map.forEach((m, v) {
      if (v > bestV) {
        bestV = v;
        bestM = m;
      }
    });
    return bestV > 0 ? bestM : null;
  }

  static double averageMonthlyExpense(List<Expense> yearItems) {
    final map = monthlyExpenses(yearItems);
    final active = map.values.where((v) => v > 0).length;
    if (active == 0) return 0;
    final total = map.values.fold(0.0, (s, v) => s + v);
    return total / active;
  }

  /// درصد تغییر هزینه نسبت به دوره قبل؛ null اگر مبنای قبل صفر یا بدون داده باشد
  static double? expenseChangePercent(double current, double previous) {
    if (previous <= 0) return null;
    return ((current - previous) / previous) * 100;
  }
}

// ---------- بودجه ماهانه ----------
class BudgetEntry {
  /// اگر [category] خالی باشد، بودجه کل ماه است.
  final String id;
  final int year; // جلالی
  final int month; // جلالی ۱–۱۲
  final String? category;
  final double limit;

  BudgetEntry({
    required this.id,
    required this.year,
    required this.month,
    this.category,
    required this.limit,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'year': year,
        'month': month,
        'category': category,
        'limit': limit,
      };

  factory BudgetEntry.fromJson(Map<String, dynamic> json) => BudgetEntry(
        id: json['id'] as String,
        year: (json['year'] as num).toInt(),
        month: (json['month'] as num).toInt(),
        category: json['category'] as String?,
        limit: (json['limit'] as num).toDouble(),
      );
}

class BudgetStore {
  static const _key = 'budgets_v1';
  List<BudgetEntry> _items = [];
  String? lastError;

  List<BudgetEntry> get items => List.unmodifiable(_items);

  List<BudgetEntry> forMonth(int year, int month) =>
      _items.where((b) => b.year == year && b.month == month).toList();

  BudgetEntry? totalForMonth(int year, int month) {
    for (final b in _items) {
      if (b.year == year && b.month == month && b.category == null) {
        return b;
      }
    }
    return null;
  }

  BudgetEntry? categoryForMonth(int year, int month, String category) {
    for (final b in _items) {
      if (b.year == year &&
          b.month == month &&
          b.category == category) {
        return b;
      }
    }
    return null;
  }

  Future<void> load() async {
    lastError = null;
    try {
      final store = await LocalStore.instance;
      final raw = store.getString(_key);
      if (raw == null || raw.isEmpty) {
        _items = [];
        return;
      }
      final list = jsonDecode(raw) as List;
      _items = list
          .map((e) {
            try {
              return BudgetEntry.fromJson(e as Map<String, dynamic>);
            } catch (_) {
              return null;
            }
          })
          .whereType<BudgetEntry>()
          .toList();
    } catch (e) {
      debugPrint('BudgetStore load: $e');
      lastError = e.toString();
      rethrow;
    }
  }

  Future<void> upsert(BudgetEntry entry) async {
    final snapshot = List<BudgetEntry>.from(_items);
    final i = _items.indexWhere((b) =>
        b.year == entry.year &&
        b.month == entry.month &&
        b.category == entry.category);
    if (i >= 0) {
      _items[i] = entry;
    } else {
      _items.add(entry);
    }
    try {
      await _save();
    } catch (e) {
      _items = snapshot;
      rethrow;
    }
  }

  Future<void> remove(String id) async {
    final snapshot = List<BudgetEntry>.from(_items);
    _items.removeWhere((b) => b.id == id);
    try {
      await _save();
    } catch (e) {
      _items = snapshot;
      rethrow;
    }
  }

  Future<void> _save() async {
    final store = await LocalStore.instance;
    final raw = jsonEncode(_items.map((e) => e.toJson()).toList());
    await store.setString(_key, raw);
    lastError = null;
  }
}

// ---------- برنامه‌های آینده (هزینه/درآمد برنامه‌ریزی‌شده) ----------
class PlannedItem {
  final String id;
  final String title;
  final double amount;
  final String category;
  final DateTime dueDate;
  final String? note;
  final bool isIncome;

  PlannedItem({
    required this.id,
    required this.title,
    required this.amount,
    required this.category,
    required this.dueDate,
    this.note,
    this.isIncome = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'amount': amount,
        'category': category,
        'dueDate': dueDate.toIso8601String(),
        'note': note,
        'isIncome': isIncome,
      };

  factory PlannedItem.fromJson(Map<String, dynamic> json) => PlannedItem(
        id: json['id'] as String,
        title: json['title'] as String,
        amount: (json['amount'] as num).toDouble(),
        category: json['category'] as String? ?? 'سایر',
        dueDate: DateTime.tryParse(json['dueDate'] as String? ?? '') ??
            DateTime.now(),
        note: json['note'] as String?,
        isIncome: json['isIncome'] as bool? ?? false,
      );
}

class PlannedStore {
  static const _key = 'planned_v1';
  List<PlannedItem> _items = [];
  String? lastError;

  List<PlannedItem> get items {
    final list = List<PlannedItem>.from(_items);
    list.sort((a, b) => a.dueDate.compareTo(b.dueDate));
    return list;
  }

  double get upcomingExpenseTotal => _items
      .where((e) => !e.isIncome)
      .fold(0.0, (s, e) => s + e.amount);

  double get upcomingIncomeTotal => _items
      .where((e) => e.isIncome)
      .fold(0.0, (s, e) => s + e.amount);

  Future<void> load() async {
    lastError = null;
    try {
      final store = await LocalStore.instance;
      final raw = store.getString(_key);
      if (raw == null || raw.isEmpty) {
        _items = [];
        return;
      }
      final list = jsonDecode(raw) as List;
      _items = list
          .map((e) {
            try {
              return PlannedItem.fromJson(e as Map<String, dynamic>);
            } catch (_) {
              return null;
            }
          })
          .whereType<PlannedItem>()
          .toList();
    } catch (e) {
      debugPrint('PlannedStore load: $e');
      lastError = e.toString();
      rethrow;
    }
  }

  Future<void> upsert(PlannedItem item) async {
    final snapshot = List<PlannedItem>.from(_items);
    final i = _items.indexWhere((e) => e.id == item.id);
    if (i >= 0) {
      _items[i] = item;
    } else {
      _items.add(item);
    }
    try {
      await _save();
    } catch (e) {
      _items = snapshot;
      rethrow;
    }
  }

  Future<void> remove(String id) async {
    final snapshot = List<PlannedItem>.from(_items);
    _items.removeWhere((e) => e.id == id);
    try {
      await _save();
    } catch (e) {
      _items = snapshot;
      rethrow;
    }
  }

  Future<void> _save() async {
    final store = await LocalStore.instance;
    final raw = jsonEncode(_items.map((e) => e.toJson()).toList());
    await store.setString(_key, raw);
  }
}

// ---------- تراکنش‌های تکرارشونده ----------
class RecurringRule {
  final String id;
  final String title;
  final double amount;
  final String category;
  final bool isIncome;
  final String? note;
  /// monthly | weekly
  final String interval;
  final DateTime startDate;
  final DateTime? endDate;
  final bool active;
  final DateTime? lastGenerated;

  RecurringRule({
    required this.id,
    required this.title,
    required this.amount,
    required this.category,
    this.isIncome = false,
    this.note,
    this.interval = 'monthly',
    required this.startDate,
    this.endDate,
    this.active = true,
    this.lastGenerated,
  });

  RecurringRule copyWith({
    bool? active,
    DateTime? lastGenerated,
    String? title,
    double? amount,
    String? category,
    String? note,
    String? interval,
    DateTime? startDate,
    DateTime? endDate,
    bool clearEnd = false,
  }) =>
      RecurringRule(
        id: id,
        title: title ?? this.title,
        amount: amount ?? this.amount,
        category: category ?? this.category,
        isIncome: isIncome,
        note: note ?? this.note,
        interval: interval ?? this.interval,
        startDate: startDate ?? this.startDate,
        endDate: clearEnd ? null : (endDate ?? this.endDate),
        active: active ?? this.active,
        lastGenerated: lastGenerated ?? this.lastGenerated,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'amount': amount,
        'category': category,
        'isIncome': isIncome,
        'note': note,
        'interval': interval,
        'startDate': startDate.toIso8601String(),
        'endDate': endDate?.toIso8601String(),
        'active': active,
        'lastGenerated': lastGenerated?.toIso8601String(),
      };

  factory RecurringRule.fromJson(Map<String, dynamic> json) => RecurringRule(
        id: json['id'] as String,
        title: json['title'] as String,
        amount: (json['amount'] as num).toDouble(),
        category: json['category'] as String? ?? 'سایر',
        isIncome: json['isIncome'] as bool? ?? false,
        note: json['note'] as String?,
        interval: json['interval'] as String? ?? 'monthly',
        startDate: DateTime.tryParse(json['startDate'] as String? ?? '') ??
            DateTime.now(),
        endDate: json['endDate'] != null
            ? DateTime.tryParse(json['endDate'] as String)
            : null,
        active: json['active'] as bool? ?? true,
        lastGenerated: json['lastGenerated'] != null
            ? DateTime.tryParse(json['lastGenerated'] as String)
            : null,
      );
}

class RecurringStore {
  static const _key = 'recurring_v1';
  List<RecurringRule> _items = [];
  String? lastError;

  List<RecurringRule> get items => List.unmodifiable(_items);

  Future<void> load() async {
    lastError = null;
    try {
      final store = await LocalStore.instance;
      final raw = store.getString(_key);
      if (raw == null || raw.isEmpty) {
        _items = [];
        return;
      }
      final list = jsonDecode(raw) as List;
      _items = list
          .map((e) {
            try {
              return RecurringRule.fromJson(e as Map<String, dynamic>);
            } catch (_) {
              return null;
            }
          })
          .whereType<RecurringRule>()
          .toList();
    } catch (e) {
      debugPrint('RecurringStore load: $e');
      lastError = e.toString();
      rethrow;
    }
  }

  Future<void> upsert(RecurringRule rule) async {
    final snapshot = List<RecurringRule>.from(_items);
    final i = _items.indexWhere((e) => e.id == rule.id);
    if (i >= 0) {
      _items[i] = rule;
    } else {
      _items.add(rule);
    }
    try {
      await _save();
    } catch (e) {
      _items = snapshot;
      rethrow;
    }
  }

  Future<void> remove(String id) async {
    final snapshot = List<RecurringRule>.from(_items);
    _items.removeWhere((e) => e.id == id);
    try {
      await _save();
    } catch (e) {
      _items = snapshot;
      rethrow;
    }
  }

  static DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  static DateTime _addMonth(DateTime d) {
    var y = d.year;
    var m = d.month + 1;
    if (m > 12) {
      m = 1;
      y++;
    }
    final last = DateTime(y, m + 1, 0).day;
    final day = d.day.clamp(1, last);
    return DateTime(y, m, day);
  }

  static DateTime? nextDue(RecurringRule rule, {DateTime? from}) {
    final today = _dateOnly(from ?? DateTime.now());
    if (!rule.active) return null;
    if (rule.endDate != null &&
        _dateOnly(rule.endDate!).isBefore(today)) {
      return null;
    }
    DateTime cursor;
    if (rule.lastGenerated != null) {
      cursor = rule.interval == 'weekly'
          ? _dateOnly(rule.lastGenerated!).add(const Duration(days: 7))
          : _addMonth(_dateOnly(rule.lastGenerated!));
    } else {
      cursor = _dateOnly(rule.startDate);
    }
    if (rule.endDate != null && cursor.isAfter(_dateOnly(rule.endDate!))) {
      return null;
    }
    return cursor;
  }

  Future<int> generateDue(ExpenseStore expenseStore) async {
    final today = _dateOnly(DateTime.now());
    var created = 0;
    final snapshot = List<RecurringRule>.from(_items);

    try {
      for (var i = 0; i < _items.length; i++) {
        var rule = _items[i];
        if (!rule.active) continue;
        var safety = 0;
        while (safety < 36) {
          safety++;
          final next = nextDue(rule);
          if (next == null || next.isAfter(today)) break;
          if (rule.endDate != null &&
              next.isAfter(_dateOnly(rule.endDate!))) {
            break;
          }
          await expenseStore.add(Expense(
            id: 'rec_${rule.id}_${next.millisecondsSinceEpoch}',
            title: rule.title,
            amount: rule.amount,
            category: rule.category,
            date: next,
            note: rule.note == null
                ? 'تکرارشونده'
                : '${rule.note} · تکرارشونده',
            isIncome: rule.isIncome,
          ));
          rule = rule.copyWith(lastGenerated: next);
          _items[i] = rule;
          created++;
        }
      }
      if (created > 0) await _save();
      return created;
    } catch (e) {
      _items = snapshot;
      rethrow;
    }
  }

  Future<void> _save() async {
    final store = await LocalStore.instance;
    final raw = jsonEncode(_items.map((e) => e.toJson()).toList());
    await store.setString(_key, raw);
  }
}

// ---------- اهداف پس‌انداز و یادآوری داخل‌برنامه ----------
class SavingsGoal {
  final String id;
  final String title;
  final double target;
  final double saved;
  final DateTime? deadline;
  final DateTime createdAt;

  SavingsGoal({
    required this.id,
    required this.title,
    required this.target,
    this.saved = 0,
    this.deadline,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  double get remaining => (target - saved).clamp(0, double.infinity);
  double get progress => target > 0 ? (saved / target).clamp(0.0, 1.0) : 0.0;

  SavingsGoal copyWith({
    String? title,
    double? target,
    double? saved,
    DateTime? deadline,
    bool clearDeadline = false,
  }) =>
      SavingsGoal(
        id: id,
        title: title ?? this.title,
        target: target ?? this.target,
        saved: saved ?? this.saved,
        deadline: clearDeadline ? null : (deadline ?? this.deadline),
        createdAt: createdAt,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'target': target,
        'saved': saved,
        'deadline': deadline?.toIso8601String(),
        'createdAt': createdAt.toIso8601String(),
      };

  factory SavingsGoal.fromJson(Map<String, dynamic> json) => SavingsGoal(
        id: json['id'] as String,
        title: json['title'] as String,
        target: (json['target'] as num).toDouble(),
        saved: (json['saved'] as num?)?.toDouble() ?? 0,
        deadline: json['deadline'] != null
            ? DateTime.tryParse(json['deadline'] as String)
            : null,
        createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '') ??
            DateTime.now(),
      );
}

class SavingsStore {
  static const _key = 'savings_v1';
  List<SavingsGoal> _items = [];

  List<SavingsGoal> get items => List.unmodifiable(_items);

  Future<void> load() async {
    try {
      final store = await LocalStore.instance;
      final raw = store.getString(_key);
      if (raw == null || raw.isEmpty) {
        _items = [];
        return;
      }
      final list = jsonDecode(raw) as List;
      _items = list
          .map((e) {
            try {
              return SavingsGoal.fromJson(e as Map<String, dynamic>);
            } catch (_) {
              return null;
            }
          })
          .whereType<SavingsGoal>()
          .toList();
    } catch (e) {
      debugPrint('SavingsStore load: $e');
      rethrow;
    }
  }

  Future<void> upsert(SavingsGoal g) async {
    final snapshot = List<SavingsGoal>.from(_items);
    final i = _items.indexWhere((e) => e.id == g.id);
    if (i >= 0) {
      _items[i] = g;
    } else {
      _items.add(g);
    }
    try {
      await _save();
    } catch (e) {
      _items = snapshot;
      rethrow;
    }
  }

  Future<void> remove(String id) async {
    final snapshot = List<SavingsGoal>.from(_items);
    _items.removeWhere((e) => e.id == id);
    try {
      await _save();
    } catch (e) {
      _items = snapshot;
      rethrow;
    }
  }

  Future<void> _save() async {
    final store = await LocalStore.instance;
    await store.setString(
        _key, jsonEncode(_items.map((e) => e.toJson()).toList()));
  }
}

class AppReminder {
  final String id;
  final String title;
  final DateTime dueDate;
  final bool enabled;
  final String? note;

  AppReminder({
    required this.id,
    required this.title,
    required this.dueDate,
    this.enabled = true,
    this.note,
  });

  AppReminder copyWith({
    String? title,
    DateTime? dueDate,
    bool? enabled,
    String? note,
  }) =>
      AppReminder(
        id: id,
        title: title ?? this.title,
        dueDate: dueDate ?? this.dueDate,
        enabled: enabled ?? this.enabled,
        note: note ?? this.note,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'dueDate': dueDate.toIso8601String(),
        'enabled': enabled,
        'note': note,
      };

  factory AppReminder.fromJson(Map<String, dynamic> json) => AppReminder(
        id: json['id'] as String,
        title: json['title'] as String,
        dueDate: DateTime.tryParse(json['dueDate'] as String? ?? '') ??
            DateTime.now(),
        enabled: json['enabled'] as bool? ?? true,
        note: json['note'] as String?,
      );
}

class ReminderStore {
  static const _key = 'reminders_v1';
  List<AppReminder> _items = [];

  List<AppReminder> get items {
    final list = List<AppReminder>.from(_items);
    list.sort((a, b) => a.dueDate.compareTo(b.dueDate));
    return list;
  }

  List<AppReminder> get upcomingEnabled {
    final today = DateTime.now();
    final start = DateTime(today.year, today.month, today.day);
    return items
        .where((r) =>
            r.enabled &&
            !r.dueDate.isBefore(start.subtract(const Duration(days: 1))))
        .toList();
  }

  Future<void> load() async {
    try {
      final store = await LocalStore.instance;
      final raw = store.getString(_key);
      if (raw == null || raw.isEmpty) {
        _items = [];
        return;
      }
      final list = jsonDecode(raw) as List;
      _items = list
          .map((e) {
            try {
              return AppReminder.fromJson(e as Map<String, dynamic>);
            } catch (_) {
              return null;
            }
          })
          .whereType<AppReminder>()
          .toList();
    } catch (e) {
      debugPrint('ReminderStore load: $e');
      rethrow;
    }
  }

  Future<void> upsert(AppReminder r) async {
    final snapshot = List<AppReminder>.from(_items);
    final i = _items.indexWhere((e) => e.id == r.id);
    if (i >= 0) {
      _items[i] = r;
    } else {
      _items.add(r);
    }
    try {
      await _save();
    } catch (e) {
      _items = snapshot;
      rethrow;
    }
  }

  Future<void> remove(String id) async {
    final snapshot = List<AppReminder>.from(_items);
    _items.removeWhere((e) => e.id == id);
    try {
      await _save();
    } catch (e) {
      _items = snapshot;
      rethrow;
    }
  }

  Future<void> _save() async {
    final store = await LocalStore.instance;
    await store.setString(
        _key, jsonEncode(_items.map((e) => e.toJson()).toList()));
  }
}

// ---------- features/expenses/presentation/expenses_screen.dart ----------
class ExpensesScreen extends StatefulWidget {
  const ExpensesScreen({super.key});

  @override
  State<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ExpensesScreenState extends State<ExpensesScreen>
    with SingleTickerProviderStateMixin {
  final _store = ExpenseStore();
  final _budgets = BudgetStore();
  final _categories = CategoryStore();
  final _planned = PlannedStore();
  final _recurring = RecurringStore();
  final _savings = SavingsStore();
  final _reminders = ReminderStore();
  bool _loading = true;
  String? _error;
  late TabController _tab;
  late int _filterMonth;
  late int _filterYear;
  final _searchCtrl = TextEditingController();
  String _typeFilter = 'all'; // all | income | expense
  String? _categoryFilter;
  String _sortMode = 'newest'; // newest | oldest | amountDesc | amountAsc
  double? _minAmount;
  double? _maxAmount;

  @override
  void initState() {
    super.initState();
    final j = Jalali.fromDateTime(DateTime.now());
    _filterYear = j.year;
    _filterMonth = j.month;
    _tab = TabController(length: 7, vsync: this);
    _searchCtrl.addListener(() => setState(() {}));
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _tab.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _store.load().timeout(const Duration(seconds: 5));
      try {
        await _budgets.load().timeout(const Duration(seconds: 5));
      } catch (_) {
        // بودجه جداست؛ شکست آن تراکنش‌ها را خالی نمی‌کند
      }
      try {
        await _categories.load().timeout(const Duration(seconds: 5));
      } catch (_) {}
      try {
        await _planned.load().timeout(const Duration(seconds: 5));
      } catch (_) {}
      try {
        await _recurring.load().timeout(const Duration(seconds: 5));
        await _recurring.generateDue(_store);
      } catch (_) {}
      try {
        await _savings.load().timeout(const Duration(seconds: 5));
      } catch (_) {}
      try {
        await _reminders.load().timeout(const Duration(seconds: 5));
      } catch (_) {}
    } catch (e) {
      _error =
          'خطا در بارگذاری اطلاعات. داده‌های قبلی پاک نشده‌اند؛ دوباره تلاش کنید.';
    }
    if (mounted) setState(() => _loading = false);
  }

  void _showStoreError(Object e) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'ذخیره انجام نشد. تغییرات اعمال نشد.',
          style: const TextStyle(fontFamily: 'Vazirmatn'),
        ),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
      ),
    );
  }

  String _fmt(double v) {
    final p = CurrencyProvider.bound;
    if (p != null) {
      final shown = p.toDisplay(v);
      final neg = shown < 0;
      final s = shown.abs().round().toString();
      final buf = StringBuffer();
      for (var i = 0; i < s.length; i++) {
        if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
        buf.write(s[i]);
      }
      return '${neg ? '-' : ''}${buf.toString()} ${p.unitLabel}';
    }
    final neg = v < 0;
    final s = v.abs().toStringAsFixed(0);
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
      buf.write(s[i]);
    }
    return '${neg ? '-' : ''}${buf.toString()} تومان';
  }

  Future<void> _openEditor({Expense? existing, bool income = false}) async {
    final result = await showModalBottomSheet<Expense>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => _AddSheet(
        initial: existing,
        asIncome: income,
        categories: _categories,
      ),
    );
    if (result == null) return;
    try {
      if (existing != null) {
        await _store.replace(existing, result);
      } else {
        await _store.add(result);
      }
      if (mounted) setState(() {});
    } catch (e) {
      _showStoreError(e);
    }
  }

  Future<void> _delete(Expense e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('حذف', style: TextStyle(fontFamily: 'Vazirmatn')),
        content: Text('«${e.title}» حذف شود؟',
            style: const TextStyle(fontFamily: 'Vazirmatn')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('انصراف',
                  style: TextStyle(fontFamily: 'Vazirmatn'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('حذف',
                  style:
                      TextStyle(fontFamily: 'Vazirmatn', color: Colors.red))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _store.remove(e.id);
      if (mounted) setState(() {});
    } catch (e) {
      _showStoreError(e);
    }
  }

  List<Expense> get _monthItems {
    return _store.items.where((e) {
      final j = Jalali.fromDateTime(e.date);
      return j.year == _filterYear && j.month == _filterMonth;
    }).toList();
  }

  double get _monthExp =>
      _monthItems.where((e) => !e.isIncome).fold(0.0, (s, e) => s + e.amount);
  double get _monthInc =>
      _monthItems.where((e) => e.isIncome).fold(0.0, (s, e) => s + e.amount);

  @override
  Widget build(BuildContext context) {
    context.watch<CurrencyProvider>();
    final scheme = Theme.of(context).colorScheme;
    final monthExp = _monthExp;
    final monthInc = _monthInc;
    final monthBal = monthInc - monthExp;

    return Scaffold(
      appBar: AppBar(
        title: const Text('درآمد و هزینه'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _load,
            tooltip: 'بازنشانی',
          ),
          if (_store.items.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.delete_sweep_outlined),
              onPressed: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('پاک کردن همه',
                        style: TextStyle(fontFamily: 'Vazirmatn')),
                    content: const Text('همه تراکنش‌ها حذف شوند؟',
                        style: TextStyle(fontFamily: 'Vazirmatn')),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('انصراف',
                              style: TextStyle(fontFamily: 'Vazirmatn'))),
                      TextButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('حذف',
                              style: TextStyle(
                                  fontFamily: 'Vazirmatn', color: Colors.red))),
                    ],
                  ),
                );
                if (ok == true) {
                  try {
                    await _store.clear();
                    if (mounted) setState(() {});
                  } catch (e) {
                    _showStoreError(e);
                  }
                }
              },
            ),
        ],
        bottom: TabBar(
          controller: _tab,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          labelPadding: const EdgeInsets.symmetric(horizontal: 14),
          labelStyle: const TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
          unselectedLabelStyle: const TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 13,
          ),
          tabs: const [
            Tab(text: 'خلاصه'),
            Tab(text: 'تراکنش‌ها'),
            Tab(text: 'بودجه'),
            Tab(text: 'آینده'),
            Tab(text: 'اهداف'),
            Tab(text: 'گزارش'),
            Tab(text: 'دسته‌ها'),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          final choice = await showModalBottomSheet<String>(
            context: context,
            builder: (ctx) => SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    leading: const Icon(Icons.arrow_upward, color: Colors.red),
                    title: const Text('ثبت درآمد و هزینه',
                        style: TextStyle(fontFamily: 'Vazirmatn')),
                    onTap: () => Navigator.pop(ctx, 'expense'),
                  ),
                  ListTile(
                    leading:
                        const Icon(Icons.arrow_downward, color: Colors.green),
                    title: const Text('ثبت درآمد',
                        style: TextStyle(fontFamily: 'Vazirmatn')),
                    onTap: () => Navigator.pop(ctx, 'income'),
                  ),
                ],
              ),
            ),
          );
          if (choice == 'expense') await _openEditor(income: false);
          if (choice == 'income') await _openEditor(income: true);
        },
        icon: const Icon(Icons.add),
        label: const Text('جدید', style: TextStyle(fontFamily: 'Vazirmatn')),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!,
                          style: const TextStyle(fontFamily: 'Vazirmatn')),
                      const SizedBox(height: 12),
                      FilledButton(
                          onPressed: _load,
                          child: const Text('تلاش دوباره',
                              style: TextStyle(fontFamily: 'Vazirmatn'))),
                    ],
                  ),
                )
              : Column(
                  children: [
                    // انتخاب ماه جلالی
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
                      child: Row(
                        children: [
                          // هم‌راستا با تقویم اصلی: راست=ماه بعد، چپ=ماه قبل
                          IconButton.filledTonal(
                            tooltip: 'ماه بعد',
                            onPressed: () {
                              setState(() {
                                _filterMonth++;
                                if (_filterMonth > 12) {
                                  _filterMonth = 1;
                                  _filterYear++;
                                }
                              });
                            },
                            icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
                          ),
                          Expanded(
                            child: Text(
                              '${Jalali.monthNames[_filterMonth - 1]} $_filterYear',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontFamily: 'Vazirmatn',
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                              ),
                            ),
                          ),
                          IconButton.filledTonal(
                            tooltip: 'ماه قبل',
                            onPressed: () {
                              setState(() {
                                _filterMonth--;
                                if (_filterMonth < 1) {
                                  _filterMonth = 12;
                                  _filterYear--;
                                }
                              });
                            },
                            icon: const Icon(Icons.arrow_forward_ios_rounded, size: 18),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: TabBarView(
                        controller: _tab,
                        children: [
                          _buildSummary(scheme, monthExp, monthInc, monthBal),
                          _buildList(),
                          _buildBudgets(scheme),
                          _buildPlanned(scheme),
                          _buildGoals(scheme),
                          _buildReports(scheme),
                          _buildCategories(scheme),
                        ],
                      ),
                    ),
                  ],
                ),
    );
  }

  Widget _buildSummary(
    ColorScheme scheme,
    double exp,
    double inc,
    double bal,
  ) {
    final items = _monthItems;
    final recent = items.take(5).toList();
    final balColor = bal >= 0 ? scheme.primary : scheme.error;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 88),
      children: [
        // کارت مانده — برجسته
        Card(
          elevation: 0,
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: balColor.withValues(alpha: 0.25)),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 22),
            child: Column(
              children: [
                Text(
                  'مانده این ماه',
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 13,
                    color: scheme.onSurface.withValues(alpha: 0.6),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  _fmt(bal),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 32,
                    fontWeight: FontWeight.w800,
                    color: balColor,
                    height: 1.15,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'درآمد منهای هزینه',
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 11.5,
                    color: scheme.onSurface.withValues(alpha: 0.45),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        // درآمد / هزینه
        Row(
          children: [
            Expanded(
              child: _dashMoneyCard(
                title: 'درآمد این ماه',
                value: _fmt(inc),
                color: Colors.green.shade700,
                icon: Icons.south_west_rounded,
                scheme: scheme,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _dashMoneyCard(
                title: 'هزینه این ماه',
                value: _fmt(exp),
                color: Colors.red.shade700,
                icon: Icons.north_east_rounded,
                scheme: scheme,
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        Text(
          'عملیات سریع',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: scheme.onSurface.withValues(alpha: 0.85),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: FilledButton.tonalIcon(
                onPressed: () => _openEditor(income: true),
                icon: Icon(Icons.add, color: Colors.green.shade700),
                label: Text(
                  'ثبت درآمد',
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    color: Colors.green.shade800,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  backgroundColor: Colors.green.withValues(alpha: 0.12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton.tonalIcon(
                onPressed: () => _openEditor(income: false),
                icon: Icon(Icons.remove, color: Colors.red.shade700),
                label: Text(
                  'ثبت هزینه',
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    color: Colors.red.shade800,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  backgroundColor: Colors.red.withValues(alpha: 0.12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            Expanded(
              child: Text(
                'بودجه این ماه',
                style: TextStyle(
                  fontFamily: 'Vazirmatn',
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface.withValues(alpha: 0.85),
                ),
              ),
            ),
            TextButton(
              onPressed: () => _tab.animateTo(2),
              child: const Text(
                'مدیریت',
                style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 12.5),
              ),
            ),
          ],
        ),
        _buildBudgetOverviewCard(scheme, exp),
        if (_planned.items.isNotEmpty) ...[
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: Text(
                  'برنامه‌های پیش‌رو',
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface.withValues(alpha: 0.85),
                  ),
                ),
              ),
              TextButton(
                onPressed: () => _tab.animateTo(3),
                child: const Text(
                  'همه',
                  style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 12.5),
                ),
              ),
            ],
          ),
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'تعهد هزینه: ${_fmt(_planned.upcomingExpenseTotal)}',
                          style: TextStyle(
                            fontFamily: 'Vazirmatn',
                            fontSize: 12.5,
                            color: Colors.red.shade700,
                          ),
                        ),
                      ),
                      Text(
                        'درآمد مورد انتظار: ${_fmt(_planned.upcomingIncomeTotal)}',
                        style: TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontSize: 12.5,
                          color: Colors.green.shade700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'این مبالغ در هزینه و درآمد واقعی ماه محاسبه نمی‌شوند.',
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 11,
                      color: scheme.onSurface.withValues(alpha: 0.45),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 22),
        Row(
          children: [
            Expanded(
              child: Text(
                'تراکنش‌های اخیر',
                style: TextStyle(
                  fontFamily: 'Vazirmatn',
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface.withValues(alpha: 0.85),
                ),
              ),
            ),
            if (items.isNotEmpty)
              TextButton(
                onPressed: () => _tab.animateTo(1),
                child: const Text(
                  'مشاهده همه',
                  style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 12.5),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        if (items.isEmpty)
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
              child: Column(
                children: [
                  Icon(Icons.receipt_long_outlined,
                      size: 40,
                      color: scheme.primary.withValues(alpha: 0.35)),
                  const SizedBox(height: 10),
                  const Text(
                    'این ماه تراکنشی ثبت نشده',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 14),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'از دکمه‌های بالا درآمد یا هزینه ثبت کنید',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 12,
                      color: scheme.onSurface.withValues(alpha: 0.5),
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          Card(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var i = 0; i < recent.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _dashRecentTile(recent[i], scheme),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _dashMoneyCard({
    required String title,
    required String value,
    required Color color,
    required IconData icon,
    required ColorScheme scheme,
  }) {
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: color.withValues(alpha: 0.08),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: color.withValues(alpha: 0.18)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        child: Column(
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(height: 6),
            Text(
              title,
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 11.5,
                color: scheme.onSurface.withValues(alpha: 0.55),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              value,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dashRecentTile(Expense e, ColorScheme scheme) {
    final j = Jalali.fromDateTime(e.date);
    final color = e.isIncome ? Colors.green.shade700 : Colors.red.shade700;
    return ListTile(
      dense: true,
      onTap: () => _openEditor(existing: e, income: e.isIncome),
      onLongPress: () => _delete(e),
      leading: CircleAvatar(
        radius: 18,
        backgroundColor: color.withValues(alpha: 0.12),
        child: Icon(
          e.isIncome ? Icons.south_west_rounded : Icons.north_east_rounded,
          size: 18,
          color: color,
        ),
      ),
      title: Text(
        e.title,
        style: const TextStyle(
          fontFamily: 'Vazirmatn',
          fontWeight: FontWeight.w600,
          fontSize: 14,
        ),
      ),
      subtitle: Text(
        '${e.category} · ${j.year}/${j.month}/${j.day}',
        style: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: 11.5,
          color: scheme.onSurface.withValues(alpha: 0.5),
        ),
      ),
      trailing: Text(
        '${e.isIncome ? '+' : '−'}${_fmt(e.amount)}',
        textAlign: TextAlign.center,
        style: TextStyle(
          fontFamily: 'Vazirmatn',
          fontWeight: FontWeight.w700,
          fontSize: 14,
          color: color,
        ),
      ),
    );
  }

  List<Expense> get _filteredMonthItems {
    var list = List<Expense>.from(_monthItems);
    final q = _searchCtrl.text.trim().toLowerCase();
    if (q.isNotEmpty) {
      list = list.where((e) {
        final title = e.title.toLowerCase();
        final note = (e.note ?? '').toLowerCase();
        final cat = e.category.toLowerCase();
        return title.contains(q) || note.contains(q) || cat.contains(q);
      }).toList();
    }
    if (_typeFilter == 'income') {
      list = list.where((e) => e.isIncome).toList();
    } else if (_typeFilter == 'expense') {
      list = list.where((e) => !e.isIncome).toList();
    }
    if (_categoryFilter != null) {
      final fid = _categoryFilter!;
      final fname = _categories.displayName(fid);
      list = list
          .where((e) =>
              e.category == fid ||
              e.category == fname ||
              _categories.displayName(e.category) == fname)
          .toList();
    }
    if (_minAmount != null) {
      list = list.where((e) => e.amount >= _minAmount!).toList();
    }
    if (_maxAmount != null) {
      list = list.where((e) => e.amount <= _maxAmount!).toList();
    }
    switch (_sortMode) {
      case 'oldest':
        list.sort((a, b) => a.date.compareTo(b.date));
        break;
      case 'amountDesc':
        list.sort((a, b) => b.amount.compareTo(a.amount));
        break;
      case 'amountAsc':
        list.sort((a, b) => a.amount.compareTo(b.amount));
        break;
      case 'newest':
      default:
        list.sort((a, b) => b.date.compareTo(a.date));
        break;
    }
    return list;
  }

  bool get _hasActiveFilters =>
      _searchCtrl.text.trim().isNotEmpty ||
      _typeFilter != 'all' ||
      _categoryFilter != null ||
      _minAmount != null ||
      _maxAmount != null ||
      _sortMode != 'newest';

  void _clearFilters() {
    setState(() {
      _searchCtrl.clear();
      _typeFilter = 'all';
      _categoryFilter = null;
      _minAmount = null;
      _maxAmount = null;
      _sortMode = 'newest';
    });
  }

  Future<void> _openFilterSheet() async {
    final minCtrl = TextEditingController(
        text: _minAmount != null ? _minAmount!.round().toString() : '');
    final maxCtrl = TextEditingController(
        text: _maxAmount != null ? _maxAmount!.round().toString() : '');
    String sort = _sortMode;
    String? cat = _categoryFilter;

    final cats = <String>{
      ..._categories.items.map((c) => c.id),
      ..._monthItems.map((e) => e.category),
    }.toList()
      ..sort();

    final applied = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            final bottom = MediaQuery.of(ctx).viewInsets.bottom;
            return Padding(
              padding: EdgeInsets.fromLTRB(20, 16, 20, 16 + bottom),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'فیلتر و مرتب‌سازی',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontFamily: 'Vazirmatn',
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Text('مرتب‌سازی',
                        style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final opt in [
                          ('newest', 'جدیدترین'),
                          ('oldest', 'قدیمی‌ترین'),
                          ('amountDesc', 'بیشترین مبلغ'),
                          ('amountAsc', 'کمترین مبلغ'),
                        ])
                          ChoiceChip(
                            label: Text(opt.$2,
                                style: const TextStyle(
                                    fontFamily: 'Vazirmatn', fontSize: 12)),
                            selected: sort == opt.$1,
                            onSelected: (_) => setLocal(() => sort = opt.$1),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    const Text('دسته',
                        style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        ChoiceChip(
                          label: const Text('همه',
                              style: TextStyle(
                                  fontFamily: 'Vazirmatn', fontSize: 12)),
                          selected: cat == null,
                          onSelected: (_) => setLocal(() => cat = null),
                        ),
                        for (final c in cats)
                          ChoiceChip(
                            label: Text(_categories.displayName(c),
                                style: const TextStyle(
                                    fontFamily: 'Vazirmatn', fontSize: 12)),
                            selected: cat == c,
                            onSelected: (_) => setLocal(() => cat = c),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Text('بازه مبلغ (${_moneyUnit()})',
                        style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13)),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: minCtrl,
                            keyboardType: TextInputType.number,
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontFamily: 'Vazirmatn'),
                            decoration: InputDecoration(
                              labelText: 'از',
                              labelStyle:
                                  const TextStyle(fontFamily: 'Vazirmatn'),
                              border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12)),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: maxCtrl,
                            keyboardType: TextInputType.number,
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontFamily: 'Vazirmatn'),
                            decoration: InputDecoration(
                              labelText: 'تا',
                              labelStyle:
                                  const TextStyle(fontFamily: 'Vazirmatn'),
                              border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12)),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(48)),
                      child: const Text('اعمال',
                          style: TextStyle(fontFamily: 'Vazirmatn')),
                    ),
                    TextButton(
                      onPressed: () {
                        sort = 'newest';
                        cat = null;
                        minCtrl.clear();
                        maxCtrl.clear();
                        Navigator.pop(ctx, true);
                      },
                      child: const Text('پاک کردن فیلترها',
                          style: TextStyle(fontFamily: 'Vazirmatn')),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );

    if (applied == true && mounted) {
      setState(() {
        _sortMode = sort;
        _categoryFilter = cat;
        final minV = NumFmt.parse(minCtrl.text);
        final maxV = NumFmt.parse(maxCtrl.text);
        _minAmount = minCtrl.text.trim().isEmpty ? null : minV;
        _maxAmount = maxCtrl.text.trim().isEmpty ? null : maxV;
      });
    }
    minCtrl.dispose();
    maxCtrl.dispose();
  }

  Widget _buildList() {
    final items = _filteredMonthItems;
    final scheme = Theme.of(context).colorScheme;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 14),
                  decoration: InputDecoration(
                    hintText: 'جست‌وجو در عنوان، یادداشت، دسته…',
                    hintStyle: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 13),
                    prefixIcon: const Icon(Icons.search, size: 20),
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                onPressed: _openFilterSheet,
                icon: Badge(
                  isLabelVisible: _hasActiveFilters,
                  child: const Icon(Icons.tune, size: 20),
                ),
                tooltip: 'فیلتر',
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 40,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            children: [
              for (final opt in [
                ('all', 'همه'),
                ('expense', 'هزینه'),
                ('income', 'درآمد'),
              ])
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: ChoiceChip(
                    label: Text(opt.$2,
                        style: const TextStyle(
                            fontFamily: 'Vazirmatn', fontSize: 12.5)),
                    selected: _typeFilter == opt.$1,
                    onSelected: (_) =>
                        setState(() => _typeFilter = opt.$1),
                  ),
                ),
              if (_hasActiveFilters)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: ActionChip(
                    label: const Text('پاک کردن فیلتر',
                        style: TextStyle(
                            fontFamily: 'Vazirmatn', fontSize: 12)),
                    onPressed: _clearFilters,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Expanded(
          child: items.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.search_off,
                            size: 40,
                            color: scheme.onSurface.withValues(alpha: 0.35)),
                        const SizedBox(height: 10),
                        Text(
                          _monthItems.isEmpty
                              ? 'تراکنشی در این ماه نیست'
                              : 'نتیجه‌ای با این فیلتر پیدا نشد',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              fontFamily: 'Vazirmatn', fontSize: 14),
                        ),
                        if (_hasActiveFilters) ...[
                          const SizedBox(height: 8),
                          TextButton(
                            onPressed: _clearFilters,
                            child: const Text('پاک کردن فیلترها',
                                style: TextStyle(fontFamily: 'Vazirmatn')),
                          ),
                        ],
                      ],
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 100),
                  itemCount: items.length,
                  itemBuilder: (ctx, i) {
                    final e = items[i];
                    final color =
                        e.isIncome ? Colors.green.shade700 : Colors.red.shade700;
                    final j = Jalali.fromDateTime(e.date);
                    return Dismissible(
                      key: Key('tx_${e.id}'),
                      direction: DismissDirection.endToStart,
                      confirmDismiss: (_) async {
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (dCtx) => AlertDialog(
                            title: const Text('حذف',
                                style: TextStyle(fontFamily: 'Vazirmatn')),
                            content: Text('«${e.title}» حذف شود؟',
                                style:
                                    const TextStyle(fontFamily: 'Vazirmatn')),
                            actions: [
                              TextButton(
                                  onPressed: () => Navigator.pop(dCtx, false),
                                  child: const Text('انصراف',
                                      style: TextStyle(
                                          fontFamily: 'Vazirmatn'))),
                              TextButton(
                                  onPressed: () => Navigator.pop(dCtx, true),
                                  child: const Text('حذف',
                                      style: TextStyle(
                                          fontFamily: 'Vazirmatn',
                                          color: Colors.red))),
                            ],
                          ),
                        );
                        if (ok != true) return false;
                        try {
                          await _store.remove(e.id);
                          return true;
                        } catch (err) {
                          _showStoreError(err);
                          return false;
                        }
                      },
                      background: Container(
                        alignment: Alignment.centerLeft,
                        padding: const EdgeInsets.only(left: 20),
                        color: Colors.red,
                        child: const Icon(Icons.delete, color: Colors.white),
                      ),
                      child: Card(
                        child: ListTile(
                          leading: CircleAvatar(
                            backgroundColor: color.withValues(alpha: 0.12),
                            child: Icon(
                              e.isIncome
                                  ? Icons.south_west_rounded
                                  : Icons.north_east_rounded,
                              color: color,
                              size: 18,
                            ),
                          ),
                          title: Text(e.title,
                              style: const TextStyle(
                                  fontFamily: 'Vazirmatn',
                                  fontWeight: FontWeight.w600)),
                          subtitle: Text(
                            '${e.category} · ${j.year}/${j.month}/${j.day}'
                            '${e.note != null && e.note!.isNotEmpty ? ' · ${e.note}' : ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontFamily: 'Vazirmatn', fontSize: 12),
                          ),
                          trailing: Text(
                            '${e.isIncome ? '+' : '−'}${_fmt(e.amount)}',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontFamily: 'Vazirmatn',
                              fontWeight: FontWeight.w700,
                              color: color,
                            ),
                          ),
                          onTap: () =>
                              _openEditor(existing: e, income: e.isIncome),
                          onLongPress: () => _delete(e),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  double _spentForCategory(String? category) {
    if (category == null) {
      return _monthItems
          .where((e) => !e.isIncome)
          .fold(0.0, (s, e) => s + e.amount);
    }
    final name = _categories.displayName(category);
    return _monthItems
        .where((e) =>
            !e.isIncome &&
            (e.category == category ||
                e.category == name ||
                _categories.displayName(e.category) == name))
        .fold(0.0, (s, e) => s + e.amount);
  }

  Widget _buildBudgetOverviewCard(ColorScheme scheme, double monthExp) {
    final total = _budgets.totalForMonth(_filterYear, _filterMonth);
    if (total == null) {
      return Card(
        margin: EdgeInsets.zero,
        child: ListTile(
          title: const Text(
            'بودجه‌ای برای این ماه تعریف نشده',
            style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13),
          ),
          trailing: TextButton(
            onPressed: () => _tab.animateTo(2),
            child: const Text('تعریف',
                style: TextStyle(fontFamily: 'Vazirmatn')),
          ),
        ),
      );
    }
    final spent = monthExp;
    final limit = total.limit;
    final ratio = limit > 0 ? (spent / limit).clamp(0.0, 1.5) : 0.0;
    final remain = limit - spent;
    final over = spent > limit;
    final near = !over && limit > 0 && spent / limit >= 0.8;
    final barColor = over
        ? scheme.error
        : (near ? Colors.orange : scheme.primary);

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    over
                        ? 'از بودجه عبور کرده‌اید'
                        : (near ? 'نزدیک به سقف بودجه' : 'مصرف بودجه'),
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: barColor,
                    ),
                  ),
                ),
                Text(
                  '${(ratio * 100).clamp(0, 999).toStringAsFixed(0)}٪',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontWeight: FontWeight.w800,
                    color: barColor,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: ratio.clamp(0.0, 1.0),
                minHeight: 10,
                backgroundColor: scheme.surfaceContainerHighest,
                color: barColor,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Text(
                  'مصرف: ${_fmt(spent)}',
                  style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 12),
                ),
                const Spacer(),
                Text(
                  over
                      ? 'تجاوز: ${_fmt(spent - limit)}'
                      : 'مانده: ${_fmt(remain)}',
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: barColor,
                  ),
                ),
              ],
            ),
            Text(
              'سقف: ${_fmt(limit)}',
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 11.5,
                color: scheme.onSurface.withValues(alpha: 0.5),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _editBudget({BudgetEntry? existing, String? category}) async {
    final limitCtrl = TextEditingController(
      text: existing != null ? existing.limit.round().toString() : '',
    );
    final title = category == null
        ? 'بودجه کل ماه'
        : 'بودجه دسته «$category»';

    if (existing != null && existing.limit > 0) {
      limitCtrl.text = NumFmt.format(existing.limit.round());
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title, style: const TextStyle(fontFamily: 'Vazirmatn')),
        content: TextField(
          controller: limitCtrl,
          keyboardType: TextInputType.number,
          textAlign: TextAlign.center,
          autofocus: true,
          inputFormatters: [
            FilteringTextInputFormatter.allow(
                RegExp(r'[\d.,۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩٫٬،]')),
            GroupedNumberFormatter(),
          ],
          style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 18),
          decoration: InputDecoration(
            labelText: 'سقف بودجه (${_moneyUnit()})',
            labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('انصراف',
                style: TextStyle(fontFamily: 'Vazirmatn')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('ذخیره',
                style: TextStyle(fontFamily: 'Vazirmatn')),
          ),
        ],
      ),
    );
    if (ok != true) {
      limitCtrl.dispose();
      return;
    }
    final limit = NumFmt.parse(limitCtrl.text);
    limitCtrl.dispose();
    if (limit <= 0) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('مبلغ بودجه باید بیشتر از صفر باشد',
            style: TextStyle(fontFamily: 'Vazirmatn')),
      ));
      return;
    }
    final entry = BudgetEntry(
      id: existing?.id ??
          '${_filterYear}_${_filterMonth}_${category ?? 'total'}',
      year: _filterYear,
      month: _filterMonth,
      category: category,
      limit: limit,
    );
    try {
      await _budgets.upsert(entry);
      if (mounted) setState(() {});
    } catch (e) {
      _showStoreError(e);
    }
  }

  Widget _buildBudgets(ColorScheme scheme) {
    final total = _budgets.totalForMonth(_filterYear, _filterMonth);
    final monthSpent = _monthExp;
    final catSpent = <String, double>{};
    for (final e in _monthItems) {
      if (e.isIncome) continue;
      catSpent[e.category] = (catSpent[e.category] ?? 0) + e.amount;
    }
    final catBudgets = _budgets
        .forMonth(_filterYear, _filterMonth)
        .where((b) => b.category != null)
        .toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
      children: [
        Text(
          'بودجه فقط از روی هزینه‌های ثبت‌شده محاسبه می‌شود؛ درآمدها در مصرف بودجه لحاظ نمی‌شوند.',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 12,
            height: 1.4,
            color: scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
        const SizedBox(height: 14),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'بودجه کل ماه',
                        style: TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => _editBudget(existing: total),
                      child: Text(
                        total == null ? 'تعریف' : 'ویرایش',
                        style: const TextStyle(fontFamily: 'Vazirmatn'),
                      ),
                    ),
                    if (total != null)
                      IconButton(
                        tooltip: 'حذف',
                        onPressed: () async {
                          try {
                            await _budgets.remove(total.id);
                            if (mounted) setState(() {});
                          } catch (e) {
                            _showStoreError(e);
                          }
                        },
                        icon: const Icon(Icons.delete_outline, size: 20),
                      ),
                  ],
                ),
                if (total == null)
                  const Text(
                    'هنوز سقف کلی برای این ماه تعیین نشده است.',
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13),
                  )
                else ...[
                  const SizedBox(height: 8),
                  _budgetProgressBlock(
                    scheme: scheme,
                    spent: monthSpent,
                    limit: total.limit,
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            const Expanded(
              child: Text(
                'بودجه دسته‌ها',
                style: TextStyle(
                  fontFamily: 'Vazirmatn',
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: () async {
                final cat = await showModalBottomSheet<String>(
                  context: context,
                  builder: (ctx) => SafeArea(
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        const Padding(
                          padding: EdgeInsets.all(16),
                          child: Text(
                            'انتخاب دسته',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontFamily: 'Vazirmatn',
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        for (final c in _categories.active(income: false))
                          ListTile(
                            title: Text(c.name,
                                style:
                                    const TextStyle(fontFamily: 'Vazirmatn')),
                            onTap: () => Navigator.pop(ctx, c.id),
                          ),
                      ],
                    ),
                  ),
                );
                if (cat != null) {
                  final existing = _budgets.categoryForMonth(
                      _filterYear, _filterMonth, cat);
                  await _editBudget(existing: existing, category: cat);
                }
              },
              icon: const Icon(Icons.add, size: 18),
              label: const Text('دسته',
                  style: TextStyle(fontFamily: 'Vazirmatn')),
            ),
          ],
        ),
        if (catBudgets.isEmpty)
          Card(
            margin: EdgeInsets.zero,
            child: const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'بودجه دسته‌ای تعریف نشده است.',
                style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13),
              ),
            ),
          )
        else
          ...catBudgets.map((b) {
            final spent = _spentForCategory(b.category);
            return Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 8, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _categories.displayName(b.category ?? ''),
                            style: const TextStyle(
                              fontFamily: 'Vazirmatn',
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.edit_outlined, size: 18),
                          onPressed: () =>
                              _editBudget(existing: b, category: b.category),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline, size: 18),
                          onPressed: () async {
                            try {
                              await _budgets.remove(b.id);
                              if (mounted) setState(() {});
                            } catch (e) {
                              _showStoreError(e);
                            }
                          },
                        ),
                      ],
                    ),
                    _budgetProgressBlock(
                      scheme: scheme,
                      spent: spent,
                      limit: b.limit,
                    ),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }

  Widget _budgetProgressBlock({
    required ColorScheme scheme,
    required double spent,
    required double limit,
  }) {
    final ratio = limit > 0 ? spent / limit : 0.0;
    final over = spent > limit;
    final near = !over && limit > 0 && ratio >= 0.8;
    final color =
        over ? scheme.error : (near ? Colors.orange : scheme.primary);
    final remain = limit - spent;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: ratio.clamp(0.0, 1.0),
            minHeight: 10,
            backgroundColor: scheme.surfaceContainerHighest,
            color: color,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Text(
              'مصرف ${_fmt(spent)}',
              style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 12),
            ),
            const Spacer(),
            Text(
              over ? 'تجاوز ${_fmt(-remain)}' : 'مانده ${_fmt(remain)}',
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ],
        ),
        Text(
          'سقف ${_fmt(limit)} · ${(ratio * 100).clamp(0, 999).toStringAsFixed(0)}٪',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 11.5,
            color: scheme.onSurface.withValues(alpha: 0.5),
          ),
        ),
        if (over || near)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              over ? 'از سقف بودجه عبور کرده‌اید.' : 'به سقف بودجه نزدیک شده‌اید.',
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 12,
                color: color,
              ),
            ),
          ),
      ],
    );
  }

  // ---- گزارش ----
  int _reportMode = 0; // 0 ماهانه 1 سالانه 2 کل
  int _reportYear = 0; // init on first build from filter

  Future<void> _openPlannedEditor({PlannedItem? existing, bool income = false}) async {
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final amountCtrl = TextEditingController(
      text: existing != null && existing.amount > 0
          ? (CurrencyProvider.bound?.formatAmount(existing.amount) ??
              NumFmt.format(existing.amount.round()))
          : '',
    );
    final noteCtrl = TextEditingController(text: existing?.note ?? '');
    var isIncome = existing?.isIncome ?? income;
    var due = existing?.dueDate ?? DateTime.now().add(const Duration(days: 7));
    var category = existing != null
        ? _categories.resolveId(existing.category, isIncome: isIncome)
        : (_categories.active(income: isIncome).isNotEmpty
            ? _categories.active(income: isIncome).first.id
            : '');

    final saved = await showModalBottomSheet<PlannedItem>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            final bottom = MediaQuery.of(ctx).viewInsets.bottom;
            final cats = _categories.active(income: isIncome);
            final j = Jalali.fromDateTime(due);
            return Padding(
              padding: EdgeInsets.fromLTRB(20, 12, 20, 16 + bottom),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      existing == null
                          ? (isIncome
                              ? 'درآمد برنامه‌ریزی‌شده'
                              : 'هزینه برنامه‌ریزی‌شده')
                          : 'ویرایش برنامه',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontFamily: 'Vazirmatn',
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 12),
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(
                          value: false,
                          label: Text('هزینه',
                              style: TextStyle(fontFamily: 'Vazirmatn')),
                        ),
                        ButtonSegment(
                          value: true,
                          label: Text('درآمد',
                              style: TextStyle(fontFamily: 'Vazirmatn')),
                        ),
                      ],
                      selected: {isIncome},
                      onSelectionChanged: (s) => setLocal(() {
                        isIncome = s.first;
                        final act = _categories.active(income: isIncome);
                        category = act.isNotEmpty ? act.first.id : '';
                      }),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: amountCtrl,
                      keyboardType: TextInputType.number,
                      textAlign: TextAlign.center,
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(
                            r'[\d.,۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩٫٬،]')),
                        GroupedNumberFormatter(),
                      ],
                      style: const TextStyle(
                        fontFamily: 'Vazirmatn',
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                      ),
                      decoration: InputDecoration(
                        labelText: 'مبلغ (${_moneyUnit()})',
                        labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: titleCtrl,
                      style: const TextStyle(fontFamily: 'Vazirmatn'),
                      decoration: const InputDecoration(
                        labelText: 'عنوان',
                        labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final c in cats)
                          ChoiceChip(
                            label: Text(c.name,
                                style: const TextStyle(
                                    fontFamily: 'Vazirmatn', fontSize: 12)),
                            selected: category == c.id,
                            onSelected: (_) =>
                                setLocal(() => category = c.id),
                          ),
                      ],
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('سررسید',
                          style: TextStyle(fontFamily: 'Vazirmatn')),
                      subtitle: Text(
                        '${j.day} ${Jalali.monthNames[j.month - 1]} ${j.year}',
                        style: const TextStyle(
                            fontFamily: 'Vazirmatn',
                            fontWeight: FontWeight.w600),
                      ),
                      trailing: TextButton(
                        onPressed: () async {
                          final picked = await showJalaliDatePicker(
                            context: ctx,
                            initial: Jalali.fromDateTime(due),
                          );
                          if (picked != null) {
                            setLocal(() => due = picked.toDateTime());
                          }
                        },
                        child: const Text('تغییر',
                            style: TextStyle(fontFamily: 'Vazirmatn')),
                      ),
                    ),
                    TextField(
                      controller: noteCtrl,
                      style: const TextStyle(fontFamily: 'Vazirmatn'),
                      decoration: const InputDecoration(
                        labelText: 'یادداشت (اختیاری)',
                        labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 14),
                    FilledButton(
                      onPressed: () {
                        final title = titleCtrl.text.trim();
                        final amount = CurrencyProvider.bound?.fromInput(NumFmt.parse(amountCtrl.text)) ??
                            NumFmt.parse(amountCtrl.text);
                        if (title.isEmpty || amount <= 0) return;
                        Navigator.pop(
                          ctx,
                          PlannedItem(
                            id: existing?.id ??
                                DateTime.now()
                                    .millisecondsSinceEpoch
                                    .toString(),
                            title: title,
                            amount: amount,
                            category: category,
                            dueDate: due,
                            note: noteCtrl.text.trim().isEmpty
                                ? null
                                : noteCtrl.text.trim(),
                            isIncome: isIncome,
                          ),
                        );
                      },
                      style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(48)),
                      child: const Text('ذخیره برنامه',
                          style: TextStyle(fontFamily: 'Vazirmatn')),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    titleCtrl.dispose();
    amountCtrl.dispose();
    noteCtrl.dispose();
    if (saved == null) return;
    try {
      await _planned.upsert(saved);
      if (mounted) setState(() {});
    } catch (e) {
      _showStoreError(e);
    }
  }

  Future<void> _convertPlanned(PlannedItem p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('ثبت به‌عنوان تراکنش واقعی',
            style: TextStyle(fontFamily: 'Vazirmatn')),
        content: Text(
          '«${p.title}» به تراکنش واقعی تبدیل شود و از فهرست برنامه حذف شود؟',
          style: const TextStyle(fontFamily: 'Vazirmatn'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('انصراف',
                style: TextStyle(fontFamily: 'Vazirmatn')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('ثبت',
                style: TextStyle(fontFamily: 'Vazirmatn')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final expense = Expense(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      title: p.title,
      amount: p.amount,
      category: p.category,
      date: p.dueDate,
      note: p.note,
      isIncome: p.isIncome,
    );
    try {
      await _store.add(expense);
      await _planned.remove(p.id);
      if (mounted) setState(() {});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('تراکنش واقعی ثبت شد',
              style: TextStyle(fontFamily: 'Vazirmatn')),
        ));
      }
    } catch (e) {
      _showStoreError(e);
    }
  }

  Widget _buildPlanned(ColorScheme scheme) {
    final items = _planned.items;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
      children: [
        Text(
          'هزینه و درآمد برنامه‌ریزی‌شده در آمار واقعی ماه محاسبه نمی‌شوند تا وقتی که به تراکنش واقعی تبدیل شوند.',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 12,
            height: 1.4,
            color: scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: FilledButton.tonalIcon(
                onPressed: () => _openPlannedEditor(income: false),
                icon: Icon(Icons.event, color: Colors.red.shade700),
                label: Text('هزینه آینده',
                    style: TextStyle(
                        fontFamily: 'Vazirmatn',
                        color: Colors.red.shade800)),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton.tonalIcon(
                onPressed: () => _openPlannedEditor(income: true),
                icon: Icon(Icons.event_available, color: Colors.green.shade700),
                label: Text('درآمد آینده',
                    style: TextStyle(
                        fontFamily: 'Vazirmatn',
                        color: Colors.green.shade800)),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    children: [
                      const Text('تعهد هزینه',
                          style:
                              TextStyle(fontFamily: 'Vazirmatn', fontSize: 12)),
                      Text(
                        _fmt(_planned.upcomingExpenseTotal),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontWeight: FontWeight.w800,
                          color: Colors.red.shade700,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Column(
                    children: [
                      const Text('درآمد مورد انتظار',
                          style:
                              TextStyle(fontFamily: 'Vazirmatn', fontSize: 12)),
                      Text(
                        _fmt(_planned.upcomingIncomeTotal),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontWeight: FontWeight.w800,
                          color: Colors.green.shade700,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        if (items.isEmpty)
          Card(
            margin: EdgeInsets.zero,
            child: const Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'برنامه‌ای ثبت نشده است.',
                textAlign: TextAlign.center,
                style: TextStyle(fontFamily: 'Vazirmatn'),
              ),
            ),
          )
        else
          ...items.map((p) {
            final j = Jalali.fromDateTime(p.dueDate);
            final color =
                p.isIncome ? Colors.green.shade700 : Colors.red.shade700;
            final overdue = p.dueDate
                .isBefore(DateTime.now().subtract(const Duration(days: 1)));
            return Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: color.withValues(alpha: 0.12),
                  child: Icon(
                    p.isIncome ? Icons.south_west : Icons.north_east,
                    color: color,
                    size: 18,
                  ),
                ),
                title: Text(
                  p.title,
                  style: const TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  '${_categories.displayName(p.category)} · ${j.day} ${Jalali.monthNames[j.month - 1]} ${j.year}'
                  '${overdue ? ' · سررسید گذشته' : ''}',
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 12,
                    color: overdue ? scheme.error : null,
                  ),
                ),
                trailing: Text(
                  '${p.isIncome ? '+' : '−'}${_fmt(p.amount)}',
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontWeight: FontWeight.w700,
                    color: color,
                  ),
                ),
                onTap: () => _openPlannedEditor(existing: p, income: p.isIncome),
                onLongPress: () async {
                  final action = await showModalBottomSheet<String>(
                    context: context,
                    builder: (ctx) => SafeArea(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ListTile(
                            leading: const Icon(Icons.check_circle_outline),
                            title: const Text('ثبت به‌عنوان تراکنش واقعی',
                                style: TextStyle(fontFamily: 'Vazirmatn')),
                            onTap: () => Navigator.pop(ctx, 'convert'),
                          ),
                          ListTile(
                            leading: const Icon(Icons.edit_outlined),
                            title: const Text('ویرایش',
                                style: TextStyle(fontFamily: 'Vazirmatn')),
                            onTap: () => Navigator.pop(ctx, 'edit'),
                          ),
                          ListTile(
                            leading:
                                const Icon(Icons.delete_outline, color: Colors.red),
                            title: const Text('حذف برنامه',
                                style: TextStyle(
                                    fontFamily: 'Vazirmatn', color: Colors.red)),
                            onTap: () => Navigator.pop(ctx, 'delete'),
                          ),
                        ],
                      ),
                    ),
                  );
                  if (action == 'convert') {
                    await _convertPlanned(p);
                  } else if (action == 'edit') {
                    await _openPlannedEditor(existing: p, income: p.isIncome);
                  } else if (action == 'delete') {
                    try {
                      await _planned.remove(p.id);
                      if (mounted) setState(() {});
                    } catch (e) {
                      _showStoreError(e);
                    }
                  }
                },
              ),
            );
          }),
        const SizedBox(height: 28),
        const Text(
          'تراکنش‌های تکرارشونده',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontWeight: FontWeight.w700,
            fontSize: 15,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'مثل حقوق ماهانه یا اجاره. در باز شدن برنامه، سررسیدهای گذشته تا امروز به‌صورت خودکار ثبت می‌شوند (بدون تکرار).',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 12,
            height: 1.4,
            color: scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _openRecurringEditor(income: false),
                icon: const Icon(Icons.repeat, size: 18),
                label: const Text('هزینه تکراری',
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 12.5)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _openRecurringEditor(income: true),
                icon: const Icon(Icons.repeat, size: 18),
                label: const Text('درآمد تکراری',
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 12.5)),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (_recurring.items.isEmpty)
          const Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'قانون تکراری تعریف نشده است.',
                textAlign: TextAlign.center,
                style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13),
              ),
            ),
          )
        else
          ..._recurring.items.map((r) {
            final next = RecurringStore.nextDue(r);
            final jNext = next != null ? Jalali.fromDateTime(next) : null;
            final intervalLabel =
                r.interval == 'weekly' ? 'هفتگی' : 'ماهانه';
            return Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                title: Text(
                  r.title,
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontWeight: FontWeight.w600,
                    color: r.active
                        ? null
                        : scheme.onSurface.withValues(alpha: 0.45),
                  ),
                ),
                subtitle: Text(
                  '${r.isIncome ? 'درآمد' : 'هزینه'} · $intervalLabel · ${_categories.displayName(r.category)}'
                  '${jNext != null ? ' · بعدی: ${jNext.day}/${jNext.month}/${jNext.year}' : ' · متوقف'}'
                  '${r.active ? '' : ' · غیرفعال'}',
                  style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 12),
                ),
                trailing: Text(
                  _fmt(r.amount),
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontWeight: FontWeight.w700,
                    color: r.isIncome
                        ? Colors.green.shade700
                        : Colors.red.shade700,
                  ),
                ),
                onTap: () =>
                    _openRecurringEditor(existing: r, income: r.isIncome),
                onLongPress: () async {
                  final action = await showModalBottomSheet<String>(
                    context: context,
                    builder: (ctx) => SafeArea(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ListTile(
                            leading: Icon(r.active
                                ? Icons.pause_circle_outline
                                : Icons.play_circle_outline),
                            title: Text(
                              r.active ? 'توقف' : 'فعال‌سازی',
                              style: const TextStyle(fontFamily: 'Vazirmatn'),
                            ),
                            onTap: () => Navigator.pop(ctx, 'toggle'),
                          ),
                          ListTile(
                            leading: const Icon(Icons.edit_outlined),
                            title: const Text('ویرایش',
                                style: TextStyle(fontFamily: 'Vazirmatn')),
                            onTap: () => Navigator.pop(ctx, 'edit'),
                          ),
                          ListTile(
                            leading: const Icon(Icons.delete_outline,
                                color: Colors.red),
                            title: const Text('حذف قانون',
                                style: TextStyle(
                                    fontFamily: 'Vazirmatn',
                                    color: Colors.red)),
                            onTap: () => Navigator.pop(ctx, 'delete'),
                          ),
                        ],
                      ),
                    ),
                  );
                  if (action == 'toggle') {
                    try {
                      await _recurring.upsert(r.copyWith(active: !r.active));
                      if (mounted) setState(() {});
                    } catch (e) {
                      _showStoreError(e);
                    }
                  } else if (action == 'edit') {
                    await _openRecurringEditor(
                        existing: r, income: r.isIncome);
                  } else if (action == 'delete') {
                    try {
                      await _recurring.remove(r.id);
                      if (mounted) setState(() {});
                    } catch (e) {
                      _showStoreError(e);
                    }
                  }
                },
              ),
            );
          }),
      ],
    );
  }

  Future<void> _openRecurringEditor(
      {RecurringRule? existing, bool income = false}) async {
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final amountCtrl = TextEditingController(
      text: existing != null && existing.amount > 0
          ? (CurrencyProvider.bound?.formatAmount(existing.amount) ??
              NumFmt.format(existing.amount.round()))
          : '',
    );
    final noteCtrl = TextEditingController(text: existing?.note ?? '');
    var isIncome = existing?.isIncome ?? income;
    var interval = existing?.interval ?? 'monthly';
    var start = existing?.startDate ?? DateTime.now();
    var category = existing != null
        ? _categories.resolveId(existing.category, isIncome: isIncome)
        : (_categories.active(income: isIncome).isNotEmpty
            ? _categories.active(income: isIncome).first.id
            : '');

    final saved = await showModalBottomSheet<RecurringRule>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            final bottom = MediaQuery.of(ctx).viewInsets.bottom;
            final cats = _categories.active(income: isIncome);
            final j = Jalali.fromDateTime(start);
            return Padding(
              padding: EdgeInsets.fromLTRB(20, 12, 20, 16 + bottom),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      existing == null ? 'قانون تکرارشونده' : 'ویرایش قانون',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontFamily: 'Vazirmatn',
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 12),
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(
                            value: false,
                            label: Text('هزینه',
                                style: TextStyle(fontFamily: 'Vazirmatn'))),
                        ButtonSegment(
                            value: true,
                            label: Text('درآمد',
                                style: TextStyle(fontFamily: 'Vazirmatn'))),
                      ],
                      selected: {isIncome},
                      onSelectionChanged: (s) => setLocal(() {
                        isIncome = s.first;
                        final act = _categories.active(income: isIncome);
                        category = act.isNotEmpty ? act.first.id : '';
                      }),
                    ),
                    const SizedBox(height: 10),
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(
                            value: 'monthly',
                            label: Text('ماهانه',
                                style: TextStyle(fontFamily: 'Vazirmatn'))),
                        ButtonSegment(
                            value: 'weekly',
                            label: Text('هفتگی',
                                style: TextStyle(fontFamily: 'Vazirmatn'))),
                      ],
                      selected: {interval},
                      onSelectionChanged: (s) =>
                          setLocal(() => interval = s.first),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: amountCtrl,
                      keyboardType: TextInputType.number,
                      textAlign: TextAlign.center,
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(
                            r'[\d.,۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩٫٬،]')),
                        GroupedNumberFormatter(),
                      ],
                      style: const TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontSize: 20,
                          fontWeight: FontWeight.w800),
                      decoration: InputDecoration(
                        labelText: 'مبلغ (${_moneyUnit()})',
                        labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: titleCtrl,
                      style: const TextStyle(fontFamily: 'Vazirmatn'),
                      decoration: const InputDecoration(
                        labelText: 'عنوان (مثلاً حقوق / اجاره)',
                        labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final c in cats)
                          ChoiceChip(
                            label: Text(c.name,
                                style: const TextStyle(
                                    fontFamily: 'Vazirmatn', fontSize: 12)),
                            selected: category == c.id,
                            onSelected: (_) =>
                                setLocal(() => category = c.id),
                          ),
                      ],
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('تاریخ شروع',
                          style: TextStyle(fontFamily: 'Vazirmatn')),
                      subtitle: Text(
                        '${j.day} ${Jalali.monthNames[j.month - 1]} ${j.year}',
                        style: const TextStyle(
                            fontFamily: 'Vazirmatn',
                            fontWeight: FontWeight.w600),
                      ),
                      trailing: TextButton(
                        onPressed: () async {
                          final picked = await showJalaliDatePicker(
                            context: ctx,
                            initial: Jalali.fromDateTime(start),
                          );
                          if (picked != null) {
                            setLocal(() => start = picked.toDateTime());
                          }
                        },
                        child: const Text('تغییر',
                            style: TextStyle(fontFamily: 'Vazirmatn')),
                      ),
                    ),
                    TextField(
                      controller: noteCtrl,
                      style: const TextStyle(fontFamily: 'Vazirmatn'),
                      decoration: const InputDecoration(
                        labelText: 'یادداشت (اختیاری)',
                        labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () {
                        final title = titleCtrl.text.trim();
                        final amount = CurrencyProvider.bound?.fromInput(NumFmt.parse(amountCtrl.text)) ??
                            NumFmt.parse(amountCtrl.text);
                        if (title.isEmpty || amount <= 0) return;
                        Navigator.pop(
                          ctx,
                          RecurringRule(
                            id: existing?.id ??
                                'r_${DateTime.now().millisecondsSinceEpoch}',
                            title: title,
                            amount: amount,
                            category: category,
                            isIncome: isIncome,
                            note: noteCtrl.text.trim().isEmpty
                                ? null
                                : noteCtrl.text.trim(),
                            interval: interval,
                            startDate: start,
                            endDate: existing?.endDate,
                            active: existing?.active ?? true,
                            lastGenerated: existing?.lastGenerated,
                          ),
                        );
                      },
                      style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(48)),
                      child: const Text('ذخیره',
                          style: TextStyle(fontFamily: 'Vazirmatn')),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    titleCtrl.dispose();
    amountCtrl.dispose();
    noteCtrl.dispose();
    if (saved == null) return;
    try {
      await _recurring.upsert(saved);
      final n = await _recurring.generateDue(_store);
      if (mounted) {
        setState(() {});
        if (n > 0) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
              '$n تراکنش سررسیدشده ثبت شد',
              style: const TextStyle(fontFamily: 'Vazirmatn'),
            ),
          ));
        }
      }
    } catch (e) {
      _showStoreError(e);
    }
  }

  Future<void> _openGoalEditor({SavingsGoal? existing}) async {
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final targetCtrl = TextEditingController(
      text: existing != null && existing.target > 0
          ? NumFmt.format(existing.target.round())
          : '',
    );
    DateTime? deadline = existing?.deadline;

    final saved = await showModalBottomSheet<SavingsGoal>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            final bottom = MediaQuery.of(ctx).viewInsets.bottom;
            final j = deadline != null ? Jalali.fromDateTime(deadline!) : null;
            return Padding(
              padding: EdgeInsets.fromLTRB(20, 12, 20, 16 + bottom),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      existing == null ? 'هدف پس‌انداز جدید' : 'ویرایش هدف',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontFamily: 'Vazirmatn',
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: titleCtrl,
                      style: const TextStyle(fontFamily: 'Vazirmatn'),
                      decoration: const InputDecoration(
                        labelText: 'عنوان (مثلاً سفر / پیش‌پرداخت)',
                        labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: targetCtrl,
                      keyboardType: TextInputType.number,
                      textAlign: TextAlign.center,
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(
                            r'[\d.,۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩٫٬،]')),
                        GroupedNumberFormatter(),
                      ],
                      style: const TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontSize: 20,
                          fontWeight: FontWeight.w800),
                      decoration: InputDecoration(
                        labelText: 'مبلغ هدف (${_moneyUnit()})',
                        labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('مهلت (اختیاری)',
                          style: TextStyle(fontFamily: 'Vazirmatn')),
                      subtitle: Text(
                        j == null
                            ? 'تعیین نشده'
                            : '${j.day} ${Jalali.monthNames[j.month - 1]} ${j.year}',
                        style: const TextStyle(fontFamily: 'Vazirmatn'),
                      ),
                      trailing: TextButton(
                        onPressed: () async {
                          final picked = await showJalaliDatePicker(
                            context: ctx,
                            initial: Jalali.fromDateTime(
                                deadline ?? DateTime.now()),
                          );
                          if (picked != null) {
                            setLocal(() => deadline = picked.toDateTime());
                          }
                        },
                        child: const Text('انتخاب',
                            style: TextStyle(fontFamily: 'Vazirmatn')),
                      ),
                    ),
                    FilledButton(
                      onPressed: () {
                        final title = titleCtrl.text.trim();
                        final target = NumFmt.parse(targetCtrl.text);
                        if (title.isEmpty || target <= 0) return;
                        Navigator.pop(
                          ctx,
                          SavingsGoal(
                            id: existing?.id ??
                                's_${DateTime.now().millisecondsSinceEpoch}',
                            title: title,
                            target: target,
                            saved: existing?.saved ?? 0,
                            deadline: deadline,
                            createdAt: existing?.createdAt,
                          ),
                        );
                      },
                      style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(48)),
                      child: const Text('ذخیره',
                          style: TextStyle(fontFamily: 'Vazirmatn')),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    titleCtrl.dispose();
    targetCtrl.dispose();
    if (saved == null) return;
    try {
      await _savings.upsert(saved);
      if (mounted) setState(() {});
    } catch (e) {
      _showStoreError(e);
    }
  }

  Future<void> _addToGoal(SavingsGoal g) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('افزودن به «${g.title}»',
            style: const TextStyle(fontFamily: 'Vazirmatn')),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          textAlign: TextAlign.center,
          autofocus: true,
          inputFormatters: [
            FilteringTextInputFormatter.allow(
                RegExp(r'[\d.,۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩٫٬،]')),
            GroupedNumberFormatter(),
          ],
          style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 18),
          decoration: InputDecoration(
            labelText: 'مبلغ (${_moneyUnit()})',
            labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('انصراف',
                  style: TextStyle(fontFamily: 'Vazirmatn'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('افزودن',
                  style: TextStyle(fontFamily: 'Vazirmatn'))),
        ],
      ),
    );
    final amount = NumFmt.parse(ctrl.text);
    ctrl.dispose();
    if (ok != true || amount <= 0) return;
    try {
      await _savings.upsert(g.copyWith(saved: g.saved + amount));
      if (mounted) setState(() {});
    } catch (e) {
      _showStoreError(e);
    }
  }

  Future<void> _openReminderEditor({AppReminder? existing}) async {
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final noteCtrl = TextEditingController(text: existing?.note ?? '');
    var due = existing?.dueDate ?? DateTime.now().add(const Duration(days: 3));
    var enabled = existing?.enabled ?? true;

    final saved = await showModalBottomSheet<AppReminder>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            final bottom = MediaQuery.of(ctx).viewInsets.bottom;
            final j = Jalali.fromDateTime(due);
            return Padding(
              padding: EdgeInsets.fromLTRB(20, 12, 20, 16 + bottom),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'یادآوری داخل برنامه',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontFamily: 'Vazirmatn',
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'اعلان سیستم فعال نیست؛ یادآوری فقط داخل همین بخش دیده می‌شود.',
                      style: TextStyle(
                        fontFamily: 'Vazirmatn',
                        fontSize: 11.5,
                        color: Theme.of(ctx)
                            .colorScheme
                            .onSurface
                            .withValues(alpha: 0.5),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: titleCtrl,
                      style: const TextStyle(fontFamily: 'Vazirmatn'),
                      decoration: const InputDecoration(
                        labelText: 'عنوان (اجاره، قسط، قبض…)',
                        labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('تاریخ',
                          style: TextStyle(fontFamily: 'Vazirmatn')),
                      subtitle: Text(
                        '${j.day} ${Jalali.monthNames[j.month - 1]} ${j.year}',
                        style: const TextStyle(
                            fontFamily: 'Vazirmatn',
                            fontWeight: FontWeight.w600),
                      ),
                      trailing: TextButton(
                        onPressed: () async {
                          final picked = await showJalaliDatePicker(
                            context: ctx,
                            initial: Jalali.fromDateTime(due),
                          );
                          if (picked != null) {
                            setLocal(() => due = picked.toDateTime());
                          }
                        },
                        child: const Text('تغییر',
                            style: TextStyle(fontFamily: 'Vazirmatn')),
                      ),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('فعال',
                          style: TextStyle(fontFamily: 'Vazirmatn')),
                      value: enabled,
                      onChanged: (v) => setLocal(() => enabled = v),
                    ),
                    TextField(
                      controller: noteCtrl,
                      style: const TextStyle(fontFamily: 'Vazirmatn'),
                      decoration: const InputDecoration(
                        labelText: 'یادداشت (اختیاری)',
                        labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () {
                        final title = titleCtrl.text.trim();
                        if (title.isEmpty) return;
                        Navigator.pop(
                          ctx,
                          AppReminder(
                            id: existing?.id ??
                                'rm_${DateTime.now().millisecondsSinceEpoch}',
                            title: title,
                            dueDate: due,
                            enabled: enabled,
                            note: noteCtrl.text.trim().isEmpty
                                ? null
                                : noteCtrl.text.trim(),
                          ),
                        );
                      },
                      style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(48)),
                      child: const Text('ذخیره',
                          style: TextStyle(fontFamily: 'Vazirmatn')),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    titleCtrl.dispose();
    noteCtrl.dispose();
    if (saved == null) return;
    try {
      await _reminders.upsert(saved);
      if (mounted) setState(() {});
    } catch (e) {
      _showStoreError(e);
    }
  }

  Widget _buildGoals(ColorScheme scheme) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
      children: [
        Text(
          'اهداف پس‌انداز مستقل از موجودی حساب هستند و در درآمد/هزینه دوبار شمارش نمی‌شوند.',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 12,
            height: 1.4,
            color: scheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.tonalIcon(
          onPressed: () => _openGoalEditor(),
          icon: const Icon(Icons.flag_outlined),
          label: const Text('هدف جدید',
              style: TextStyle(fontFamily: 'Vazirmatn')),
        ),
        const SizedBox(height: 12),
        if (_savings.items.isEmpty)
          const Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Text(
                'هنوز هدفی تعریف نشده است.',
                textAlign: TextAlign.center,
                style: TextStyle(fontFamily: 'Vazirmatn'),
              ),
            ),
          )
        else
          ..._savings.items.map((g) {
            final j = g.deadline != null
                ? Jalali.fromDateTime(g.deadline!)
                : null;
            return Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            g.title,
                            style: const TextStyle(
                              fontFamily: 'Vazirmatn',
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.add_circle_outline, size: 22),
                          tooltip: 'افزودن مبلغ',
                          onPressed: () => _addToGoal(g),
                        ),
                        IconButton(
                          icon: const Icon(Icons.edit_outlined, size: 20),
                          onPressed: () => _openGoalEditor(existing: g),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline, size: 20),
                          onPressed: () async {
                            try {
                              await _savings.remove(g.id);
                              if (mounted) setState(() {});
                            } catch (e) {
                              _showStoreError(e);
                            }
                          },
                        ),
                      ],
                    ),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: LinearProgressIndicator(
                        value: g.progress,
                        minHeight: 10,
                        backgroundColor: scheme.surfaceContainerHighest,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Text(
                          '${_fmt(g.saved)} از ${_fmt(g.target)}',
                          style: const TextStyle(
                              fontFamily: 'Vazirmatn', fontSize: 12.5),
                        ),
                        const Spacer(),
                        Text(
                          'مانده ${_fmt(g.remaining)}',
                          style: TextStyle(
                            fontFamily: 'Vazirmatn',
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: scheme.primary,
                          ),
                        ),
                      ],
                    ),
                    if (j != null)
                      Text(
                        'مهلت: ${j.day} ${Jalali.monthNames[j.month - 1]} ${j.year}',
                        style: TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontSize: 11.5,
                          color: scheme.onSurface.withValues(alpha: 0.5),
                        ),
                      ),
                  ],
                ),
              ),
            );
          }),
        const SizedBox(height: 24),
        Row(
          children: [
            const Expanded(
              child: Text(
                'یادآوری‌ها',
                style: TextStyle(
                  fontFamily: 'Vazirmatn',
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: () => _openReminderEditor(),
              icon: const Icon(Icons.alarm_add, size: 18),
              label: const Text('جدید',
                  style: TextStyle(fontFamily: 'Vazirmatn')),
            ),
          ],
        ),
        Text(
          'بدون دسترسی اعلان سیستم؛ فقط نمایش داخل برنامه.',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: 11.5,
            color: scheme.onSurface.withValues(alpha: 0.45),
          ),
        ),
        const SizedBox(height: 8),
        if (_reminders.items.isEmpty)
          const Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'یادآوری ثبت نشده است.',
                textAlign: TextAlign.center,
                style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13),
              ),
            ),
          )
        else
          ..._reminders.items.map((r) {
            final j = Jalali.fromDateTime(r.dueDate);
            final overdue = r.enabled &&
                r.dueDate.isBefore(
                    DateTime.now().subtract(const Duration(days: 0)));
            return Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: Icon(
                  r.enabled ? Icons.alarm : Icons.alarm_off,
                  color: r.enabled ? scheme.primary : scheme.outline,
                ),
                title: Text(
                  r.title,
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontWeight: FontWeight.w600,
                    color: r.enabled
                        ? null
                        : scheme.onSurface.withValues(alpha: 0.45),
                  ),
                ),
                subtitle: Text(
                  '${j.day} ${Jalali.monthNames[j.month - 1]} ${j.year}'
                  '${overdue ? ' · رسیده' : ''}'
                  '${r.note != null ? ' · ${r.note}' : ''}',
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 12,
                    color: overdue ? scheme.error : null,
                  ),
                ),
                onTap: () => _openReminderEditor(existing: r),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline, size: 20),
                  onPressed: () async {
                    try {
                      await _reminders.remove(r.id);
                      if (mounted) setState(() {});
                    } catch (e) {
                      _showStoreError(e);
                    }
                  },
                ),
              ),
            );
          }),
      ],
    );
  }

  Widget _buildReports(ColorScheme scheme) {
    if (_reportYear == 0) _reportYear = _filterYear;
    final all = _store.items.toList();

    List<Expense> scope;
    String periodLabel;
    List<Expense> prevScope = const [];

    if (_reportMode == 0) {
      scope = ReportLogic.inJalaliMonth(all, _filterYear, _filterMonth);
      prevScope = ReportLogic.inJalaliMonth(
        all,
        _filterMonth == 1 ? _filterYear - 1 : _filterYear,
        _filterMonth == 1 ? 12 : _filterMonth - 1,
      );
      periodLabel =
          '${Jalali.monthNames[_filterMonth - 1]} $_filterYear';
    } else if (_reportMode == 1) {
      scope = ReportLogic.inJalaliYear(all, _reportYear);
      prevScope = ReportLogic.inJalaliYear(all, _reportYear - 1);
      periodLabel = 'سال $_reportYear';
    } else {
      scope = all;
      periodLabel = 'کل دوره';
    }

    final inc = ReportLogic.sumIncome(scope);
    final exp = ReportLogic.sumExpense(scope);
    final bal = ReportLogic.balance(scope);
    final cats = ReportLogic.expenseByCategory(scope);
    final topCat = ReportLogic.topExpenseCategory(scope);
    final prevExp = ReportLogic.sumExpense(prevScope);
    final changePct = _reportMode == 2
        ? null
        : ReportLogic.expenseChangePercent(exp, prevExp);

    final yearItems = _reportMode == 1
        ? scope
        : ReportLogic.inJalaliYear(all, _reportYear == 0 ? _filterYear : _reportYear);
    final costliest = ReportLogic.costliestMonth(yearItems);
    final avgMonth = ReportLogic.averageMonthlyExpense(yearItems);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
      children: [
        Center(
          child: SegmentedButton<int>(
            segments: const [
              ButtonSegment(
                  value: 0,
                  label: Text('ماهانه',
                      style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 12))),
              ButtonSegment(
                  value: 1,
                  label: Text('سالانه',
                      style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 12))),
              ButtonSegment(
                  value: 2,
                  label: Text('کل دوره',
                      style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 12))),
            ],
            selected: {_reportMode},
            onSelectionChanged: (s) => setState(() => _reportMode = s.first),
          ),
        ),
        if (_reportMode == 1) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              IconButton.filledTonal(
                tooltip: 'سال قبل',
                onPressed: () => setState(() => _reportYear--),
                icon: const Icon(Icons.arrow_forward_ios_rounded, size: 18),
              ),
              Expanded(
                child: Text(
                  'سال $_reportYear',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
              ),
              IconButton.filledTonal(
                tooltip: 'سال بعد',
                onPressed: () => setState(() => _reportYear++),
                icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
              ),
            ],
          ),
        ] else if (_reportMode == 0) ...[
          const SizedBox(height: 8),
          Text(
            'بر اساس ماه انتخاب‌شده در بالای صفحه: $periodLabel',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: 'Vazirmatn',
              fontSize: 12,
              color: scheme.onSurface.withValues(alpha: 0.55),
            ),
          ),
        ],
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () async {
              try {
                final file = await FinancialDataPort.buildReportPdf(
                  periodLabel: periodLabel,
                  income: inc,
                  expense: exp,
                  balance: bal,
                  txCount: scope.length,
                  categories: {
                    for (final e in cats.entries)
                      _categories.displayName(e.key): e.value,
                  },
                  topCategory: topCat == null
                      ? null
                      : _categories.displayName(topCat),
                  changePercent: changePct,
                );
                if (!mounted) return;
                final inDownloads = file.path.contains('/Download');
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                  content: Text(
                    inDownloads
                        ? 'PDF در پوشه دانلودها ذخیره شد:\n${file.path}'
                        : 'دسترسی دانلود محدود بود؛ در حافظه اپ ذخیره شد:\n${file.path}',
                    style: const TextStyle(fontFamily: 'Vazirmatn'),
                  ),
                  duration: const Duration(seconds: 5),
                ));
              } catch (e) {
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                  content: Text(
                    'خطا در ساخت PDF: $e',
                    style: const TextStyle(fontFamily: 'Vazirmatn'),
                  ),
                ));
              }
            },
            icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
            label: const Text(
              'خروجی PDF',
              style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 12.5),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Text(
                  periodLabel,
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 13,
                    color: scheme.onSurface.withValues(alpha: 0.55),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _fmt(bal),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                    color: bal >= 0 ? scheme.primary : scheme.error,
                  ),
                ),
                const Text(
                  'مانده',
                  style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 12),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: _reportStat(
                        'درآمد',
                        _fmt(inc),
                        Colors.green.shade700,
                      ),
                    ),
                    Expanded(
                      child: _reportStat(
                        'هزینه',
                        _fmt(exp),
                        Colors.red.shade700,
                      ),
                    ),
                    Expanded(
                      child: _reportStat(
                        'تراکنش',
                        '${scope.length}',
                        scheme.primary,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          'مقایسه درآمد و هزینه',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontWeight: FontWeight.w700,
            color: scheme.onSurface.withValues(alpha: 0.85),
          ),
        ),
        const SizedBox(height: 8),
        _barCompare(scheme, inc, exp),
        if (_reportMode == 1) ...[
          const SizedBox(height: 16),
          Text(
            'روند ماه‌های سال',
            style: TextStyle(
              fontFamily: 'Vazirmatn',
              fontWeight: FontWeight.w700,
              color: scheme.onSurface.withValues(alpha: 0.85),
            ),
          ),
          const SizedBox(height: 8),
          _yearTrendChart(scheme, yearItems),
        ],
        const SizedBox(height: 16),
        Text(
          'سهم دسته‌های هزینه',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontWeight: FontWeight.w700,
            color: scheme.onSurface.withValues(alpha: 0.85),
          ),
        ),
        const SizedBox(height: 8),
        if (cats.isEmpty)
          Card(
            margin: EdgeInsets.zero,
            child: const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'در این بازه هزینه‌ای ثبت نشده است.',
                style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13),
              ),
            ),
          )
        else
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                children: [
                  for (final e in cats.entries) ...[
                    _catShareRow(scheme, e.key, e.value, exp),
                    const SizedBox(height: 10),
                  ],
                ],
              ),
            ),
          ),
        const SizedBox(height: 16),
        Text(
          'تحلیل',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontWeight: FontWeight.w700,
            color: scheme.onSurface.withValues(alpha: 0.85),
          ),
        ),
        const SizedBox(height: 8),
        Card(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              ListTile(
                title: const Text('بیشترین دسته هزینه',
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13)),
                trailing: Text(
                  topCat ?? '—',
                  style: const TextStyle(
                      fontFamily: 'Vazirmatn', fontWeight: FontWeight.w700),
                ),
              ),
              if (_reportMode != 2) ...[
                const Divider(height: 1),
                ListTile(
                  title: const Text('تغییر هزینه نسبت به دوره قبل',
                      style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13)),
                  trailing: Text(
                    changePct == null
                        ? 'داده کافی نیست'
                        : '${changePct >= 0 ? '+' : ''}${changePct.toStringAsFixed(1)}٪',
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontWeight: FontWeight.w700,
                      color: changePct == null
                          ? scheme.onSurface
                          : (changePct > 0
                              ? Colors.red.shade700
                              : Colors.green.shade700),
                    ),
                  ),
                ),
              ],
              if (_reportMode == 1 || _reportMode == 2) ...[
                const Divider(height: 1),
                ListTile(
                  title: const Text('پرهزینه‌ترین ماه (در سال گزارش)',
                      style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13)),
                  trailing: Text(
                    costliest == null
                        ? '—'
                        : Jalali.monthNames[costliest - 1],
                    style: const TextStyle(
                        fontFamily: 'Vazirmatn', fontWeight: FontWeight.w700),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  title: const Text('میانگین هزینه ماه‌های دارای داده',
                      style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13)),
                  trailing: Text(
                    avgMonth <= 0 ? '—' : _fmt(avgMonth),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontFamily: 'Vazirmatn', fontWeight: FontWeight.w700),
                  ),
                ),
              ],
              if (scope.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    'برای این بازه تراکنشی نیست؛ تحلیلی نمایش داده نمی‌شود.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _reportStat(String title, String value, Color color) {
    return Column(
      children: [
        Text(title,
            style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 11)),
        const SizedBox(height: 4),
        Text(
          value,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontWeight: FontWeight.w800,
            fontSize: 14,
            color: color,
          ),
        ),
      ],
    );
  }

  Widget _barCompare(ColorScheme scheme, double inc, double exp) {
    final maxV = [inc, exp, 1.0].reduce((a, b) => a > b ? a : b);
    Widget bar(String label, double v, Color c) {
      final w = (v / maxV).clamp(0.0, 1.0);
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(label,
                    style:
                        const TextStyle(fontFamily: 'Vazirmatn', fontSize: 12)),
                const Spacer(),
                Text(_fmt(v),
                    style: TextStyle(
                        fontFamily: 'Vazirmatn',
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: c)),
              ],
            ),
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: w,
                minHeight: 12,
                backgroundColor: scheme.surfaceContainerHighest,
                color: c,
              ),
            ),
          ],
        ),
      );
    }

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: [
            bar('درآمد', inc, Colors.green.shade700),
            bar('هزینه', exp, Colors.red.shade700),
          ],
        ),
      ),
    );
  }

  Widget _catShareRow(
      ColorScheme scheme, String name, double value, double totalExp) {
    final pct = totalExp > 0 ? value / totalExp : 0.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(name,
                  style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 13)),
            ),
            Text(
              '${_fmt(value)} (${(pct * 100).toStringAsFixed(0)}٪)',
              style: const TextStyle(
                  fontFamily: 'Vazirmatn',
                  fontSize: 12,
                  fontWeight: FontWeight.w600),
            ),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: pct.clamp(0.0, 1.0),
            minHeight: 8,
            backgroundColor: scheme.surfaceContainerHighest,
          ),
        ),
      ],
    );
  }

  Widget _yearTrendChart(ColorScheme scheme, List<Expense> yearItems) {
    final expM = ReportLogic.monthlyExpenses(yearItems);
    final incM = ReportLogic.monthlyIncomes(yearItems);
    final maxV = [
      ...expM.values,
      ...incM.values,
      1.0,
    ].reduce((a, b) => a > b ? a : b);

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 12, 8, 8),
        child: SizedBox(
          height: 140,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var m = 1; m <= 12; m++)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 1.5),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Expanded(
                                child: Container(
                                  height: 100 *
                                      ((incM[m] ?? 0) / maxV).clamp(0.0, 1.0),
                                  decoration: BoxDecoration(
                                    color: Colors.green.withValues(alpha: 0.75),
                                    borderRadius: const BorderRadius.vertical(
                                        top: Radius.circular(3)),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 1),
                              Expanded(
                                child: Container(
                                  height: 100 *
                                      ((expM[m] ?? 0) / maxV).clamp(0.0, 1.0),
                                  decoration: BoxDecoration(
                                    color: Colors.red.withValues(alpha: 0.75),
                                    borderRadius: const BorderRadius.vertical(
                                        top: Radius.circular(3)),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '$m',
                          style: TextStyle(
                            fontFamily: 'Vazirmatn',
                            fontSize: 9,
                            color: scheme.onSurface.withValues(alpha: 0.55),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCategories(ColorScheme scheme) {
    final expenseCats = _categories.allForKind(income: false);
    final incomeCats = _categories.allForKind(income: true);

    bool used(String idOrName) {
      final name = _categories.displayName(idOrName);
      for (final e in _store.items) {
        if (e.category == idOrName ||
            e.category == name ||
            _categories.displayName(e.category) == name) {
          return true;
        }
      }
      for (final b in _budgets.items) {
        if (b.category == null) continue;
        if (b.category == idOrName ||
            b.category == name ||
            _categories.displayName(b.category!) == name) {
          return true;
        }
      }
      return false;
    }

    Future<void> addOrEdit({AppCategory? existing, required bool income}) async {
      final nameCtrl =
          TextEditingController(text: existing?.name ?? '');
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(
            existing == null
                ? (income ? 'دسته درآمد جدید' : 'دسته هزینه جدید')
                : 'ویرایش دسته',
            style: const TextStyle(fontFamily: 'Vazirmatn'),
          ),
          content: TextField(
            controller: nameCtrl,
            autofocus: true,
            style: const TextStyle(fontFamily: 'Vazirmatn'),
            decoration: const InputDecoration(
              labelText: 'نام دسته',
              labelStyle: TextStyle(fontFamily: 'Vazirmatn'),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('انصراف',
                  style: TextStyle(fontFamily: 'Vazirmatn')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('ذخیره',
                  style: TextStyle(fontFamily: 'Vazirmatn')),
            ),
          ],
        ),
      );
      final name = nameCtrl.text.trim();
      nameCtrl.dispose();
      if (ok != true || name.isEmpty) return;
      final cat = existing != null
          ? existing.copyWith(name: name, archived: false)
          : AppCategory(
              id: 'custom_${DateTime.now().millisecondsSinceEpoch}',
              name: name,
              isIncome: income,
            );
      try {
        await _categories.upsert(cat);
        if (mounted) setState(() {});
      } catch (e) {
        _showStoreError(e);
      }
    }

    Widget section(String title, List<AppCategory> list, bool income) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: () => addOrEdit(income: income),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('جدید',
                    style: TextStyle(fontFamily: 'Vazirmatn')),
              ),
            ],
          ),
          if (list.isEmpty)
            const Text('—', style: TextStyle(fontFamily: 'Vazirmatn'))
          else
            ...list.map((c) {
              return Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  title: Text(
                    c.name,
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      decoration:
                          c.archived ? TextDecoration.lineThrough : null,
                      color: c.archived
                          ? scheme.onSurface.withValues(alpha: 0.45)
                          : null,
                    ),
                  ),
                  subtitle: Text(
                    c.archived
                        ? 'آرشیو شده'
                        : (c.builtIn ? 'پیش‌فرض' : 'سفارشی'),
                    style: const TextStyle(
                        fontFamily: 'Vazirmatn', fontSize: 11.5),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'ویرایش نام',
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        onPressed: () =>
                            addOrEdit(existing: c, income: income),
                      ),
                      IconButton(
                        tooltip: c.archived ? 'فعال‌سازی' : 'حذف/آرشیو',
                        icon: Icon(
                          c.archived
                              ? Icons.unarchive_outlined
                              : Icons.delete_outline,
                          size: 18,
                        ),
                        onPressed: () async {
                          try {
                            if (c.archived) {
                              await _categories
                                  .upsert(c.copyWith(archived: false));
                            } else {
                              final r = await _categories.removeOrArchive(
                                c.id,
                                isUsed: used,
                              );
                              if (mounted && r == 'archived') {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      'دسته در تراکنش/بودجه استفاده شده و آرشیو شد',
                                      style:
                                          TextStyle(fontFamily: 'Vazirmatn'),
                                    ),
                                  ),
                                );
                              }
                            }
                            if (mounted) setState(() {});
                          } catch (e) {
                            _showStoreError(e);
                          }
                        },
                      ),
                    ],
                  ),
                ),
              );
            }),
        ],
      );
    }

    // مجموع ماه برای نمایش سریع
    final expMap = <String, double>{};
    final incMap = <String, double>{};
    for (final e in _monthItems) {
      final name = _categories.displayName(e.category);
      if (e.isIncome) {
        incMap[name] = (incMap[name] ?? 0) + e.amount;
      } else {
        expMap[name] = (expMap[name] ?? 0) + e.amount;
      }
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
      children: [
        section('دسته‌های هزینه', expenseCats, false),
        const SizedBox(height: 16),
        section('دسته‌های درآمد', incomeCats, true),
        const SizedBox(height: 20),
        const Text(
          'جمع این ماه',
          style: TextStyle(
            fontFamily: 'Vazirmatn',
            fontWeight: FontWeight.w700,
            fontSize: 15,
          ),
        ),
        const SizedBox(height: 8),
        if (expMap.isEmpty && incMap.isEmpty)
          const Text('تراکنشی در این ماه نیست',
              style: TextStyle(fontFamily: 'Vazirmatn'))
        else ...[
          for (final e in expMap.entries)
            ListTile(
              dense: true,
              title: Text(e.key,
                  style: const TextStyle(fontFamily: 'Vazirmatn')),
              trailing: Text(_fmt(e.value),
                  style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontWeight: FontWeight.w700,
                      color: Colors.red.shade700)),
            ),
          for (final e in incMap.entries)
            ListTile(
              dense: true,
              title: Text(e.key,
                  style: const TextStyle(fontFamily: 'Vazirmatn')),
              trailing: Text(_fmt(e.value),
                  style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontWeight: FontWeight.w700,
                      color: Colors.green.shade700)),
            ),
        ],
      ],
    );
  }
}

class _AddSheet extends StatefulWidget {
  final Expense? initial;
  final bool asIncome;
  final CategoryStore categories;
  const _AddSheet({
    this.initial,
    this.asIncome = false,
    required this.categories,
  });

  @override
  State<_AddSheet> createState() => _AddSheetState();
}

class _AddSheetState extends State<_AddSheet> {
  late final TextEditingController _title;
  late final TextEditingController _amount;
  late final TextEditingController _note;
  late String _category;
  late bool _isIncome;
  late DateTime _date;
  bool _saving = false;
  String? _fieldError;

  @override
  void initState() {
    super.initState();
    final i = widget.initial;
    _isIncome = i?.isIncome ?? widget.asIncome;
    _title = TextEditingController(text: i?.title ?? '');
    _amount = TextEditingController(
      text: i != null && i.amount > 0 ? NumFmt.format(i.amount.round()) : '',
    );
    _note = TextEditingController(text: i?.note ?? '');
    _date = i?.date ?? DateTime.now();
    if (i != null) {
      _category = widget.categories.resolveId(i.category, isIncome: _isIncome);
    } else {
      final act = widget.categories.active(income: _isIncome);
      _category = act.isNotEmpty ? act.first.id : '';
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showJalaliDatePicker(
      context: context,
      initial: Jalali.fromDateTime(_date),
    );
    if (picked != null && mounted) {
      setState(() => _date = picked.toDateTime());
    }
  }

  void _submit() {
    if (_saving) return;
    final title = _title.text.trim();
    final amount = NumFmt.parse(_amount.text);
    if (title.isEmpty) {
      setState(() => _fieldError = 'عنوان را وارد کنید.');
      return;
    }
    if (amount <= 0) {
      setState(() => _fieldError = 'مبلغ معتبر وارد کنید.');
      return;
    }
    setState(() {
      _fieldError = null;
      _saving = true;
    });
    Navigator.pop(
      context,
      Expense(
        id: widget.initial?.id ??
            DateTime.now().millisecondsSinceEpoch.toString(),
        title: title,
        amount: amount,
        category: _category,
        date: _date,
        note: _note.text.trim().isEmpty ? null : _note.text.trim(),
        isIncome: _isIncome,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final catObjs = widget.categories.active(income: _isIncome);
    final cats = catObjs.map((c) => c.id).toList();
    if (cats.isNotEmpty && !cats.contains(_category)) {
      _category = cats.first;
    }
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    final j = Jalali.fromDateTime(_date);
    final isEdit = widget.initial != null;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 12, 20, 16 + bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 14),
                decoration: BoxDecoration(
                  color: scheme.onSurface.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Text(
              isEdit
                  ? ( _isIncome ? 'ویرایش درآمد' : 'ویرایش هزینه')
                  : (_isIncome ? 'ثبت درآمد' : 'ثبت هزینه'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 14),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(
                  value: false,
                  label: Text('هزینه',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  icon: Icon(Icons.north_east, size: 18),
                ),
                ButtonSegment(
                  value: true,
                  label: Text('درآمد',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  icon: Icon(Icons.south_west, size: 18),
                ),
              ],
              selected: {_isIncome},
              onSelectionChanged: (s) => setState(() {
                _isIncome = s.first;
                final act = widget.categories.active(income: _isIncome);
                _category = act.isNotEmpty ? act.first.id : '';
                _fieldError = null;
              }),
            ),
            const SizedBox(height: 16),
            Text(
              'مبلغ (${_moneyUnit()})',
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 12.5,
                color: scheme.onSurface.withValues(alpha: 0.55),
              ),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: _amount,
              autofocus: !isEdit,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              textAlign: TextAlign.center,
              inputFormatters: [
                FilteringTextInputFormatter.allow(
                    RegExp(r'[\d.,۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩٫٬،]')),
                GroupedNumberFormatter(),
              ],
              onChanged: (_) {
                if (_fieldError != null) setState(() => _fieldError = null);
              },
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 26,
                fontWeight: FontWeight.w800,
                color: _isIncome ? Colors.green.shade700 : Colors.red.shade700,
              ),
              decoration: InputDecoration(
                hintText: '0',
                hintStyle: TextStyle(
                  fontFamily: 'Vazirmatn',
                  color: scheme.onSurface.withValues(alpha: 0.25),
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _title,
              textAlign: TextAlign.right,
              style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 15),
              onChanged: (_) {
                if (_fieldError != null) setState(() => _fieldError = null);
              },
              decoration: InputDecoration(
                labelText: 'عنوان',
                labelStyle: const TextStyle(fontFamily: 'Vazirmatn'),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'دسته‌بندی',
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 12.5,
                color: scheme.onSurface.withValues(alpha: 0.55),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in catObjs)
                  ChoiceChip(
                    label: Text(
                      c.name,
                      style: const TextStyle(
                          fontFamily: 'Vazirmatn', fontSize: 12.5),
                    ),
                    selected: _category == c.id,
                    onSelected: (_) => setState(() => _category = c.id),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.calendar_month_outlined,
                  color: scheme.primary),
              title: const Text(
                'تاریخ',
                style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 14),
              ),
              subtitle: Text(
                '${j.day} ${Jalali.monthNames[j.month - 1]} ${j.year}',
                style: const TextStyle(
                  fontFamily: 'Vazirmatn',
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                ),
              ),
              trailing: TextButton(
                onPressed: _pickDate,
                child: const Text(
                  'تغییر',
                  style: TextStyle(fontFamily: 'Vazirmatn'),
                ),
              ),
            ),
            TextField(
              controller: _note,
              textAlign: TextAlign.right,
              maxLines: 2,
              style: const TextStyle(fontFamily: 'Vazirmatn'),
              decoration: InputDecoration(
                labelText: 'یادداشت (اختیاری)',
                labelStyle: const TextStyle(fontFamily: 'Vazirmatn'),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            if (_fieldError != null) ...[
              const SizedBox(height: 10),
              Text(
                _fieldError!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: 'Vazirmatn',
                  fontSize: 13,
                  color: scheme.error,
                ),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _saving ? null : _submit,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(50),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: Text(
                isEdit ? 'ذخیره تغییرات' : 'ذخیره',
                style: const TextStyle(
                  fontFamily: 'Vazirmatn',
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: _saving ? null : () => Navigator.pop(context),
              child: const Text(
                'انصراف',
                style: TextStyle(fontFamily: 'Vazirmatn'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------- features/calendar/logic/jalali.dart ----------
/// تبدیل ساده میلادی ↔ شمسی (الگوریتم استاندارد)
/// انتخابگر تاریخ شمسی ساده بر اساس کلاس Jalali موجود
Future<Jalali?> showJalaliDatePicker({
  required BuildContext context,
  required Jalali initial,
}) {
  return showModalBottomSheet<Jalali>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => _JalaliPickerSheet(initial: initial),
  );
}

class _JalaliPickerSheet extends StatefulWidget {
  final Jalali initial;
  const _JalaliPickerSheet({required this.initial});

  @override
  State<_JalaliPickerSheet> createState() => _JalaliPickerSheetState();
}

class _JalaliPickerSheetState extends State<_JalaliPickerSheet> {
  late int _year;
  late int _month;
  late int _day;

  @override
  void initState() {
    super.initState();
    _year = widget.initial.year;
    _month = widget.initial.month;
    _day = widget.initial.day;
  }

  Jalali get _current {
    final len = Jalali(_year, _month, 1).monthLength;
    final d = _day.clamp(1, len);
    return Jalali(_year, _month, d);
  }

  void _shiftMonth(int delta) {
    var m = _month + delta;
    var y = _year;
    if (m < 1) {
      m = 12;
      y--;
    } else if (m > 12) {
      m = 1;
      y++;
    }
    setState(() {
      _month = m;
      _year = y;
      final len = Jalali(_year, _month, 1).monthLength;
      if (_day > len) _day = len;
    });
  }

  Future<void> _pickYear() async {
    final nowY = Jalali.fromDateTime(DateTime.now()).year;
    // بازهٔ معقول برای تسهیلات و هزینه‌ها
    final years = [for (var y = nowY + 5; y >= nowY - 60; y--) y];
    final selected = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        return SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.55,
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: scheme.onSurface.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  'انتخاب سال شمسی',
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontWeight: FontWeight.w900,
                    fontSize: 16,
                  ),
                ),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: years.length,
                  itemBuilder: (_, i) {
                    final y = years[i];
                    final sel = y == _year;
                    return ListTile(
                      title: Text(
                        '$y',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontWeight:
                              sel ? FontWeight.w900 : FontWeight.w600,
                          fontSize: sel ? 18 : 15,
                          color: sel ? scheme.primary : null,
                        ),
                      ),
                      selected: sel,
                      onTap: () => Navigator.pop(ctx, y),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
    if (selected != null) {
      setState(() {
        _year = selected;
        final len = Jalali(_year, _month, 1).monthLength;
        if (_day > len) _day = len;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final first = Jalali(_year, _month, 1);
    final len = first.monthLength;
    final g = first.toDateTime();
    // شنبه اول هفته: Sat=6→0, Sun=7→1, Mon=1→2, ... Fri=5→6
    final lead2 = g.weekday == 6
        ? 0
        : g.weekday == 7
            ? 1
            : g.weekday + 1;

    final days = <Widget>[];
    for (var i = 0; i < lead2; i++) {
      days.add(const SizedBox());
    }
    for (var d = 1; d <= len; d++) {
      final selected = d == _current.day;
      days.add(
        InkWell(
          onTap: () => setState(() => _day = d),
          borderRadius: BorderRadius.circular(20),
          child: Container(
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? scheme.primary : null,
              shape: BoxShape.circle,
            ),
            child: Text(
              '$d',
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                color: selected ? scheme.onPrimary : null,
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 4,
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: scheme.onSurface.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const Text(
            'انتخاب تاریخ شمسی',
            style: TextStyle(
              fontFamily: 'Vazirmatn',
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 12),
          // یکدست: چپ صفحه=ماه بعد، راست صفحه=ماه قبل
          Row(
            children: [
              // در RTL: اول = راست صفحه = ماه قبل
              IconButton.filledTonal(
                tooltip: 'ماه قبل',
                onPressed: () => _shiftMonth(-1),
                icon: const Icon(Icons.arrow_forward_ios_rounded, size: 18),
              ),
              Expanded(
                child: Column(
                  children: [
                    Text(
                      Jalali.monthNames[_month - 1],
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontFamily: 'Vazirmatn',
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                      ),
                    ),
                    InkWell(
                      onTap: _pickYear,
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              '$_year',
                              style: TextStyle(
                                fontFamily: 'Vazirmatn',
                                fontWeight: FontWeight.w800,
                                fontSize: 16,
                                color: scheme.primary,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(Icons.arrow_drop_down,
                                color: scheme.primary, size: 22),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              // در RTL: آخر = چپ صفحه = ماه بعد
              IconButton.filledTonal(
                tooltip: 'ماه بعد',
                onPressed: () => _shiftMonth(1),
                icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
              ),
            ],
          ),
          Row(
            children: [
              for (final w in Jalali.weekDays)
                Expanded(
                  child: Text(
                    w.substring(0, 1),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 11,
                      color: scheme.onSurface.withValues(alpha: 0.5),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          GestureDetector(
            onHorizontalDragEnd: (details) {
              final v = details.primaryVelocity ?? 0;
              if (v.abs() < 200) return;
              // مثل تقویم اصلی: کشیدن به چپ → ماه قبل؛ به راست → ماه بعد
              _shiftMonth(v < 0 ? -1 : 1);
            },
            child: GridView.count(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: 7,
              children: days,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('انصراف',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  onPressed: () => Navigator.pop(context, _current),
                  child: const Text('تأیید',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class Jalali {
  final int year;
  final int month;
  final int day;

  const Jalali(this.year, this.month, this.day);

  static const monthNames = [
    'فروردین',
    'اردیبهشت',
    'خرداد',
    'تیر',
    'مرداد',
    'شهریور',
    'مهر',
    'آبان',
    'آذر',
    'دی',
    'بهمن',
    'اسفند',
  ];

  static const weekDays = [
    'شنبه',
    'یکشنبه',
    'دوشنبه',
    'سه‌شنبه',
    'چهارشنبه',
    'پنجشنبه',
    'جمعه',
  ];

  String get monthName => monthNames[month - 1];

  /// تعداد روزهای ماه شمسی
  int get monthLength {
    if (month <= 6) return 31;
    if (month <= 11) return 30;
    return isLeap(year) ? 30 : 29;
  }

  static bool isLeap(int year) {
    final breaks = [
      -61, 9, 38, 199, 426, 686, 756, 818, 1111, 1181,
      1210, 1635, 2060, 2097, 2192, 2262, 2324, 2394, 2456, 3178
    ];
    final jp = breaks.indexWhere((b) => year < b);
    final jump = breaks[jp] - breaks[jp - 1];
    var n = year - breaks[jp - 1];
    if (jump - n < 6) n = n - jump + ((jump + 4) ~/ 33) * 33;
    var leap = ((n + 1) % 33) % 4;
    if (jump == 33 && leap == 1) leap = 0;
    return leap == 1;
  }

  static Jalali fromDateTime(DateTime dt) {
    // فقط سال/ماه/روز محلی — بدون اثر timezone
    final local = DateTime(dt.year, dt.month, dt.day);
    return fromGregorian(local.year, local.month, local.day);
  }

  static Jalali fromGregorian(int gy, int gm, int gd) {
    final gdm = [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334];
    var gy2 = (gm > 2) ? (gy + 1) : gy;
    var days = 355666 +
        (365 * gy) +
        ((gy2 + 3) ~/ 4) -
        ((gy2 + 99) ~/ 100) +
        ((gy2 + 399) ~/ 400) +
        gd +
        gdm[gm - 1];
    var jy = -1595 + (33 * (days ~/ 12053));
    days %= 12053;
    jy += 4 * (days ~/ 1461);
    days %= 1461;
    if (days > 365) {
      jy += (days - 1) ~/ 365;
      days = (days - 1) % 365;
    }
    int jm, jd;
    if (days < 186) {
      jm = 1 + (days ~/ 31);
      jd = 1 + (days % 31);
    } else {
      jm = 7 + ((days - 186) ~/ 30);
      jd = 1 + ((days - 186) % 30);
    }
    return Jalali(jy, jm, jd);
  }

  DateTime toDateTime() {
    final jdn = _jalaliToJdn(year, month, day);
    final g = _jdnToGregorian(jdn);
    // ظهر محلی تا مشکل timezone باعث جابه‌جایی روز نشود
    return DateTime(g.year, g.month, g.day, 12);
  }

  static int _jalaliToJdn(int jy, int jm, int jd) {
    final epbase = jy - ((jy >= 0) ? 474 : 473);
    final epyear = 474 + (epbase % 2820);
    return jd +
        ((jm <= 7) ? ((jm - 1) * 31) : (((jm - 1) * 30) + 6)) +
        (((epyear * 682) - 110) ~/ 2816) +
        (epyear - 1) * 365 +
        (epbase ~/ 2820) * 1029983 +
        1948320;
  }

  static DateTime _jdnToGregorian(int jdn) {
    var j = 4 * jdn + 139361631;
    j = j + ((((4 * jdn + 183187720) ~/ 146097) * 3) ~/ 4) * 4 - 3908;
    final i = ((j % 1461) ~/ 4) * 5 + 308;
    final gd = ((i % 153) ~/ 5) + 1;
    final gm = ((i ~/ 153) % 12) + 1;
    final gy = (j ~/ 1461) - 100100 + ((8 - gm) ~/ 6);
    return DateTime(gy, gm, gd);
  }

  /// روز هفته: ۰ = شنبه
  int get weekDay {
    final dt = toDateTime();
    // DateTime.weekday: 1=Mon ... 7=Sun
    // شمسی: شنبه=0
    return (dt.weekday % 7); // Sun=0 in this formula... wait
    // Monday=1 -> we want Sat=0
    // Sat=6 in DateTime -> 0
    // Sun=7 -> 1
    // Mon=1 -> 2
  }

  int get weekdayIndex {
    final wd = toDateTime().weekday; // 1=Mon ... 7=Sun
    // Map to Sat=0, Sun=1, ..., Fri=6
    return (wd % 7 + 1) % 7; // Sun(7)->1, Mon(1)->2, ... Sat(6)->0
    // Actually: Sat=6 -> (6%7+1)%7 = 0 ✓
    // Sun=7 -> (0+1)%7 = 1 ✓
    // Mon=1 -> (1+1)%7 = 2 ✓
    // Fri=5 -> (5+1)%7 = 6 ✓
  }

  Jalali addMonths(int n) {
    var y = year;
    var m = month + n;
    while (m > 12) {
      m -= 12;
      y++;
    }
    while (m < 1) {
      m += 12;
      y--;
    }
    final maxDay = Jalali(y, m, 1).monthLength;
    final d = day > maxDay ? maxDay : day;
    return Jalali(y, m, d);
  }

  @override
  String toString() =>
      '$year/${month.toString().padLeft(2, '0')}/${day.toString().padLeft(2, '0')}';
}

// ---------- features/calendar/presentation/calendar_screen.dart ----------

// ---------- تقویم چندگانه + مناسبت‌ها ----------
class HijriDate {
  final int year, month, day;
  const HijriDate(this.year, this.month, this.day);

  static const monthNames = [
    'محرم', 'صفر', 'ربیع‌الاول', 'ربیع‌الثانی', 'جمادی‌الاول', 'جمادی‌الثانی',
    'رجب', 'شعبان', 'رمضان', 'شوال', 'ذیقعده', 'ذیحجه',
  ];

  String get monthName =>
      (month >= 1 && month <= 12) ? monthNames[month - 1] : '$month';

  /// تقریب استاندارد تبدیل میلادی → قمری
  static HijriDate fromGregorian(DateTime dt) {
    final jd = _gregorianToJd(dt.year, dt.month, dt.day);
    return _jdToHijri(jd);
  }

  static int _gregorianToJd(int y, int m, int d) {
    final a = ((14 - m) ~/ 12);
    final y2 = y + 4800 - a;
    final m2 = m + 12 * a - 3;
    return d +
        ((153 * m2 + 2) ~/ 5) +
        365 * y2 +
        (y2 ~/ 4) -
        (y2 ~/ 100) +
        (y2 ~/ 400) -
        32045;
  }

  static HijriDate _jdToHijri(int jd) {
    final l = jd - 1948440 + 10632;
    final n = ((l - 1) ~/ 10631);
    final l2 = l - 10631 * n + 354;
    final j = ((10985 - l2) ~/ 5316) * ((50 * l2) ~/ 17719) +
        (l2 ~/ 5670) * ((43 * l2) ~/ 15238);
    final l3 = l2 -
        ((30 - j) ~/ 15) * ((17719 * j) ~/ 50) -
        (j ~/ 16) * ((15238 * j) ~/ 43) +
        29;
    var m = (24 * l3) ~/ 709;
    var d = l3 - (709 * m) ~/ 24;
    var y = 30 * n + j - 30;
    if (d < 1) d = 1;
    if (m < 1) m = 1;
    if (m > 12) m = 12;
    return HijriDate(y, m, d);
  }

  /// تبدیل قمری → میلادی (از طریق روز جولیان)
  static int _hijriToJd(int y, int m, int d) {
    return ((11 * y + 3) ~/ 30) +
        354 * y +
        30 * m -
        ((m - 1) ~/ 2) +
        d +
        1948440 -
        385;
  }

  static DateTime _jdToGregorian(int jd) {
    final a = jd + 32044;
    final b = ((4 * a + 3) ~/ 146097);
    final c = a - ((146097 * b) ~/ 4);
    final d = ((4 * c + 3) ~/ 1461);
    final e = c - ((1461 * d) ~/ 4);
    final m = ((5 * e + 2) ~/ 153);
    final day = e - ((153 * m + 2) ~/ 5) + 1;
    final month = m + 3 - 12 * (m ~/ 10);
    final year = 100 * b + d - 4800 + (m ~/ 10);
    return DateTime(year, month, day, 12);
  }

  DateTime toDateTime() {
    final jd = _hijriToJd(year, month, day);
    return _jdToGregorian(jd);
  }

  @override
  String toString() => '$day $monthName $year';
}

class CalendarOccasion {
  final int month; // در سیستم همان تقویم
  final int day;
  final String title;
  final bool isHoliday;
  /// برجسته‌نمایی در شبکهٔ تقویم (مثل روز دانش‌آموز)
  final bool isFeatured;
  const CalendarOccasion(
    this.month,
    this.day,
    this.title, {
    this.isHoliday = false,
    this.isFeatured = false,
  });
}

class OccasionData {
  /// مناسبت‌های ثابت شمسی (ملی/مذهبی رایج)
  static const jalali = <CalendarOccasion>[
    CalendarOccasion(1, 1, 'عید نوروز', isHoliday: true),
    CalendarOccasion(1, 2, 'عید نوروز', isHoliday: true),
    CalendarOccasion(1, 3, 'عید نوروز', isHoliday: true),
    CalendarOccasion(1, 4, 'عید نوروز', isHoliday: true),
    CalendarOccasion(1, 12, 'روز جمهوری اسلامی', isHoliday: true),
    CalendarOccasion(1, 13, 'روز طبیعت (سیزده‌به‌در)', isHoliday: true),
    CalendarOccasion(3, 14, 'رحلت امام خمینی', isHoliday: true),
    CalendarOccasion(3, 15, 'قیام ۱۵ خرداد', isHoliday: true),
    CalendarOccasion(11, 22, 'پیروزی انقلاب اسلامی', isHoliday: true),
    CalendarOccasion(12, 29, 'ملی شدن صنعت نفت', isHoliday: true),
    CalendarOccasion(7, 13, 'روز نیروی دریایی'),
    CalendarOccasion(8, 4, 'روز ارتش'),
    CalendarOccasion(8, 13, 'روز دانش‌آموز', isFeatured: true),
    CalendarOccasion(9, 16, 'روز دانشجو'),
    CalendarOccasion(10, 12, 'روز میلاد حضرت رسول (تقریبی ملی)'),
    CalendarOccasion(2, 25, 'روز بزرگداشت فردوسی'),
    CalendarOccasion(5, 15, 'روز مهر'),
  ];

  static const gregorian = <CalendarOccasion>[
    CalendarOccasion(1, 1, 'سال نو میلادی'),
    CalendarOccasion(2, 14, 'ولنتاین'),
    CalendarOccasion(3, 8, 'روز جهانی زن'),
    CalendarOccasion(4, 22, 'روز زمین'),
    CalendarOccasion(5, 1, 'روز جهانی کارگر'),
    CalendarOccasion(6, 5, 'روز محیط زیست'),
    CalendarOccasion(10, 31, 'هالووین'),
    CalendarOccasion(12, 25, 'کریسمس'),
    CalendarOccasion(12, 31, 'شب سال نو'),
  ];

  static const hijri = <CalendarOccasion>[
    CalendarOccasion(1, 10, 'عاشورای حسینی', isHoliday: true),
    CalendarOccasion(1, 9, 'تاسوعای حسینی', isHoliday: true),
    CalendarOccasion(2, 20, 'اربعین حسینی', isHoliday: true),
    CalendarOccasion(2, 28, 'رحلت پیامبر و شهادت امام حسن', isHoliday: true),
    CalendarOccasion(3, 17, 'میلاد پیامبر و امام صادق', isHoliday: true),
    CalendarOccasion(7, 13, 'ولادت امام علی', isHoliday: true),
    CalendarOccasion(7, 27, 'مبعث پیامبر', isHoliday: true),
    CalendarOccasion(8, 15, 'ولادت امام زمان', isHoliday: true),
    CalendarOccasion(9, 21, 'شهادت امام علی', isHoliday: true),
    CalendarOccasion(10, 1, 'عید فطر', isHoliday: true),
    CalendarOccasion(10, 2, 'تعطیلی عید فطر', isHoliday: true),
    CalendarOccasion(12, 10, 'عید قربان', isHoliday: true),
    CalendarOccasion(12, 18, 'عید غدیر', isHoliday: true),
  ];

  static List<CalendarOccasion> forDay({
    required String system,
    required int month,
    required int day,
  }) {
    final list = system == 'gregorian'
        ? gregorian
        : system == 'hijri'
            ? hijri
            : jalali;
    return list.where((o) => o.month == month && o.day == day).toList();
  }
}


// CalendarScreen در calendar_v2.dart پیاده‌سازی شده است.

class DateConverterSheet extends StatefulWidget {
  /// اگر از تقویم باز شود، می‌تواند روز را در تقویم انتخاب کند
  final ValueChanged<DateTime>? onGoToDate;

  const DateConverterSheet({super.key, this.onGoToDate});

  @override
  State<DateConverterSheet> createState() => _DateConverterSheetState();
}

class _DateConverterSheetState extends State<DateConverterSheet> {
  String _from = 'jalali';
  final _y = TextEditingController();
  final _m = TextEditingController();
  final _d = TextEditingController();
  String _result = '';
  String _weekday = '';
  DateTime? _resolved;
  String? _error;

  static const _gMonths = [
    'ژانویه', 'فوریه', 'مارس', 'آوریل', 'مه', 'ژوئن',
    'ژوئیه', 'اوت', 'سپتامبر', 'اکتبر', 'نوامبر', 'دسامبر',
  ];

  @override
  void initState() {
    super.initState();
    final j = Jalali.fromDateTime(DateTime.now());
    _y.text = '${j.year}';
    _m.text = '${j.month}';
    _d.text = '${j.day}';
    _convert();
  }

  @override
  void dispose() {
    _y.dispose();
    _m.dispose();
    _d.dispose();
    super.dispose();
  }

  InputDecoration _numDeco(String label) => InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(fontFamily: 'Vazirmatn'),
        border: const OutlineInputBorder(),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
      );

  static const _numStyle = TextStyle(
    fontFamily: 'Vazirmatn',
    fontSize: 16,
    fontWeight: FontWeight.w600,
  );

  void _convert() {
    final y = int.tryParse(_y.text.trim());
    final m = int.tryParse(_m.text.trim());
    final d = int.tryParse(_d.text.trim());
    if (y == null || m == null || d == null) {
      setState(() {
        _error = 'سال، ماه و روز را عددی وارد کنید';
        _result = '';
        _weekday = '';
        _resolved = null;
      });
      return;
    }
    if (m < 1 || m > 12 || d < 1 || d > 31 || y < 1) {
      setState(() {
        _error = 'مقادیر خارج از محدوده مجاز است';
        _result = '';
        _weekday = '';
        _resolved = null;
      });
      return;
    }

    try {
      DateTime g;
      if (_from == 'jalali') {
        final maxD = Jalali(y, m, 1).monthLength;
        if (d > maxD) {
          setState(() {
            _error = 'این ماه شمسی فقط $maxD روز دارد';
            _result = '';
            _weekday = '';
            _resolved = null;
          });
          return;
        }
        g = Jalali(y, m, d).toDateTime();
      } else if (_from == 'gregorian') {
        final maxD = DateTime(y, m + 1, 0).day;
        if (d > maxD) {
          setState(() {
            _error = 'این ماه میلادی فقط $maxD روز دارد';
            _result = '';
            _weekday = '';
            _resolved = null;
          });
          return;
        }
        g = DateTime(y, m, d);
      } else {
        // قمری تقریبی با جستجو
        DateTime? found;
        final base = DateTime.now();
        for (var delta = -1200; delta < 1200; delta++) {
          final cand = base.add(Duration(days: delta));
          final h = HijriDate.fromGregorian(cand);
          if (h.year == y && h.month == m && h.day == d) {
            found = DateTime(cand.year, cand.month, cand.day);
            break;
          }
        }
        if (found == null) {
          setState(() {
            _error = 'تاریخ قمری پیدا نشد (محدوده جستجو)';
            _result = '';
            _weekday = '';
            _resolved = null;
          });
          return;
        }
        g = found;
      }

      final j = Jalali.fromDateTime(g);
      final h = HijriDate.fromGregorian(g);
      final wd = Jalali.weekDays[j.weekdayIndex];
      setState(() {
        _error = null;
        _resolved = g;
        _weekday = wd;
        _result =
            'شمسی: ${j.day} ${j.monthName} ${j.year}\n'
            'قمری: ${h.day} ${HijriDate.monthNames[h.month - 1]} ${h.year}\n'
            'میلادی: ${g.day} ${_gMonths[g.month - 1]} ${g.year}';
      });
    } catch (_) {
      setState(() {
        _error = 'تاریخ نامعتبر';
        _result = '';
        _weekday = '';
        _resolved = null;
      });
    }
  }

  Future<void> _pickJalali() async {
    Jalali initial;
    try {
      final y = int.tryParse(_y.text) ?? _todayJYear();
      final m = (int.tryParse(_m.text) ?? 1).clamp(1, 12);
      final d = (int.tryParse(_d.text) ?? 1).clamp(1, 31);
      initial = Jalali(y, m, d);
    } catch (_) {
      initial = Jalali.fromDateTime(DateTime.now());
    }
    final picked = await showJalaliDatePicker(
      context: context,
      initial: initial,
    );
    if (picked == null) return;
    setState(() {
      _from = 'jalali';
      _y.text = '${picked.year}';
      _m.text = '${picked.month}';
      _d.text = '${picked.day}';
    });
    _convert();
  }

  int _todayJYear() => Jalali.fromDateTime(DateTime.now()).year;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 16, 20, 16 + bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'تبدیل تاریخ',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: 'jalali',
                  label: Text('شمسی',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                ),
                ButtonSegment(
                  value: 'gregorian',
                  label: Text('میلادی',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                ),
                ButtonSegment(
                  value: 'hijri',
                  label: Text('قمری',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                ),
              ],
              selected: {_from},
              onSelectionChanged: (s) {
                setState(() => _from = s.first);
                _convert();
              },
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _y,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    style: _numStyle,
                    decoration: _numDeco('سال'),
                    onChanged: (_) => _convert(),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _m,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    style: _numStyle,
                    decoration: _numDeco('ماه'),
                    onChanged: (_) => _convert(),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _d,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    style: _numStyle,
                    decoration: _numDeco('روز'),
                    onChanged: (_) => _convert(),
                  ),
                ),
              ],
            ),
            if (_from == 'jalali') ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _pickJalali,
                  icon: const Icon(Icons.calendar_month_outlined, size: 18),
                  label: const Text(
                    'انتخاب از تقویم شمسی',
                    style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            if (_error != null)
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: 'Vazirmatn',
                  color: scheme.error,
                  fontSize: 13,
                ),
              )
            else ...[
              if (_weekday.isNotEmpty)
                Text(
                  _weekday,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                    color: scheme.primary,
                  ),
                ),
              const SizedBox(height: 8),
              Card(
                child: InkWell(
                  onLongPress: () async {
                    if (_result.isEmpty) return;
                    await Clipboard.setData(ClipboardData(text: _result));
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'نتیجه کپی شد',
                          style: TextStyle(fontFamily: 'Vazirmatn'),
                        ),
                      ),
                    );
                  },
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      _result,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontFamily: 'Vazirmatn',
                        fontSize: 15,
                        height: 1.7,
                      ),
                    ),
                  ),
                ),
              ),
              Text(
                'نگه‌داشتن روی نتیجه = کپی',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: 'Vazirmatn',
                  fontSize: 11,
                  color: scheme.onSurface.withValues(alpha: 0.45),
                ),
              ),
            ],
            if (widget.onGoToDate != null && _resolved != null) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () {
                  widget.onGoToDate!(_resolved!);
                },
                icon: const Icon(Icons.event_rounded),
                label: const Text(
                  'نمایش این روز در تقویم',
                  style: TextStyle(fontFamily: 'Vazirmatn'),
                ),
              ),
            ],
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}


class ThemeGalleryScreen extends StatefulWidget {
  const ThemeGalleryScreen({super.key});

  @override
  State<ThemeGalleryScreen> createState() => _ThemeGalleryScreenState();
}

class _ThemeGalleryScreenState extends State<ThemeGalleryScreen> {
  bool _extracting = false;

  Future<void> _pickFromImage() async {
    setState(() => _extracting = true);
    final provider = context.read<ThemeProvider>();
    final ok = await provider.pickImageAndGenerateTheme();
    if (!mounted) return;
    setState(() => _extracting = false);
    final err = provider.lastError;
    String msg;
    if (ok) {
      msg = 'تم از عکس ساخته شد ✓';
    } else if (err == 'cancelled') {
      msg = 'انتخاب عکس لغو شد';
    } else if (err != null && err.isNotEmpty) {
      msg = 'خطا: $err';
    } else {
      msg = 'خطا در ساخت تم از عکس';
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: const TextStyle(fontFamily: 'Vazirmatn')),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<ThemeProvider>();
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('گالری تم‌ها')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // ---- ساخت تم از عکس ----
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (provider.useCustom && provider.imagePath != null)
                  SizedBox(
                    height: 140,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Image.file(
                          File(provider.imagePath!),
                          fit: BoxFit.cover,
                        ),
                        Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.transparent,
                                Colors.black.withValues(alpha: 0.65),
                              ],
                            ),
                          ),
                        ),
                        const Positioned(
                          bottom: 12,
                          right: 12,
                          child: Text(
                            'تم فعلی از این عکس',
                            style: TextStyle(
                              fontFamily: 'Vazirmatn',
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.photo_camera_outlined,
                              color: scheme.primary),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'تم از عکس شما',
                              style: TextStyle(
                                fontFamily: 'Vazirmatn',
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'یک عکس از گالری انتخاب کنید؛ رنگ‌های اصلی استخراج می‌شوند و تم اپ بر اساس آن ساخته می‌شود.',
                        style: TextStyle(
                            fontFamily: 'Vazirmatn', fontSize: 13, height: 1.4),
                      ),
                      const SizedBox(height: 14),
                      FilledButton.icon(
                        onPressed: _extracting ? null : _pickFromImage,
                        icon: _extracting
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white),
                              )
                            : const Icon(Icons.image_outlined),
                        label: Text(
                          _extracting ? 'در حال ساخت تم...' : 'انتخاب عکس',
                          style: const TextStyle(fontFamily: 'Vazirmatn'),
                        ),
                      ),
                      if (provider.useCustom) ...[
                        const SizedBox(height: 10),
                        // پیش‌نمایش رنگ‌ها
                        Row(
                          children: [
                            _colorDot(provider.customSeed, 'اصلی'),
                            const SizedBox(width: 12),
                            _colorDot(provider.customSecondary, 'فرعی'),
                            const Spacer(),
                            FilterChip(
                              label: Text(
                                provider.customDark ? 'تاریک' : 'روشن',
                                style: const TextStyle(fontFamily: 'Vazirmatn'),
                              ),
                              selected: provider.customDark,
                              onSelected: (v) =>
                                  provider.toggleCustomDark(v),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: () => provider.clearCustomTheme(),
                          icon: const Icon(Icons.close, size: 18),
                          label: const Text('حذف تم سفارشی',
                              style: TextStyle(fontFamily: 'Vazirmatn')),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 20),
          const Text(
            'تم‌های آماده',
            style: TextStyle(
              fontFamily: 'Vazirmatn',
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 10),

          // ---- شبکه تم‌ها ----
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              childAspectRatio: 1.15,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
            ),
            itemCount: AppThemePresets.all.length,
            itemBuilder: (context, index) {
              final preset = AppThemePresets.all[index];
              final selected =
                  !provider.useCustom && provider.presetId == preset.id;

              return InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () => provider.setPreset(preset.id),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: selected
                          ? preset.seed
                          : Colors.grey.withValues(alpha: 0.3),
                      width: selected ? 2.5 : 1,
                    ),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        preset.seed.withValues(alpha: 0.85),
                        preset.secondary.withValues(alpha: 0.75),
                      ],
                    ),
                  ),
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(preset.emoji,
                              style: const TextStyle(fontSize: 22)),
                          const Spacer(),
                          if (selected)
                            const Icon(Icons.check_circle,
                                color: Colors.white, size: 22),
                        ],
                      ),
                      const Spacer(),
                      Text(
                        preset.name,
                        style: const TextStyle(
                          fontFamily: 'Vazirmatn',
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 15,
                          shadows: [
                            Shadow(blurRadius: 4, color: Colors.black45)
                          ],
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        preset.description,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: 'Vazirmatn',
                          color: Colors.white.withValues(alpha: 0.9),
                          fontSize: 11,
                          shadows: const [
                            Shadow(blurRadius: 3, color: Colors.black38)
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _colorDot(Color c, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: c,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.grey.shade400),
          ),
        ),
        const SizedBox(width: 6),
        Text(label, style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 12)),
      ],
    );
  }
}

// ---------- features/settings/presentation/settings_screen.dart ----------

// ---------- راهنمای داخل اپ (با هر قابلیت جدید این متن را به‌روز کن) ----------
// ---------- پشتیبان‌گیری، CSV و PDF ----------
class FinancialDataPort {
  /// نسخهٔ ساختار فایل پشتیبان (۲ = پوشش تقویم + تنظیمات + بازیابی امن‌تر)
  static const formatVersion = 2;

  /// داده‌های مالی و تسهیلات/چک
  static const dataKeys = [
    'expenses_v2',
    'budgets_v1',
    'categories_v1',
    'planned_v1',
    'recurring_v1',
    'savings_v1',
    'reminders_v1',
    'checks_v1',
    'tracked_loans_v1',
  ];

  /// تقویم
  static const calendarKeys = [
    'cal_events_v1',
    'cal_notes_v1',
    'cal_tasks_v1',
    'cal_cats_v1',
    'cal_personal_occ_v1',
    'cal_settings_v1',
    'cal_dhikr_v1',
  ];

  /// تنظیمات و شخصی‌سازی لازم برای بازسازی تجربه
  static const settingsKeys = [
    'calc_history_v1',
    'home_tab_v1',
    'currency_unit_v1',
    'feedback_haptic',
    'feedback_sound',
    'calc_display_size_v1',
    'theme_preset_id',
    'theme_custom_seed',
    'theme_custom_secondary',
    'theme_custom_dark',
    'theme_image_path',
    'theme_use_custom',
  ];

  /// همه کلیدهای رشته‌ای/JSON که در پشتیبان می‌آیند
  static List<String> get keys => [...dataKeys, ...calendarKeys];

  static List<String> get allManagedKeys =>
      [...dataKeys, ...calendarKeys, ...settingsKeys];

  /// اعتبارسنجی ساختار پشتیبان بدون نوشتن روی دیسک
  static Map<String, dynamic> validateBackupObject(dynamic decoded) {
    if (decoded is! Map) {
      throw FormatException('فایل پشتیبان نامعتبر است');
    }
    final map = Map<String, dynamic>.from(decoded);
    if (map['app'] != null && map['app'] != 'hesabgar_man') {
      throw FormatException('این فایل برای حسابگر من نیست');
    }
    final data = map['data'];
    if (data is! Map) {
      throw FormatException('بخش data در پشتیبان پیدا نشد');
    }
    final fv = map['formatVersion'];
    if (fv != null && fv is! num) {
      throw FormatException('نسخه ساختار پشتیبان نامعتبر است');
    }
    if (fv is num && fv != fv.toInt()) {
      throw FormatException('نسخه ساختار پشتیبان باید عدد صحیح باشد');
    }
    final version = fv is num ? fv.toInt() : 1;
    if (version < 1 || version > formatVersion) {
      throw FormatException(
          'نسخه پشتیبان ($version) پشتیبانی نمی‌شود؛ حداکثر پشتیبانی‌شده $formatVersion است');
    }

    // فقط کلیدهای تنظیمات شناخته‌شده اجازهٔ ورود به ذخیره‌سازی را دارند.
    final settings = map['settings'];
    if (settings != null && settings is! Map) {
      throw FormatException('ساختار تنظیمات پشتیبان نامعتبر است');
    }
    if (settings is Map) {
      for (final key in settings.keys) {
        if (key is! String || !settingsKeys.contains(key)) {
          throw FormatException('کلید تنظیمات ناشناخته در پشتیبان');
        }
      }
    }

    // داده‌های فهرستی باید واقعاً آرایه باشند؛ تنظیمات تقویم در نسخه‌های
    // مختلف هم به شکل Map و هم List ذخیره شده‌اند.
    for (final e in data.entries) {
      if (e.key is! String) {
        throw FormatException('کلید داده در پشتیبان نامعتبر است');
      }
      dynamic value = e.value;
      if (value is String) {
        try {
          value = jsonDecode(value);
        } catch (_) {
          throw FormatException('دادهٔ کلید ${e.key} در پشتیبان خراب است');
        }
      }
      if (e.key == 'cal_settings_v1') {
        if (value is! Map && value is! List) {
          throw FormatException('ساختار تنظیمات تقویم نامعتبر است');
        }
      } else if (dataKeys.contains(e.key) || calendarKeys.contains(e.key)) {
        if (value is! List) {
          throw FormatException('ساختار فهرست ${e.key} در پشتیبان نامعتبر است');
        }
      }
    }

    // قبل از هر عملیات بازیابی، تمام payloadهای تصویر را اعتبارسنجی کن.
    final images = map['checkImages'];
    if (images != null && images is! Map) {
      throw FormatException('ساختار تصاویر پشتیبان نامعتبر است');
    }
    if (images is Map) {
      for (final entry in images.entries) {
        if (entry.key is! String || entry.value is! String) {
          throw FormatException('اطلاعات تصویر در پشتیبان نامعتبر است');
        }
        try {
          base64Decode(entry.value as String);
        } catch (_) {
          throw FormatException('دادهٔ تصویر در پشتیبان خراب است');
        }
      }
    }
    return map;
  }

  static Future<Map<String, dynamic>> buildBackupMap() async {
    final store = await LocalStore.instance;
    final data = <String, dynamic>{};
    for (final k in keys) {
      final v = store.getString(k);
      if (v != null && v.isNotEmpty) {
        try {
          data[k] = jsonDecode(v);
        } catch (_) {
          data[k] = v;
        }
      } else {
        data[k] = [];
      }
    }

    final settings = <String, dynamic>{};
    for (final k in settingsKeys) {
      // int/bool هم ممکن است
      final s = store.getString(k);
      if (s != null) {
        settings[k] = s;
        continue;
      }
      final i = store.getInt(k);
      if (i != null) {
        settings[k] = i;
        continue;
      }
      final b = store.getBool(k);
      if (b != null) {
        settings[k] = b;
      }
    }

    // تصاویر چک‌ها (base64)
    final checkImages = <String, String>{};
    try {
      final rawChecks = data['checks_v1'];
      if (rawChecks is List) {
        for (final e in rawChecks) {
          if (e is! Map) continue;
          for (final key in ['imagePath', 'imagePathBack']) {
            final path = e[key] as String?;
            if (path == null || path.isEmpty) continue;
            final f = File(path);
            if (await f.exists()) {
              final b64 = base64Encode(await f.readAsBytes());
              checkImages[path] = b64;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('backup check images: $e');
    }

    // تصویر تم سفارشی (در صورت وجود)
    try {
      final themePath = settings['theme_image_path'];
      if (themePath is String && themePath.isNotEmpty) {
        final f = File(themePath);
        if (await f.exists()) {
          checkImages['__theme_bg__:$themePath'] =
              base64Encode(await f.readAsBytes());
        }
      }
    } catch (e) {
      debugPrint('backup theme image: $e');
    }

    return {
      'app': 'hesabgar_man',
      'formatVersion': formatVersion,
      'exportedAt': DateTime.now().toIso8601String(),
      'data': data,
      'settings': settings,
      'checkImages': checkImages,
      // سازگاری با نسخه‌های قدیمی‌خوان: keys هم در ریشه نیست
    };
  }

  static Future<String> buildBackupJson() async {
    final map = await buildBackupMap();
    return jsonEncode(map);
  }

  /// نگهداری چند نسخهٔ محلی در پوشه اسناد (حداکثر [keep])
  static Future<File> writeVersionedBackup(String json,
      {int keep = 5}) async {
    final dir = await getApplicationDocumentsDirectory();
    final folder = Directory(p.join(dir.path, 'backups'));
    if (!await folder.exists()) await folder.create(recursive: true);
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .replaceAll('.', '-');
    final file = File(p.join(folder.path, 'hesabgar_backup_$stamp.json'));
    await file.writeAsString(json, flush: true);

    final files = folder
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.json'))
        .toList()
      ..sort((a, b) => b.path.compareTo(a.path));
    for (var i = keep; i < files.length; i++) {
      try {
        await files[i].delete();
      } catch (_) {}
    }
    return file;
  }

  static Future<List<File>> listLocalBackups() async {
    final dir = await getApplicationDocumentsDirectory();
    final folder = Directory(p.join(dir.path, 'backups'));
    if (!await folder.exists()) return [];
    final files = folder
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.json'))
        .toList()
      ..sort((a, b) => b.path.compareTo(a.path));
    return files;
  }

  static Future<String> buildTransactionsCsv() async {
    final store = await LocalStore.instance;
    final raw = store.getString('expenses_v2');
    final buf = StringBuffer();
    buf.writeln('id,title,amount,category,date,note,isIncome');
    if (raw == null || raw.isEmpty) return buf.toString();
    final list = jsonDecode(raw) as List;
    for (final e in list) {
      if (e is! Map) continue;
      String esc(dynamic v) {
        final s = '${v ?? ''}'.replaceAll('"', '""');
        return '"$s"';
      }
      buf.writeln([
        esc(e['id']),
        esc(e['title']),
        esc(e['amount']),
        esc(e['category']),
        esc(e['date']),
        esc(e['note']),
        esc(e['isIncome']),
      ].join(','));
    }
    return buf.toString();
  }

  static Future<File> writeToDocuments(String name, String content) async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File(p.join(dir.path, name));
    await file.writeAsString(content, flush: true);
    return file;
  }

  /// بازیابی امن: اعتبارسنجی → تصویر ایمنی → اعمال → در شکست rollback
  static Future<String> restoreFromJson(String raw,
      {bool replace = true}) async {
    final decoded = jsonDecode(raw);
    final map = validateBackupObject(decoded);
    final data = Map<String, dynamic>.from(map['data'] as Map);
    final settings = map['settings'] is Map
        ? Map<String, dynamic>.from(map['settings'] as Map)
        : <String, dynamic>{};

    final store = await LocalStore.instance;

    // تصویر ایمنی از همه کلیدهای تحت مدیریت + نوشتن فایل
    final safetyKeys = allManagedKeys;
    final safetySnap = <String, dynamic>{};
    for (final k in safetyKeys) {
      if (store.keys.contains(k) || store.getString(k) != null) {
        final s = store.getString(k);
        if (s != null) {
          safetySnap[k] = s;
        } else {
          final i = store.getInt(k);
          if (i != null) safetySnap[k] = i;
          final b = store.getBool(k);
          if (b != null) safetySnap[k] = b;
        }
      }
    }
    // snapshot کامل‌تر
    final fullSnap = store.snapshot();
    final safetyJson = await buildBackupJson();
    await writeToDocuments('hesabgar_autosave_before_restore.json', safetyJson);
    try {
      await writeVersionedBackup(safetyJson, keep: 8);
    } catch (e) {
      debugPrint('versioned safety backup: $e');
    }

    // آماده‌سازی payload رشته‌ای
    final stringUpdates = <String, String>{};
    for (final k in keys) {
      if (!data.containsKey(k)) {
        if (replace) stringUpdates[k] = '[]';
        continue;
      }
      final val = data[k];
      final encoded = val is String ? val : jsonEncode(val);
      // اعتبارسنجی JSON
      try {
        jsonDecode(encoded);
      } catch (_) {
        throw FormatException('دادهٔ کلید $k در پشتیبان خراب است');
      }
      stringUpdates[k] = encoded;
    }

    try {
      await store.applyStringMap(stringUpdates);

      // تنظیمات
      for (final e in settings.entries) {
        final k = e.key;
        final v = e.value;
        if (v is bool) {
          await store.setBool(k, v);
        } else if (v is int) {
          await store.setInt(k, v);
        } else if (v is num) {
          await store.setInt(k, v.toInt());
        } else if (v is String) {
          await store.setString(k, v);
        }
      }

      // تصاویر چک + تم
      try {
        final imgs = map['checkImages'];
        if (imgs is Map) {
          final dir = await getApplicationDocumentsDirectory();
          final folder = Directory(p.join(dir.path, 'check_images'));
          if (!await folder.exists()) await folder.create(recursive: true);
          final pathMap = <String, String>{};
          for (final e in imgs.entries) {
            final oldPath = e.key.toString();
            final b64 = e.value.toString();
            if (oldPath.startsWith('__theme_bg__:')) {
              final original = oldPath.substring('__theme_bg__:'.length);
              final ext = p.extension(original);
              final dest = p.join(dir.path, 'theme_bg$ext');
              await File(dest).writeAsBytes(base64Decode(b64), flush: true);
              await store.setString('theme_image_path', dest);
              continue;
            }
            final name = p.basename(oldPath);
            final dest = p.join(folder.path, name);
            await File(dest).writeAsBytes(base64Decode(b64), flush: true);
            pathMap[oldPath] = dest;
          }
          if (pathMap.isNotEmpty) {
            final rawC = store.getString('checks_v1');
            if (rawC != null && rawC.isNotEmpty) {
              final list = jsonDecode(rawC) as List;
              for (var i = 0; i < list.length; i++) {
                if (list[i] is! Map) continue;
                final m = Map<String, dynamic>.from(list[i] as Map);
                for (final key in ['imagePath', 'imagePathBack']) {
                  final op = m[key] as String?;
                  if (op != null && pathMap.containsKey(op)) {
                    m[key] = pathMap[op];
                  }
                }
                list[i] = m;
              }
              await store.setString('checks_v1', jsonEncode(list));
            }
          }
        }
      } catch (e) {
        debugPrint('restore images: $e');
      }

      // بارگذاری مجدد فروشگاه‌ها و زمان‌بندی اعلان‌ها
      try {
        await CheckStore.instance.load();
        await CheckStore.instance.rescheduleAll();
      } catch (e) {
        debugPrint('reschedule checks after restore: $e');
      }
      try {
        await ExpenseStore.instance.load();
      } catch (_) {}
      try {
        await CalendarStore.instance.load();
      } catch (e) {
        debugPrint('reload calendar after restore: $e');
      }
      try {
        await _rescheduleLoansAfterRestore();
      } catch (e) {
        debugPrint('reschedule loans after restore: $e');
      }
      try {
        await _rescheduleCalendarEventsAfterRestore();
      } catch (e) {
        debugPrint('reschedule calendar after restore: $e');
      }

      return 'ok';
    } catch (e) {
      // rollback
      try {
        await store.restoreSnapshot(fullSnap, onlyKeys: safetyKeys);
      } catch (re) {
        debugPrint('rollback failed: $re');
      }
      rethrow;
    }
  }

  static Future<void> _rescheduleLoansAfterRestore() async {
    final store = await LocalStore.instance;
    final raw = store.getString('tracked_loans_v1');
    if (raw == null || raw.isEmpty) return;
    final list = jsonDecode(raw);
    if (list is! List) return;
    for (final e in list) {
      if (e is! Map) continue;
      final m = Map<String, dynamic>.from(e);
      final id = m['id']?.toString() ?? '';
      final title = m['title']?.toString() ?? 'تسهیلات';
      final amount = (m['monthlyPayment'] as num?)?.toDouble() ?? 0;
      final months = (m['months'] as num?)?.toInt() ?? 0;
      final paymentDay = (m['paymentDay'] as num?)?.toInt() ?? 1;
      final hour = (m['reminderHour'] as num?)?.toInt() ?? 9;
      final paid = <int>{};
      final pr = m['paidIndices'];
      if (pr is List) {
        for (final x in pr) {
          if (x is num) paid.add(x.toInt());
        }
      }
      final remDays = <int>[];
      final rd = m['reminderDays'];
      if (rd is List) {
        for (final x in rd) {
          if (x is num) remDays.add(x.toInt());
        }
      }
      final sameDay = m['remindSameDay'] == true || remDays.contains(0);
      final dayBefore = m['remindDayBefore'] == true || remDays.contains(1);
      final start = DateTime.tryParse(m['start']?.toString() ?? '');
      if (id.isEmpty || months <= 0 || start == null) continue;
      final startJ = Jalali.fromDateTime(start);
      final dates = <DateTime>[];
      for (var i = 0; i < months; i++) {
        if (paid.contains(i)) continue;
        final jm = startJ.addMonths(i);
        final len = jm.monthLength;
        final day = paymentDay.clamp(1, len);
        final jPay = Jalali(jm.year, jm.month, day);
        dates.add(jPay.toDateTime());
      }
      if (dates.isEmpty) continue;
      await AppNotifications.instance.scheduleLoanInstallments(
        loanId: id,
        title: title,
        amount: amount,
        paymentDates: dates,
        sameDay: sameDay,
        dayBefore: dayBefore,
        reminderDays: remDays.isEmpty ? null : remDays,
        reminderHour: hour,
      );
    }
  }

  static Future<void> _rescheduleCalendarEventsAfterRestore() async {
    final cal = CalendarStore.instance;
    for (final ev in cal.events) {
      if (ev.reminderMinutes <= 0) continue;
      try {
        final next = CalendarStore.nextOccurrenceStarts(ev, limit: 5);
        await AppNotifications.instance.scheduleEventReminder(
          eventId: ev.id,
          title: ev.title,
          start: ev.start,
          reminderMinutes: ev.reminderMinutes,
          nextStarts: next,
        );
      } catch (e) {
        debugPrint('event reschedule ${ev.id}: $e');
      }
    }
  }

  /// گزارش مالی PDF سبک
  static Future<File> buildReportPdf({
    required String periodLabel,
    required double income,
    required double expense,
    required double balance,
    required int txCount,
    required Map<String, double> categories,
    String? topCategory,
    double? changePercent,
  }) async {
    pw.Font? font;
    pw.Font? fontBold;
    try {
      final reg = await rootBundle.load('assets/fonts/Vazirmatn-Regular.ttf');
      font = pw.Font.ttf(reg);
    } catch (_) {}
    try {
      final bold = await rootBundle.load('assets/fonts/Vazirmatn-Bold.ttf');
      fontBold = pw.Font.ttf(bold);
    } catch (_) {
      fontBold = font;
    }

    final doc = pw.Document();
    final theme = font != null
        ? pw.ThemeData.withFont(base: font, bold: fontBold ?? font)
        : pw.ThemeData.withFont(
            base: pw.Font.helvetica(),
            bold: pw.Font.helveticaBold(),
          );

    String money(double v) {
      final n = v.round();
      final s = n.abs().toString();
      final buf = StringBuffer();
      for (var i = 0; i < s.length; i++) {
        if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
        buf.write(s[i]);
      }
      final body = buf.toString();
      return n < 0 ? '-$body' : body;
    }

    final catRows = categories.entries.toList();
    final nowJ = Jalali.fromDateTime(DateTime.now());

    doc.addPage(
      pw.MultiPage(
        theme: theme,
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(40),
        textDirection: pw.TextDirection.rtl,
        build: (context) => [
          pw.Text(
            'گزارش مالی — حسابگر من',
            style: pw.TextStyle(
              fontSize: 18,
              fontWeight: pw.FontWeight.bold,
            ),
            textAlign: pw.TextAlign.center,
          ),
          pw.SizedBox(height: 8),
          pw.Text(
            periodLabel,
            style: const pw.TextStyle(fontSize: 13),
            textAlign: pw.TextAlign.center,
          ),
          pw.SizedBox(height: 4),
          pw.Text(
            'تاریخ صدور: ${nowJ.day} ${Jalali.monthNames[nowJ.month - 1]} ${nowJ.year}',
            style: const pw.TextStyle(fontSize: 10),
            textAlign: pw.TextAlign.center,
          ),
          pw.SizedBox(height: 20),
          pw.Container(
            padding: const pw.EdgeInsets.all(12),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: PdfColors.grey400),
              borderRadius: pw.BorderRadius.circular(6),
            ),
            child: pw.Column(
              children: [
                _pdfRow('درآمد', money(income)),
                _pdfRow('هزینه', money(expense)),
                _pdfRow('مانده', money(balance)),
                _pdfRow('تعداد تراکنش', '$txCount'),
                if (topCategory != null)
                  _pdfRow('بیشترین دسته هزینه', topCategory),
                if (changePercent != null)
                  _pdfRow(
                    'تغییر هزینه نسبت به دوره قبل',
                    '${changePercent >= 0 ? '+' : ''}${changePercent.toStringAsFixed(1)}٪',
                  ),
              ],
            ),
          ),
          pw.SizedBox(height: 18),
          pw.Text(
            'سهم دسته‌های هزینه',
            style: pw.TextStyle(
              fontSize: 13,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
          pw.SizedBox(height: 8),
          if (catRows.isEmpty)
            pw.Text(
              'در این بازه هزینه‌ای ثبت نشده است.',
              style: const pw.TextStyle(fontSize: 11),
            )
          else
            pw.Table(
              border: pw.TableBorder.all(color: PdfColors.grey400),
              children: [
                pw.TableRow(
                  decoration: const pw.BoxDecoration(color: PdfColors.grey300),
                  children: [
                    for (final h in ['دسته', 'مبلغ', 'سهم'])
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(6),
                        child: pw.Text(
                          h,
                          style: pw.TextStyle(
                            fontWeight: pw.FontWeight.bold,
                            fontSize: 11,
                          ),
                          textAlign: pw.TextAlign.center,
                        ),
                      ),
                  ],
                ),
                for (final e in catRows)
                  pw.TableRow(
                    children: [
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(6),
                        child: pw.Text(e.key,
                            style: const pw.TextStyle(fontSize: 10)),
                      ),
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(6),
                        child: pw.Text(
                          money(e.value),
                          style: const pw.TextStyle(fontSize: 10),
                          textAlign: pw.TextAlign.center,
                        ),
                      ),
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(6),
                        child: pw.Text(
                          expense > 0
                              ? '${((e.value / expense) * 100).toStringAsFixed(0)}٪'
                              : '—',
                          style: const pw.TextStyle(fontSize: 10),
                          textAlign: pw.TextAlign.center,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          pw.SizedBox(height: 24),
          pw.Text(
            'این گزارش از داده‌های ثبت‌شده در اپ ساخته شده و جنبه رسمی ندارد.',
            style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey600),
            textAlign: pw.TextAlign.center,
          ),
        ],
      ),
    );

    final bytes = await doc.save();
    final name =
        'hesabgar_report_${DateTime.now().millisecondsSinceEpoch}.pdf';
    return writeToDownloads(name, bytes);
  }

  /// تلاش برای ذخیره در پوشه Downloads عمومی؛ در صورت خطا → حافظه اپ
  static Future<File> writeToDownloads(String name, List<int> bytes) async {
    final candidates = <Directory>[];
    if (Platform.isAndroid) {
      candidates.addAll([
        Directory('/storage/emulated/0/Download'),
        Directory('/storage/emulated/0/Downloads'),
        Directory('/sdcard/Download'),
      ]);
    }
    try {
      final d = await getDownloadsDirectory();
      if (d != null) candidates.add(d);
    } catch (_) {}

    for (final dir in candidates) {
      try {
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        final file = File(p.join(dir.path, name));
        await file.writeAsBytes(bytes, flush: true);
        // اطمینان از قابل‌خواندن بودن
        if (await file.exists() && await file.length() > 0) {
          return file;
        }
      } catch (e) {
        debugPrint('Downloads write failed for ${dir.path}: $e');
      }
    }

    // پشتیبان: حافظه داخلی اپ
    final fallback = await getApplicationDocumentsDirectory();
    final file = File(p.join(fallback.path, name));
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  static pw.Widget _pdfRow(String label, String value) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 3),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(label, style: const pw.TextStyle(fontSize: 11)),
          pw.Text(
            value,
            style: pw.TextStyle(
              fontSize: 11,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}


class GuideItem {
  final String title;
  final String body;
  final List<String> bullets;
  const GuideItem({
    required this.title,
    required this.body,
    this.bullets = const [],
  });

  String get searchable =>
      '$title $body ${bullets.join(' ')}'.toLowerCase();
}

class GuideSection {
  final String id;
  final String title;
  final IconData icon;
  final List<GuideItem> items;
  const GuideSection({
    required this.id,
    required this.title,
    required this.icon,
    required this.items,
  });

  String get searchable =>
      '$title ${items.map((e) => e.searchable).join(' ')}'.toLowerCase();
}

/// راهنمای داخل اپ — با هر قابلیت جدید بخش‌ها را به‌روز کن
class AppGuide {
  static const String title = 'راهنمای حسابگر من';
  static const String versionLabel = '۱.۰.۱۶';

  /// متن ساده برای سازگاری با کدهای قدیمی (در صورت ارجاع)
  static String get body =>
      sections.map((s) => '■ ${s.title}\n${s.items.map((i) => '• ${i.title}').join('\n')}').join('\n\n');

  static const List<GuideSection> sections = [
    GuideSection(
      id: 'welcome',
      title: 'خوش‌آمدید',
      icon: Icons.waving_hand_outlined,
      items: [
        GuideItem(
          title: 'حسابگر من چیست؟',
          body:
              'مجموعه‌ای از ابزارهای محاسباتی، مالی و روزمره در یک برنامه فارسی: ماشین‌حساب، مدیریت درآمد و هزینه، تسهیلات و چک، تقویم و تنظیمات شخصی.',
        ),
      ],
    ),
    GuideSection(
      id: 'calculator',
      title: 'ماشین‌حساب',
      icon: Icons.calculate_outlined,
      items: [
        GuideItem(
          title: 'حالت ساده',
          body: 'محاسبات روزمره با چهار عمل اصلی.',
          bullets: [
            'جمع، تفریق، ضرب و تقسیم',
            'درصد و پرانتز',
            'نمایش جداکننده هزارگان برای اعداد',
          ],
        ),
        GuideItem(
          title: 'حالت علمی',
          body: 'برای محاسبات پیشرفته‌تر ریاضی.',
          bullets: [
            'سینوس، کسینوس، تانژانت و معکوس آن‌ها',
            'لگاریتم، ریشه، توان و فاکتوریل',
            'ثابت‌های π و e',
            'حالت زاویه DEG (درجه) یا RAD (رادیان) را متناسب با مسئله انتخاب کنید',
          ],
        ),
        GuideItem(
          title: 'حالت حسابداری',
          body: 'مناسب محاسبات سریع فروشگاهی و مالی.',
          bullets: [
            'جمع و تفریق با اعمال سریع',
            'ضرب، تقسیم و درصد به سبک حسابداری',
            'دکمه سه صفر برای ورود سریع مبالغ',
            'نوار عملیات و تاریخچه محاسبات',
          ],
        ),
        GuideItem(
          title: 'تاریخچه و حافظه',
          body: 'نتایج قبلی و حافظه عددی در دسترس است.',
          bullets: [
            'تاریخچه تا وقتی خودتان پاک نکنید باقی می‌ماند',
            'MC پاک‌کردن حافظه · MR فراخوانی · M+ و M− تغییر حافظه',
          ],
        ),
      ],
    ),
    GuideSection(
      id: 'finance_home',
      title: 'مدیریت مالی من',
      icon: Icons.account_balance_wallet_outlined,
      items: [
        GuideItem(
          title: 'ثبت درآمد و هزینه',
          body: 'از صفحه هزینه‌ها تراکنش جدید ثبت کنید.',
          bullets: [
            'مبلغ، عنوان، تاریخ شمسی و دسته‌بندی را وارد کنید',
            'اعداد با جداکننده هزارگان نمایش داده می‌شوند',
          ],
        ),
        GuideItem(
          title: 'دسته‌بندی‌ها',
          body:
              'درآمد و هزینه را با دسته‌های پیش‌فرض یا سفارشی مرتب کنید تا گزارش‌ها دقیق‌تر باشد.',
        ),
        GuideItem(
          title: 'گزارش‌ها و بودجه',
          body:
              'درآمد و هزینه ماهانه و سالانه، سهم هر دسته و مقایسه با بودجه را ببینید.',
        ),
        GuideItem(
          title: 'برنامه آینده و تکرارشونده',
          body:
              'تعهدات و دریافت‌های آینده یا پرداخت‌های دوره‌ای را ثبت کنید. این موارد به‌تنهایی تراکنش قطعی نیستند مگر جداگانه ثبت شوند.',
        ),
        GuideItem(
          title: 'اهداف پس‌انداز و یادآوری',
          body:
              'هدف پس‌انداز تعریف کنید و برای پیگیری کارها از یادآوری داخل برنامه استفاده کنید.',
        ),
      ],
    ),
    GuideSection(
      id: 'finance_tools',
      title: 'ابزارهای مالی',
      icon: Icons.insights_outlined,
      items: [
        GuideItem(
          title: 'تسهیلات من',
          body: 'محاسبه و پیگیری وام و اقساط.',
          bullets: [
            'محاسبه قسط: مبلغ وام، نرخ سود و تعداد اقساط',
            'مشاهده قسط ماهانه، مجموع پرداختی و جدول بازپرداخت',
            'نرخ واقعی وام از روی مبلغ، قسط و تعداد اقساط',
            'ثبت وام، اقساط پرداخت‌شده، یادآوری و اتصال به تقویم در صورت فعال بودن گزینه‌ها',
          ],
        ),
        GuideItem(
          title: 'چک‌های من',
          body: 'مدیریت چک‌های دریافتی و پرداختی.',
          bullets: [
            'ثبت مبلغ، سررسید، طرف مقابل و اطلاعات اختیاری (صیاد، بانک، تصویر)',
            'وضعیت‌ها: وصول/پاس، برگشت، منتقل، باطل',
            'یادآوری محلی قبل از سررسید (با مجوز اعلان گوشی)',
            'با تأیید شما، وصول می‌تواند درآمد و پاس می‌تواند هزینه ثبت شود — بدون تکرار',
          ],
        ),
        GuideItem(
          title: 'محاسبه طلا',
          body:
              'قیمت هر گرم، وزن، اجرت، سود و مالیات را وارد کنید یا نرخ روز را بگیرید.',
        ),
        GuideItem(
          title: 'سود سپرده و تخفیف',
          body:
              'سود سپرده با مبلغ و نرخ؛ و محاسبه تخفیف یا سود و زیان فروش از همین بخش.',
        ),
        GuideItem(
          title: 'تبدیل عدد به حروف',
          body:
              'مبلغ عددی را به نوشتار فارسی تبدیل کنید؛ مناسب مبلغ چک و اسناد.',
        ),
      ],
    ),
    GuideSection(
      id: 'calendar',
      title: 'تقویم',
      icon: Icons.calendar_month_outlined,
      items: [
        GuideItem(
          title: 'گاه‌شماری‌ها و نماها',
          body:
              'تقویم شمسی، میلادی و قمری. نماهای ماه، هفته، روز و فهرست را انتخاب کنید.',
        ),
        GuideItem(
          title: 'رویداد، یادداشت و تسک',
          body:
              'برای هر روز رویداد با تکرار و یادآوری، یادداشت یا تسک اضافه کنید. مناسبت‌های شخصی سالانه نیز قابل ثبت‌اند.',
        ),
        GuideItem(
          title: 'اعلان‌ها',
          body:
              'برای دریافت اعلان واقعی سیستم‌عامل، مجوز اعلان را در تنظیمات گوشی فعال کنید.',
        ),
        GuideItem(
          title: 'ابزارهای تقویم',
          body: 'اوقات شرعی تقریبی بر اساس شهر، جهت قبله و ذکرشمار.',
          bullets: [
            'اوقات شرعی جایگزین اعلام رسمی مراجع نیست',
            'قبله‌نما به حسگر گوشی وابسته است؛ از فلز و آهنربا فاصله بگیرید',
          ],
        ),
      ],
    ),
    GuideSection(
      id: 'tools',
      title: 'مبدل و جمع مرکب',
      icon: Icons.swap_horiz_rounded,
      items: [
        GuideItem(
          title: 'مبدل واحد',
          body:
              'مقدار را وارد کنید، واحد مبدأ و مقصد را انتخاب کنید. گروه‌هایی مانند طول، وزن، زمان و زاویه در فهرست برنامه هستند.',
        ),
        GuideItem(
          title: 'جمع و تفریق مرکب',
          body:
              'برای مقادیر چندبخشی (مثل ساعت و دقیقه) واحد را انتخاب کنید، مقادیر را وارد و نتیجه را محاسبه کنید.',
        ),
        GuideItem(
          title: 'اختلاف تاریخ',
          body:
              'در همان بخش، حالت «اختلاف تاریخ» را بزنید. دو تاریخ را شمسی، میلادی یا قمری وارد کنید تا فاصله به‌صورت سال و ماه و روز و مجموع روزها نمایش داده شود؛ هر تاریخ در هر سه تقویم گزارش می‌شود.',
        ),
      ],
    ),
    GuideSection(
      id: 'settings',
      title: 'تنظیمات و پشتیبان',
      icon: Icons.settings_outlined,
      items: [
        GuideItem(
          title: 'تم و ظاهر',
          body:
              'از گالری تم‌ها ظاهر را عوض کنید یا با انتخاب عکس، رنگ‌های تم اختصاصی بسازید.',
        ),
        GuideItem(
          title: 'صدا و ویبره',
          body: 'بازخورد دکمه‌ها را از تنظیمات روشن یا خاموش کنید.',
        ),
        GuideItem(
          title: 'پشتیبان‌گیری و بازیابی',
          body:
              'فایل پشتیبان شامل هزینه‌ها، چک‌ها، تسهیلات، تقویم و تنظیمات است. قبل از بازیابی یک نسخه ایمنی خودکار ذخیره می‌شود. در صورت خطا، داده قبلی برمی‌گردد.',
        ),
        GuideItem(
          title: 'خروجی CSV و گزارش',
          body:
              'تراکنش‌ها را برای Excel به‌صورت CSV بگیرید. گزارش PDF نیز در بخش گزارش مالی در دسترس است.',
        ),
      ],
    ),
    GuideSection(
      id: 'tips',
      title: 'نکات مهم',
      icon: Icons.lightbulb_outline,
      items: [
        GuideItem(
          title: 'استفاده بهتر',
          body: '',
          bullets: [
            'مبالغ و تاریخ‌ها را دقیق ثبت کنید و دسته‌بندی مناسب انتخاب کنید',
            'از اطلاعات مهم مرتب پشتیبان بگیرید',
            'برای اعلان‌ها مجوز گوشی را بدهید',
            'در ماشین‌حساب علمی حالت DEG یا RAD را درست بگذارید',
            'نرخ طلای آنلاین ممکن است با بازار اختلاف داشته باشد',
            'ابزارهای مالی کمک تصمیم‌گیری‌اند و جایگزین قرارداد رسمی بانکی نیستند',
          ],
        ),
      ],
    ),
  ];
}

class GuideScreen extends StatefulWidget {
  const GuideScreen({super.key});

  @override
  State<GuideScreen> createState() => _GuideScreenState();
}

class _GuideScreenState extends State<GuideScreen> {
  final _query = TextEditingController();
  String _q = '';
  final Set<String> _expanded = {};

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  List<GuideSection> get _filtered {
    final q = _q.trim().toLowerCase();
    if (q.isEmpty) return AppGuide.sections;
    final out = <GuideSection>[];
    for (final s in AppGuide.sections) {
      if (s.searchable.contains(q)) {
        final items = s.items
            .where((i) =>
                i.searchable.contains(q) || s.title.toLowerCase().contains(q))
            .toList();
        out.add(GuideSection(
          id: s.id,
          title: s.title,
          icon: s.icon,
          items: items.isEmpty ? s.items : items,
        ));
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final sections = _filtered;

    return Scaffold(
      appBar: AppBar(title: const Text(AppGuide.title)),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              controller: _query,
              textAlign: TextAlign.right,
              style: const TextStyle(fontFamily: 'Vazirmatn'),
              decoration: InputDecoration(
                hintText: 'جست‌وجو در راهنما… مثلاً چک، وام، تم',
                hintStyle:
                    const TextStyle(fontFamily: 'Vazirmatn', fontSize: 13),
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _q.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          _query.clear();
                          setState(() => _q = '');
                        },
                      ),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14)),
                isDense: true,
              ),
              onChanged: (v) => setState(() {
                _q = v;
                final qq = v.trim().toLowerCase();
                if (qq.isNotEmpty) {
                  _expanded
                    ..clear()
                    ..addAll(AppGuide.sections
                        .where((s) => s.searchable.contains(qq))
                        .map((s) => s.id));
                }
              }),
            ),
          ),
          Expanded(
            child: sections.isEmpty
                ? Center(
                    child: Text(
                      'موردی پیدا نشد',
                      style: TextStyle(
                        fontFamily: 'Vazirmatn',
                        color: scheme.onSurface.withValues(alpha: 0.5),
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
                    itemCount: sections.length + 2,
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        return Card(
                          color: scheme.primaryContainer.withValues(alpha: 0.35),
                          margin: const EdgeInsets.only(bottom: 12),
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Row(
                              children: [
                                Icon(Icons.menu_book_rounded,
                                    color: scheme.primary, size: 28),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    'بخش موردنظر را باز کنید یا در بالا جست‌وجو کنید. نسخه ${AppGuide.versionLabel}',
                                    style: TextStyle(
                                      fontFamily: 'Vazirmatn',
                                      fontWeight: FontWeight.w600,
                                      fontSize: 13.5,
                                      color: scheme.onSurface,
                                      height: 1.5,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      }
                      if (index == sections.length + 1) {
                        return Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            'حسابگر من؛ محاسبه، برنامه‌ریزی و مدیریت مالی در یک‌جا.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontFamily: 'Vazirmatn',
                              fontSize: 12.5,
                              color: scheme.onSurface.withValues(alpha: 0.55),
                              height: 1.5,
                            ),
                          ),
                        );
                      }
                      final s = sections[index - 1];
                      final open = _expanded.contains(s.id) ||
                          (_q.trim().isNotEmpty &&
                              s.searchable.contains(_q.trim().toLowerCase()));
                      return Card(
                        margin: const EdgeInsets.only(bottom: 10),
                        clipBehavior: Clip.antiAlias,
                        child: Theme(
                          data: Theme.of(context).copyWith(
                            dividerColor: Colors.transparent,
                          ),
                          child: ExpansionTile(
                            key: ValueKey('guide_${s.id}_$open'),
                            initiallyExpanded: open,
                            onExpansionChanged: (v) {
                              setState(() {
                                if (v) {
                                  _expanded.add(s.id);
                                } else {
                                  _expanded.remove(s.id);
                                }
                              });
                            },
                            leading: CircleAvatar(
                              backgroundColor:
                                  scheme.primary.withValues(alpha: 0.12),
                              child: Icon(s.icon,
                                  color: scheme.primary, size: 22),
                            ),
                            title: Text(
                              s.title,
                              style: const TextStyle(
                                fontFamily: 'Vazirmatn',
                                fontWeight: FontWeight.w800,
                                fontSize: 15,
                              ),
                            ),
                            children: [
                              for (final item in s.items)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                      16, 0, 16, 14),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Text(
                                        item.title,
                                        style: TextStyle(
                                          fontFamily: 'Vazirmatn',
                                          fontWeight: FontWeight.w700,
                                          fontSize: 14,
                                          color: scheme.primary,
                                        ),
                                      ),
                                      if (item.body.isNotEmpty) ...[
                                        const SizedBox(height: 4),
                                        Text(
                                          item.body,
                                          style: const TextStyle(
                                            fontFamily: 'Vazirmatn',
                                            fontSize: 13.5,
                                            height: 1.65,
                                          ),
                                        ),
                                      ],
                                      if (item.bullets.isNotEmpty) ...[
                                        const SizedBox(height: 6),
                                        for (final b in item.bullets)
                                          Padding(
                                            padding: const EdgeInsets.only(
                                                bottom: 4),
                                            child: Row(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text('•  ',
                                                    style: TextStyle(
                                                      fontFamily: 'Vazirmatn',
                                                      color: scheme.primary,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    )),
                                                Expanded(
                                                  child: Text(
                                                    b,
                                                    style: const TextStyle(
                                                      fontFamily: 'Vazirmatn',
                                                      fontSize: 13.2,
                                                      height: 1.55,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                      ],
                                    ],
                                  ),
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
    );
  }
}




class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  Widget _sectionTitle(BuildContext context, String text) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
      child: Text(
        text,
        style: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: scheme.primary,
        ),
      ),
    );
  }

  Future<void> _backupAndShare(BuildContext context) async {
    try {
      final json = await FinancialDataPort.buildBackupJson();
      try {
        await FinancialDataPort.writeVersionedBackup(json, keep: 5);
      } catch (_) {}
      final name =
          'hesabgar_backup_${DateTime.now().millisecondsSinceEpoch}.json';
      final bytes = utf8.encode(json);
      String? pickedPath;
      try {
        pickedPath = await FilePicker.platform.saveFile(
          dialogTitle: 'ذخیره پشتیبان حسابگر من',
          fileName: name,
          type: FileType.custom,
          allowedExtensions: const ['json'],
          bytes: bytes,
        );
      } catch (_) {}

      late final File file;
      if (pickedPath != null && pickedPath.isNotEmpty) {
        file = File(pickedPath);
        if (!await file.exists() || await file.length() == 0) {
          await file.writeAsBytes(bytes, flush: true);
        }
      } else {
        file = await FinancialDataPort.writeToDownloads(name, bytes);
      }

      try {
        await Share.shareXFiles(
          [XFile(file.path)],
          subject: 'پشتیبان حسابگر من',
          text: 'نسخه پشتیبان اطلاعات حسابگر من',
        );
      } catch (_) {}

      if (context.mounted) {
        final tag = file.path.toLowerCase().contains('download')
            ? 'دانلودها'
            : 'مسیر انتخابی/اسناد';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
            'پشتیبان در $tag ذخیره شد:\n${file.path}',
            style: const TextStyle(fontFamily: 'Vazirmatn'),
          ),
          duration: const Duration(seconds: 5),
        ));
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('خطا در پشتیبان: $e',
              style: const TextStyle(fontFamily: 'Vazirmatn')),
        ));
      }
    }
  }

  Future<void> _restoreFromRaw(BuildContext context, String raw) async {
    raw = raw.trim();
    if (raw.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('محتوای خالی است',
            style: TextStyle(fontFamily: 'Vazirmatn')),
      ));
      return;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        throw const FormatException('ساختار JSON نامعتبر است');
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('فایل یا متن نامعتبر است. اطلاعات فعلی تغییر نکرد.\n$e',
              style: const TextStyle(fontFamily: 'Vazirmatn')),
        ));
      }
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تأیید بازیابی',
            style: TextStyle(fontFamily: 'Vazirmatn')),
        content: const Text(
          'اطلاعات مالی فعلی با پشتیبان جایگزین می‌شود. قبل از بازیابی یک نسخه ایمنی خودکار ذخیره می‌شود.',
          style: TextStyle(fontFamily: 'Vazirmatn'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('انصراف',
                style: TextStyle(fontFamily: 'Vazirmatn')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('بازیابی',
                style: TextStyle(fontFamily: 'Vazirmatn')),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    try {
      await FinancialDataPort.restoreFromJson(raw);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('بازیابی با موفقیت انجام شد',
              style: TextStyle(fontFamily: 'Vazirmatn')),
        ));
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('بازیابی ناموفق بود؛ اطلاعات قبلی حفظ شده است.\n$e',
              style: const TextStyle(fontFamily: 'Vazirmatn')),
        ));
      }
    }
  }

  Future<void> _restoreFromFile(BuildContext context) async {
    try {
      final res = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['json'],
        withData: true,
      );
      if (res == null || res.files.isEmpty) return;
      final f = res.files.single;
      String? raw = f.bytes != null ? utf8.decode(f.bytes!) : null;
      if (raw == null && f.path != null) {
        raw = await File(f.path!).readAsString();
      }
      if (raw == null || raw.isEmpty) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('خواندن فایل ممکن نشد',
                style: TextStyle(fontFamily: 'Vazirmatn')),
          ));
        }
        return;
      }
      if (context.mounted) await _restoreFromRaw(context, raw);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('خطا در انتخاب فایل: $e',
              style: const TextStyle(fontFamily: 'Vazirmatn')),
        ));
      }
    }
  }

  Future<void> _restoreFromPaste(BuildContext context) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('چسباندن JSON',
            style: TextStyle(fontFamily: 'Vazirmatn')),
        content: SizedBox(
          width: double.maxFinite,
          child: TextField(
            controller: ctrl,
            maxLines: 8,
            style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 12),
            decoration: const InputDecoration(
              hintText: 'محتوای فایل JSON را اینجا بچسبانید',
              hintStyle: TextStyle(fontFamily: 'Vazirmatn'),
              border: OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('انصراف',
                style: TextStyle(fontFamily: 'Vazirmatn')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('ادامه',
                style: TextStyle(fontFamily: 'Vazirmatn')),
          ),
        ],
      ),
    );
    final raw = ctrl.text;
    ctrl.dispose();
    if (ok != true || !context.mounted) return;
    await _restoreFromRaw(context, raw);
  }

  @override
  Widget build(BuildContext context) {
    final themeProvider = context.watch<ThemeProvider>();
    final feedback = context.watch<FeedbackProvider>();
    final calcUi = context.watch<CalcUiProvider>();
    final currency = context.watch<CurrencyProvider>();
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('تنظیمات')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _sectionTitle(context, 'ظاهر و شخصی‌سازی'),
          Card(
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const ThemeGalleryScreen(),
                  ),
                );
              },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (themeProvider.useCustom &&
                      themeProvider.imagePath != null)
                    SizedBox(
                      height: 100,
                      child: Image.file(
                        File(themeProvider.imagePath!),
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                          color: scheme.primaryContainer,
                          alignment: Alignment.center,
                          child: const Text('🎨',
                              style: TextStyle(fontSize: 36)),
                        ),
                      ),
                    )
                  else
                    Container(
                      height: 80,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [scheme.primary, scheme.secondary],
                        ),
                      ),
                      child: Center(
                        child: Text(
                          themeProvider.useCustom
                              ? '🎨'
                              : themeProvider.currentPreset.emoji,
                          style: const TextStyle(fontSize: 36),
                        ),
                      ),
                    ),
                  ListTile(
                    leading:
                        Icon(Icons.palette_outlined, color: scheme.primary),
                    title: const Text('تم و ظاهر',
                        style: TextStyle(
                            fontFamily: 'Vazirmatn',
                            fontWeight: FontWeight.w600)),
                    subtitle: Text(
                      themeProvider.label,
                      style: const TextStyle(
                          fontFamily: 'Vazirmatn', fontSize: 12),
                    ),
                    trailing: const Icon(Icons.chevron_left),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: ListTile(
              leading: Icon(Icons.format_size, color: scheme.primary),
              title: const Text('اندازه اعداد ماشین‌حساب',
                  style: TextStyle(fontFamily: 'Vazirmatn')),
              subtitle: Text(
                calcUi.label,
                style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 12),
              ),
            ),
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: SegmentedButton<int>(
                segments: const [
                  ButtonSegment(
                      value: 0,
                      label: Text('کوچک',
                          style: TextStyle(fontFamily: 'Vazirmatn'))),
                  ButtonSegment(
                      value: 1,
                      label: Text('متوسط',
                          style: TextStyle(fontFamily: 'Vazirmatn'))),
                  ButtonSegment(
                      value: 2,
                      label: Text('بزرگ',
                          style: TextStyle(fontFamily: 'Vazirmatn'))),
                ],
                selected: {calcUi.size},
                onSelectionChanged: (s) => calcUi.setSize(s.first),
              ),
            ),
          ),
          const SizedBox(height: 12),
          _sectionTitle(context, 'واحد پول'),
          Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.payments_outlined),
                    title: Text('نمایش مبالغ',
                        style: TextStyle(
                            fontFamily: 'Vazirmatn',
                            fontWeight: FontWeight.w600)),
                    subtitle: Text(
                      'در بخش مالی، هزینه، تسهیلات و چک‌ها',
                      style:
                          TextStyle(fontFamily: 'Vazirmatn', fontSize: 12),
                    ),
                  ),
                  SegmentedButton<int>(
                    segments: const [
                      ButtonSegment(
                        value: 0,
                        label: Text('تومان',
                            style: TextStyle(fontFamily: 'Vazirmatn')),
                        icon: Icon(Icons.money_outlined, size: 18),
                      ),
                      ButtonSegment(
                        value: 1,
                        label: Text('ریال',
                            style: TextStyle(fontFamily: 'Vazirmatn')),
                        icon: Icon(Icons.currency_exchange, size: 18),
                      ),
                    ],
                    selected: {currency.isRial ? 1 : 0},
                    onSelectionChanged: (s) => currency.setUnit(s.first),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    currency.isRial
                        ? 'همه مبلغ‌ها به ریال نشان داده می‌شوند (هر ۱۰ ریال برابر ۱ تومان است).'
                        : 'همه مبلغ‌ها به تومان نشان داده می‌شوند.',
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 12,
                      height: 1.4,
                      color: scheme.onSurface.withValues(alpha: 0.55),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          _sectionTitle(context, 'رفتار و تجربه کاربری'),
          Card(
            child: Column(
              children: [
                const ListTile(
                  leading: Icon(Icons.tune),
                  title: Text('بازخورد دکمه‌ها',
                      style: TextStyle(
                          fontFamily: 'Vazirmatn',
                          fontWeight: FontWeight.w600)),
                  subtitle: Text('برای ماشین‌حساب و منوها',
                      style:
                          TextStyle(fontFamily: 'Vazirmatn', fontSize: 12)),
                ),
                SwitchListTile(
                  title: const Text('ویبره',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  secondary: const Icon(Icons.vibration),
                  value: feedback.hapticEnabled,
                  onChanged: (v) => feedback.setHaptic(v),
                ),
                SwitchListTile(
                  title: const Text('صدای کلیک',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  secondary: const Icon(Icons.volume_up_outlined),
                  value: feedback.soundEnabled,
                  onChanged: (v) {
                    feedback.setSound(v);
                    if (v) feedback.playTap();
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _sectionTitle(context, 'مدیریت اطلاعات'),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.search),
                  title: const Text('جست‌وجوی سراسری',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  subtitle: const Text('تراکنش، چک، تسهیلات، تقویم',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const GlobalSearchPage()),
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.dashboard_outlined),
                  title: const Text('نمای کلی مالی',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  subtitle: const Text('خلاصه درآمد، اقساط و تعهدات آینده',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const OverviewScreen()),
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.notifications_active_outlined),
                  title: const Text('مرکز یادآوری‌ها',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  subtitle: const Text('چک، قسط، رویداد و یادآوری‌ها',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const RemindersHubScreen()),
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.home_outlined),
                  title: const Text('صفحه شروع برنامه',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  subtitle: const Text('تب پیش‌فرض هنگام باز شدن اپ',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  onTap: () async {
                    final store = await LocalStore.instance;
                    final cur = store.getInt('home_tab_v1') ?? 0;
                    if (!context.mounted) return;
                    final picked = await showDialog<int>(
                      context: context,
                      builder: (ctx) => SimpleDialog(
                        title: const Text('صفحه شروع',
                            style: TextStyle(fontFamily: 'Vazirmatn')),
                        children: [
                          for (final e in [
                            (0, 'ماشین‌حساب'),
                            (1, 'مالی'),
                            (2, 'درآمد و هزینه'),
                            (3, 'تقویم'),
                            (4, 'تنظیمات'),
                          ])
                            SimpleDialogOption(
                              onPressed: () => Navigator.pop(ctx, e.$1),
                              child: Text(
                                '${e.$2}${cur == e.$1 ? ' ✓' : ''}',
                                style: const TextStyle(fontFamily: 'Vazirmatn'),
                              ),
                            ),
                        ],
                      ),
                    );
                    if (picked != null) {
                      await store.setInt('home_tab_v1', picked);
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('صفحه شروع ذخیره شد',
                                style: TextStyle(fontFamily: 'Vazirmatn')),
                          ),
                        );
                      }
                    }
                  },
                ),
                const Divider(height: 1),
                ListTile(
                  leading: Icon(Icons.backup_outlined, color: scheme.primary),
                  title: const Text('تهیه نسخه پشتیبان',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  subtitle: const Text('ذخیره و اشتراک‌گذاری فایل پشتیبان',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  onTap: () => _backupAndShare(context),
                ),
                ListTile(
                  leading: const Icon(Icons.restore),
                  title: const Text('بازیابی از فایل',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  subtitle: const Text('انتخاب فایل پشتیبان از حافظه',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  onTap: () => _restoreFromFile(context),
                ),
                ListTile(
                  leading: const Icon(Icons.content_paste),
                  title: const Text('بازیابی با چسباندن متن',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  subtitle: const Text('اگر فایل پشتیبان را به‌صورت متن دارید',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  onTap: () => _restoreFromPaste(context),
                ),
                ListTile(
                  leading: const Icon(Icons.table_view_outlined),
                  title: const Text('خروجی CSV تراکنش‌ها',
                      style: TextStyle(fontFamily: 'Vazirmatn')),
                  onTap: () async {
                    try {
                      final csv = await FinancialDataPort.buildTransactionsCsv();
                      final file = await FinancialDataPort.writeToDocuments(
                        'hesabgar_transactions.csv',
                        csv,
                      );
                      try {
                        await Share.shareXFiles([XFile(file.path)],
                            subject: 'تراکنش‌های حسابگر من');
                      } catch (_) {}
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                          content: Text('CSV ذخیره شد:\n${file.path}',
                              style: const TextStyle(fontFamily: 'Vazirmatn')),
                        ));
                      }
                    } catch (e) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                          content: Text('خطا: $e',
                              style: const TextStyle(fontFamily: 'Vazirmatn')),
                        ));
                      }
                    }
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _sectionTitle(context, 'راهنما و درباره برنامه'),
          Card(
            child: ListTile(
              leading: Icon(Icons.menu_book_outlined, color: scheme.primary),
              title: const Text('راهنمای استفاده',
                  style: TextStyle(fontFamily: 'Vazirmatn')),
              subtitle: const Text('طرز کار و امکانات اپ',
                  style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 12)),
              trailing: const Icon(Icons.chevron_left),
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const GuideScreen()),
                );
              },
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: ListTile(
              leading: Icon(Icons.info_outline, color: scheme.primary),
              title: const Text('درباره اپ',
                  style: TextStyle(fontFamily: 'Vazirmatn')),
              subtitle: Text('نسخه ${AppGuide.versionLabel}',
                  style: const TextStyle(
                      fontFamily: 'Vazirmatn', fontSize: 12)),
              trailing: const Icon(Icons.chevron_left),
              onTap: () {
                showDialog(
                  context: context,
                  builder: (ctx) => Dialog(
                    backgroundColor: const Color(0xFFFF8A42),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(24)),
                    child: const Padding(
                      padding:
                          EdgeInsets.symmetric(vertical: 32, horizontal: 20),
                      child: BrandSignature(),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

// ---------- features/calculator/presentation/calculator_screen.dart ----------

// ---------- حالت حسابداری (ماشین جمع‌کننده) ----------
/// منطق شبیه ماشین‌حساب نواری / حسابداری:
/// عدد را وارد کن → + یا − بزن → به جمع کل اضافه/کم می‌شود → آماده عدد بعدی.
/// تمرکز: جمع، تفریق، درصد از جمع.
class AccountingLogic {
  double _total = 0;
  String _entry = '';
  bool _entryFresh = true; // بعد از عملگر، رقم جدید جایگزین می‌شود
  /// آخرین عملوند برای تکرار +/− (رفتار ماشین حساب اداری Sharp/Casio)
  double _lastOperand = 0;
  bool _hasLastOperand = false;
  /// آخرین عمل: 1=جمع  -1=تفریق  0=ندارد
  int _lastSign = 0;
  /// عملیات ضرب/تقسیم در انتظار عدد دوم: '×' یا '÷' یا null
  String? _pendingMulDiv;
  /// اگر true باشد، ورود به‌صورت درصد تفسیر می‌شود (÷۱۰۰ هنگام اعمال)
  bool _percentFlag = false;
  final List<Map<String, String>> _tape = [];
  static const _tapeKey = 'acc_tape_v1';

  double get total => _total;
  String get entry => _entry;
  List<Map<String, String>> get tape => List.unmodifiable(_tape);

  /// خط کوچک بالا (جمع جاری)
  String get totalDisplay {
    return CalcNum.format(_total);
  }

  /// عدد بزرگ: هنگام تایپ → ورود؛ وگرنه → جمع
  String get mainDisplay {
    if (!_entryFresh && _entry.isNotEmpty) {
      return _formatEntry(_entry);
    }
    return moneyFormat(_total);
  }

  /// نمایش ورود با جداکننده هزارگان (سه رقم سه رقم)
  String _formatEntry(String e) {
    if (e.isEmpty || e == '-') return e.isEmpty ? '0' : e;
    final neg = e.startsWith('-');
    var raw = neg ? e.substring(1) : e;
    String intPart;
    String? decPart;
    if (raw.contains('.')) {
      final parts = raw.split('.');
      intPart = parts[0].isEmpty ? '0' : parts[0];
      decPart = parts.length > 1 ? parts[1] : '';
    } else {
      intPart = raw;
    }
    final grouped = _groupThousands(intPart);
    final body = decPart != null ? '$grouped.$decPart' : grouped;
    return neg ? '-$body' : body;
  }

  static String _groupThousands(String digits) {
    if (digits.isEmpty) return '0';
    final buf = StringBuffer();
    final len = digits.length;
    for (var i = 0; i < len; i++) {
      if (i > 0 && (len - i) % 3 == 0) buf.write(',');
      buf.write(digits[i]);
    }
    return buf.toString();
  }

  /// نمایش جمع — بدون صفرهای اعشاری اجباری، با جداکننده هزارگان
  String moneyFormat(double v) {
    if (v.isNaN || v.isInfinite) return 'خطا';
    final neg = v < 0;
    // حذف نویز ممیز شناور
    final abs = (v.abs() * 1e10).roundToDouble() / 1e10;
    String body;
    if ((abs - abs.roundToDouble()).abs() < 1e-9 && abs < 1e15) {
      body = _groupThousands(abs.round().toString());
    } else {
      var s = abs.toStringAsFixed(6);
      s = s.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
      final parts = s.split('.');
      body = _groupThousands(parts[0]);
      if (parts.length > 1 && parts[1].isNotEmpty) {
        body = '$body.${parts[1]}';
      }
    }
    return neg ? '($body)' : body;
  }

  void clearTape() {
    _tape.clear();
    _persistTape();
  }

  Future<void> loadTape() async {
    try {
      final store = await LocalStore.instance;
      final raw = store.getString(_tapeKey);
      if (raw == null || raw.isEmpty) return;
      final list = jsonDecode(raw);
      if (list is! List) return;
      _tape
        ..clear()
        ..addAll(list.whereType<Map>().map((e) => {
              'op': '${e['op'] ?? ''}',
              'val': '${e['val'] ?? ''}',
              'total': '${e['total'] ?? ''}',
            }));
    } catch (_) {}
  }

  Future<void> _persistTape() async {
    try {
      final store = await LocalStore.instance;
      await store.setString(_tapeKey, jsonEncode(_tape));
    } catch (_) {}
  }

  void _pushTape(String op, String val, String total) {
    _tape.insert(0, {'op': op, 'val': val, 'total': total});
    if (_tape.length > 100) _tape.removeLast();
    _persistTape();
  }

  String get statusLabel {
    if (_pendingMulDiv == '×' && _percentFlag) return '× %';
    if (_pendingMulDiv == '÷' && _percentFlag) return '÷ %';
    if (_pendingMulDiv == '×') return '× …';
    if (_pendingMulDiv == '÷') return '÷ …';
    if (_percentFlag) return '%';
    if (_entry.isNotEmpty && !_entryFresh) return 'ورود';
    if (_hasLastOperand && _lastSign > 0) return 'ثابت +';
    if (_hasLastOperand && _lastSign < 0) return 'ثابت −';
    if (_tape.isEmpty) return 'آماده';
    return 'جمع';
  }

  void inputDigit(String d) {
    if (_entryFresh) {
      _entry = '';
      _entryFresh = false;
      _percentFlag = false;
    }
    if (d == '000') {
      if (_entry.isEmpty || _entry == '0') {
        _entry = '0';
      } else if (!_entry.contains('.')) {
        _entry += '000';
      }
      return;
    }
    if (d == '.' && _entry.contains('.')) return;
    if (d == '.' && _entry.isEmpty) {
      _entry = '0.';
      return;
    }
    if (d != '.' && _entry == '0') {
      _entry = d;
      return;
    }
    _entry += d;
  }

  void backspace() {
    if (_entryFresh || _entry.isEmpty) return;
    _entry = _entry.substring(0, _entry.length - 1);
    if (_entry.isEmpty) {
      _entryFresh = true;
    }
  }

  void clearEntry() {
    _entry = '';
    _entryFresh = true;
  }

  void clearAll() {
    _total = 0;
    _entry = '';
    _entryFresh = true;
    _lastOperand = 0;
    _hasLastOperand = false;
    _lastSign = 0;
    _pendingMulDiv = null;
    _percentFlag = false;
    _tape.clear();
    _persistTape();
  }

  double? _parseEntry() {
    if (_entry.isEmpty || _entry == '-' || _entry == '.' || _entry == '-.') {
      return null;
    }
    return double.tryParse(_entry);
  }

  void plus() => _applyAddSub(1);

  void minus() => _applyAddSub(-1);

  /// ضرب: فوری اجرا نمی‌شود — صبر برای عدد بعدی و =
  /// الگو: [جمع/عدد] × [عدد] =
  void multiply() {
    _armMulDiv('×');
  }

  /// تقسیم: مثل ضرب، منتظر عدد دوم و =
  void divide() {
    _armMulDiv('÷');
  }

  void _armMulDiv(String op) {
    final typed = _parseEntry();
    if (typed != null) {
      if (_pendingMulDiv != null) {
        _applyMulDiv(typed);
      } else {
        _total = typed;
        // ثبت مبلغ پایه در نوار
        _pushTape('→', moneyFormat(typed), moneyFormat(_total),);
      }
    } else if (_tape.isEmpty && _total != 0) {
      // پایه از جمع قبلی، یک‌بار در نوار بیاید
      _pushTape('→', moneyFormat(_total), moneyFormat(_total));
    }
    _pendingMulDiv = op;
    _percentFlag = false;
    _lastSign = 0;
    _entry = '';
    _entryFresh = true;
  }

  void _applyMulDiv(double operand) {
    final op = _pendingMulDiv;
    if (op == null) return;
    final wasPercent = _percentFlag;
    final displayOp = wasPercent ? '$op%' : op;
    final rawOperand = operand;
    if (wasPercent) {
      operand = operand / 100.0;
      _percentFlag = false;
    }
    if (op == '×') {
      _total = _total * operand;
    } else if (op == '÷') {
      if (operand == 0) {
        _pendingMulDiv = null;
        _entry = '';
        _entryFresh = true;
        return;
      }
      _total = _total / operand;
    }
    _pushTape(displayOp, moneyFormat(rawOperand), moneyFormat(_total),);
    _pendingMulDiv = null;
    _lastOperand = rawOperand;
    _hasLastOperand = true;
    _lastSign = 0;
    _entry = '';
    _entryFresh = true;
  }

  /// رفتار ماشین حساب اداری برای + و − (اعمال فوری + تکرار ثابت)
  void _applyAddSub(int sign) {
    final typed = _parseEntry();
    if (_pendingMulDiv != null) {
      if (typed != null) {
        _applyMulDiv(typed);
      } else {
        _pendingMulDiv = null;
      }
      // بعد از بستن ×÷ با +/− دیگر همان لحظه جمع تکراری نکن
      _entry = '';
      _entryFresh = true;
      return;
    }

    double operand;
    if (typed != null) {
      operand = typed;
      _lastOperand = operand;
      _hasLastOperand = true;
      _lastSign = sign;
    } else if (_hasLastOperand && _lastSign == sign) {
      operand = _lastOperand;
    } else if (_hasLastOperand) {
      operand = _lastOperand;
      _lastSign = sign;
    } else {
      _entry = '';
      _entryFresh = true;
      return;
    }

    _total += sign * operand;
    _pushTape(sign > 0 ? '+' : '−', moneyFormat(operand), moneyFormat(_total),);
    _entry = '';
    _entryFresh = true;
  }

  /// درصد:
  /// - بعد از × یا ÷: عدد ورود به‌عنوان درصد علامت می‌خورد؛ با = اعمال می‌شود
  ///   مثال: ۱۰۰ × ۲۵ ٪ =  →  ۲۵
  /// - بدون عملگر: ورود = درصد از جمع (برای += بعدی)
  void percent() {
    final v = _parseEntry();
    if (v == null) return;
    if (_pendingMulDiv != null) {
      // فقط پرچم درصد؛ نمایش همان عدد می‌ماند
      _percentFlag = true;
      _entryFresh = false;
      return;
    }
    // بدون ×÷: مقدار ریالیِ درصد از جمع
    if (_total != 0) {
      final result = _total * (v / 100.0);
      _entry = CalcNum.format(result);
    } else {
      _entry = CalcNum.format(v / 100.0);
    }
    _entryFresh = false;
    _percentFlag = false;
  }

  /// = : اگر × یا ÷ در انتظار است → با عدد واردشده محاسبه کن
  /// وگرنه مثل جمع‌کننده، ورود را با + به جمع اضافه کن
  void totalKey() {
    final v = _parseEntry();
    if (_pendingMulDiv != null) {
      if (v != null) {
        _applyMulDiv(v);
      } else {
        // بدون عدد جدید چیزی روی خودش اعمال نکن
        _pendingMulDiv = null;
        _entry = '';
        _entryFresh = true;
      }
      return;
    }
    if (v != null) {
      _total += v;
      _lastOperand = v;
      _hasLastOperand = true;
      _lastSign = 1;
      _pushTape('+', moneyFormat(v), moneyFormat(_total),);
    }
    _entry = '';
    _entryFresh = true;
  }

  void toggleSign() {
    if (_entryFresh) {
      // تغییر علامت جمع کل
      _total = -_total;
      return;
    }
    if (_entry.startsWith('-')) {
      _entry = _entry.substring(1);
    } else if (_entry.isNotEmpty) {
      _entry = '-$_entry';
    }
  }
}

class CalculatorScreen extends StatefulWidget {
  const CalculatorScreen({super.key});

  @override
  State<CalculatorScreen> createState() => _CalculatorScreenState();
}

class _CalculatorScreenState extends State<CalculatorScreen> {
  final _logic = CalculatorLogic();
  final _acc = AccountingLogic();
  /// 0=ساده  1=علمی  2=حسابداری
  int _mode = 0;
  bool get _isScientific => _mode == 1;
  bool get _isAccounting => _mode == 2;
  final TextEditingController _textController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadPersistedHistory();
  }

  Future<void> _loadPersistedHistory() async {
    await Future.wait([_logic.loadHistory(), _acc.loadTape()]);
    if (mounted) setState(() {});
  }

  void _onButton(String value) {
    if (value.isEmpty) return;
    setState(() {
      if (_isAccounting) {
        _onAccountingButton(value);
        return;
      }
      if (value == '⌫') {
        _logic.backspace();
      } else if (value == 'MC') {
        _logic.memoryClear();
      } else if (value == 'MR') {
        _logic.memoryRecall();
      } else if (value == 'M+') {
        _logic.memoryAdd();
      } else if (value == 'M-') {
        _logic.memorySubtract();
      } else if (value == 'DEG' || value == 'RAD') {
        _logic.toggleAngleMode();
      } else {
        _logic.input(value);
      }
    });
  }

  void _onAccountingButton(String value) {
    // تطبیق امن کاراکترها (بعضی فونت‌ها ×÷ مشابه رندر می‌کنند)
    if (value == 'C') {
      _acc.clearAll();
      return;
    }
    if (value == 'CE') {
      _acc.clearEntry();
      return;
    }
    if (value == '⌫') {
      _acc.backspace();
      return;
    }
    if (value == '+' || value == '+=') {
      _acc.plus();
      return;
    }
    if (value == '-' || value == '−' || value == '−=' || value == '-=') {
      _acc.minus();
      return;
    }
    // ضرب: چند شکل رایج علامت
    if (value == '×' ||
        value == '*' ||
        value == 'x' ||
        value == 'X' ||
        value == '✕' ||
        value == '✖') {
      _acc.multiply();
      return;
    }
    // تقسیم
    if (value == '÷' || value == '/' || value == '⁄') {
      _acc.divide();
      return;
    }
    if (value == '%') {
      _acc.percent();
      return;
    }
    if (value == '=' || value == 'T') {
      _acc.totalKey();
      return;
    }
    if (value == '+/-') {
      _acc.toggleSign();
      return;
    }
    if (value == '.') {
      _acc.inputDigit('.');
      return;
    }
    if (value == '000') {
      _acc.inputDigit('000');
      return;
    }
    if (RegExp(r'^[0-9]$').hasMatch(value)) {
      _acc.inputDigit(value);
    }
  }

  Future<void> _copyResult() async {
    final text = _logic.livePreview.isNotEmpty
        ? _logic.livePreview
        : (_logic.result == 'خطا' ? '' : _logic.result);
    if (text.isEmpty || text == '0' && _logic.expression.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('چیزی برای کپی نیست',
              style: TextStyle(fontFamily: 'Vazirmatn')),
          duration: Duration(seconds: 1),
        ),
      );
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    HapticFeedback.mediumImpact();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('کپی شد: $text',
            style: const TextStyle(fontFamily: 'Vazirmatn')),
        duration: const Duration(seconds: 1),
      ),
    );
  }

  void _showFormulaDialog() {
    _textController.text = _logic.expression;
    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('تایپ دستی فرمول',
              style: TextStyle(fontFamily: 'Vazirmatn')),
          content: TextField(
            controller: _textController,
            autofocus: true,
            textDirection: TextDirection.ltr,
            decoration: const InputDecoration(
              hintText: 'مثال: sin(30)+sqrt(16)^2',
              hintStyle: TextStyle(fontFamily: 'Vazirmatn', fontSize: 14),
            ),
            style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 18),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('انصراف',
                  style: TextStyle(fontFamily: 'Vazirmatn')),
            ),
            ElevatedButton(
              onPressed: () {
                setState(() {
                  _logic.calculateFromKeyboard(_textController.text);
                });
                Navigator.pop(context);
              },
              child: const Text('محاسبه',
                  style: TextStyle(fontFamily: 'Vazirmatn')),
            ),
          ],
        );
      },
    );
  }


  void _showHistory() {
    final isAcc = _isAccounting;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setModal) {
            final empty = isAcc ? _acc.tape.isEmpty : _logic.history.isEmpty;
            final count = isAcc ? _acc.tape.length : _logic.history.length;
            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.5,
              minChildSize: 0.3,
              maxChildSize: 0.85,
              builder: (context, scrollController) {
                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                      child: Row(
                        children: [
                          Text(isAcc ? 'نوار حسابداری' : 'تاریخچه',
                              style: const TextStyle(
                                  fontFamily: 'Vazirmatn',
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold)),
                          const Spacer(),
                          if (!empty)
                            TextButton.icon(
                              onPressed: () {
                                setState(() {
                                  if (isAcc) {
                                    _acc.clearTape();
                                  } else {
                                    _logic.clearHistory();
                                  }
                                });
                                setModal(() {});
                              },
                              icon: const Icon(Icons.delete_outline, size: 18),
                              label: const Text('پاک کردن',
                                  style: TextStyle(fontFamily: 'Vazirmatn')),
                            ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: empty
                          ? Center(
                              child: Text(
                                  isAcc
                                      ? 'هنوز عملیاتی ثبت نشده'
                                      : 'تاریخچه خالی است',
                                  style: const TextStyle(
                                      fontFamily: 'Vazirmatn')))
                          : ListView.builder(
                              controller: scrollController,
                              padding: const EdgeInsets.all(12),
                              itemCount: count,
                              itemBuilder: (context, index) {
                                if (isAcc) {
                                  final item = _acc.tape[index];
                                  return Card(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 14, vertical: 12),
                                      child: Directionality(
                                        textDirection: TextDirection.ltr,
                                        child: Row(
                                          children: [
                                            SizedBox(
                                              width: 36,
                                              child: Text(
                                                item['op'] ?? '',
                                                style: const TextStyle(
                                                  fontFamily: 'Vazirmatn',
                                                  fontSize: 20,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              child: Text(
                                                item['val'] ?? '',
                                                style: const TextStyle(
                                                  fontFamily: 'Vazirmatn',
                                                  fontSize: 15,
                                                ),
                                                textAlign: TextAlign.left,
                                              ),
                                            ),
                                            Text(
                                              item['total'] ?? '',
                                              style: const TextStyle(
                                                fontFamily: 'Vazirmatn',
                                                fontSize: 16,
                                                fontWeight: FontWeight.bold,
                                                color: Colors.teal,
                                              ),
                                              textAlign: TextAlign.right,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                }
                                final item = _logic.history[index];
                                return Card(
                                  child: InkWell(
                                    onTap: () {
                                      setState(() {
                                        _logic.clear();
                                        _logic.input(item['res']!);
                                      });
                                      Navigator.pop(context);
                                    },
                                    onLongPress: () async {
                                      await Clipboard.setData(
                                          ClipboardData(text: item['res']!));
                                      HapticFeedback.lightImpact();
                                    },
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 14, vertical: 12),
                                      child: Directionality(
                                        textDirection: TextDirection.ltr,
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                item['exp'] ?? '',
                                                style: const TextStyle(
                                                  fontFamily: 'Vazirmatn',
                                                  fontSize: 15,
                                                ),
                                                textAlign: TextAlign.left,
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              item['res'] ?? '',
                                              style: const TextStyle(
                                                fontFamily: 'Vazirmatn',
                                                fontSize: 16,
                                                fontWeight: FontWeight.bold,
                                                color: Colors.teal,
                                              ),
                                              textAlign: TextAlign.right,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  void _showQuickCalc() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => const _QuickCalcSheet(),
    );
  }

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isLandscape =
        MediaQuery.of(context).orientation == Orientation.landscape;

    return Scaffold(
      appBar: isLandscape
          ? null
          : AppBar(
              title: const Text('حسابگر من'),
              actions: [
                IconButton(
                  icon: const Icon(Icons.flash_on_outlined),
                  onPressed: _showQuickCalc,
                  tooltip: 'محاسبه سریع',
                ),
                IconButton(
                  icon: const Icon(Icons.school_outlined),
                  onPressed: () {
                    Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => const CompoundScreen()));
                  },
                  tooltip: 'جمع مرکب',
                ),
                IconButton(
                  icon: const Icon(Icons.straighten),
                  onPressed: () {
                    Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => const ConverterScreen()));
                  },
                  tooltip: 'مبدل واحد',
                ),
                IconButton(
                  icon: const Icon(Icons.keyboard),
                  onPressed: _showFormulaDialog,
                  tooltip: 'تایپ فرمول',
                ),
                IconButton(
                  icon: const Icon(Icons.history),
                  onPressed: _showHistory,
                  tooltip: 'تاریخچه',
                ),
                IconButton(
                  icon: Icon(
                    Icons.functions,
                    color: _mode == 1 ? AppColors.primary : null,
                  ),
                  onPressed: () => setState(() {
                    _mode = _mode == 1 ? 0 : 1;
                  }),
                  tooltip: _mode == 1 ? 'ساده' : 'علمی',
                ),
                IconButton(
                  icon: Icon(
                    Icons.account_balance_wallet_outlined,
                    color: _mode == 2 ? AppColors.primary : null,
                  ),
                  onPressed: () => setState(() {
                    _mode = _mode == 2 ? 0 : 2;
                  }),
                  tooltip: _mode == 2 ? 'ساده' : 'حسابداری',
                ),
              ],
            ),
      body: SafeArea(
        child: isLandscape
            ? _buildLandscapeLayout(isDark)
            : _buildPortraitLayout(isDark),
      ),
    );
  }


  Widget _buildPortraitLayout(bool isDark) {
    final displayH = _isAccounting ? 168.0 : (_isScientific ? 128.0 : 164.0);

    return Column(
      children: [
        _isAccounting
            ? _buildAccountingDisplay(isDark, displayH)
            : _buildDisplay(isDark, displayH),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: _isAccounting
                  ? _buildButtonGrid(_accountingButtons, crossCount: 4)
                  : _isScientific
                      ? _buildScientificPad()
                      : _buildButtonGrid(_simpleButtons, crossCount: 4),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildAccountingDisplay(bool isDark, double height) {
    return GestureDetector(
      onLongPress: () async {
        final text = _acc.moneyFormat(_acc.total);
        await Clipboard.setData(ClipboardData(text: text));
        HapticFeedback.mediumImpact();
      },
      child: Container(
        height: height,
        width: double.infinity,
        margin: const EdgeInsets.fromLTRB(8, 6, 8, 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
              color: isDark ? Colors.grey[800]! : Colors.grey[300]!),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'حسابداری',
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  _acc.statusLabel,
                  style: TextStyle(
                    fontFamily: 'Vazirmatn',
                    fontSize: 12,
                    color: isDark ? Colors.grey[500] : Colors.grey[600],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'جمع: ${_acc.moneyFormat(_acc.total)}',
              style: TextStyle(
                fontFamily: 'Vazirmatn',
                fontSize: 14,
                color: isDark ? Colors.grey[400] : Colors.grey[700],
              ),
              textDirection: TextDirection.ltr,
            ),
            const Spacer(),
            Builder(
              builder: (context) {
                double uiScale = 1.0;
                try {
                  uiScale = context.watch<CalcUiProvider>().scale;
                } catch (_) {}
                return FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    _acc.mainDisplay,
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 48 * uiScale,
                      fontWeight: FontWeight.w800,
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                    maxLines: 1,
                    textDirection: TextDirection.ltr,
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  /// علمی: توابع بالا + صفحه اعداد استاندارد (۷۸۹ / ۴۵۶ / ۱۲۳ / ۰.=)
  Widget _buildScientificPad() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final sciH = constraints.maxHeight * 0.40;
        return Column(
          children: [
            SizedBox(
              height: sciH,
              child: _buildButtonGrid(
                _sciFuncButtons,
                crossCount: 4,
                scrollable: true,
              ),
            ),
            const SizedBox(height: 4),
            Expanded(
              child: _buildButtonGrid(
                _numPadButtons,
                crossCount: 4,
                scrollable: false,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildButtonGrid(
    List<Map<String, dynamic>> buttons, {
    required int crossCount,
    bool scrollable = false,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final rows = (buttons.length / crossCount).ceil().clamp(1, 20);
        const spacing = 5.0;
        final h = constraints.maxHeight;
        final w = constraints.maxWidth;
        var btnH = (h - (rows - 1) * spacing) / rows;
        if (btnH < 30) btnH = 30;
        final btnW = (w - (crossCount - 1) * spacing) / crossCount;
        var aspect = btnW / btnH;
        if (!aspect.isFinite || aspect <= 0) aspect = 1.2;
        aspect = aspect.clamp(0.5, 3.5);

        return GridView.builder(
          physics: scrollable
              ? const BouncingScrollPhysics()
              : const NeverScrollableScrollPhysics(),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossCount,
            childAspectRatio: aspect,
            crossAxisSpacing: spacing,
            mainAxisSpacing: spacing,
          ),
          itemCount: buttons.length,
          itemBuilder: (context, index) {
            final btn = buttons[index];
            return _buildBtn(
              btn['label'] as String,
              isOp: btn['isOp'] == true,
              isEq: btn['isEq'] == true,
              isSci: btn['isSci'] == true,
              isMemory: btn['isMemory'] == true,
            );
          },
        );
      },
    );
  }

  Widget _buildLandscapeLayout(bool isDark) {
    final rows = <List<Map<String, dynamic>>>[
      [
        {'label': 'MC', 'isMemory': true},
        {'label': 'MR', 'isMemory': true},
        {'label': 'M+', 'isMemory': true},
        {'label': 'M-', 'isMemory': true},
        {'label': 'DEG', 'isSci': true},
        {'label': 'C', 'isOp': true},
      ],
      [
        {'label': 'sin', 'isSci': true},
        {'label': 'cos', 'isSci': true},
        {'label': 'tan', 'isSci': true},
        {'label': 'ln', 'isSci': true},
        {'label': 'log', 'isSci': true},
        {'label': '⌫', 'isOp': true},
      ],
      [
        {'label': '(', 'isOp': true},
        {'label': ')', 'isOp': true},
        {'label': '√', 'isSci': true},
        {'label': '∛', 'isSci': true},
        {'label': '^', 'isOp': true},
        {'label': 'π', 'isSci': true},
      ],
      [
        {'label': '7'},
        {'label': '8'},
        {'label': '9'},
        {'label': '÷', 'isOp': true},
        {'label': 'e', 'isSci': true},
        {'label': '!', 'isSci': true},
      ],
      [
        {'label': '4'},
        {'label': '5'},
        {'label': '6'},
        {'label': '×', 'isOp': true},
        {'label': 'abs', 'isSci': true},
        {'label': '%', 'isOp': true},
      ],
      [
        {'label': '1'},
        {'label': '2'},
        {'label': '3'},
        {'label': '-', 'isOp': true},
        {'label': '0'},
        {'label': '.'},
      ],
    ];
    final lastRow = [
      {'label': '+', 'isOp': true, 'flex': 2},
      {'label': '=', 'isEq': true, 'flex': 4},
    ];

    return Row(
      children: [
        Expanded(
          flex: 3,
          child: Column(
            children: [
              Expanded(child: _buildDisplay(isDark, double.infinity)),
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    IconButton(
                        icon: const Icon(Icons.flash_on_outlined, size: 22),
                        onPressed: _showQuickCalc),
                    IconButton(
                        icon: const Icon(Icons.straighten, size: 22),
                        onPressed: () {
                          Navigator.of(context).push(MaterialPageRoute(
                              builder: (_) => const ConverterScreen()));
                        }),
                    IconButton(
                        icon: const Icon(Icons.keyboard, size: 22),
                        onPressed: _showFormulaDialog),
                    IconButton(
                        icon: const Icon(Icons.history, size: 22),
                        onPressed: _showHistory),
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(
          flex: 7,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Column(
                children: [
                  for (final row in rows)
                    Expanded(
                      child: Row(
                        children: [
                          for (final btn in row)
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.all(2),
                                child: _buildBtn(
                                  btn['label'] as String,
                                  isOp: btn['isOp'] == true,
                                  isEq: btn['isEq'] == true,
                                  isSci: btn['isSci'] == true,
                                  isMemory: btn['isMemory'] == true,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  Expanded(
                    child: Row(
                      children: [
                        for (final btn in lastRow)
                          Expanded(
                            flex: btn['flex'] as int? ?? 1,
                            child: Padding(
                              padding: const EdgeInsets.all(2),
                              child: _buildBtn(
                                btn['label'] as String,
                                isOp: btn['isOp'] == true,
                                isEq: btn['isEq'] == true,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDisplay(bool isDark, double height) {
    final preview = _logic.livePreview;
    final showPreview = preview.isNotEmpty && preview != _logic.expressionDisplay;

    return GestureDetector(
      onLongPress: _copyResult,
      child: Container(
        height: height == double.infinity ? null : height,
        width: double.infinity,
        margin: const EdgeInsets.fromLTRB(8, 6, 8, 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
              color: isDark ? Colors.grey[800]! : Colors.grey[300]!),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  _logic.memoryDisplay,
                  style: const TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 15,
                      color: Colors.amber,
                      fontWeight: FontWeight.bold),
                ),
                Row(
                  children: [
                    Icon(Icons.copy,
                        size: 14,
                        color: isDark ? Colors.grey[600] : Colors.grey[400]),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: () {
                        setState(() => _logic.toggleAngleMode());
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: Theme.of(context)
                              .colorScheme
                              .primary
                              .withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          _logic.angleMode,
                          style: TextStyle(
                            fontFamily: 'Vazirmatn',
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const Spacer(),
            // عدد اول / عبارت در حال ورود: درشت
            // پیش‌نمایش زنده: عبارت درشت + نتیجه کوچک
            // بعد از = : عبارت کوچک + نتیجه درشت
            Builder(
              builder: (context) {
                double uiScale = 1.0;
                try {
                  uiScale = context.watch<CalcUiProvider>().scale;
                } catch (_) {}
                final expr = _logic.expression.isEmpty
                    ? ''
                    : _logic.expressionDisplay;
                final resRaw =
                    _logic.result.isEmpty ? '0' : _logic.result;
                // بعد از مساوی معمولاً عبارت و نتیجه یکی می‌شوند
                final afterEquals = !showPreview &&
                    expr.isNotEmpty &&
                    expr.replaceAll(',', '') ==
                        resRaw.replaceAll(',', '');
                // ورود عدد اول یا وسط عملیات
                final inputFocus =
                    expr.isNotEmpty && (showPreview || !afterEquals);
                final primaryIsExpr = inputFocus;

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    LayoutBuilder(
                      builder: (context, constraints) {
                        var fontSize = (primaryIsExpr ? 42.0 : 16.0) * uiScale;
                        final minSize = (primaryIsExpr ? 18.0 : 12.0) * uiScale;
                        final color = primaryIsExpr
                            ? (isDark ? Colors.white : Colors.black87)
                            : (isDark
                                ? Colors.grey[500]!
                                : Colors.grey[600]!);
                        if (expr.isNotEmpty) {
                          while (fontSize > minSize) {
                            final tp = TextPainter(
                              text: TextSpan(
                                text: expr,
                                style: TextStyle(
                                  fontFamily: 'Vazirmatn',
                                  fontSize: fontSize,
                                  fontWeight: primaryIsExpr
                                      ? FontWeight.w800
                                      : FontWeight.w500,
                                  color: color,
                                ),
                              ),
                              maxLines: 2,
                              textDirection: TextDirection.ltr,
                            )..layout(maxWidth: constraints.maxWidth);
                            if (!tp.didExceedMaxLines) break;
                            fontSize -= 1;
                          }
                        }
                        return Text(
                          expr,
                          style: TextStyle(
                            fontFamily: 'Vazirmatn',
                            fontSize: fontSize,
                            fontWeight: primaryIsExpr
                                ? FontWeight.w800
                                : FontWeight.w500,
                            color: color,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.fade,
                          softWrap: true,
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.left,
                        );
                      },
                    ),
                    const SizedBox(height: 6),
                    // خط دوم: پیش‌نمایش کوچک، یا نتیجه نهایی درشت؛ هنگام ورود عدد اول «۰» درشت نشان نده
                    if (showPreview)
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: GestureDetector(
                          onLongPress: () =>
                              _copyToClipboard(context, preview),
                          child: Text(
                            preview,
                            style: TextStyle(
                              fontFamily: 'Vazirmatn',
                              fontSize: 26 * uiScale,
                              fontWeight: FontWeight.w600,
                              color: isDark
                                  ? Colors.grey[400]
                                  : Colors.grey[600],
                            ),
                            maxLines: 1,
                            textDirection: TextDirection.ltr,
                          ),
                        ),
                      )
                    else if (!inputFocus)
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: GestureDetector(
                          onLongPress: () =>
                              _copyToClipboard(context, resRaw),
                          child: Text(
                            resRaw,
                            style: TextStyle(
                              fontFamily: 'Vazirmatn',
                              fontSize: 48 * uiScale,
                              fontWeight: FontWeight.w800,
                              color: isDark ? Colors.white : Colors.black87,
                            ),
                            maxLines: 1,
                            textDirection: TextDirection.ltr,
                          ),
                        ),
                      )
                    else
                      const SizedBox(height: 4),
                    if (!showPreview && afterEquals)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          'لمس طولانی برای کپی',
                          style: TextStyle(
                            fontFamily: 'Vazirmatn',
                            fontSize: 10,
                            color: isDark
                                ? Colors.grey[600]
                                : Colors.grey[500],
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBtn(
    String label, {
    bool isOp = false,
    bool isEq = false,
    bool isSci = false,
    bool isMemory = false,
  }) {
    final displayLabel =
        (label == 'DEG' || label == 'RAD') ? _logic.angleMode : label;

    return CalcButton(
      label: displayLabel,
      isOperator: isOp,
      isEqual: isEq,
      isScientific: isSci,
      isMemory: isMemory,
      onTap: () => _onButton(label),
    );
  }

  static const List<Map<String, dynamic>> _accountingButtons = [
    {'label': 'C', 'isOp': true},
    {'label': '⌫', 'isOp': true},
    {'label': '%', 'isOp': true},
    {'label': '÷', 'isOp': true},
    {'label': '7'},
    {'label': '8'},
    {'label': '9'},
    {'label': '×', 'isOp': true},
    {'label': '4'},
    {'label': '5'},
    {'label': '6'},
    {'label': '−=', 'isOp': true},
    {'label': '1'},
    {'label': '2'},
    {'label': '3'},
    {'label': '+=', 'isOp': true},
    {'label': '0'},
    {'label': '000', 'isOp': true},
    {'label': '.'},
    {'label': '=', 'isEq': true},
  ];

  static const List<Map<String, dynamic>> _simpleButtons = [
    {'label': 'C', 'isOp': true},
    {'label': '⌫', 'isOp': true},
    {'label': '()', 'isOp': true},
    {'label': '÷', 'isOp': true},
    {'label': '7'},
    {'label': '8'},
    {'label': '9'},
    {'label': '×', 'isOp': true},
    {'label': '4'},
    {'label': '5'},
    {'label': '6'},
    {'label': '-', 'isOp': true},
    {'label': '1'},
    {'label': '2'},
    {'label': '3'},
    {'label': '+', 'isOp': true},
    {'label': '0'},
    {'label': '.'},
    {'label': '%', 'isOp': true},
    {'label': '=', 'isEq': true},
  ];

  /// فقط توابع علمی / حافظه (بالای صفحه)
  static const List<Map<String, dynamic>> _sciFuncButtons = [
    {'label': 'MC', 'isMemory': true},
    {'label': 'MR', 'isMemory': true},
    {'label': 'M+', 'isMemory': true},
    {'label': 'M-', 'isMemory': true},
    {'label': 'sin', 'isSci': true},
    {'label': 'cos', 'isSci': true},
    {'label': 'tan', 'isSci': true},
    {'label': 'DEG', 'isSci': true},
    {'label': 'asin', 'isSci': true},
    {'label': 'acos', 'isSci': true},
    {'label': 'atan', 'isSci': true},
    {'label': 'C', 'isOp': true},
    {'label': 'ln', 'isSci': true},
    {'label': 'log', 'isSci': true},
    {'label': '√', 'isSci': true},
    {'label': '∛', 'isSci': true},
    {'label': 'x²', 'isSci': true},
    {'label': 'x³', 'isSci': true},
    {'label': '(', 'isOp': true},
    {'label': ')', 'isOp': true},
    {'label': 'π', 'isSci': true},
    {'label': 'e', 'isSci': true},
    {'label': '10ˣ', 'isSci': true},
    {'label': 'eˣ', 'isSci': true},
  ];

  /// صفحه اعداد استاندارد ۴ستونه
  static const List<Map<String, dynamic>> _numPadButtons = [
    {'label': '7'},
    {'label': '8'},
    {'label': '9'},
    {'label': '÷', 'isOp': true},
    {'label': '4'},
    {'label': '5'},
    {'label': '6'},
    {'label': '×', 'isOp': true},
    {'label': '1'},
    {'label': '2'},
    {'label': '3'},
    {'label': '-', 'isOp': true},
    {'label': '0'},
    {'label': '.'},
    {'label': '⌫', 'isOp': true},
    {'label': '+', 'isOp': true},
    {'label': '%', 'isOp': true},
    {'label': '()', 'isOp': true},
    {'label': 'n!', 'isSci': true},
    {'label': '=', 'isEq': true},
  ];
}

/// محاسبه سریع — شبیه ویجت داخل اپ
class _QuickCalcSheet extends StatefulWidget {
  const _QuickCalcSheet();

  @override
  State<_QuickCalcSheet> createState() => _QuickCalcSheetState();
}

class _QuickCalcSheetState extends State<_QuickCalcSheet> {
  final _logic = CalculatorLogic();

  void _tap(String v) {
    setState(() {
      if (v == '⌫') {
        _logic.backspace();
      } else {
        _logic.input(v);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // ترتیب استاندارد چپ‌به‌راست
    const keys = [
      ['C', '⌫', '%', '÷'],
      ['7', '8', '9', '×'],
      ['4', '5', '6', '-'],
      ['1', '2', '3', '+'],
      ['()', '0', '.', '='],
    ];

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewPadding.bottom + 12,
        top: 12,
        left: 16,
        right: 16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.grey[400],
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 12),
          const Text('محاسبه سریع',
              style: TextStyle(
                  fontFamily: 'Vazirmatn',
                  fontSize: 16,
                  fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  _logic.expression.isEmpty ? ' ' : _logic.expressionDisplay,
                  style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 14,
                      color: Colors.grey[600]),
                  textDirection: TextDirection.ltr,
                ),
                Text(
                  _logic.livePreview.isNotEmpty
                      ? _logic.livePreview
                      : _logic.result,
                  style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 32,
                      fontWeight: FontWeight.bold,
                      color: scheme.primary),
                  textDirection: TextDirection.ltr,
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Directionality(
            textDirection: TextDirection.ltr,
            child: Column(
              children: [
                for (final row in keys)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      children: [
                        for (final k in row)
                          Expanded(
                            child: Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 4),
                              child: SizedBox(
                                height: 52,
                                child: FilledButton(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: k == '='
                                        ? scheme.primary
                                        : ([
                                            '÷',
                                            '×',
                                            '-',
                                            '+',
                                            '%',
                                            'C',
                                            '⌫',
                                            '()'
                                          ].contains(k)
                                            ? scheme.secondaryContainer
                                            : scheme.surfaceContainerHighest),
                                    foregroundColor: k == '='
                                        ? scheme.onPrimary
                                        : scheme.onSurface,
                                    shape: RoundedRectangleBorder(
                                        borderRadius:
                                            BorderRadius.circular(14)),
                                  ),
                                  onPressed: () => _tap(k),
                                  child: Text(k,
                                      style: const TextStyle(
                                          fontFamily: 'Vazirmatn',
                                          fontSize: 20,
                                          fontWeight: FontWeight.bold)),
                                ),
                              ),
                            ),
                          ),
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

// ---------- shared/widgets/main_scaffold.dart ----------

// ===== Stage B: Overview / Global Search / Reminders Hub =====

String normalizeFaQuery(String input) {
  var s = CalcNum.toLatinDigits(input).toLowerCase().trim();
  const pairs = {'ي': 'ی', 'ك': 'ک', 'ة': 'ه', 'أ': 'ا', 'إ': 'ا', 'آ': 'ا'};
  for (final e in pairs.entries) {
    s = s.replaceAll(e.key, e.value);
  }
  return s.replaceAll(RegExp(r'\s+'), ' ');
}

bool faContains(String hay, String needle) {
  if (needle.trim().isEmpty) return true;
  return normalizeFaQuery(hay).contains(normalizeFaQuery(needle));
}

class OverviewSnapshot {
  final double monthIncome;
  final double monthExpense;
  final int loanDueSoon;
  final double loanDueSoonAmount;
  final int checkDueSoon;
  final double checkDueSoonAmount;
  final int todayEvents;
  final int activeReminders;
  final List<({int days, double outflow, double inflow})> cashflows;
  final List<({String title, double progress, double saved, double target})> savings;
  const OverviewSnapshot({
    required this.monthIncome,
    required this.monthExpense,
    required this.loanDueSoon,
    required this.loanDueSoonAmount,
    required this.checkDueSoon,
    required this.checkDueSoonAmount,
    required this.todayEvents,
    required this.activeReminders,
    required this.cashflows,
    required this.savings,
  });
  double get monthBalance => monthIncome - monthExpense;
}

class OverviewData {
  static DateTime _day(DateTime x) => DateTime(x.year, x.month, x.day);

  static Future<OverviewSnapshot> load() async {
    final now = DateTime.now();
    final today = _day(now);
    final jNow = Jalali.fromDateTime(now);
    try { await ExpenseStore.instance.load(); } catch (_) {}
    try { await CheckStore.instance.load(); } catch (_) {}
    try { await CalendarStore.instance.load(); } catch (_) {}
    final planned = PlannedStore();
    final savings = SavingsStore();
    final reminders = ReminderStore();
    try { await planned.load(); } catch (_) {}
    try { await savings.load(); } catch (_) {}
    try { await reminders.load(); } catch (_) {}

    double inc = 0, exp = 0;
    for (final e in ExpenseStore.instance.items) {
      final j = Jalali.fromDateTime(e.date);
      if (j.year == jNow.year && j.month == jNow.month) {
        if (e.isIncome) inc += e.amount; else exp += e.amount;
      }
    }

    final store = await LocalStore.instance;
    final loanOut = <int, double>{};
    var loanSoonN = 0; double loanSoonAmt = 0;
    final rawLoans = store.getString('tracked_loans_v1');
    if (rawLoans != null && rawLoans.isNotEmpty) {
      try {
        final list = jsonDecode(rawLoans);
        if (list is List) {
          for (final e in list) {
            if (e is! Map) continue;
            final m = Map<String, dynamic>.from(e);
            final months = (m['months'] as num?)?.toInt() ?? 0;
            final paymentDay = (m['paymentDay'] as num?)?.toInt() ?? 1;
            final monthly = (m['monthlyPayment'] as num?)?.toDouble() ?? 0;
            final start = DateTime.tryParse(m['start']?.toString() ?? '');
            if (start == null || months <= 0) continue;
            final paid = <int>{};
            final pr = m['paidIndices'];
            if (pr is List) for (final x in pr) { if (x is num) paid.add(x.toInt()); }
            final startJ = Jalali.fromDateTime(start);
            for (var i = 0; i < months; i++) {
              if (paid.contains(i)) continue;
              final jm = startJ.addMonths(i);
              final day = paymentDay.clamp(1, jm.monthLength);
              final due = _day(Jalali(jm.year, jm.month, day).toDateTime());
              final key = due.millisecondsSinceEpoch;
              loanOut[key] = (loanOut[key] ?? 0) + monthly;
              final diff = due.difference(today).inDays;
              if (diff >= 0 && diff <= 7) { loanSoonN++; loanSoonAmt += monthly; }
            }
          }
        }
      } catch (_) {}
    }

    final checkOut = <int, double>{}; final checkIn = <int, double>{};
    var checkSoonN = 0; double checkSoonAmt = 0;
    for (final c in CheckStore.instance.items) {
      if (CheckStatus.isFinal(c.status)) continue;
      final due = _day(c.dueDate);
      final key = due.millisecondsSinceEpoch;
      final diff = due.difference(today).inDays;
      if (c.kind == CheckKind.paid) {
        checkOut[key] = (checkOut[key] ?? 0) + c.amount;
      } else {
        checkIn[key] = (checkIn[key] ?? 0) + c.amount;
      }
      if (diff >= 0 && diff <= 7) { checkSoonN++; checkSoonAmt += c.amount; }
    }

    final plannedOut = <int, double>{}; final plannedIn = <int, double>{};
    for (final p in planned.items) {
      final key = _day(p.dueDate).millisecondsSinceEpoch;
      if (p.isIncome) plannedIn[key] = (plannedIn[key] ?? 0) + p.amount;
      else plannedOut[key] = (plannedOut[key] ?? 0) + p.amount;
    }

    final windows = <({int days, double outflow, double inflow})>[];
    for (final days in [7, 30, 90]) {
      double out = 0, inn = 0;
      for (var i = 0; i <= days; i++) {
        final key = _day(today.add(Duration(days: i))).millisecondsSinceEpoch;
        out += (loanOut[key] ?? 0) + (checkOut[key] ?? 0) + (plannedOut[key] ?? 0);
        inn += (checkIn[key] ?? 0) + (plannedIn[key] ?? 0);
      }
      windows.add((days: days, outflow: out, inflow: inn));
    }

    var todayEv = 0;
    for (final ev in CalendarStore.instance.events) {
      if (_day(ev.start) == today) todayEv++;
    }
    final sav = <({String title, double progress, double saved, double target})>[];
    for (final g in savings.items) {
      final t = g.target <= 0 ? 1.0 : g.target;
      sav.add((title: g.title, progress: (g.saved / t).clamp(0.0, 1.0), saved: g.saved, target: g.target));
    }

    return OverviewSnapshot(
      monthIncome: inc, monthExpense: exp,
      loanDueSoon: loanSoonN, loanDueSoonAmount: loanSoonAmt,
      checkDueSoon: checkSoonN, checkDueSoonAmount: checkSoonAmt,
      todayEvents: todayEv,
      activeReminders: reminders.items.where((r) => r.enabled).length,
      cashflows: windows, savings: sav,
    );
  }
}

class OverviewScreen extends StatefulWidget {
  const OverviewScreen({super.key});
  @override
  State<OverviewScreen> createState() => _OverviewScreenState();
}

class _OverviewScreenState extends State<OverviewScreen> {
  OverviewSnapshot? _snap;
  bool _loading = true;

  @override
  void initState() { super.initState(); _reload(); }

  Future<void> _reload() async {
    setState(() => _loading = true);
    try {
      final s = await OverviewData.load();
      if (mounted) setState(() { _snap = s; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    context.watch<CurrencyProvider>();
    final s = _snap;
    return Scaffold(
      appBar: AppBar(
        title: const Text('نمای کلی'),
        actions: [
          IconButton(icon: const Icon(Icons.search), onPressed: () {
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const GlobalSearchPage()));
          }),
          IconButton(icon: const Icon(Icons.refresh), onPressed: _loading ? null : _reload),
        ],
      ),
      body: _loading || s == null
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _reload,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                children: [
                  Text('بر اساس داده‌های داخل اپ — موجودی بانک نیست',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 12, color: scheme.onSurface.withValues(alpha: 0.5))),
                  const SizedBox(height: 12),
                  Card(
                    elevation: 0,
                    color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(children: [
                        const Text('مانده این ماه', style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 12.5)),
                        const SizedBox(height: 6),
                        Text(_money(s.monthBalance), textAlign: TextAlign.center, style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 26, fontWeight: FontWeight.w900, color: s.monthBalance >= 0 ? Colors.green.shade700 : scheme.error)),
                        const SizedBox(height: 8),
                        Text('درآمد ${_money(s.monthIncome)}  ·  هزینه ${_money(s.monthExpense)}', textAlign: TextAlign.center, style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 12)),
                      ]),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(child: Card(elevation: 0, color: const Color(0xFFFFF3E0), child: Padding(padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('اقساط ۷ روز', style: TextStyle(fontFamily: 'Vazirmatn', fontWeight: FontWeight.w700, fontSize: 12)),
                      Text('${s.loanDueSoon} قسط', style: const TextStyle(fontFamily: 'Vazirmatn', fontWeight: FontWeight.w800, fontSize: 16)),
                      Text(_money(s.loanDueSoonAmount), style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 12)),
                    ])))),
                    const SizedBox(width: 8),
                    Expanded(child: Card(elevation: 0, color: const Color(0xFFE3F2FD), child: Padding(padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('چک‌های ۷ روز', style: TextStyle(fontFamily: 'Vazirmatn', fontWeight: FontWeight.w700, fontSize: 12)),
                      Text('${s.checkDueSoon} فقره', style: const TextStyle(fontFamily: 'Vazirmatn', fontWeight: FontWeight.w800, fontSize: 16)),
                      Text(_money(s.checkDueSoonAmount), style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 12)),
                    ])))),
                  ]),
                  const SizedBox(height: 10),
                  Card(elevation: 0, child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    const Text('برآورد جریان نقدی آینده', style: TextStyle(fontFamily: 'Vazirmatn', fontWeight: FontWeight.w800)),
                    Text('اقساط باز + چک باز + برنامه‌ریزی‌شده', style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 11, color: scheme.onSurface.withValues(alpha: 0.45))),
                    const SizedBox(height: 8),
                    for (final c in s.cashflows)
                      Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Row(children: [
                        SizedBox(width: 64, child: Text('${c.days} روز', style: const TextStyle(fontFamily: 'Vazirmatn', fontWeight: FontWeight.w700))),
                        Expanded(child: Text('خروج ${_money(c.outflow)} · ورود ${_money(c.inflow)}', style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 12))),
                        Text(_money(c.inflow - c.outflow), style: TextStyle(fontFamily: 'Vazirmatn', fontWeight: FontWeight.w900, color: (c.inflow - c.outflow) >= 0 ? Colors.green.shade700 : scheme.error)),
                      ])),
                  ]))),
                  if (s.savings.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Card(elevation: 0, child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      const Text('اهداف پس‌انداز', style: TextStyle(fontFamily: 'Vazirmatn', fontWeight: FontWeight.w800)),
                      for (final g in s.savings.take(3)) ...[
                        const SizedBox(height: 8),
                        Text(g.title, style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 13)),
                        LinearProgressIndicator(value: g.progress, minHeight: 6),
                        Text('${_money(g.saved)} از ${_money(g.target)}', style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 11, color: scheme.onSurface.withValues(alpha: 0.5))),
                      ],
                    ]))),
                  ],
                  const SizedBox(height: 10),
                  Card(color: scheme.primaryContainer.withValues(alpha: 0.35), child: ListTile(
                    leading: const Icon(Icons.event_available),
                    title: Text('امروز: ${s.todayEvents} رویداد · ${s.activeReminders} یادآوری فعال', style: const TextStyle(fontFamily: 'Vazirmatn')),
                  )),
                  const SizedBox(height: 12),
                  FilledButton.tonalIcon(
                    onPressed: () {
                      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const RemindersHubScreen()));
                    },
                    icon: const Icon(Icons.notifications_active_outlined),
                    label: const Text('مرکز یادآوری‌ها', style: TextStyle(fontFamily: 'Vazirmatn')),
                  ),
                ],
              ),
            ),
    );
  }
}

class GlobalSearchPage extends StatefulWidget {
  const GlobalSearchPage({super.key});
  @override
  State<GlobalSearchPage> createState() => _GlobalSearchPageState();
}

class _GlobalSearchPageState extends State<GlobalSearchPage> {
  final _ctrl = TextEditingController();
  final _hits = <({String type, String title, String sub, VoidCallback open})>[];
  bool _loading = false;
  @override
  void dispose() { _ctrl.dispose(); super.dispose(); }

  Future<void> _run(String q) async {
    if (q.trim().isEmpty) { setState(() => _hits.clear()); return; }
    setState(() => _loading = true);
    final hits = <({String type, String title, String sub, VoidCallback open})>[];
    try {
      await ExpenseStore.instance.load();
      await CheckStore.instance.load();
      await CalendarStore.instance.load();
      final reminders = ReminderStore();
      await reminders.load();
      final store = await LocalStore.instance;
      for (final e in ExpenseStore.instance.items) {
        if (!faContains('${e.title} ${e.note ?? ''} ${e.category}', q)) continue;
        hits.add((type: e.isIncome ? 'درآمد' : 'هزینه', title: e.title, sub: _money(e.amount), open: () {
          Navigator.pop(context);
          context.findAncestorStateOfType<_MainScaffoldState>()?.jumpToTab(2);
        }));
      }
      for (final c in CheckStore.instance.items) {
        if (!faContains('${c.personName} ${c.bankName ?? ''} ${c.checkNumber ?? ''} ${c.description ?? ''} ${c.history.map((h) => h.note ?? '').join(' ')}', q)) continue;
        hits.add((type: 'چک', title: c.personName.isEmpty ? 'چک' : c.personName, sub: '${_money(c.amount)} · ${c.statusLabel}', open: () {
          Navigator.pop(context);
          Navigator.of(context).push(MaterialPageRoute(builder: (_) => CheckDetailPage(checkId: c.id)));
        }));
      }
      final raw = store.getString('tracked_loans_v1');
      if (raw != null && raw.isNotEmpty) {
        final list = jsonDecode(raw);
        if (list is List) {
          for (final e in list) {
            if (e is! Map) continue;
            final title = '${e['title'] ?? ''}';
            if (!faContains('$title ${e['note'] ?? ''} ${e['bankName'] ?? ''}', q)) continue;
            hits.add((type: 'تسهیلات', title: title, sub: '${e['bankName'] ?? 'وام'}', open: () {
              Navigator.pop(context);
              context.findAncestorStateOfType<_MainScaffoldState>()?.jumpToTab(1);
            }));
          }
        }
      }
      for (final ev in CalendarStore.instance.events) {
        if (!faContains('${ev.title} ${ev.note ?? ''}', q)) continue;
        hits.add((type: 'رویداد', title: ev.title, sub: DateDiffLogic.formatJalali(ev.start), open: () {
          Navigator.pop(context);
          context.findAncestorStateOfType<_MainScaffoldState>()?.jumpToTab(3);
        }));
      }
      for (final n in CalendarStore.instance.notes) {
        if (!faContains('${n.title} ${n.body}', q)) continue;
        hits.add((type: 'یادداشت', title: n.title, sub: n.body, open: () {
          Navigator.pop(context);
          context.findAncestorStateOfType<_MainScaffoldState>()?.jumpToTab(3);
        }));
      }
      for (final r in reminders.items) {
        if (!faContains(r.title, q)) continue;
        hits.add((type: 'یادآوری', title: r.title, sub: r.enabled ? 'فعال' : 'خاموش', open: () {
          Navigator.pop(context);
          Navigator.of(context).push(MaterialPageRoute(builder: (_) => const RemindersHubScreen()));
        }));
      }
    } catch (_) {}
    if (mounted) setState(() { _hits..clear()..addAll(hits.take(80)); _loading = false; });
  }

  @override
  Widget build(BuildContext context) {
    final groups = <String, List<({String type, String title, String sub, VoidCallback open})>>{};
    for (final h in _hits) {
      groups.putIfAbsent(h.type, () => []).add(h);
    }
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _ctrl,
          autofocus: true,
          style: const TextStyle(fontFamily: 'Vazirmatn'),
          decoration: const InputDecoration(
            hintText: 'جست‌وجو در تراکنش، چک، وام، تقویم…',
            hintStyle: TextStyle(fontFamily: 'Vazirmatn'),
            border: InputBorder.none,
          ),
          onChanged: (v) => Future.delayed(const Duration(milliseconds: 280), () {
            if (_ctrl.text == v) _run(v);
          }),
          onSubmitted: _run,
        ),
      ),
      body: _loading
          ? const LinearProgressIndicator(minHeight: 2)
          : _hits.isEmpty
              ? Center(child: Text(_ctrl.text.isEmpty ? 'عبارت جست‌وجو را بنویسید' : 'موردی پیدا نشد', style: const TextStyle(fontFamily: 'Vazirmatn')))
              : ListView(children: [
                  for (final g in groups.entries) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                      child: Text(g.key, style: const TextStyle(fontFamily: 'Vazirmatn', fontWeight: FontWeight.w800)),
                    ),
                    for (final h in g.value)
                      ListTile(
                        title: Text(h.title, style: const TextStyle(fontFamily: 'Vazirmatn')),
                        subtitle: Text(h.sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 12)),
                        onTap: h.open,
                      ),
                  ],
                ]),
    );
  }
}

class RemindersHubScreen extends StatefulWidget {
  const RemindersHubScreen({super.key});
  @override
  State<RemindersHubScreen> createState() => _RemindersHubScreenState();
}

class _RemindersHubScreenState extends State<RemindersHubScreen> {
  bool _loading = true;
  final _rows = <({String type, String title, String when})>[];

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    setState(() => _loading = true);
    final rows = <({String type, String title, String when})>[];
    final today = DateTime.now();
    try {
      await CheckStore.instance.load();
      await CalendarStore.instance.load();
      final reminders = ReminderStore();
      await reminders.load();
      final store = await LocalStore.instance;
      for (final c in CheckStore.instance.items) {
        if (!c.remindersEnabled || CheckStatus.isFinal(c.status)) continue;
        rows.add((type: 'چک', title: c.personName.isEmpty ? 'چک' : c.personName, when: DateDiffLogic.formatJalali(c.dueDate)));
      }
      final raw = store.getString('tracked_loans_v1');
      if (raw != null && raw.isNotEmpty) {
        final list = jsonDecode(raw);
        if (list is List) {
          for (final e in list) {
            if (e is! Map) continue;
            final title = '${e['title'] ?? 'تسهیلات'}';
            final months = (e['months'] as num?)?.toInt() ?? 0;
            final paymentDay = (e['paymentDay'] as num?)?.toInt() ?? 1;
            final start = DateTime.tryParse('${e['start'] ?? ''}');
            if (start == null) continue;
            final paid = <int>{};
            final pr = e['paidIndices'];
            if (pr is List) for (final x in pr) { if (x is num) paid.add(x.toInt()); }
            final startJ = Jalali.fromDateTime(start);
            for (var i = 0; i < months; i++) {
              if (paid.contains(i)) continue;
              final jm = startJ.addMonths(i);
              final day = paymentDay.clamp(1, jm.monthLength);
              final due = Jalali(jm.year, jm.month, day).toDateTime();
              if (due.isBefore(today.subtract(const Duration(days: 1)))) continue;
              rows.add((type: 'قسط', title: '$title · قسط ${i + 1}', when: DateDiffLogic.formatJalali(due)));
              break;
            }
          }
        }
      }
      for (final ev in CalendarStore.instance.events) {
        if (ev.reminderMinutes <= 0) continue;
        rows.add((type: 'رویداد', title: ev.title, when: DateDiffLogic.formatJalali(ev.start)));
      }
      for (final r in reminders.items.where((e) => e.enabled)) {
        rows.add((type: 'یادآوری', title: r.title, when: DateDiffLogic.formatJalali(r.dueDate)));
      }
    } catch (_) {}
    if (mounted) setState(() { _rows..clear()..addAll(rows); _loading = false; });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('مرکز یادآوری‌ها'), actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: _load)]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                const Card(child: ListTile(
                  leading: Icon(Icons.info_outline),
                  title: Text('جمع‌آوری یادآوری‌های موجود برنامه — سیستم موازی نیست', style: TextStyle(fontFamily: 'Vazirmatn', fontSize: 13)),
                )),
                if (_rows.isEmpty)
                  const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('یادآوری فعالی نیست', style: TextStyle(fontFamily: 'Vazirmatn'))))
                else
                  for (final r in _rows)
                    Card(child: ListTile(
                      title: Text(r.title, style: const TextStyle(fontFamily: 'Vazirmatn')),
                      subtitle: Text('${r.type} · ${r.when}', style: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 12)),
                    )),
              ],
            ),
    );
  }
}

class MainScaffold extends StatefulWidget {
  const MainScaffold({super.key});

  @override
  State<MainScaffold> createState() => _MainScaffoldState();
}

class _MainScaffoldState extends State<MainScaffold> {
  int _currentIndex = 0;

  final List<Widget> _screens = const [
    CalculatorScreen(),
    FinanceScreen(),
    ExpensesScreen(),
    CalendarScreen(),
    SettingsScreen(),
  ];

  void jumpToTab(int index) {
    if (index < 0 || index >= _screens.length) return;
    setState(() => _currentIndex = index);
  }

  @override
  void initState() {
    super.initState();
    _loadHomeTab();
  }

  Future<void> _loadHomeTab() async {
    try {
      final store = await LocalStore.instance;
      final v = store.getInt('home_tab_v1');
      if (v != null && v >= 0 && v < _screens.length && mounted) {
        setState(() => _currentIndex = v);
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final isLandscape = MediaQuery.of(context).orientation == Orientation.landscape;

    return Scaffold(
      body: IndexedStack(
        index: _currentIndex,
        children: _screens,
      ),
      // اگر در حالت افقی و در تب ماشین‌حساب (0) باشیم، منوی پایین را مخفی کن
      bottomNavigationBar: (isLandscape && _currentIndex == 0) 
          ? null 
          : BottomNavigationBar(
              currentIndex: _currentIndex,
              type: BottomNavigationBarType.fixed,
              onTap: (index) {
                HapticFeedback.selectionClick();
                setState(() => _currentIndex = index);
              },
              items: const [
                BottomNavigationBarItem(
                  icon: Icon(Icons.calculate_outlined),
                  activeIcon: Icon(Icons.calculate),
                  label: 'ماشین‌حساب',
                ),
                BottomNavigationBarItem(
                  icon: Icon(Icons.account_balance_wallet_outlined),
                  activeIcon: Icon(Icons.account_balance_wallet),
                  label: 'مالی',
                ),
                BottomNavigationBarItem(
                  icon: Icon(Icons.receipt_long_outlined),
                  activeIcon: Icon(Icons.receipt_long),
                  label: 'درآمد و هزینه',
                ),
                BottomNavigationBarItem(
                  icon: Icon(Icons.calendar_month_outlined),
                  activeIcon: Icon(Icons.calendar_month),
                  label: 'تقویم',
                ),
                BottomNavigationBarItem(
                  icon: Icon(Icons.settings_outlined),
                  activeIcon: Icon(Icons.settings),
                  label: 'تنظیمات',
                ),
              ],
            ),
    );
  }
}