import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../../navigation/recall_page_route.dart';
import '../../../../theme/ui_tokens.dart';
import '../../application/review_controller.dart';
import '../../data/card_search_index.dart';
import '../widgets/card_face.dart';

class CardSearchScreen extends StatefulWidget {
  const CardSearchScreen({
    super.key,
    required this.controller,
    required this.ownerId,
  });

  final ReviewController controller;
  final String ownerId;

  @override
  State<CardSearchScreen> createState() => _CardSearchScreenState();
}

class _CardSearchScreenState extends State<CardSearchScreen> {
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  late Future<CardSearchIndex> _index = _load();

  ReviewController get _controller => widget.controller;
  String get _owner => widget.ownerId;
  bool get _ownsSnapshot =>
      _controller.currentUser?.id == _owner &&
      _controller.store.isActiveOwner(_owner);

  Future<CardSearchIndex> _load() async {
    final snapshots = await _controller.store.searchSnapshots(_owner);
    return CardSearchIndex.build(_owner, _ownsSnapshot ? snapshots : const []);
  }

  void _reload() => setState(() => _index = _load());

  @override
  void initState() {
    super.initState();
    _controller.store.snapshotRevision.addListener(_reload);
  }

  @override
  void dispose() {
    _controller.store.snapshotRevision.removeListener(_reload);
    _input.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  void _open(CardSearchHit hit) {
    if (!_ownsSnapshot) return;
    FocusScope.of(context).unfocus();
    Navigator.of(context).push(
      buildRecallPageRoute<void>(
        nativeIos: false,
        builder: (_) => _CardPreview(hit: hit),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: _inputFocus,
      // The field has a themed focus border. Keep the house ring for the
      // other controls and leave the inner widget theme intact.
      builder: (context, child) => Theme(
        data: _inputFocus.hasFocus
            ? theme.copyWith(
                colorScheme: theme.colorScheme.copyWith(
                  primary: Colors.transparent,
                ),
              )
            : theme,
        child: KeyboardFocusOutline(child: child!),
      ),
      child: Theme(data: theme, child: _scaffold(context)),
    );
  }

  Widget _scaffold(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Search cards')),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: recallPageWidth),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: recallPageMargin(context),
            ),
            child: Column(
              children: [
                const SizedBox(height: HsSpace.titleToContent),
                TextField(
                  key: const Key('recall_card_search'),
                  controller: _input,
                  focusNode: _inputFocus,
                  autocorrect: false,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: 'Find text on a card',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _input.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            onPressed: () {
                              _input.clear();
                              setState(() {});
                            },
                            icon: const Icon(Icons.close),
                          ),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: HsSpace.titleToContent),
                Expanded(
                  child: ListenableBuilder(
                    listenable: _controller,
                    builder: (_, _) => !_ownsSnapshot
                        ? const SizedBox.shrink()
                        : FutureBuilder<CardSearchIndex>(
                            future: _index,
                            builder: (_, snapshot) => _results(snapshot),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _results(AsyncSnapshot<CardSearchIndex> snapshot) {
    if (_input.text.trim().isEmpty) {
      return const _SearchStatus('Search the cards saved on this device.');
    }
    if (snapshot.hasError) {
      return const _SearchStatus('Saved cards are unavailable.');
    }
    if (snapshot.connectionState != ConnectionState.done) {
      return const Align(
        alignment: Alignment.topCenter,
        child: LinearProgressIndicator(semanticsLabel: 'Reading saved cards'),
      );
    }
    final hits = snapshot.data?.find(_owner, _input.text) ?? const [];
    if (hits.isEmpty) return const _SearchStatus('No matching saved cards.');
    return ListView.separated(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: hits.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final hit = hits[index];
        return ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(
            hit.front.isEmpty ? 'Card' : hit.front,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            [
              if (hit.match != hit.front) hit.match,
              if (hit.deck.isNotEmpty) hit.deck,
            ].join('\n'),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _open(hit),
        );
      },
    );
  }
}

class _SearchStatus extends StatelessWidget {
  const _SearchStatus(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topLeft,
    child: Semantics(
      liveRegion: true,
      child: Text(
        message,
        style: HsType.body.copyWith(color: HsColors.textSecondary),
      ),
    ),
  );
}

class _CardPreview extends StatelessWidget {
  const _CardPreview({required this.hit});

  final CardSearchHit hit;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Card')),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: recallPageWidth),
          child: ListView(
            padding: EdgeInsets.all(recallPageMargin(context)),
            children: [
              if (hit.deck.isNotEmpty) ...[
                Text(hit.deck, style: HsType.caption),
                const SizedBox(height: HsSpace.betweenSections),
              ],
              _face('Front', hit.card.front),
              const SizedBox(height: HsSpace.betweenSections),
              const Divider(),
              const SizedBox(height: HsSpace.titleToContent),
              _face('Back', hit.card.back, reveal: true),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _face(String label, String html, {bool reveal = false}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(label, style: HsType.section),
      const SizedBox(height: HsSpace.titleToContent),
      CardFace(
        html: html,
        hasLatex: hit.card.hasLatex,
        latexSvg: hit.card.latexSvg,
        revealCloze: reveal,
        selectable: false,
        textAlign: TextAlign.start,
        style: HsType.reading,
      ),
    ],
  );
}
