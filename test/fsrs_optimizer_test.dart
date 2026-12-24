import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' show defaultParameters;

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/settings/presentation/screens/settings_screen.dart';

final _parameters = List<double>.from(defaultParameters);

Map<String, dynamic> _report({DateTime? fittedAt}) => {
  'parameters': _parameters,
  'desired_retention': 0.86,
  if (fittedAt != null) 'fitted_at': fittedAt.toIso8601String(),
};

void main() {
  group('FsrsOptimizerResult', () {
    test('accepts the exact DIR-1a contract and preserves fitted date', () {
      final result = FsrsOptimizerResult.tryParse(
        _report(fittedAt: DateTime.utc(2026, 8, 5)),
      );

      expect(result, isNotNull);
      expect(result!.parameters, _parameters);
      expect(result.desiredRetention, 0.86);
      expect(result.fittedAt, DateTime.utc(2026, 8, 5));
      expect(
        result.toJson().keys,
        containsAll(['parameters', 'desired_retention']),
      );
    });

    test('rejects a wrong vector before an apply can start', () {
      expect(
        FsrsOptimizerResult.tryParse({
          'parameters': _parameters.sublist(0, 20),
          'desired_retention': 0.86,
        }),
        isNull,
      );
    });
  });

  test('Settings says which schedule is really in use', () {
    final engine = FsrsEngine();
    expect(describeSchedule(engine), 'You’re on the standard schedule.');

    engine.configure(
      FsrsSettings(
        parameters: _parameters,
        optimizerStatus: FsrsConfigurationStatus.suggested,
        fittedAt: DateTime.utc(2026, 8, 1),
      ),
    );
    expect(
      describeSchedule(engine),
      'A schedule fitted to you is ready, but you’re still on the standard one.',
    );
    expect(engine.parameters, defaultParameters);

    engine.configure(
      FsrsSettings(
        parameters: _parameters,
        optimizerStatus: FsrsConfigurationStatus.applied,
        fittedAt: DateTime.utc(2026, 8, 1),
      ),
    );
    expect(
      describeSchedule(engine),
      'Your schedule is fitted to how you remember.',
    );
    expect(engine.parameters, _parameters);
  });
}
