import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/review/domain/figure_box.dart';

String _figure(String body, {String box = '0 0 600 360'}) =>
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="$box" '
    'font-family="sans-serif">$body</svg>';

void main() {
  test('takes the empty bands off and leaves the drawing alone', () {
    const body =
        '<rect x="50" y="110" width="32" height="180" fill="#A78BFA"/>'
        '<line x1="40" y1="290" x2="270" y2="290" stroke="#8A8595" '
        'stroke-width="2"/>'
        '<text x="155" y="320" font-size="20" fill="#D6D2DC">one</text>';
    // From 8 above the bar (and its half line) to 8 below the letters.
    expect(tightFigure(_figure(body)), _figure(body, box: '0 101.5 600 232.5'));
  });

  test('keeps a canvas that is already full', () {
    final full = _figure(
      '<polygon points="10,8 590,8 590,352 10,352" fill="#6EE7B7"/>',
    );
    expect(tightFigure(full), full);
  });

  test('a curve counts with its control points, letters with their size', () {
    expect(
      tightFigure(_figure('<path d="M 0 200 C 100 90, 200 300, 300 200"/>')),
      _figure(
        '<path d="M 0 200 C 100 90, 200 300, 300 200"/>',
        box: '0 80 600 230',
      ),
    );
    final raised = _figure(
      '<text x="9" y="100" font-size="40">x<tspan dy="-20">2</tspan></text>'
      '<rect y="200" width="9" height="60"/>',
    );
    expect(tightFigure(raised), contains('viewBox="0 40 600 '));
  });

  test('letter size and line width end with their group', () {
    final figure = _figure(
      '<g font-size="100" stroke-width="40"><rect y="150" width="9" '
      'height="90"/></g><text y="130" >a</text>',
    );
    expect(tightFigure(figure), contains('viewBox="0 109.2 '));
  });

  for (final (why, body) in const [
    ('moved parts', '<g transform="translate(0 9)"><rect height="90"/></g>'),
    ('relative steps', '<path d="M 0 200 l 10 100"/>'),
    ('arcs', '<path d="M 0 200 A 9 9 0 0 1 20 100"/>'),
    ('percentages', '<rect y="50%" height="90"/>'),
    ('unknown parts', '<image y="100" height="90"/>'),
    ('comments', '<!-- <rect y="0"/> --><rect y="100" height="90"/>'),
    ('nothing drawn', ''),
    ('unbalanced markup', '</g></svg></svg>'),
  ]) {
    test('leaves $why as they came', () {
      expect(tightFigure(_figure(body)), _figure(body));
    });
  }

  test('a figure without a canvas passes through', () {
    expect(
      tightFigure('<svg><rect height="9"/></svg>'),
      isNot(contains('viewBox')),
    );
    expect(tightFigure('not a picture'), 'not a picture');
  });
}
