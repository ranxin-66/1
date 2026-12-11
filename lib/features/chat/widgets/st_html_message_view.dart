/// SillyTavern message HTML rendering.
///
/// SillyTavern draws a message with `innerHTML`, so a character card can wrap
/// its greeting in `<div>` panels, `<style>` rules, `<details>` spoilers or its
/// own custom tags (`<start>…</start>`), and the browser silently drops every
/// tag it does not know. Kelivo renders Markdown instead, which is why an
/// imported card shows `<start>` and `<div class="panel">` as literal text.
///
/// This view parses the message as an HTML fragment and lays it out natively:
///
/// * every known block tag becomes a `Column`/`Container`, honouring the subset
///   of CSS that cards actually use (colour, background, border, radius,
///   padding, margin, font size/weight/style, alignment, line height),
/// * `<style>` blocks are parsed into a tiny cascade (type, `.class`, `#id`,
///   `tag.class`, comma lists; inline `style=""` always wins),
/// * unknown tags render their children and nothing else — the browser
///   behaviour that makes `<start>` invisible,
/// * `<script>` and `<style>` never show up as text.
///
/// Text nodes keep Markdown off on purpose: SillyTavern does not run Markdown
/// over a message it renders as HTML, and half-rendering both produces mangled
/// output. Cards that are plain text never reach this view — the caller checks
/// [looksLikeStHtml] first and falls back to the Markdown pipeline.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:url_launcher/url_launcher.dart' as launcher;

/// Tags that start a new block. Everything else is inline.
const Set<String> _kBlockTags = <String>{
  'address',
  'article',
  'aside',
  'blockquote',
  'body',
  'center',
  'dd',
  'details',
  'dialog',
  'dir',
  'div',
  'dl',
  'dt',
  'fieldset',
  'figcaption',
  'figure',
  'footer',
  'form',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'header',
  'hgroup',
  'hr',
  'html',
  'li',
  'main',
  'menu',
  'nav',
  'ol',
  'p',
  'pre',
  'section',
  'summary',
  'table',
  'tbody',
  'td',
  'tfoot',
  'th',
  'thead',
  'tr',
  'ul',
};

/// Tags whose content must never be rendered.
const Set<String> _kSkipTags = <String>{'script', 'style', 'head', 'title', 'meta', 'link'};

final RegExp _kTagPattern = RegExp(
  r'<\/?([a-zA-Z][a-zA-Z0-9:-]*)(\s[^<>]*)?\/?>',
);

/// True when [text] carries HTML markup that SillyTavern would render.
///
/// Deliberately conservative: a `<` followed by a letter and a closing `>` is
/// enough, but fenced code is ignored so a message that only *documents* HTML
/// keeps going through the Markdown pipeline (where it becomes a code block).
bool looksLikeStHtml(String text) {
  if (text.isEmpty) return false;
  if (!text.contains('<') || !text.contains('>')) return false;
  if (!_kTagPattern.hasMatch(text)) return false;
  // Only-markdown bold like `<b>` inside a fenced block must not switch views.
  final stripped = _stripFencedBlocks(text);
  return _kTagPattern.hasMatch(stripped);
}

String _stripFencedBlocks(String text) {
  if (!text.contains('```')) return text;
  final buffer = StringBuffer();
  var inFence = false;
  for (final line in text.split('\n')) {
    if (line.trimLeft().startsWith('```')) {
      inFence = !inFence;
      continue;
    }
    if (!inFence) buffer.writeln(line);
  }
  return buffer.toString();
}

// ---------------------------------------------------------------------------
// CSS
// ---------------------------------------------------------------------------

class _CssRule {
  _CssRule(this.selector, this.specificity, this.declarations);

  final _Selector selector;
  final int specificity;
  final Map<String, String> declarations;
}

class _Selector {
  _Selector({this.tag, this.clazz, this.id});

  final String? tag;
  final String? clazz;
  final String? id;

  bool matches(dom.Element element) {
    final name = (element.localName ?? '').toLowerCase();
    if (tag != null && tag != '*' && tag != name) return false;
    if (id != null) {
      final value = element.attributes['id'];
      if (value == null || value.trim() != id) return false;
    }
    if (clazz != null) {
      final value = element.attributes['class'];
      if (value == null) return false;
      final classes = value.split(RegExp(r'\s+'));
      if (!classes.contains(clazz)) return false;
    }
    return true;
  }
}

/// A parsed `<style>` block. Only the parts a character card uses are honoured;
/// anything unrecognised is ignored rather than guessed at.
class _StyleSheet {
  const _StyleSheet(this.rules);

  final List<_CssRule> rules;

  static const _StyleSheet empty = _StyleSheet(<_CssRule>[]);

  static _StyleSheet parse(String css, _StyleSheet previous) {
    if (css.isEmpty) return previous;
    final rules = <_CssRule>[...previous.rules];
    var source = css;
    // Comments can nest quotes; strip them first.
    source = source.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');
    final blocks = RegExp(r'([^{}]+)\{([^{}]*)\}').allMatches(source);
    for (final block in blocks) {
      final selectorText = block.group(1) ?? '';
      final body = block.group(2) ?? '';
      final declarations = _parseDeclarations(body);
      if (declarations.isEmpty) continue;
      for (final raw in selectorText.split(',')) {
        final selector = _parseSelector(raw.trim());
        if (selector == null) continue;
        var specificity = 0;
        if (selector.id != null) specificity += 100;
        if (selector.clazz != null) specificity += 10;
        if (selector.tag != null && selector.tag != '*') specificity += 1;
        rules.add(_CssRule(selector, specificity, declarations));
      }
    }
    return _StyleSheet(rules);
  }

