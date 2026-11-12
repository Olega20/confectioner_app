import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/utils/smart_search.dart';

void main() {
  group('matchesSmartSearch', () {
    test('matches partial fragments inside words in any order', () {
      expect(
        matchesSmartSearch('сэ ку', ['Сэндвич с курицей']),
        isTrue,
      );
    });

    test('normalizes ё and punctuation', () {
      expect(
        matchesSmartSearch('еж с', ['Ёж-салат']),
        isTrue,
      );
    });

    test('requires every fragment to match', () {
      expect(
        matchesSmartSearch('сэ рыба', ['Сэндвич с курицей']),
        isFalse,
      );
    });

    test('matches article and code fields as well as names', () {
      expect(
        matchesSmartSearch('12345', ['Сахар', 'АРТ-12345']),
        isTrue,
      );
    });

    test('empty query matches all rows', () {
      expect(matchesSmartSearch('   ', ['Любой товар']), isTrue);
    });
  });
}
