import 'dart:math' as math;

import 'package:health_anki_flutter/features/review/data/models.dart';
import 'package:health_anki_flutter/features/review/domain/stats_models.dart';

import '../../test/support/recall_acceptance_fixture.dart';

/// An invented library for looking at the app. Every card and page here was
/// made up for this file, in the shape docs/card-golden-standard.md describes.
/// Nothing is copied from a real collection.
typedef DemoCard = ({String deck, String node, String front, String back});

const _cards = <DemoCard>[
  (
    deck: 'ML',
    node: 'temperature',
    front:
        'Temperature: you raise it from 1 to 2. What happens to the words a '
        'model picks?',
    back:
        '<b>They spread out, so unlikely words get picked more often.</b><br>'
        '<i>Picture:</i> a sharp peak worn down into a low hill. The order '
        'stays the same, the gaps shrink.',
  ),
  (
    deck: 'Math',
    node: 'bayes',
    front:
        'A test catches 9 in 10 people who are ill and wrongly flags 1 in 10 '
        'who are not. One person in 100 is ill. Yours comes back positive. '
        'How likely is it that you are ill?',
    back:
        '<b>About 8%.</b><br><i>Check:</i> out of 1,000 people, 9 ill and 99 '
        'healthy ones test positive. That is 9 out of 108.',
  ),
  (
    deck: 'ML',
    node: 'attention',
    front: r'Attention: why divide the scores by \(\sqrt{d_k}\)?',
    back:
        r'<b>Long vectors make big scores, and big scores freeze softmax.</b>'
        r'<br><i>e.g.</i> with \(d_k = 64\) a typical score is about 8. '
        r'Dividing by 8 brings it back to about 1.',
  ),
  (
    deck: 'ML',
    node: 'softmax',
    front: 'Softmax: how does it turn a list of scores into probabilities?',
    back:
        r'\(p_i = \dfrac{e^{z_i}}{\sum_j e^{z_j}}\)<br><i>Why:</i> the '
        'exponential makes every score positive, and dividing by the sum makes '
        'them add up to 1.',
  ),
  (
    deck: 'Math',
    node: 'averages',
    front:
        r'What does \(\operatorname{Var}(\bar{X}) = \dfrac{\sigma^2}{n}\) '
        'tell you to do if you want half the error?',
    back:
        '<b>Collect four times as many readings.</b><br><i>Why:</i> the error '
        r'shrinks with \(\sqrt{n}\), so halving it costs \(2^2\) times the data.',
  ),
  (
    deck: 'Computing',
    node: 'indexes',
    front:
        'A table has a million rows. <code>WHERE email = ?</code> takes two '
        'seconds. What would you add first, and why?',
    back:
        '<b>An index on <code>email</code>, so it can jump instead of '
        'reading.</b><br><i>e.g.</i> about 20 comparisons instead of a million.',
  ),
  (
    deck: 'ML',
    node: 'gradients',
    front:
        'You forget to call <code>optimizer.zero_grad()</code> between steps. '
        'What goes wrong?',
    back:
        '<b>Old gradients pile onto new ones, so every step points at stale '
        'advice.</b><br><i>Picture:</i> following directions from the last '
        'five taxis at once.',
  ),
  (
    deck: 'Math',
    node: 'eigen',
    front:
        'A matrix can be undone exactly when its {{c1::determinant}} is '
        'not zero.',
    back:
        'A zero determinant flattens space onto a line or a point, and there '
        'is no way back from flat.',
  ),
  (
    deck: 'ML',
    node: 'surprisal',
    front:
        r'Surprisal: a model gives the right word probability \(\frac18\). '
        'How many bits of surprise is that?',
    back:
        r'<b>3 bits.</b><br><i>Check:</i> \(-\log_2 \tfrac18 = 3\), the same '
        'as three fair coin flips all landing your way.',
  ),
  (
    deck: 'ML',
    node: 'overfitting',
    front:
        'Training loss keeps falling, but the loss on new data has started to '
        'climb. What is the model learning now?',
    back:
        '<b>The accidents in this particular data set.</b><br><i>e.g.</i> it '
        'remembers that photo 212 is a cat rather than what cats look like.',
  ),
  (
    deck: 'Math',
    node: 'averages',
    front:
        'Where does the normal distribution come from when nothing you '
        'measured was normal?',
    back:
        r'\[\sqrt{n}\,(\bar{X}_n - \mu) \;\to\; \mathcal{N}(0, \sigma^2)\]<br>'
        '<i>Why:</i> add up enough independent wobbles and their shapes '
        'cancel out. Only the average and the spread survive.',
  ),
  (
    deck: 'Computing',
    node: 'indexes',
    front:
        'What does the operating system save when it switches from one '
        'process to another?',
    back:
        '<ul><li>The registers, including where it was up to</li>'
        '<li>Its map of memory</li><li>Which files it has open</li></ul>',
  ),
  (
    deck: 'ML',
    node: 'attention',
    front: 'Why is a transformer blind to word order without help?',
    back:
        '<b>Attention looks at every word at once, as a bag.</b><br>'
        '<i>e.g.</i> “dog bites man” and “man bites dog” would score the same.',
  ),
  (
    deck: 'Math',
    node: 'eigen',
    front: 'What is special about an eigenvector?',
    back:
        '<b>The matrix stretches it but never turns it.</b><br><i>Picture:</i> '
        'the axis of a spinning globe. Everything else moves around it.',
  ),
];