  /// Declarations that apply to [element], weakest first.
  Map<String, String> declarationsFor(dom.Element element) {
    final matched = <_CssRule>[];
    for (final rule in rules) {
      if (rule.selector.matches(element)) matched.add(rule);
    }
    if (matched.isEmpty) return const <String, String>{};
    matched.sort((a, b) => a.specificity.compareTo(b.specificity));
    final result = <String, String>{};
    for (final rule in matched) {
      result.addAll(rule.declarations);
    }
    return result;
  }

  static _Selector? _parseSelector(String raw) {
    if (raw.isEmpty) return null;
    // Descendant / child combinators: the right-most compound carries the match.
    var compound = raw;
    final parts = raw.split(RegExp(r'\s+|>|\+|~'));
    for (final part in parts.reversed) {
      if (part.trim().isNotEmpty) {
        compound = part.trim();
        break;
      }
    }
    if (compound.startsWith('@')) return null;
    // Drop pseudo classes / elements: `:hover`, `::before`, `[data-x]`.
    compound = compound.replaceAll(RegExp(r'::?[a-zA-Z-]+(\([^)]*\))?'), '');
    compound = compound.replaceAll(RegExp(r'\[[^\]]*\]'), '');
    compound = compound.trim();
    if (compound.isEmpty) return null;
    String? tag;
    String? clazz;
    String? id;
    final token = RegExp(r'([#.]?)([A-Za-z0-9_\-*]+)');
    var index = 0;
    for (final match in token.allMatches(compound)) {
      if (match.start != index) break;
      index = match.end;
      final kind = match.group(1) ?? '';
      final name = match.group(2) ?? '';
      if (name.isEmpty) continue;
      switch (kind) {
        case '#':
          id = name;
          break;
        case '.':
          clazz ??= name;
          break;
        default:
          tag = name.toLowerCase();
      }
    }
    if (tag == null && clazz == null && id == null) return null;
    return _Selector(tag: tag, clazz: clazz, id: id);
  }

  static Map<String, String> _parseDeclarations(String body) {
    final result = <String, String>{};
    for (final piece in body.split(';')) {
      final colon = piece.indexOf(':');
      if (colon <= 0) continue;
      final key = piece.substring(0, colon).trim().toLowerCase();
      final value = piece.substring(colon + 1).trim();
      if (key.isEmpty || value.isEmpty) continue;
      if (value.contains('!important')) {
        result[key] = value.replaceAll('!important', '').trim();
      } else {
        result.putIfAbsent(key, () => value);
      }
    }
    return result;
  }
}

Map<String, String> _parseInlineStyle(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const <String, String>{};
  return _StyleSheet._parseDeclarations(raw);
}

// ---------------------------------------------------------------------------
// Value helpers
// ---------------------------------------------------------------------------

const Map<String, Color> _kNamedColors = <String, Color>{
  'black': Color(0xFF000000),
  'white': Color(0xFFFFFFFF),
  'red': Color(0xFFF44336),
  'green': Color(0xFF4CAF50),
  'blue': Color(0xFF2196F3),
  'yellow': Color(0xFFFFEB3B),
  'orange': Color(0xFFFF9800),
  'purple': Color(0xFF9C27B0),
  'pink': Color(0xFFE91E63),
  'grey': Color(0xFF9E9E9E),
  'gray': Color(0xFF9E9E9E),
  'brown': Color(0xFF795548),
  'cyan': Color(0xFF00BCD4),
  'teal': Color(0xFF009688),
  'gold': Color(0xFFFFD700),
  'silver': Color(0xFFC0C0C0),
  'maroon': Color(0xFF800000),
  'navy': Color(0xFF000080),
  'olive': Color(0xFF808000),
  'lime': Color(0xFF00FF00),
  'aqua': Color(0xFF00FFFF),
  'fuchsia': Color(0xFFFF00FF),
  'magenta': Color(0xFFFF00FF),
  'transparent': Color(0x00000000),
};

Color? _colorOrNull(String? raw, [Color? fallback]) {
  if (raw == null) return null;
  var value = raw.trim().toLowerCase();
  if (value.isEmpty) return null;
  if (value == 'inherit') return fallback;
  if (value == 'currentcolor') return fallback;
  if (value.startsWith('#')) {
    var hex = value.substring(1);
    if (hex.length == 3) {
      hex = hex.split('').map((c) => '$c$c').join();
    }
    if (hex.length == 6) hex = 'ff$hex';
    if (hex.length != 8) return null;
    final parsed = int.tryParse(hex, radix: 16);
    if (parsed == null) return null;
    return Color(parsed);
  }
  final rgb = RegExp(r'rgba?\(([^)]*)\)').firstMatch(value);
  if (rgb != null) {
    final parts = rgb
        .group(1)!
        .split(',')
        .map((p) => p.trim())
        .toList();
    if (parts.length >= 3) {
      int channel(String raw, {int fallbackValue = 0}) {
        if (raw.endsWith('%')) {
          final pct = double.tryParse(raw.replaceAll('%', '')) ?? 0;
          return (pct * 255 / 100).round().clamp(0, 255);
        }
        final number = double.tryParse(raw);
        if (number == null) return fallbackValue;
        return number.round().clamp(0, 255);
      }

      final r = channel(parts[0]);
      final g = channel(parts[1]);
      final b = channel(parts[2]);
      var a = 255;
      if (parts.length >= 4) {
        final rawAlpha = double.tryParse(parts[3]) ?? 1;
        a = (rawAlpha * 255).round().clamp(0, 255);
      }
      return Color.fromARGB(a, r, g, b);
    }
  }
  return _kNamedColors[value];
}

