import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:house_style/house_style.dart';

import '../../../theme/recall_palette.dart';
import '../../../theme/recall_theme.dart';
import '../../../theme/recall_type.dart';
import 'book_layout.dart';
import 'foot_key.dart';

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
    this.foot = 0,
    this.fold = true,
  });

  final Widget left;
  final List<Widget> right;
  final RefreshCallback? onRefresh;
  final String? storageKey;

  /// Space above the first line. The study page's own drop when left out.
  final double? top;

  /// Height kept free at the end for a key that floats over the page.
  final double foot;

  /// Whether the line between two facing pages shows. The coloured pages have
  /// none.
  final bool fold;

  @override
  Widget build(BuildContext context) {
    final margin = BookLayout.margin(context);
    final sink = top ?? BookLayout.sink(context);
    final end = MediaQuery.viewPaddingOf(context).bottom + foot + 48;
    final physics = onRefresh == null
        ? null
        : const AlwaysScrollableScrollPhysics();
    Widget pull(Widget child) => onRefresh == null
        ? child
        : RefreshIndicator(
            onRefresh: onRefresh!,
            color: context.palette.ink,
            backgroundColor: context.palette.key,
            child: child,
          );

    if (!BookLayout.isSpread(context)) {
      return pull(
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
      );
    }
    final gutter = BookLayout.gutter(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(margin, sink, gutter, end),
            child: left,
          ),
        ),
        ColoredBox(
          color: fold ? context.palette.rule : Colors.transparent,
          child: const SizedBox(width: 1),
        ),
        Expanded(
          child: pull(
            CustomScrollView(
              key: storageKey == null ? null : PageStorageKey(storageKey!),
              physics: physics,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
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
      ],
    );
  }
}

/// A page opened over another one. The way back is one key at the foot, where
/// the thumb already is; the back gesture and Escape do the same.
class BookLeaf extends StatelessWidget {
  const BookLeaf({super.key, required this.child, this.back = 'Back'});

  static const footHeight = 64.0;

  final Widget child;
  final String back;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: recallSystemBars(palette.page),
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.maybePop(context),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            backgroundColor: palette.page,
            body: Column(
              children: [
                Expanded(
                  child: SafeArea(
                    left: false,
                    right: false,
                    bottom: false,
                    child: MediaQuery.removeViewPadding(
                      context: context,
                      removeBottom: true,
                      child: child,
                    ),
                  ),
                ),
                // Out of the way while the keyboard is up.
                if (MediaQuery.viewInsetsOf(context).bottom == 0)
                  FootKey(
                    key: const Key('recall_page_back'),
                    label: back,
                    height: footHeight,
                    onPressed: () => Navigator.maybePop(context),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The words a page opens with. They are large already, so large text only
/// grows them while the longest word still fits on a line.
class BookStatement extends StatelessWidget {
  const BookStatement(this.text, {super.key, this.color, this.cover = false});

  final String text;
  final Color? color;

  /// The name on the cover, larger still.
  final bool cover;

  @override
  Widget build(BuildContext context) {
    final ink = color ?? context.palette.ink;
    return Semantics(
      header: true,
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: MediaQuery.sizeOf(context).width < 370 ? 1 : 1.2,
        child: Text(
          text,
          style: cover ? RecallType.cover(ink) : RecallType.statement(ink),
        ),
      ),
    );
  }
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
      child: Text(text, style: RecallType.ui(context.palette.soft)),
    ),
  );
}

/// One line in a list of things to open, set in the book face.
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
  });

  final String title;
  final VoidCallback? onTap;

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
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: 52,
            minWidth: double.infinity,
          ),
          child: Padding(
            padding: EdgeInsets.fromLTRB(indent, 10, 0, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    border: selected == true
                        ? Border(
                            bottom: BorderSide(color: palette.accent, width: 2),
                          )
                        : null,
                  ),
                  child: Text(
                    title,
                    maxLines: maxLines,
                    overflow: maxLines == null ? null : TextOverflow.ellipsis,
                    style: strong
                        ? style.copyWith(fontWeight: FontWeight.w600)
                        : style,
                  ),
                ),
                if (note case final note?)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      note,
                      maxLines: maxLines,
                      overflow: maxLines == null ? null : TextOverflow.ellipsis,
                      style: RecallType.ui(palette.soft),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Something to type on: the book face over a single line.
class BookField extends StatelessWidget {
  const BookField({
    super.key,
    this.fieldKey,
    required this.controller,
    required this.hint,
    this.focusNode,
    this.onChanged,
    this.onSubmitted,
    this.ink,
    this.soft,
    this.line,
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
  final Color? ink;
  final Color? soft;
  final Color? line;
  final String? semanticsLabel;
  final bool obscure;
  final bool clearable;
  final TextInputType? keyboardType;
  final TextInputAction? action;
  final Iterable<String>? autofillHints;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final ink = this.ink ?? palette.ink;
    final soft = this.soft ?? palette.soft;
    UnderlineInputBorder edge(Color color, double width) =>
        UnderlineInputBorder(
          borderRadius: BorderRadius.zero,
          borderSide: BorderSide(color: color, width: width),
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
          cursorColor: ink,
          style: RecallType.entry(ink),
          decoration: InputDecoration(
            filled: false,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(vertical: 12),
            constraints: const BoxConstraints(minHeight: 54),
            hint: Text(
              hint,
              semanticsLabel: semanticsLabel ?? hint,
              style: RecallType.entry(soft),
            ),
            border: edge(line ?? soft, 1),
            enabledBorder: edge(line ?? soft, 1),
            focusedBorder: edge(ink, 2),
            suffixIcon: clearable && controller.text.isNotEmpty
                ? IconButton(
                    tooltip: 'Clear',
                    color: soft,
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

/// A few words to pick one from. The picked one stands on the yellow line.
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
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Transform.translate(
      offset: const Offset(-10, 0),
      child: Wrap(
        children: [
          for (final option in options.entries)
            Semantics(
              inMutuallyExclusiveGroup: true,
              checked: option.key == selected,
              button: true,
              label: option.value,
              onTap: onChanged == null ? null : () => onChanged!(option.key),
              excludeSemantics: true,
              child: InkWell(
                onTap: onChanged == null ? null : () => onChanged!(option.key),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: 48,
                    minWidth: 48,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Align(
                      widthFactor: 1,
                      heightFactor: 1,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                              width: 2,
                              color: option.key == selected
                                  ? palette.accent
                                  : Colors.transparent,
                            ),
                          ),
                        ),
                        child: Text(
                          option.value,
                          style: RecallType.ui(
                            option.key == selected ? palette.ink : palette.soft,
                            size: 17,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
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
        duration: HouseMotion.duration(
          context,
          const Duration(milliseconds: 180),
        ),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: _open
            ? widget.builder(context)
            : const SizedBox(width: double.infinity),
      ),
    ],
  );
}