const _ink = '#D6D2DC',
    _grey = '#8A8595',
    _violet = '#A78BFA',
    _mint = '#6EE7B7',
    _amber = '#FBBF24';

String _svg(String body) =>
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 600 360" '
    'font-family="sans-serif">$body</svg>';

String _text(num x, num y, String s, String fill, {int size = 22}) =>
    '<text x="$x" y="$y" font-size="$size" fill="$fill" '
    'text-anchor="middle">$s</text>';

String _bars(double t, num x0, String colour) {
  const scores = [3.0, 2.2, 1.2, .4, -.4];
  final exp = [for (final s in scores) math.exp(s / t)];
  final sum = exp.reduce((a, b) => a + b);
  final out = StringBuffer();
  for (final (i, e) in exp.indexed) {
    final h = 260 * e / sum;
    out.write(
      '<rect x="${x0 + i * 44}" y="${(290 - h).toStringAsFixed(1)}" '
      'width="32" height="${h.toStringAsFixed(1)}" fill="$colour"/>',
    );
  }
  return out.toString();
}

final _temperatureFigure = _svg(
  '${_bars(1, 50, _violet)}${_bars(2, 335, _mint)}'
  '<line x1="40" y1="290" x2="270" y2="290" stroke="$_grey" stroke-width="2"/>'
  '<line x1="325" y1="290" x2="555" y2="290" stroke="$_grey" '
  'stroke-width="2"/>'
  '${_text(155, 326, 'temperature 1', _ink)}'
  '${_text(440, 326, 'temperature 2', _ink)}',
);

final _overfitFigure = () {
  String curve(double Function(double) f) {
    final d = StringBuffer();
    for (var i = 0; i <= 60; i++) {
      final x = i / 60;
      d.write(
        '${i == 0 ? 'M' : 'L'}${(70 + 470 * x).toStringAsFixed(1)} '
        '${(290 - 230 * f(x)).toStringAsFixed(1)} ',
      );
    }
    return d.toString();
  }

  return _svg(
    '<line x1="70" y1="290" x2="550" y2="290" stroke="$_grey" '
    'stroke-width="2"/>'
    '<line x1="70" y1="40" x2="70" y2="290" stroke="$_grey" stroke-width="2"/>'
    '<path d="${curve((x) => .92 * math.exp(-3.4 * x) + .04)}" fill="none" '
    'stroke="$_violet" stroke-width="4"/>'
    '<path d="${curve((x) => .92 * math.exp(-4.2 * x) + .12 + .62 * x * x)}" '
    'fill="none" stroke="$_amber" stroke-width="4"/>'
    '${_text(486, 262, 'training', _violet)}'
    '${_text(486, 112, 'new data', _amber)}'
    '${_text(310, 330, 'time spent training', _ink)}',
  );
}();