double? _sizeOrNull(String? raw, {double? relativeTo}) {
  if (raw == null) return null;
  final value = raw.trim().toLowerCase();
  if (value.isEmpty) return null;
  if (value == 'inherit' || value == 'auto' || value == 'initial') return null;
  final match = RegExp(r'^(-?[0-9.]+)\s*([a-z%]*)$').firstMatch(value);
  if (match == null) return null;
  final number = double.tryParse(match.group(1) ?? '');
  if (number == null) return null;
  final unit = match.group(2) ?? '';
  switch (unit) {
    case 'px':
    case '':
      return number;
    case 'em':
      return number * (relativeTo ?? 16);
    case 'rem':
      return number * 16;
    case 'pt':
      return number * 4 / 3;
    case 'vw':
      return number * 3.6;
    case 'vh':
      return number * 6.4;
    case '%':
      return relativeTo == null ? null : number * relativeTo / 100;
    default:
      return null;
  }
}

/// Like [_sizeOrNull] but ignores percentage values.
double? _absoluteSize(String? raw) {
  if (raw == null || raw.contains('%') || raw.toLowerCase().contains('auto')) {
    return null;
  }
  return _sizeOrNull(raw);
}

EdgeInsets? _edgeInsets(String? raw, {double? base}) {
  if (raw == null) return null;
  final parts = raw
      .trim()
      .split(RegExp(r'\s+'))
      .where((p) => p.isNotEmpty)
      .toList();
  if (parts.isEmpty) return null;
  final values = <double>[];
  for (final part in parts) {
    final size = _sizeOrNull(part, relativeTo: base);
    if (size == null) {
      if (part.toLowerCase() == 'auto') {
        values.add(0);
        continue;
      }
      return null;
    }
    values.add(size);
  }
  switch (values.length) {
    case 1:
      return EdgeInsets.all(values[0]);
    case 2:
      return EdgeInsets.symmetric(vertical: values[0], horizontal: values[1]);
    case 3:
      return EdgeInsets.only(
        top: values[0],
        right: values[1],
        bottom: values[2],
        left: values[1],
      );
    default:
      return EdgeInsets.fromLTRB(values[0], values[1], values[2], values[3]);
  }
}

FontWeight? _fontWeightOrNull(String? raw) {
  if (raw == null) return null;
  final value = raw.trim().toLowerCase();
  switch (value) {
    case 'normal':
      return FontWeight.normal;
    case 'bold':
    case 'bolder':
      return FontWeight.bold;
    case 'lighter':
      return FontWeight.w300;
    case '100':
      return FontWeight.w100;
    case '200':
      return FontWeight.w200;
    case '300':
      return FontWeight.w300;
    case '400':
      return FontWeight.w400;
    case '500':
      return FontWeight.w500;
    case '600':
      return FontWeight.w600;
    case '700':
      return FontWeight.w700;
    case '800':
      return FontWeight.w800;
    case '900':
      return FontWeight.w900;
    default:
      return null;
  }
}

TextAlign? _textAlignOrNull(String? raw) {
  if (raw == null) return null;
  switch (raw.trim().toLowerCase()) {
    case 'left':
    case 'start':
      return TextAlign.left;
    case 'right':
    case 'end':
      return TextAlign.right;
    case 'center':
      return TextAlign.center;
    case 'justify':
      return TextAlign.justify;
    default:
      return null;
  }
}

/// Keeps a card's authored text colour readable on the background it lands on.
///
/// Tavern cards are written for a white page: `color:#1a1a1a` is normal there and
/// invisible on a dark chat. When the contrast is hopeless the colour is pulled
/// towards the theme's ink instead of being dropped, so the panel still looks
/// like the author meant while the text can be read.
Color _readableOn(Color text, Color background) {
  double channel(double value) =>
      value <= 0.03928 ? value / 12.92 : math.pow((value + 0.055) / 1.055, 2.4).toDouble();
  double luminance(Color color) =>
      0.2126 * channel(color.r) + 0.7152 * channel(color.g) + 0.0722 * channel(color.b);
  final textLum = luminance(text);
  final backgroundLum = luminance(background);
  final contrast = (math.max(textLum, backgroundLum) + 0.05) /
      (math.min(textLum, backgroundLum) + 0.05);
  if (contrast >= 2.2) return text;
  final target = backgroundLum < 0.4 ? const Color(0xFFF2F4F8) : const Color(0xFF1A1C22);
  return Color.lerp(text, target, 0.72) ?? target;
}

// ---------------------------------------------------------------------------
// Resolved style for one element
// ---------------------------------------------------------------------------

class _BoxStyle {
  const _BoxStyle({
    this.padding,
    this.margin,
    this.background,
    this.border,
    this.radius,
    this.align,
    this.width,
    this.minHeight,
  });

  final EdgeInsets? padding;
  final EdgeInsets? margin;
  final Color? background;
  final Border? border;
  final BorderRadius? radius;
  final TextAlign? align;
  final double? width;
  final double? minHeight;

  bool get isPlain =>
      padding == null &&
      margin == null &&
      background == null &&
      border == null &&
      radius == null &&
      width == null &&
      minHeight == null;

