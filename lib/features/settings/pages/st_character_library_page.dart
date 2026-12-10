import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/models/assistant.dart';
import '../../../core/providers/assistant_provider.dart';
import '../../../icons/lucide_adapter.dart';

/// Card shelf: every assistant that was imported from a SillyTavern card.
///
/// Import used to live only inside assistant settings, so finding "the card I
/// just imported" meant digging through a settings list. This page lists them
/// as cards and makes switching a one-tap action.
class StCharacterLibraryPage extends StatelessWidget {
  const StCharacterLibraryPage({super.key});

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<AssistantProvider>();
    final cards = provider.assistants.where((a) => a.stCard != null).toList();
    final currentId = provider.currentAssistantId;
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Lucide.ArrowLeft),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: const Text('角色卡'),
      ),
      body: cards.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Text(
                  '还没有导入角色卡。\n在「助手设置」右上角选「导入角色卡」，'
                  '可以一次选卡 + 世界书 + 预设 + 正则。',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: cs.onSurfaceVariant,
                    fontSize: 13,
                    height: 1.6,
                  ),
                ),
              ),
            )
          : GridView.builder(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 220,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: 0.95,
              ),
              itemCount: cards.length,
              itemBuilder: (context, index) {
                final card = cards[index];
                return _CardTile(
                  assistant: card,
                  selected: card.id == currentId,
                  onTap: () async {
                    await provider.setCurrentAssistant(card.id);
                    if (!context.mounted) return;
                    Navigator.of(context).popUntil((route) => route.isFirst);
                  },
                );
              },
            ),
    );
  }
}

class _CardTile extends StatelessWidget {
  const _CardTile({
    required this.assistant,
    required this.selected,
    required this.onTap,
  });

  final Assistant assistant;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final description = _descriptionOf(assistant);
    final greetings = _greetingCount(assistant);

    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: selected
              ? cs.primary.withValues(alpha: 0.16)
              : cs.surfaceContainerHighest.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(16),
          border: selected
              ? Border.all(color: cs.primary.withValues(alpha: 0.45))
              : null,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    assistant.name.isEmpty ? '未命名' : assistant.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: cs.onSurface,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (selected)
                  Text('当前', style: TextStyle(color: cs.primary, fontSize: 11)),
              ],
            ),
            const SizedBox(height: 6),
            Expanded(
              child: Text(
                description,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: cs.onSurfaceVariant,
                  fontSize: 11,
                  height: 1.45,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              greetings > 1 ? '$greetings 条开场白' : '单一开场白',
              style: TextStyle(color: cs.onSurfaceVariant, fontSize: 10),
            ),
          ],
        ),
      ),
    );
  }

  static Map<String, dynamic> _card(Assistant assistant) {
    final payload = assistant.stCard;
    if (payload == null) return const <String, dynamic>{};
    final raw = payload['card'];
    if (raw is Map) return raw.cast<String, dynamic>();
    return payload;
  }

  static String _descriptionOf(Assistant assistant) {
    final card = _card(assistant);
    final text = (card['description'] ?? assistant.systemPrompt).toString().trim();
    if (text.isEmpty) return '（没有描述）';
    return text.replaceAll(RegExp(r'\s+'), ' ');
  }

  static int _greetingCount(Assistant assistant) {
    final card = _card(assistant);
    final first = (card['first_mes'] ?? '').toString().trim();
    final alternates = card['alternate_greetings'];
    var count = first.isEmpty ? 0 : 1;
    if (alternates is List) {
      count += alternates
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .length;
    }
    return count;
  }
}