const _temperatureBody =
    '<b>In short.</b> Temperature is a dial for how adventurous a model is '
    'when it picks the next word.\n<br><br>\n'
    '<b>Picture it.</b> Think of a jukebox where popular songs have bigger '
    'buttons. Turning the temperature down makes the big buttons bigger still, '
    'until you can only ever hit the number one song. Turning it up shrinks '
    'them all towards the same size.\n<br><br>\n'
    'The picture breaks in one place: a jukebox never plays a song it does not '
    'have, but a hot model will happily pick a word that makes no sense.'
    '\n<br><br>\n'
    '<b>How it works.</b> The model gives every word a score. Before those '
    'scores become probabilities, each one is divided by the temperature.'
    '\n<br><br>\n'
    'Dividing by a big number squeezes the scores together. Dividing by a '
    'small one pulls them apart. Nothing is ever reordered: the favourite '
    'stays the favourite.\n<br><br>\n'
    r'<b>The formula.</b> \[p_i = \frac{e^{z_i / T}}{\sum_j e^{z_j / T}}\] '
    r'Here \(z_i\) is the score for word \(i\) and \(T\) is the temperature. '
    'The bottom half just makes the numbers add up to 1.\n<br><br>\n'
    r'<b>Worked example.</b> Two words score 2 and 0. At \(T = 1\) the first '
    r'is \(e^2 \approx 7.4\) times as likely. At \(T = 2\) it is only '
    r'\(e^1 \approx 2.7\) times as likely.'
    '\n<br><br>\n'
    'So doubling the temperature did not halve the favourite. It took the '
    'square root of its lead.\n<br><br>\n'
    '<b>Compare.</b> Top-p also makes a model safer, but in a different way. '
    'It throws the unlikely words out completely, and temperature only turns '
    'them down.\n<br><br>\n'
    '<b>Watch out.</b> A temperature of zero is not a very small number '
    'divided in. It is a special case that means “always take the top word”.';

String _shortBody(String idea, String picture, String trap) =>
    '<b>In short.</b> $idea\n<br><br>\n<b>Picture it.</b> $picture'
    '\n<br><br>\n<b>Watch out.</b> $trap';

final _pages =
    <
      ({
        String node,
        String title,
        String module,
        String body,
        String? figure,
        List<ConceptExtraFigure> extra,
      })
    >[
      (
        node: 'temperature',
        title: 'Temperature',
        module: 'Language models',
        body: _temperatureBody,
        figure: _temperatureFigure,
        extra: const [],
      ),
      (
        node: 'overfitting',
        title: 'Overfitting',
        module: 'Training',
        body: _shortBody(
          'A model overfits when it learns the accidents in its data along with '
              'the pattern.',
          'A student who memorises last year’s exam does brilliantly on last '
              'year’s exam.',
          'A gap between the two curves is normal. The warning sign is the second '
              'one turning upwards.',
        ),
        figure: null,
        extra: [ConceptExtraFigure(svg: _overfitFigure, afterParagraph: 2)],
      ),
      for (final (node, title, module) in const [
        ('attention', 'Attention, and why it gets scaled', 'Language models'),
        ('softmax', 'Softmax', 'Language models'),
        ('surprisal', 'Surprisal and cross-entropy', 'Language models'),
        ('gradients', 'Gradient descent', 'Training'),
        ('bayes', 'Bayes’ rule with whole people', 'Probability'),
        ('averages', 'Why averages behave', 'Probability'),
        ('eigen', 'Eigenvectors', 'Linear algebra'),
        ('indexes', 'How a database finds a row', 'Databases'),
        ('tokens', 'What a token is', 'Language models'),
        ('embeddings', 'Words as places on a map', 'Language models'),
        ('regularisation', 'Keeping a model honest', 'Training'),
        ('batches', 'Learning in small handfuls', 'Training'),
        ('variance', 'Spread, and why we square it', 'Probability'),
        ('projection', 'Shadows of vectors', 'Linear algebra'),
        ('locks', 'Two people, one row', 'Databases'),
        ('scheduling', 'Who gets the processor next', 'Operating systems'),
        ('caches', 'Why the second visit is faster', 'Operating systems'),
        ('packets', 'A letter torn into postcards', 'Networks'),
        ('sorting', 'Sorting without looking at everything', 'Algorithms'),
        ('trees', 'Halving your way to an answer', 'Algorithms'),
        ('soviets', 'What a soviet was', 'Russian Revolution'),
        ('saudade', 'Words that refuse to translate', 'Portuguese'),
      ])
        (
          node: node,
          title: title,
          module: module,
          body: _shortBody(
            'One plain sentence that clicks on the first read, about '
                '${title.toLowerCase()}.',
            'An everyday scene goes here, with one honest line about where it '
                'stops being true.',
            'The classic trap is to take the picture for the thing itself.',
          ),
          figure: null,
          extra: const [],
        ),
    ];