  static _BoxStyle resolve(
    Map<String, String> declarations, {
    required double baseFontSize,
    required Color? fallbackBackground,
  }) {
    if (declarations.isEmpty) return const _BoxStyle();
    final padding = _edgeInsets(
      declarations['padding'] ??
          _sides(declarations, 'padding', baseFontSize),
      base: baseFontSize,
    );
    final margin = _edgeInsets(
      declarations['margin'] ?? _sides(declarations, 'margin', baseFontSize),
      base: baseFontSize,
    );
    final background = _colorOrNull(
      declarations['background-color'] ??
          declarations['background'] ??
          declarations['background-image'],
      fallbackBackground,
    );
    final radiusValue = _sizeOrNull(
      declarations['border-radius'] ?? declarations['border-bottom-left-radius'],
      relativeTo: baseFontSize,
    );
    Border? border;
    final borderRaw =
        declarations['border'] ?? declarations['border-top'] ?? '';
    if (borderRaw.isNotEmpty && borderRaw.toLowerCase() != 'none') {
      final width =
          _sizeOrNull(RegExp(r'([0-9.]+px)').firstMatch(borderRaw)?.group(1)) ??
              1;
      final color = _colorOrNull(_lastColorToken(borderRaw));
      final style = borderRaw.toLowerCase().contains('dashed')
          ? BorderStyle.none
          : BorderStyle.solid;
      if (style == BorderStyle.solid) {
        border = Border.all(color: color ?? const Color(0x33000000), width: width);
      }
    }
    final borderLeftRaw = declarations['border-left'] ?? '';
    if (border == null && borderLeftRaw.isNotEmpty) {
      final width =
          _sizeOrNull(RegExp(r'([0-9.]+px)').firstMatch(borderLeftRaw)?.group(1)) ??
              3;
      final color = _colorOrNull(_lastColorToken(borderLeftRaw));
      border = Border(
        left: BorderSide(
          color: color ?? const Color(0x33000000),
          width: width,
        ),
      );
    }
    final insetSides = declarations.keys.any(
      (key) =>
          key.startsWith('border-top-') ||
          key.startsWith('border-bottom-') ||
          key.startsWith('border-left-') ||
          key.startsWith('border-right-'),
    );
    // A card that styles only border-left keeps the default look elsewhere.
    if (border == null && declarations['border-width'] != null && !insetSides) {
      final width = _sizeOrNull(declarations['border-width']) ?? 1;
      border = Border.all(
        color: _colorOrNull(declarations['border-color']) ??
            const Color(0x33000000),
        width: width,
      );
    }
    return _BoxStyle(
      padding: padding,
      margin: margin,
      background: background,
      border: border,
      radius: radiusValue == null
          ? null
          : BorderRadius.circular(radiusValue.clamp(0, 64)),
      align: _textAlignOrNull(declarations['text-align']),
      // A percentage width/height refers to the bubble we do not measure here;
      // honouring it against the font size would shrink the panel to a few
      // pixels, so only absolute units are applied.
      width: _absoluteSize(declarations['width']),
      minHeight: _absoluteSize(
        declarations['min-height'] ?? declarations['height'],
      ),
    );
  }

  /// `padding-top: …; padding-left: …` collects into a shorthand.
  static String? _sides(
    Map<String, String> declarations,
    String prefix,
    double base,
  ) {
    final top = declarations['$prefix-top'];
    final right = declarations['$prefix-right'];
    final bottom = declarations['$prefix-bottom'];
    final left = declarations['$prefix-left'];
    if (top == null && right == null && bottom == null && left == null) {
      return null;
    }
    return '${top ?? 0} ${right ?? top ?? 0} ${bottom ?? top ?? 0} '
        '${left ?? right ?? top ?? 0}';
  }

  static String? _lastColorToken(String raw) {
    final tokens = raw
        .split(RegExp(r'\s+'))
        .where((t) => t.trim().isNotEmpty)
        .toList();
    for (final token in tokens.reversed) {
      if (token.toLowerCase().contains('px') ||
          token.toLowerCase() == 'solid' ||
          token.toLowerCase() == 'dashed' ||
          token.toLowerCase() == 'dotted' ||
          token.toLowerCase() == 'none') {
        continue;
      }
      return token;
    }
    return null;
  }
}

class _Ctx {
  const _Ctx({
    required this.style,
    this.align,
    this.baseFontSize = 15.7,
    this.background,
  });

  final TextStyle style;
  final TextAlign? align;
  final double baseFontSize;

  /// Effective paint behind the text: the nearest ancestor panel colour, or the
  /// chat surface. Used to keep authored colours readable.
  final Color? background;

  _Ctx copyWith({TextStyle? style, TextAlign? align, Color? background}) =>
      _Ctx(
        style: style ?? this.style,
        align: align ?? this.align,
        baseFontSize: baseFontSize,
        background: background ?? this.background,
      );
}

// ---------------------------------------------------------------------------
// View
// ---------------------------------------------------------------------------

/// Renders a SillyTavern message body as it looks inside the Tavern.
class StHtmlMessageView extends StatefulWidget {
  const StHtmlMessageView({
    super.key,
    required this.source,
    required this.baseStyle,
    this.selectable = true,
  });

  final String source;
  final TextStyle baseStyle;
  final bool selectable;

  @override
  State<StHtmlMessageView> createState() => _StHtmlMessageViewState();
}

class _StHtmlMessageViewState extends State<StHtmlMessageView> {
  static final Map<String, _ParsedMessage> _cache = <String, _ParsedMessage>{};

  _ParsedMessage _parse() {
    final key = '${widget.source.length}:${widget.source.hashCode}';
    final cached = _cache[key];
    if (cached != null) return cached;
    final parsed = _ParsedMessage.parse(widget.source);
    if (_cache.length > 32) _cache.clear();
    _cache[key] = parsed;
    return parsed;
  }

  @override
  Widget build(BuildContext context) {
    final parsed = _parse();
    final builder = _Builder(
      sheet: parsed.sheet,
      baseStyle: widget.baseStyle,
      baseFontSize: widget.baseStyle.fontSize ?? 15.7,
      context: context,
    );
    final children = builder.build(parsed.fragment.nodes, _Ctx(style: widget.baseStyle));
    if (children.isEmpty) {
      // A body made only of `<script>`/`<style>` (or one this view could not lay
      // out) must not become an empty bubble: show the text the parser can see,
      // and the raw source when even that is empty. Silently rendering nothing
      // is indistinguishable from a broken reply.
      final visible = (parsed.fragment.text ?? '').trim();
      return Text(
        visible.isEmpty ? widget.source.trim() : visible,
        style: widget.baseStyle,
      );
    }
    Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
    if (widget.selectable) {
      content = SelectionArea(child: content);
    }
    return content;
  }
}

