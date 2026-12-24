import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:house_style/house_style.dart';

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
    final edge = BookLayout.edge(context);
    double side(Widget part) => part is BookWide ? edge : margin;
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
                padding: EdgeInsets.fromLTRB(side(left), sink, side(left), 0),
                sliver: SliverToBoxAdapter(child: left),
              ),
              for (final sliver in right)
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: side(sliver)),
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
      child: Text(
        text,
        style: BookLayout.reading(context, RecallType.statement),
      ),
    ),
  );
}

/// The heading over a group of entries.
class BookLabel extends StatelessWidget {
  const BookLabel(this.text, {super.key, this.top = 0});

  final String text;
  final double top;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: top, bottom: HsSpace.grid),
    child: HouseSectionLabel(text),
  );
}

/// One line in a list of things to open, over a hairline.
class BookEntry extends StatelessWidget {
  const BookEntry({
    super.key,
    required this.title,
    required this.onTap,
    this.note,
    this.above,
    this.indent = 0,
    this.strong = false,
    this.quiet = false,
    this.selected,
    this.expanded,
    this.semanticsLabel,
    this.maxLines,
    this.line = true,
    this.book = false,
  });

  final String title;
  final VoidCallback? onTap;

  /// The title of something to read, set in the book's own face.
  final bool book;

  /// Whether the hairline that parts it from the next one shows.
  final bool line;

  /// A second, softer line.
  final String? note;

  /// A quiet word over the title that says what it is.
  final String? above;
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
    final color = quiet ? palette.soft : palette.ink;
    final style = book
        ? BookLayout.reading(context, RecallType.entry(color))
        : RecallType.say(color);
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
              minHeight: HsLayout.rowMinHeight,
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
                        if (above case final above?)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Text(
                              above,
                              style: RecallType.second(palette.quiet),
                            ),
                          ),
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
                              style: RecallType.second(palette.quiet),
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
          style: RecallType.lead(palette.ink),
          // The rest of the field is the family's.
          decoration: InputDecoration(
            hint: Text(
              hint,
              semanticsLabel: semanticsLabel ?? hint,
              style: RecallType.lead(palette.quiet),
            ),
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
