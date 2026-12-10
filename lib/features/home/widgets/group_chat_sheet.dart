import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/models/conversation_prompt_settings.dart';
import '../../../core/providers/assistant_provider.dart';
import '../../../core/services/chat/chat_service.dart';
import '../../../icons/lucide_adapter.dart';

/// Picks which assistants take part in this conversation's group chat.
///
/// Kelivo conversations point at exactly one assistant. A group chat keeps the
/// roster on the conversation itself (`extras['group.assistantIds']`) and
/// rotates the speaker per turn, so no schema change is needed — the existing
/// `assistantId` stays as the fallback for ordinary chats.
Future<void> editConversationGroupChat(
  BuildContext context, {
  required String conversationId,
}) async {
  final chat = context.read<ChatService>();
  final assistants = context.read<AssistantProvider>().assistants;
  final conversation = chat.getConversation(conversationId);
  if (conversation == null || assistants.isEmpty) return;

  final current = ConversationPromptSettings.fromExtras(
    conversation.extras,
  ).groupAssistantIds;

  final picked = await showModalBottomSheet<List<String>>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _GroupChatSheet(
      assistants: assistants.map((a) => (id: a.id, name: a.name)).toList(),
      selected: current,
    ),
  );
  if (picked == null) return;

  await chat.updateConversationExtras(conversationId, (extras) {
    final next = Map<String, dynamic>.from(extras);
    if (picked.length > 1) {
      next[ConversationPromptSettings.groupAssistantIdsKey] = picked;
      // A fresh roster starts the rotation over.
      next[ConversationPromptSettings.groupTurnKey] = 0;
    } else {
      next.remove(ConversationPromptSettings.groupAssistantIdsKey);
      next.remove(ConversationPromptSettings.groupTurnKey);
    }
    return next;
  });
}

class _GroupChatSheet extends StatefulWidget {
  const _GroupChatSheet({required this.assistants, required this.selected});

  final List<({String id, String name})> assistants;
  final List<String> selected;

  @override
  State<_GroupChatSheet> createState() => _GroupChatSheetState();
}

class _GroupChatSheetState extends State<_GroupChatSheet> {
  late final Set<String> _picked = <String>{...widget.selected};

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.75,
      ),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 12, 4),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '群聊成员',
                    style: TextStyle(
                      color: cs.onSurface,
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Lucide.CircleX, size: 20),
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '选两个以上角色就进入群聊：每发一条，按顺序换一个角色接话。'
                '选零个或一个则回到普通单角色聊天。',
                style: TextStyle(
                  color: cs.onSurfaceVariant,
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
            ),
          ),
          Flexible(
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              itemCount: widget.assistants.length,
              itemBuilder: (context, index) {
                final a = widget.assistants[index];
                final checked = _picked.contains(a.id);
                return CheckboxListTile(
                  value: checked,
                  title: Text(
                    a.name.isEmpty ? '未命名助手' : a.name,
                    style: TextStyle(color: cs.onSurface, fontSize: 14),
                  ),
                  onChanged: (value) {
                    setState(() {
                      if (value == true) {
                        _picked.add(a.id);
                      } else {
                        _picked.remove(a.id);
                      }
                    });
                  },
                );
              },
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              4,
              16,
              MediaQuery.of(context).viewInsets.bottom + 16,
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(<String>[]),
                    child: const Text('关闭群聊'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).pop(
                      _picked.toList(growable: false),
                    ),
                    child: const Text('保存'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