class _ParsedMessage {
  _ParsedMessage(this.fragment, this.sheet);

  final dom.DocumentFragment fragment;
  final _StyleSheet sheet;

  static _ParsedMessage parse(String source) {
    var sheet = _StyleSheet.empty;
    dom.DocumentFragment fragment;
    try {
      fragment = html_parser.parseFragment(source);
    } catch (_) {
      return _ParsedMessage(html_parser.parseFragment(''), _StyleSheet.empty);
    }
    for (final element in fragment.querySelectorAll('style')) {
      sheet = _StyleSheet.parse(element.text, sheet);
    }
    return _ParsedMessage(fragment, sheet);
  }
}

// ---------------------------------------------------------------------------
// Builder
// ---------------------------------------------------------------------------

class _Builder {
  _Builder({
    required this.sheet,
    required this.baseStyle,
    required this.baseFontSize,
    required this.context,
  });

  final _StyleSheet sheet;
  final TextStyle baseStyle;
  final double baseFontSize;
  final BuildContext context;

  /// Builds the nodes, ranging consecutive inline nodes into one paragraph.
  List<Widget> build(List<dom.Node> nodes, _Ctx ctx) {
    final widgets = <Widget>[];
    final run = <InlineSpan>[];

    void flush() {
      if (run.isEmpty) return;
      final spans = List<InlineSpan>.from(run);
      run.clear();
      final hasContent = spans.any((span) {
        if (span is WidgetSpan) return true;
        if (span is TextSpan) {
          final text = span.text;
          if (text != null && text.trim().isNotEmpty) return true;
          final children = span.children;
          if (children != null && children.isNotEmpty) {
            return spanText(children).trim().isNotEmpty ||
                children.any((child) => child is WidgetSpan);
          }
        }
        return false;
      });
      if (!hasContent) {
        // Keep whitespace-only runs only when they separate two blocks.
        return;
      }
      widgets.add(
        Text.rich(
          TextSpan(style: ctx.style, children: spans),
          textAlign: ctx.align,
        ),
      );
    }

    for (final node in nodes) {
      if (node is dom.Text) {
        final data = node.data;
        if (data.trim().isEmpty && !data.contains('\n')) {
          if (run.isNotEmpty) run.add(TextSpan(text: ' '));
          continue;
        }
        run.addAll(_inlineMarkdownSpans(_collapseWhitespace(data), null));
        continue;
      }
      if (node is! dom.Element) continue;
      final tag = (node.localName ?? '').toLowerCase();
      if (_kSkipTags.contains(tag)) continue;
      if (tag == 'br') {
        run.add(const TextSpan(text: '\n'));
        continue;
      }
      if (_kBlockTags.contains(tag)) {
        flush();
        final widget = _buildBlock(node, ctx);
        if (widget != null) widgets.add(widget);
        continue;
      }
      run.addAll(_inlineSpans(node, ctx));
    }
    flush();
    return widgets;
  }

  static String _collapseWhitespace(String raw) {
    return raw.replaceAll(RegExp(r'[ \t]+'), ' ').replaceAll('\r\n', '\n');
  }

  // -- inline ---------------------------------------------------------------

  List<InlineSpan> _inlineSpans(dom.Element element, _Ctx ctx) {
    final tag = (element.localName ?? '').toLowerCase();
    if (_kSkipTags.contains(tag)) return const <InlineSpan>[];

    final style = _textStyleFor(element, ctx.style, tag, background: ctx.background);
    if (tag == 'br') return const <InlineSpan>[TextSpan(text: '\n')];
    if (tag == 'img') {
      final image = _imageWidget(element, style);
      if (image == null) return const <InlineSpan>[];
      return <InlineSpan>[WidgetSpan(child: image, alignment: PlaceholderAlignment.middle)];
    }
    if (tag == 'a') {
      final href = element.attributes['href'];
      final linkStyle = style.copyWith(
        decoration: TextDecoration.underline,
        color: style.color,
      );
      final spans = <InlineSpan>[];
      for (final child in element.nodes) {
        spans.addAll(_inlineNode(child, _Ctx(style: linkStyle, align: ctx.align, baseFontSize: ctx.baseFontSize)));
      }
      if (spanText(spans).trim().isEmpty) {
        return <InlineSpan>[TextSpan(text: href ?? '', style: linkStyle)];
      }
      if (href == null || href.trim().isEmpty) return spans;
      return <InlineSpan>[
        TextSpan(
          children: spans,
          recognizer: _linkRecognizer(href.trim()),
          style: linkStyle,
        ),
      ];
    }
    final spans = <InlineSpan>[];
    for (final child in element.nodes) {
      spans.addAll(_inlineNode(child, _Ctx(style: style, align: ctx.align, baseFontSize: ctx.baseFontSize)));
    }
    if (spans.isEmpty) return spans;
    return spans;
  }

