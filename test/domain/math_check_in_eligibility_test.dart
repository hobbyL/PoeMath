import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/domain/math_check_in_eligibility.dart';

void main() {
  group('MathCheckInEligibility.meetsAccuracy', () {
    test('18/19 is below 95% even though it rounds to 95%', () {
      expect(
        MathCheckInEligibility.meetsAccuracy(correctCount: 18, totalCount: 19),
        isFalse,
      );
    });

    test('19/20 meets the exact 95% threshold', () {
      expect(
        MathCheckInEligibility.meetsAccuracy(correctCount: 19, totalCount: 20),
        isTrue,
      );
    });

    test(
      'uses the configured threshold and permits 0% for nonempty sessions',
      () {
        expect(
          MathCheckInEligibility.meetsAccuracy(
            correctCount: 8,
            totalCount: 10,
            minimumAccuracyPercent: 80,
          ),
          isTrue,
        );
        expect(
          MathCheckInEligibility.meetsAccuracy(
            correctCount: 7,
            totalCount: 10,
            minimumAccuracyPercent: 80,
          ),
          isFalse,
        );
        expect(
          MathCheckInEligibility.meetsAccuracy(
            correctCount: 0,
            totalCount: 10,
            minimumAccuracyPercent: 0,
          ),
          isTrue,
        );
        expect(
          MathCheckInEligibility.meetsAccuracy(
            correctCount: 0,
            totalCount: 0,
            minimumAccuracyPercent: 0,
          ),
          isFalse,
        );
      },
    );

    test('accepts higher accuracy and one-question sessions', () {
      expect(
        MathCheckInEligibility.meetsAccuracy(correctCount: 20, totalCount: 20),
        isTrue,
      );
      expect(
        MathCheckInEligibility.meetsAccuracy(correctCount: 1, totalCount: 1),
        isTrue,
      );
    });

    test('rejects empty sessions and invalid counts', () {
      expect(
        MathCheckInEligibility.meetsAccuracy(correctCount: 0, totalCount: 0),
        isFalse,
      );
      expect(
        MathCheckInEligibility.meetsAccuracy(correctCount: -1, totalCount: 10),
        isFalse,
      );
      expect(
        MathCheckInEligibility.meetsAccuracy(correctCount: 11, totalCount: 10),
        isFalse,
      );
    });
  });
}
