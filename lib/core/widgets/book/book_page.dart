import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:house_style/house_style.dart';

import '../../../theme/recall_motion.dart';
import '../../../theme/recall_palette.dart';
import '../../../theme/recall_type.dart';
import '../frame/app_head.dart';
import 'book_edges.dart';
import 'book_layout.dart';

/// One column on a phone, two facing pages once there is room. [left] opens
/// the page: what it is about. [right] is what follows, as slivers, so a long
/// list only builds what shows.
class BookSpread extends StatelessWidget {
  const BookSpread({
    super.key,
    required this.left,
    required this.right,
    this.onRefresh,
    this.storageKey,
    this.top,
    this.fold = true,
  });

  final Widget left;
  final List<Widget> right;
  final RefreshCallback? onRefresh;
  final String? storageKey;

  /// Space above the first line. The study page's own drop when left out.
  final double? top;

  /// Whether the line between two facing pages shows.
  final bool fold;

  @override
  Widget build(BuildContext context) {
    final margin = BookLayout.margin(context);
    final sink = top ?? BookLayout.sink(context);
    final end = MediaQuery.viewPaddingOf(context).bottom + 48;
    final physics = onRefresh == null
        ? null
        : const AlwaysScrollableScrollPhysics();
    Widget pull(Widget child) => onRefresh == null
        ? child
        : RefreshIndicator(
            onRefresh: onRefresh!,
            color: context.palette.accent,
            backgroundColor: context.palette.lift,
            child: child,
          );

    if (!BookLayout.isSpread(context)) {
      return BookEdges(
        foot: BookArea.maybeOf(context) != null,
        child: pull(
          CustomScrollView(
            key: storageKey == null ? null : PageStorageKey(storageKey!),
            physics: physics,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(margin, sink, margin, 0),
                sliver: SliverToBoxAdapter(child: left),
              ),
              for (final sliver in right)
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: margin),
                  sliver: sliver,
                ),
              SliverToBoxAdapter(child: SizedBox(height: end)),
            ],
          ),
        ),
      );
    }
    final gutter = BookLayout.gutter(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: BookEdges(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(margin, sink, gutter, end),
              child: left,
            ),
          ),
        ),
        if (fold) const FoldLine() else const SizedBox(width: HsStroke.rule),
        Expanded(
          child: BookEdges(
            child: pull(
              CustomScrollView(
                key: storageKey == null ? null : PageStorageKey(storageKey!),
                physics: physics,
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  SliverToBoxAdapter(child: SizedBox(height: sink)),
                  for (final sliver in right)
                    SliverPadding(
                      padding: EdgeInsets.only(left: gutter, right: margin),
                      sliver: sliver,
                    ),
                  SliverToBoxAdapter(child: SizedBox(height: end)),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The line between two facing pages. It ends where the one beside the places
/// does.
class FoldLine extends StatelessWidget {
  const FoldLine({super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: HsBar.lineInset),
    child: ColoredBox(
      color: context.palette.rule,
      child: const SizedBox(width: HsStroke.rule, height: double.infinity),
    ),
  );
}

/// A page opened over another one: the way back and its title on top. The back
/// gesture and Escape do the same as the arrow.
class BookLeaf extends StatelessWidget {
  const BookLeaf({
    super.key,
    required this.title,
    required this.child,
    this.titled = true,
  });

  final String title;

  /// Off while the page itself still shows [title] in large.
  final bool titled;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: houseSystemBars,
    child: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.maybePop(context),
      },
      child: Focus(
        autofocus: true,
        // It listens for keys but is no control, so it gets no ring.
        skipTraversal: true,
        child: Scaffold(
          backgroundColor: context.palette.page,
          body: SafeArea(
            left: false,
            right: false,
            bottom: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                PageHead(title: title, shown: titled),
                Expanded(child: child),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// The one thing a page has to say. The words are large already, so large text
/// only grows them while the longest one still fits on a line.
class BookStatement extends StatelessWidget {
  const BookStatement(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: MediaQuery.withClampedTextScaling(
      maxScaleFactor: MediaQuery.sizeOf(context).width < 370 ? 1 : 1.2,
      child: Text(text, style: RecallType.statement(context.palette)),
    ),
  );
}

/// The small heading over a group of entries.
class BookLabel extends StatelessWidget {
  const BookLabel(this.text, {super.key, this.top = 0});

  final String text;
  final double top;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: top, bottom: 4),
    child: Semantics(
      header: true,
      child: Text(text, style: RecallType.label(context.palette)),
    ),
  );
}

/// One line in a list of things to open, over a hairline.
class BookEntry extends StatelessWidget {
  const BookEntry({
    super.key,
    required this.title,
    required this.onTap,
    this.note,
    this.indent = 0,
    this.strong = false,
    this.quiet = false,
    this.selected,
    this.expanded,
    this.semanticsLabel,
    this.maxLines,
    this.line = true,
  });

  final String title;
  final VoidCallback? onTap;

  /// Whether the hairline that parts it from the next one shows.
  final bool line;

  /// A second, softer line.
  final String? note;
  final double indent;
  final bool strong;

  /// Still there to tap, but nothing in it calls for attention.
  final bool quiet;
  final bool? selected;
  final bool? expanded;
  final String? semanticsLabel;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final style = RecallType.entry(quiet ? palette.soft : palette.ink);
    return Semantics(
      button: true,
      selected: selected,
      expanded: expanded,
      label: semanticsLabel ?? [title, ?note].join('. '),
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: line
                ? Border(bottom: BorderSide(color: palette.rule))
                : null,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: 52,
              minWidth: double.infinity,
            ),
            child: Padding(
              padding: EdgeInsets.fromLTRB(indent, 12, 0, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: maxLines,
                          overflow: maxLines == null
                              ? null
                              : TextOverflow.ellipsis,
                          style: strong
                              ? style.copyWith(fontWeight: FontWeight.w600)
                              : style,
                        ),
                        if (note case final note?)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              note,
                              maxLines: maxLines,
                              overflow: maxLines == null
                                  ? null
                                  : TextOverflow.ellipsis,
                              style: RecallType.label(palette),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (selected == true)
                    Padding(
                      padding: const EdgeInsets.only(left: 12),
                      child: Icon(Icons.check, size: 20, color: palette.accent),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Something to type on.
class BookField extends StatelessWidget {
  const BookField({
    super.key,
    this.fieldKey,
    required this.controller,
    required this.hint,
    this.focusNode,
    this.onChanged,
    this.onSubmitted,
    this.semanticsLabel,
    this.obscure = false,
    this.clearable = false,
    this.keyboardType,
    this.action,
    this.autofillHints,
  });

  final Key? fieldKey;
  final TextEditingController controller;
  final String hint;
  final FocusNode? focusNode;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final String? semanticsLabel;
  final bool obscure;
  final bool clearable;
  final TextInputType? keyboardType;
  final TextInputAction? action;
  final Iterable<String>? autofillHints;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    OutlineInputBorder edge(Color color) => OutlineInputBorder(
      borderRadius: const BorderRadius.all(Radius.circular(16)),
      borderSide: BorderSide(color: color, width: 1.5),
    );
    return Material(
      color: Colors.transparent,
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) => TextField(
          key: fieldKey,
          controller: controller,
          focusNode: focusNode,
          onChanged: onChanged,
          onSubmitted: onSubmitted,
          obscureText: obscure,
          autocorrect: false,
          enableSuggestions: !obscure,
          keyboardType: keyboardType,
          textInputAction: action,
          autofillHints: autofillHints,
          cursorColor: palette.accent,
          style: RecallType.entry(palette.ink),
          decoration: InputDecoration(
            filled: true,
            fillColor: palette.lift,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 14,
            ),
            constraints: const BoxConstraints(minHeight: 52),
            hint: Text(
              hint,
              semanticsLabel: semanticsLabel ?? hint,
              style: RecallType.entry(palette.quiet),
            ),
            border: edge(Colors.transparent),
            enabledBorder: edge(Colors.transparent),
            focusedBorder: edge(palette.washLine),
            suffixIcon: clearable && controller.text.isNotEmpty
                ? IconButton(
                    tooltip: 'Clear',
                    color: palette.soft,
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () {
                      controller.clear();
                      onChanged?.call('');
                      focusNode?.requestFocus();
                    },
                  )
                : null,
          ),
        ),
      ),
    );
  }
}

/// A word to choose. Chosen, it stands on a sand wash.
class BookWord extends StatelessWidget {
  const BookWord({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.exclusive = false,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  /// Whether choosing it lets go of the others beside it.
  final bool exclusive;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    const round = BorderRadius.all(Radius.circular(14));
    return Semantics(
      inMutuallyExclusiveGroup: exclusive,
      checked: exclusive ? selected : null,
      selected: exclusive ? null : selected,
      button: true,
      enabled: onTap != null,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: round,
        // The whole 48 is the target; the word's ground is a little smaller.
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: AnimatedContainer(
            duration: HouseMotion.duration(context, RecallMotion.touch),
            constraints: const BoxConstraints(minHeight: 42, minWidth: 48),
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 6),
            foregroundDecoration: BoxDecoration(
              borderRadius: round,
              border: Border.all(
                width: 1.5,
                color: selected ? palette.washLine : Colors.transparent,
              ),
            ),
            decoration: BoxDecoration(
              borderRadius: round,
              color: selected ? palette.wash : palette.lift,
            ),
            child: Align(
              widthFactor: 1,
              heightFactor: 1,
              child: Text(
                label,
                style: RecallType.ui(
                  onTap == null
                      ? palette.quiet
                      : selected
                      ? palette.ink
                      : palette.soft,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A few words to pick one from.
class BookChoice<T extends Object> extends StatelessWidget {
  const BookChoice({
    super.key,
    required this.options,
    required this.selected,
    required this.onChanged,
  });

  final Map<T, String> options;
  final T selected;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 2,
    children: [
      for (final option in options.entries)
        BookWord(
          label: option.value,
          selected: option.key == selected,
          exclusive: true,
          onTap: onChanged == null ? null : () => onChanged!(option.key),
        ),
    ],
  );
}

/// A line that opens to show more, in place.
class BookFold extends StatefulWidget {
  const BookFold({
    super.key,
    required this.title,
    required this.builder,
    this.initiallyOpen = false,
  });

  final String title;
  final WidgetBuilder builder;
  final bool initiallyOpen;

  @override
  State<BookFold> createState() => _BookFoldState();
}

class _BookFoldState extends State<BookFold> {
  late bool _open = widget.initiallyOpen;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      BookEntry(
        title: widget.title,
        expanded: _open,
        onTap: () => setState(() => _open = !_open),
      ),
      AnimatedSize(
        duration: HouseMotion.duration(context, RecallMotion.change),
        curve: RecallMotion.curve,
        alignment: Alignment.topCenter,
        child: _open
            ? widget.builder(context)
            : const SizedBox(width: double.infinity),
      ),
    ],
  );
}