  /// Inline Markdown inside an HTML block.
  ///
  /// SillyTavern runs Markdown over the whole message and then lets the browser
  /// resolve the HTML, so a card may happily write `**粗体**` inside a `<div>`.
  /// Only the constructs that survive a single line are handled here; everything
  /// else stays literal, which is what a browser would show.
  static List<InlineSpan> _inlineMarkdownSpans(String text, TextStyle? style) {
    final spans = <InlineSpan>[];
    final buffer = StringBuffer();
    TextStyle current = style ?? const TextStyle();
    final stack = <TextStyle>[current];

    void flush() {
      if (buffer.isEmpty) return;
      spans.add(TextSpan(text: buffer.toString(), style: current));
      buffer.clear();
    }

    var index = 0;
    while (index < text.length) {
      final rest = text.substring(index);
      if (rest.startsWith('\\')) {
        index += 1;
        if (index < text.length) buffer.write(text[index]);
        index += 1;
        continue;
      }
      if (rest.startsWith('**') || rest.startsWith('__')) {
        final marker = rest.substring(0, 2);
        final close = text.indexOf(marker, index + 2);
        if (close > index + 2) {
          flush();
          current = current.copyWith(fontWeight: FontWeight.bold);
          stack.add(current);
          buffer.write(text.substring(index + 2, close));
          flush();
          current = stack.removeLast();
          index = close + 2;
          continue;
        }
      }
      if (rest.startsWith('~~')) {
        final close = text.indexOf('~~', index + 2);
        if (close > index + 2) {
          flush();
          current = current.copyWith(decoration: TextDecoration.lineThrough);
          buffer.write(text.substring(index + 2, close));
          flush();
          current = stack.last;
          index = close + 2;
          continue;
        }
      }
      if (text[index] == '*' || text[index] == '_') {
        final marker = text[index];
        final close = text.indexOf(marker, index + 1);
        if (close > index + 1) {
          flush();
          current = current.copyWith(fontStyle: FontStyle.italic);
          buffer.write(text.substring(index + 1, close));
          flush();
          current = stack.last;
          index = close + 1;
          continue;
        }
      }
      if (text[index] == '`') {
        final close = text.indexOf('`', index + 1);
        if (close > index + 1) {
          flush();
          current = current.copyWith(fontFamily: 'monospace');
          buffer.write(text.substring(index + 1, close));
          flush();
          current = stack.last;
          index = close + 1;
          continue;
        }
      }
      buffer.write(text[index]);
      index += 1;
    }
    flush();
    if (spans.isEmpty) return const <InlineSpan>[];
    return spans;
  }

  List<InlineSpan> _inlineNode(dom.Node node, _Ctx ctx) {
    if (node is dom.Text) {
      final data = node.data;
      if (data.isEmpty) return const <InlineSpan>[];
      return _inlineMarkdownSpans(_collapseWhitespace(data), ctx.style);
    }
    if (node is dom.Element) return _inlineSpans(node, ctx);
    return const <InlineSpan>[];
  }

  TapGestureRecognizer _linkRecognizer(String href) {
    final recognizer = TapGestureRecognizer();
    recognizer.onTap = () => _openLink(href);
    return recognizer;
  }

  Future<void> _openLink(String href) async {
    final uri = Uri.tryParse(href);
    if (uri == null) return;
    try {
      await launcher.launchUrl(uri, mode: launcher.LaunchMode.externalApplication);
    } catch (_) {}
  }

  TextStyle _textStyleFor(
    dom.Element element,
    TextStyle inherited,
    String tag, {
    Color? background,
  }) {
    var style = inherited;
    switch (tag) {
      case 'b':
      case 'strong':
      case 'th':
        style = style.copyWith(fontWeight: FontWeight.bold);
        break;
      case 'i':
      case 'em':
      case 'cite':
      case 'var':
        style = style.copyWith(fontStyle: FontStyle.italic);
        break;
      case 'u':
      case 'ins':
        style = style.copyWith(decoration: TextDecoration.underline);
        break;
      case 's':
      case 'strike':
      case 'del':
        style = style.copyWith(decoration: TextDecoration.lineThrough);
        break;
      case 'mark':
        style = style.copyWith(backgroundColor: const Color(0xFFFFF59D), color: const Color(0xFF1E232E));
        break;
      case 'code':
      case 'tt':
      case 'kbd':
      case 'samp':
        style = style.copyWith(
          fontFamily: 'monospace',
          fontFamilyFallback: const <String>['Menlo', 'Courier New'],
          backgroundColor: const Color(0x14000000),
        );
        break;
      case 'small':
        style = style.copyWith(fontSize: (style.fontSize ?? baseFontSize) * 0.85);
        break;
      case 'big':
        style = style.copyWith(fontSize: (style.fontSize ?? baseFontSize) * 1.2);
        break;
      case 'sub':
      case 'sup':
        style = style.copyWith(fontSize: (style.fontSize ?? baseFontSize) * 0.75);
        break;
      case 'font':
        final legacyColor = _colorOrNull(element.attributes['color'], null);
        if (legacyColor != null) style = style.copyWith(color: legacyColor);
        final legacySize = _sizeOrNull(element.attributes['size']);
        if (legacySize != null) {
          // HTML4 font sizes run 1..7 around the base size.
          final scale = 0.6 + legacySize.clamp(1, 7) * 0.2;
          style = style.copyWith(
            fontSize: (style.fontSize ?? baseFontSize) * scale,
          );
        }
        break;
      default:
        break;
    }
    final declarations = <String, String>{
      ...sheet.declarationsFor(element),
      ..._parseInlineStyle(element.attributes['style']),
    };
    return _applyTextDeclarations(
      style,
      declarations,
      background: background,
    );
  }

