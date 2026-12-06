import 'package:flutter_test/flutter_test.dart';
import 'package:hesabgar_man/features.dart';

void main() {
  group('FinancialDataPort.validateBackupObject', () {
    test('rejects non-map', () {
      expect(
        () => FinancialDataPort.validateBackupObject([]),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects wrong app', () {
      expect(
        () => FinancialDataPort.validateBackupObject({
          'app': 'other',
          'data': {},
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects missing data', () {
      expect(
        () => FinancialDataPort.validateBackupObject({
          'app': 'hesabgar_man',
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('accepts v1 minimal backup', () {
      final map = FinancialDataPort.validateBackupObject({
        'app': 'hesabgar_man',
        'formatVersion': 1,
        'data': {
          'expenses_v2': [],
          'checks_v1': [],
        },
      });
      expect(map['formatVersion'], 1);
    });

    test('accepts v2 with settings', () {
      final map = FinancialDataPort.validateBackupObject({
        'app': 'hesabgar_man',
        'formatVersion': 2,
        'data': {
          'expenses_v2': [],
          'cal_events_v1': [],
        },
        'settings': {'currency_unit_v1': 0},
      });
      expect(map['settings'], isA<Map>());
    });

    test('rejects unsupported future formatVersion', () {
      expect(
        () => FinancialDataPort.validateBackupObject({
          'app': 'hesabgar_man',
          'formatVersion': 99,
          'data': {},
        }),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('DateDiffLogic', () {
    test('same day', () {
      final a = DateTime(2024, 3, 20, 10);
      final r = DateDiffLogic.between(a, a);
      expect(r.totalDays, 0);
      expect(r.isSameDay, isTrue);
    });

    test('year month day split', () {
      final a = DateTime(2020, 1, 15);
      final b = DateTime(2022, 3, 20);
      final r = DateDiffLogic.between(a, b);
      expect(r.forward, isTrue);
      expect(r.years, 2);
      expect(r.months, 2);
      expect(r.days, 5);
    });
  });

  group('Backup validation hardening', () {
    test('rejects fractional format version', () {
      expect(
        () => FinancialDataPort.validateBackupObject({
          'app': 'hesabgar_man',
          'formatVersion': 1.5,
          'data': {},
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects unknown settings keys', () {
      expect(
        () => FinancialDataPort.validateBackupObject({
          'app': 'hesabgar_man',
          'formatVersion': 2,
          'data': {},
          'settings': {'unexpected_internal_key': true},
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('accepts home tab setting in v2 backup', () {
      final map = FinancialDataPort.validateBackupObject({
        'app': 'hesabgar_man',
        'formatVersion': 2,
        'data': {},
        'settings': {'home_tab_v1': 2},
      });
      expect(map['settings']['home_tab_v1'], 2);
    });

    test('rejects corrupt image payload before restore', () {
      expect(
        () => FinancialDataPort.validateBackupObject({
          'app': 'hesabgar_man',
          'formatVersion': 2,
          'data': {},
          'checkImages': {'check.jpg': 'not-base64'},
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects wrong JSON shape for list data', () {
      expect(
        () => FinancialDataPort.validateBackupObject({
          'app': 'hesabgar_man',
          'formatVersion': 2,
          'data': {'expenses_v2': {'amount': 10}},
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('accepts object-shaped calendar settings', () {
      expect(
        () => FinancialDataPort.validateBackupObject({
          'app': 'hesabgar_man',
          'formatVersion': 2,
          'data': {'cal_settings_v1': {'weekStart': 6}},
        }),
        returnsNormally,
      );
    });
  });
}
