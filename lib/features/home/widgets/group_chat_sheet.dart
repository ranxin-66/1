import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/models/conversation_prompt_settings.dart';
import '../../../core/providers/assistant_provider.dart';
import '../../../core/services/chat/chat_service.dart';
import '../../../icons/lucide_adapter.dart';

typedef _GroupChatResult = ({
  List<String> ids,
  List<String> muted,
  String order,
});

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

  final existing = ConversationPromptSettings.fromExtras(conversation.extras);

  final result = await showModalBottomSheet<_GroupChatResult>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _GroupChatSheet(
      assistants: assistants.map((a) => (id: a.id, name: a.name)).toList(),
      selected: existing.groupAssistantIds,
      muted: existing.groupMutedIds,
      order: existing.groupOrder,
    ),
  );
  if (result == null) return;

  await chat.updateConversationExtras(conversationId, (extras) {
    final next = Map<String, dynamic>.from(extras);
    if (result.ids.length > 1) {
      next[ConversationPromptSettings.groupAssistantIdsKey] = result.ids;
      final muted = result.muted
          .where(result.ids.contains)
          .toList(growable: false);
      if (muted.isNotEmpty) {
        next[ConversationPromptSettings.groupMutedKey] = muted;
      } else {
        next.remove(ConversationPromptSettings.groupMutedKey);
      }
      if (result.order != 'sequential') {
        next[ConversationPromptSettings.groupOrderKey] = result.order;
      } else {
        next.remove(ConversationPromptSettings.groupOrderKey);
      }
      // A fresh roster starts the rotation over.
      next[ConversationPromptSettings.groupTurnKey] = 0;
    } else {
      next.remove(ConversationPromptSettings.groupAssistantIdsKey);
      next.remove(ConversationPromptSettings.groupMutedKey);
      next.remove(ConversationPromptSettings.groupOrderKey);
      next.remove(ConversationPromptSettings.groupTurnKey);
    }
    return next;
  });
}

class _GroupChatSheet extends StatefulWidget {
  const _GroupChatSheet({
    required this.assistants,
    required this.selected,
    required this.muted,
    required this.order,
  });

  final List<({String id, String name})> assistants;
  final List<String> selected;
  final List<String> muted;
  final String order;

  @override
  State<_GroupChatSheet> createState() => _GroupChatSheetState();
}

class _GroupChatSheetState extends State<_GroupChatSheet> {
  late final Set<String> _picked = <String>{...widget.selected};
  late final Set<String> _muted = <String>{...widget.muted};
  late String _order = widget.order;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isGroup = _picked.length > 1;
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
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
                '选两个以上角色进入群聊。勾「静音」的成员留在名单里但不会接话；'
                '顺序模式决定下一句由谁来说。',
                style: TextStyle(
                  color: cs.onSurfaceVariant,
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
            ),
          ),
          if (isGroup)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: SegmentedButton<String>(
                segments: const <ButtonSegment<String>>[
                  ButtonSegment<String>(value: 'sequential', label: Text('顺序')),
                  ButtonSegment<String>(value: 'random', label: Text('随机')),
                ],
                selected: <String>{_order},
                onSelectionChanged: (selection) =>
                    setState(() => _order = selection.first),
              ),
            ),
          Flexible(
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              itemCount: widget.assistants.length,
              itemBuilder: (context, index) {
                final a = widget.assistants[index];
                final checked = _picked.contains(a.id);
                final muted = _muted.contains(a.id);
                return ListTile(
                  leading: Checkbox(
                    value: checked,
                    onChanged: (value) {
                      setState(() {
                        if (value == true) {
                          _picked.add(a.id);
                        } else {
                          _picked.remove(a.id);
                          _muted.remove(a.id);
                        }
                      });
                    },
                  ),
                  title: Text(
                    a.name.isEmpty ? '未命名助手' : a.name,
                    style: TextStyle(
                      color: checked ? cs.onSurface : cs.onSurfaceVariant,
                      fontSize: 14,
                    ),
                  ),
                  trailing: checked
                      ? TextButton(
                          onPressed: () {
                            setState(() {
                              if (muted) {
                                _muted.remove(a.id);
                              } else {
                                _muted.add(a.id);
                              }
                            });
                          },
                          child: Text(
                            muted ? '已静音' : '静音',
                            style: TextStyle(
                              color: muted ? cs.error : cs.primary,
                              fontSize: 12,
                            ),
                          ),
                        )
                      : null,
                  onTap: () {
                    setState(() {
                      if (checked) {
                        _picked.remove(a.id);
                        _muted.remove(a.id);
                      } else {
                        _picked.add(a.id);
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
                    onPressed: () => Navigator.of(context).pop((
                      ids: const <String>[],
                      muted: const <String>[],
                      order: 'sequential',
                    )),
                    child: const Text('关闭群聊'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).pop((
                      ids: _picked.toList(growable: false),
                      muted: _muted.toList(growable: false),
                      order: _order,
                    )),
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