  TextStyle _applyTextDeclarations(
    TextStyle style,
    Map<String, String> declarations, {
    String? tag,
    Color? background,
  }) {
    if (declarations.isEmpty) return style;
    var result = style;
    final base = result.fontSize ?? baseFontSize;
    final authored = _colorOrNull(
      declarations['color'] ?? declarations['-webkit-text-fill-color'],
      result.color,
    );
    if (authored != null) {
      // Only authored colours are corrected: the theme's own ink is already
      // right for the surface it was chosen for.
      final surface = background ??
          (Theme.of(context).brightness == Brightness.dark
              ? const Color(0xFF14161B)
              : const Color(0xFFF7F8FA));
      result = result.copyWith(color: _readableOn(authored, surface));
    }
    final size = _sizeOrNull(
      declarations['font-size'],
      relativeTo: base,
    );
    if (size != null && size > 0 && size < 200) {
      result = result.copyWith(fontSize: size);
    }
    final weight = _fontWeightOrNull(declarations['font-weight']);
    if (weight != null) result = result.copyWith(fontWeight: weight);
    final fontStyle = (declarations['font-style'] ?? '').toLowerCase();
    if (fontStyle == 'italic' || fontStyle == 'oblique') {
      result = result.copyWith(fontStyle: FontStyle.italic);
    } else if (fontStyle == 'normal') {
      result = result.copyWith(fontStyle: FontStyle.normal);
    }
    final lineHeight = _sizeOrNull(
      declarations['line-height'],
      relativeTo: base,
    );
    if (lineHeight != null && lineHeight > 0) {
      result = result.copyWith(
        height: lineHeight / base,
      );
    }
    final decoration = (declarations['text-decoration'] ?? '').toLowerCase();
    if (decoration.contains('underline')) {
      result = result.copyWith(decoration: TextDecoration.underline);
    } else if (decoration.contains('line-through')) {
      result = result.copyWith(decoration: TextDecoration.lineThrough);
    }
    final spacing = _sizeOrNull(
      declarations['letter-spacing'],
      relativeTo: base,
    );
    if (spacing != null && spacing.abs() < 20) {
      result = result.copyWith(letterSpacing: spacing);
    }
    final family = declarations['font-family'];
    if (family != null && family.trim().isNotEmpty) {
      final first = family
          .split(',')
          .first
          .trim()
          .replaceAll('"', '')
          .replaceAll("'", '');
      if (first.isNotEmpty) {
        result = result.copyWith(fontFamily: first);
      }
    }
    return result;
  }

  // -- block ----------------------------------------------------------------

  static String? _blockAlignAttribute(dom.Element element) {
    final value = element.attributes['align'];
    return value == null || value.trim().isEmpty ? null : value;
  }