/// [due] of the invented cards wait today; the rest are spread over the next
/// weeks. The history shows a steady learner who slowly remembers more.
SanitizedRecallDataset demoLibrary({
  required DateTime now,
  int due = 14,
  int historyDays = 182,
}) {
  final anchor = now.toUtc();
  const deckNames = [
    'ML',
    'Math',
    'Computing',
    'Opt-in::Portuguese',
    'Opt-in::Russian Revolution',
  ];
  final decks = [
    for (final (i, name) in deckNames.indexed)
      DeckRow(deckId: i + 1, name: name),
  ];
  final tags = <String, String>{};
  final cards = <ReviewCard>[];
  // Fourteen different faces, then quiet copies that only fill the history.
  for (var i = 0; i < 420; i++) {
    final c = _cards[i % _cards.length];
    final guid = 'demo-$i';
    tags[guid] = 'node::${c.node}';
    final waiting = i < due;
    final unseen = i >= 380;
    cards.add(
      ReviewCard(
        id: i + 1,
        guid: guid,
        deckId: i >= 300 ? 4 + i % 2 : deckNames.indexOf(c.deck) + 1,
        front: c.front,
        back: c.back,
        hasLatex: c.front.contains(r'\(') || c.back.contains(r'\'),
        stability: unseen ? null : 6 + (i * 7 % 90),
        difficulty: unseen ? null : 4 + (i % 40) / 10,
        due: unseen
            ? null
            : waiting
            ? anchor.subtract(Duration(hours: 40 - i))
            : anchor.add(Duration(hours: 30 + i * 5 % 700)),
        state: unseen ? 0 : 2,
        reps: unseen ? 0 : 3 + i % 9,
        lapses: unseen ? 0 : i % 3,
        lastReview: unseen ? null : anchor.subtract(Duration(days: 4 + i % 40)),
        cloudSeen: !unseen,
        tags: tags[guid],
      ),
    );
  }
  final random = math.Random(7);
  final reviews = <ReviewLogEntry>[];
  for (var day = historyDays; day >= 0; day--) {
    // Rest days, a week away in autumn, busier spells.
    if (day % 7 == 3 || (day > 62 && day < 70)) continue;
    final count = day == 0 ? 0 : 8 + random.nextInt(26);
    final progress = 1 - day / historyDays;
    for (var n = 0; n < count; n++) {
      final card = cards[random.nextInt(380)];
      final missed = random.nextDouble() > .81 + .11 * progress;
      final at = anchor.subtract(Duration(days: day, minutes: 40 + n));
      reviews.add(
        ReviewLogEntry(
          cardId: card.id,
          guid: card.guid,
          at: at.toLocal(),
          rating: missed ? 1 : (n % 9 == 0 ? 2 : (n % 7 == 0 ? 4 : 3)),
          stateAfter: missed ? 3 : 2,
          dueAfter: at.add(Duration(days: 3 + n % 30)).toLocal(),
          elapsedMs: 9000 + random.nextInt(16000),
        ),
      );
    }
  }
  reviews.sort((a, b) => a.at.compareTo(b.at));
  return SanitizedRecallDataset(
    now: anchor,
    decks: decks,
    cards: cards,
    reviews: reviews,
    noteTags: tags,
    conceptNodes: [
      for (final p in _pages)
        ConceptNodeInfo(nodeId: p.node, title: p.title, module: p.module),
    ],
    conceptPages: [
      for (final (i, p) in _pages.indexed)
        ConceptPage(
          nodeId: p.node,
          title: p.title,
          bodyHtml: p.body,
          figureSvg: p.figure,
          extraFigures: p.extra,
          updatedAt: anchor.subtract(Duration(days: i)),
        ),
    ],
  );
}
