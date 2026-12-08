import 'package:flutter/material.dart';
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

  testWidgets('Settings line shows defaults, suggested, and applied states', (
    tester,
  ) async {
    final engine = FsrsEngine();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: FsrsOptimizerStatusLine(engine: engine)),
      ),
    );
    expect(find.text('Using the standard review schedule.'), findsOneWidget);

    engine.configure(
      FsrsSettings(
        parameters: _parameters,
        optimizerStatus: FsrsConfigurationStatus.suggested,
        fittedAt: DateTime.utc(2026, 8, 1),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: FsrsOptimizerStatusLine(engine: engine)),
      ),
    );
    expect(
      find.text(
        'A personalized schedule has been calculated. Recall is still using the standard schedule.',
      ),
      findsOneWidget,
    );
    expect(engine.parameters, defaultParameters);

    engine.configure(
      FsrsSettings(
        parameters: _parameters,
        optimizerStatus: FsrsConfigurationStatus.applied,
        fittedAt: DateTime.utc(2026, 8, 1),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: FsrsOptimizerStatusLine(engine: engine)),
      ),
    );
    expect(
      find.text(
        'Using a schedule based on your reviews. Last updated 2026-08-01.',
      ),
      findsOneWidget,
    );
    expect(engine.parameters, _parameters);
  });
}