  Widget? _buildBlock(dom.Element element, _Ctx ctx) {
    final tag = (element.localName ?? '').toLowerCase();
    final declarations = <String, String>{
      ...sheet.declarationsFor(element),
      ..._parseInlineStyle(element.attributes['style']),
    };
    if ((declarations['display'] ?? '').toLowerCase() == 'none') return null;

    if (tag == 'hr') {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Divider(height: 1),
      );
    }
    if (tag == 'img') {
      final image = _imageWidget(element, ctx.style);
      return image == null ? null : Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: image);
    }

    final style = _textStyleFor(
      element,
      ctx.style,
      tag,
      background: ctx.background,
    );
    final blockBox = _BoxStyle.resolve(
      declarations,
      baseFontSize: baseFontSize,
      fallbackBackground: null,
    );
    var childCtx = _Ctx(
      style: style,
      align: _textAlignOrNull(
            declarations['text-align'] ?? _blockAlignAttribute(element),
          ) ??
          ctx.align,
      baseFontSize: style.fontSize ?? baseFontSize,
      // A panel with its own fill changes what counts as readable inside it.
      background: blockBox.background ?? ctx.background,
    );

    // Headings scale even without CSS (the browser default).
    final headingMatch = RegExp(r'^h([1-6])$').firstMatch(tag);
    if (headingMatch != null) {
      final level = int.tryParse(headingMatch.group(1) ?? '3') ?? 3;
      final scale = switch (level) {
        1 => 1.6,
        2 => 1.4,
        3 => 1.25,
        4 => 1.15,
        5 => 1.08,
        _ => 1.0,
      };
      childCtx = _Ctx(
        style: style.copyWith(
          fontSize: (style.fontSize ?? baseFontSize) * scale,
          fontWeight: style.fontWeight ?? FontWeight.bold,
        ),
        align: childCtx.align,
        baseFontSize: baseFontSize,
        background: childCtx.background,
      );
    }

    List<Widget> children;
    if (tag == 'pre') {
      final text = element.text;
      children = <Widget>[
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: const Color(0x14000000),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            text,
            style: style.copyWith(fontFamily: 'monospace', height: 1.35),
          ),
        ),
      ];
    } else if (tag == 'ul' || tag == 'ol') {
      children = <Widget>[];
      var index = 0;
      for (final item in element.children) {
        if ((item.localName ?? '').toLowerCase() != 'li') continue;
        index++;
        final bullet = tag == 'ol' ? '$index.' : '•';
        final itemStyle = _textStyleFor(item, childCtx.style, 'li', background: childCtx.background);
        final itemWidgets = build(
          item.nodes,
          _Ctx(
            style: itemStyle,
            align: childCtx.align,
            baseFontSize: itemStyle.fontSize ?? baseFontSize,
          ),
        );
        children.add(
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SizedBox(
                  width: 22,
                  child: Text(
                    bullet,
                    style: itemStyle,
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: itemWidgets,
                  ),
                ),
              ],
            ),
          ),
        );
      }
    } else if (tag == 'table') {
      children = <Widget>[_buildTable(element, childCtx)];
    } else if (tag == 'details') {
      children = <Widget>[];
      for (final node in element.nodes) {
        if (node is dom.Element && (node.localName ?? '').toLowerCase() == 'summary') {
          final summaryStyle = _textStyleFor(node, childCtx.style, 'summary', background: childCtx.background);
          children.add(
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                node.text.trim().isEmpty ? '详情' : node.text,
                style: summaryStyle.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
          );
          continue;
        }
        children.addAll(build(<dom.Node>[node], childCtx));
      }
    } else {
      children = build(element.nodes, childCtx);
    }

    if (children.isEmpty) {
      final plain = element.text;
      if (plain.trim().isEmpty) return null;
      children = <Widget>[Text(plain, style: style, textAlign: childCtx.align)];
    }

    // `display:flex` rows are how card authors build stat panels; a Wrap keeps
    // them side by side without ever overflowing the bubble.
    final displayValue = (declarations['display'] ?? '').toLowerCase();
    final flexDirection = (declarations['flex-direction'] ?? 'row').toLowerCase();
    final isFlex = displayValue.contains('flex') || displayValue.contains('grid');
    final gap = _sizeOrNull(declarations['gap'], relativeTo: baseFontSize);

    Widget content;
    if (isFlex && flexDirection != 'column' && children.length > 1) {
      final justify = (declarations['justify-content'] ?? '').toLowerCase();
      content = Wrap(
        spacing: gap ?? 6,
        runSpacing: gap ?? 6,
        alignment: justify.contains('center')
            ? WrapAlignment.center
            : (justify.contains('end') || justify.contains('right')
                  ? WrapAlignment.end
                  : (justify.contains('space-between')
                        ? WrapAlignment.spaceBetween
                        : WrapAlignment.start)),
        crossAxisAlignment: WrapCrossAlignment.start,
        children: children,
      );
    } else {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: children,
      );
    }

    final box = blockBox;
    if (tag == 'blockquote') {
      content = Container(
        padding: const EdgeInsets.only(left: 10),
        decoration: const BoxDecoration(
          border: Border(left: BorderSide(color: Color(0x33000000), width: 3)),
        ),
        child: content,
      );
    }
    if (tag == 'center') {
      content = DefaultTextStyle.merge(
        textAlign: TextAlign.center,
        child: content,
      );
    }
    if (box.isPlain) {
      return Padding(
        padding: EdgeInsets.zero,
        child: content,
      );
    }
    return Container(
      padding: box.padding,
      margin: box.margin,
      width: box.width,
      constraints: box.minHeight == null
          ? null
          : BoxConstraints(minHeight: box.minHeight!),
      decoration: BoxDecoration(
        color: box.background,
        border: box.border,
        borderRadius: box.radius,
      ),
      child: content,
    );
  }

  Widget _buildTable(dom.Element table, _Ctx ctx) {
    final rows = <Widget>[];
    for (final row in table.querySelectorAll('tr')) {
      final cells = <Widget>[];
      for (final cell in row.children) {
        final tag = (cell.localName ?? '').toLowerCase();
        if (tag != 'td' && tag != 'th') continue;
        final cellStyle = _textStyleFor(cell, ctx.style, tag, background: ctx.background);
        final declarations = <String, String>{
          ...sheet.declarationsFor(cell),
          ..._parseInlineStyle(cell.attributes['style']),
        };
        final box = _BoxStyle.resolve(
          declarations,
          baseFontSize: baseFontSize,
          fallbackBackground: null,
        );
        cells.add(
          Expanded(
            child: Container(
              padding: box.padding ?? const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              decoration: BoxDecoration(
                color: box.background,
                border: box.border ??
                    const Border(
                      bottom: BorderSide(color: Color(0x22000000)),
                    ),
              ),
              child: Text(
                cell.text.trim().isEmpty ? ' ' : cell.text,
                style: cellStyle,
                textAlign: _textAlignOrNull(declarations['text-align']) ??
                    ctx.align ??
                    TextAlign.left,
              ),
            ),
          ),
        );
      }
      if (cells.isEmpty) continue;
      rows.add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: cells,
        ),
      );
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: const Color(0x22000000)),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: rows,
      ),
    );
  }

  // -- images ---------------------------------------------------------------

  Widget? _imageWidget(dom.Element element, TextStyle style) {
    final src = (element.attributes['src'] ?? '').trim();
    if (src.isEmpty) return null;
    final width = _sizeOrNull(
      element.attributes['width'] ?? _parseInlineStyle(element.attributes['style'])['width'],
      relativeTo: baseFontSize,
    );
    final height = _sizeOrNull(
      element.attributes['height'] ?? _parseInlineStyle(element.attributes['style'])['height'],
      relativeTo: baseFontSize,
    );
    final maxWidth = width?.clamp(16, 4096).toDouble();
    final maxHeight = height?.clamp(16, 4096).toDouble();
    Widget build(ImageProvider provider) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(
          _sizeOrNull(_parseInlineStyle(element.attributes['style'])['border-radius']) ?? 4,
        ),
        child: Image(
          image: provider,
          width: maxWidth,
          height: maxHeight,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        ),
      );
    }

    try {
      if (src.startsWith('data:')) {
        final comma = src.indexOf(',');
        if (comma < 0) return null;
        final bytes = base64Decode(src.substring(comma + 1));
        return build(MemoryImage(bytes));
      }
      if (src.startsWith('http://') || src.startsWith('https://')) {
        return build(NetworkImage(src));
      }
      if (src.startsWith('file://')) {
        final file = File(Uri.parse(src).toFilePath());
        if (!file.existsSync()) return null;
        return build(FileImage(file));
      }
      final file = File(src);
      if (file.existsSync()) return build(FileImage(file));
    } catch (_) {
      return null;
    }
    return null;
  }
}

/// Flattens spans to plain text (used to detect an empty link body).
String spanText(List<InlineSpan> spans) {
  final buffer = StringBuffer();
  for (final span in spans) {
    if (span is TextSpan) {
      if (span.text != null) buffer.write(span.text);
      final children = span.children;
      if (children != null && children.isNotEmpty) buffer.write(spanText(children));
    }
  }
  return buffer.toString();
}
