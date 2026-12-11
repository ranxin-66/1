/// SillyTavern-style 快捷回复条 (quick reply bar).
///
/// SillyTavern keeps a row of user-defined quick reply buttons above the chat
/// input. A tap hands a string back to the host: the built-in four map to slash
/// commands this fork already implements (`/continue`, `/regenerate`, `/new`,
/// `/help`), while user-defined replies usually insert plain text. Custom
/// replies are stored in SharedPreferences as a JSON list, following the same
/// load/persist shape as `StExpressionStore` in
/// `lib/core/services/sillytavern/st_expressions.dart`.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One quick reply pill: the label shown on the chip and the text the host
/// receives when it is tapped.
class StQuickReply {
  const StQuickReply({required this.label, required this.text});

  final String label;
  final String text;

  Map<String, Object?> toJson() => <String, Object?>{
    'label': label,
    'text': text,
  };

  /// Parses one stored entry, or null when it is not a usable pair.
  static StQuickReply? fromJson(Object? json) {
    if (json is Map) {
      final label = json['label'];
      final text = json['text'];
      if (label is String && text is String) {
        final trimmedLabel = label.trim();
        final trimmedText = text.trim();
        if (trimmedLabel.isNotEmpty && trimmedText.isNotEmpty) {
          return StQuickReply(label: trimmedLabel, text: trimmedText);
        }
      }
    }
    return null;
  }
}

/// Replies that always exist. They match the slash commands handled by
/// `HomePageController._tryRunSlashCommand`, so tapping one behaves exactly like
/// typing the command and pressing send.
const List<StQuickReply> kStBuiltInQuickReplies = <StQuickReply>[
  StQuickReply(label: '继续', text: '/continue'),
  StQuickReply(label: '重写', text: '/regenerate'),
  StQuickReply(label: '新对话', text: '/new'),
  StQuickReply(label: '帮助', text: '/help'),
];

/// Compact horizontal strip of quick reply pills shown directly above the
/// composer.
///
/// Built-in replies are fixed; custom ones are added through the `＋` chip and
/// removed by long-pressing them. Nothing here knows how a reply is delivered —
/// the host decides whether `/continue` is submitted or a plain sentence is
/// parked in the composer.
class StQuickReplyBar extends StatefulWidget {
  const StQuickReplyBar({super.key, required this.onPick});

  /// Every chip tap reports its text here.
  final ValueChanged<String> onPick;

  @override
  State<StQuickReplyBar> createState() => _StQuickReplyBarState();
}

class _StQuickReplyBarState extends State<StQuickReplyBar> {
  static const String _kQuickReplies = 'st_quick_replies_v1';

  final List<StQuickReply> _custom = <StQuickReply>[];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    var next = const <StQuickReply>[];
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kQuickReplies);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          next = decoded
              .map<StQuickReply?>(StQuickReply.fromJson)
              .whereType<StQuickReply>()
              .toList(growable: false);
        }
      }
    } catch (_) {
      next = const <StQuickReply>[];
    }
    if (!mounted) return;
    setState(() {
      _custom
        ..clear()
        ..addAll(next);
    });
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _kQuickReplies,
        jsonEncode(<Object?>[
          for (final reply in _custom) reply.toJson(),
        ]),
      );
    } catch (_) {}
  }

  Future<void> _addReply() async {
    final reply = await showDialog<StQuickReply>(
      context: context,
      builder: (_) => const _StQuickReplyDialog(),
    );
    if (reply == null || !mounted) return;
    setState(() => _custom.add(reply));
    await _persist();
  }

  Future<void> _deleteReply(StQuickReply reply) async {
    final scheme = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除快捷回复'),
        content: Text('「${reply.label}」会从快捷回复条移除。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('删除', style: TextStyle(color: scheme.error)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _custom.removeWhere(
        (item) => item.label == reply.label && item.text == reply.text,
      );
    });
    await _persist();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 40,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            for (final reply in kStBuiltInQuickReplies)
              _chip(
                label: reply.label,
                onTap: () => widget.onPick(reply.text),
              ),
            for (final reply in _custom)
              _chip(
                label: reply.label,
                onTap: () => widget.onPick(reply.text),
                onLongPress: () => _deleteReply(reply),
              ),
            _chip(
              label: '＋',
              onTap: _addReply,
              accent: true,
            ),
          ],
        ),
      ),
    );
  }

  Widget _chip({
    required String label,
    required VoidCallback onTap,
    VoidCallback? onLongPress,
    bool accent = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final background = accent
        ? scheme.primaryContainer
        : scheme.surfaceContainerHighest;
    final foreground = accent
        ? scheme.onPrimaryContainer
        : scheme.onSurfaceVariant;
    final radius = BorderRadius.circular(20);
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: Material(
        color: background,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          onLongPress: onLongPress,
          child: Container(
            constraints: const BoxConstraints(
              minHeight: 30,
              maxHeight: 34,
              maxWidth: 148,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
            alignment: Alignment.center,
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                height: 1.05,
                fontWeight: accent ? FontWeight.w600 : FontWeight.w500,
                color: foreground,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Small two-field dialog: the pill label and the text it hands to the host.
class _StQuickReplyDialog extends StatefulWidget {
  const _StQuickReplyDialog();

  @override
  State<_StQuickReplyDialog> createState() => _StQuickReplyDialogState();
}

class _StQuickReplyDialogState extends State<_StQuickReplyDialog> {
  final TextEditingController _labelController = TextEditingController();
  final TextEditingController _textController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _labelController.addListener(_handleChanged);
    _textController.addListener(_handleChanged);
  }

  @override
  void dispose() {
    _labelController
      ..removeListener(_handleChanged)
      ..dispose();
    _textController
      ..removeListener(_handleChanged)
      ..dispose();
    super.dispose();
  }

  void _handleChanged() => setState(() {});

  bool get _canSubmit =>
      _labelController.text.trim().isNotEmpty &&
      _textController.text.trim().isNotEmpty;

  void _submit() {
    if (!_canSubmit) return;
    Navigator.of(context).pop(
      StQuickReply(
        label: _labelController.text.trim(),
        text: _textController.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('添加快捷回复'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          TextField(
            controller: _labelController,
            autofocus: true,
            textInputAction: TextInputAction.next,
            style: const TextStyle(fontSize: 14),
            decoration: const InputDecoration(
              labelText: '名称',
              hintText: '显示在按钮上，例如「续写」',
              isDense: true,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _textController,
            minLines: 1,
            maxLines: 3,
            style: const TextStyle(fontSize: 14),
            decoration: const InputDecoration(
              labelText: '内容',
              hintText: '点击后填入输入框的文字，例如「继续写下去」',
              isDense: true,
            ),
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: _canSubmit ? _submit : null,
          child: Text(
            '添加',
            style: TextStyle(color: _canSubmit ? scheme.primary : null),
          ),
        ),
      ],
    );
  }
}
