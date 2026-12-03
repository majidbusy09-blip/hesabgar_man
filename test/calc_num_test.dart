import 'package:flutter_test/flutter_test.dart';
import 'package:hesabgar_man/features.dart';

void main() {
  group('CalcNum.plainNumber', () {
    test('removes trailing fractional zeroes', () {
      expect(CalcNum.plainNumber(2.5), '2.5');
      expect(CalcNum.plainNumber(12.340000000000), '12.34');
      expect(CalcNum.plainNumber(-3.125), '-3.125');
    });

    test('keeps small values within the 12-decimal display precision', () {
      expect(CalcNum.plainNumber(0.000000000001), '0.000000000001');
    });

    test('formats integral values without a decimal point', () {
      expect(CalcNum.plainNumber(2.0), '2');
      expect(CalcNum.plainNumber(-100.0), '-100');
    });
  });
}
