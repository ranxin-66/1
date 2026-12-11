/// 酒馆扩展设置页：提示词模版 (ST-Prompt-Template) 与酒馆助手 (JS-Slash-Runner)。
///
/// Both extensions exist in SillyTavern as browser add-ons. This fork carries
/// their behaviour natively:
///
/// * **提示词模版** evaluates `<% … %>` EJS blocks, at display time and inside
///   the prompt pipeline.
/// * **酒馆助手** runs the JavaScript a card ships in a hidden WebView, behind
///   a `SillyTavern.getContext()` shim, and writes the variables it sets back
///   into the store the message renderer reads.
///
/// The page also shows the runtime's health, because a script that throws is
/// otherwise invisible — it just does nothing.
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../../icons/lucide_adapter.dart';
import 'package:provider/provider.dart';

import '../../../core/models/chat_message.dart';
import '../../../core/models/conversation.dart';
import '../../../core/providers/assistant_provider.dart';
import '../../../core/providers/settings_provider.dart';
import '../../../core/providers/user_provider.dart';
import '../../../core/services/chat/chat_service.dart';
import '../../../core/services/sillytavern/st_chat_jsonl.dart';
import '../../../core/services/sillytavern/st_script_engine.dart';
import '../../../core/services/sillytavern/tavern_js_runtime.dart';
import '../../../icons/lucide_adapter.dart';
import '../../chat/widgets/message_export_sheet.dart' show saveExportTextWithPicker;

class StExtensionsPage extends StatefulWidget {
  const StExtensionsPage({super.key});

  @override
  State<StExtensionsPage> createState() => _StExtensionsPageState();
}

class _StExtensionsPageState extends State<StExtensionsPage> {
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final settings = context.watch<SettingsProvider>();
    return Scaffold(
      appBar: AppBar(title: const Text('酒馆扩展')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: <Widget>[
          _sectionTitle(cs, '内置扩展'),
          _toggleCard(
            cs,
            icon: Lucide.Code,
            title: '提示词模板',
            subtitle:
                '展开消息和提示词里的 <% %> 模板块（酒馆的 ST-Prompt-Template）。关掉后模板按原文显示。',
            value: settings.stPromptTemplateEnabled,
            onChanged: (v) =>
                context.read<SettingsProvider>().setStPromptTemplateEnabled(v),
          ),
          const SizedBox(height: 10),
          _toggleCard(
            cs,
            icon: Lucide.Braces,
            title: '酒馆助手',
            subtitle:
                '在隐藏的 JS 沙箱里执行角色卡自带的 <script>，支持 getVariables / replaceVariables / triggerSlash。关掉后脚本一律不跑。',
            value: settings.stTavernHelperEnabled,
            onChanged: (v) =>
                context.read<SettingsProvider>().setStTavernHelperEnabled(v),
          ),
          const SizedBox(height: 10),
          _toggleCard(
            cs,
            icon: Lucide.Image,
            title: '表情立绘',
            subtitle: '回复里出现情绪词时在气泡角上显示你指定的立绘。关掉后不再出现，设置仍保留。',
            value: settings.stExpressionEnabled,
            onChanged: (v) =>
                context.read<SettingsProvider>().setStExpressionEnabled(v),
          ),
          const SizedBox(height: 18),
          _sectionTitle(cs, '运行状态'),
          _runtimeCard(cs),
          const SizedBox(height: 18),
          _sectionTitle(cs, '聊天文件互操作'),
          _chatFileCard(cs),
          const SizedBox(height: 18),
          _sectionTitle(cs, '变量'),
          _variablesCard(cs),
        ],
      ),
    );
  }

  Widget _sectionTitle(ColorScheme cs, String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: cs.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _toggleCard(
    ColorScheme cs, {
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, size: 20, color: cs.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(title, style: const TextStyle(fontSize: 15)),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }

  Widget _runtimeCard(ColorScheme cs) {
    final runtime = TavernJsRuntime.instance;
    return ValueListenableBuilder<int>(
      valueListenable: runtime.revision,
      builder: (context, revision, _) {
        final ready = runtime.isReady;
        final error = runtime.lastError;
        return Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(
                    ready ? Lucide.CheckCircle : Lucide.CircleAlert,
                    size: 18,
                    color: ready ? cs.primary : cs.error,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    ready ? 'JS 沙箱已就绪' : 'JS 沙箱未启动',
                    style: const TextStyle(fontSize: 14),
                  ),
                  const Spacer(),
                  Text(
                    '变量更新 $revision',
                    style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
              if (!ready) ...[
                const SizedBox(height: 8),
                Text(
                  '打开任意对话后这里会变成已就绪；脚本只在消息出现时才会执行。',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              ],
              if (error != null) ...[
                const SizedBox(height: 8),
                Text(
                  '最近错误：$error',
                  style: TextStyle(fontSize: 12, color: cs.error),
                ),
              ],
              if (runtime.log.isNotEmpty) ...[
                const SizedBox(height: 8),
                for (final line in runtime.log.take(5))
                  Text(
                    '· $line',
                    style: TextStyle(
                      fontSize: 11,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _variablesCard(ColorScheme cs) {
    final store = StScriptVariableStore.instance;
    final globals = store.globalVariables;
    final chat = store.chatScope(null);
    Widget rows(String title, Map<String, Object?> values) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            title,
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 4),
          if (values.isEmpty)
            Text(
              '（空）',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            )
          else
            for (final entry in values.entries.take(12))
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(
                  '${entry.key} = ${entry.value}',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
        ],
      );
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          rows('全局变量', globals),
          const SizedBox(height: 10),
          rows('对话变量（未进入对话时为空）', chat),
          const SizedBox(height: 8),
          Text(
            '脚本和 /setvar 写的是同一份变量，所以 {{getvar::名字}} 在消息里能直接显示出来。',
            style: TextStyle(
              fontSize: 11,
              height: 1.45,
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _chatFileCard(ColorScheme cs) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '酒馆把聊天存成 .jsonl（一行一条消息）。在这里导出，桌面酒馆能直接打开；导回来也会新建一个对话。',
            style: TextStyle(
              fontSize: 12,
              height: 1.45,
              color: cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _exportChatJsonl,
                  icon: const Icon(Lucide.Download, size: 18),
                  label: const Text('导出对话'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _importChatJsonl,
                  icon: const Icon(Lucide.Upload, size: 18),
                  label: const Text('导入聊天'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _exportChatJsonl() async {
    final chat = context.read<ChatService>();
    final conversations = chat.getAllConversations();
    if (conversations.isEmpty) {
      _toast('还没有任何对话');
      return;
    }
    final picked = await showModalBottomSheet<Conversation>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: conversations.length,
          itemBuilder: (itemCtx, index) {
            final conversation = conversations[index];
            return ListTile(
              title: Text(conversation.title),
              subtitle: Text(
                '${conversation.messageIds.length} 条 · '
                '${conversation.updatedAt.toLocal().toString().substring(0, 16)}',
              ),
              onTap: () => Navigator.of(itemCtx).pop(conversation),
            );
          },
        ),
      ),
    );
    if (picked == null || !mounted) return;

    final messages = chat.getMessages(picked.id);
    if (messages.isEmpty) {
      _toast('这个对话还没有消息');
      return;
    }
    final userProvider = context.read<UserProvider>();
    final assistantProvider = context.read<AssistantProvider>();
    final assistantId = picked.assistantId;
    final assistantName =
        (assistantId == null ? null : assistantProvider.getById(assistantId)?.name) ??
        (assistantProvider.currentAssistant?.name ?? 'Assistant');
    final userName = userProvider.effectiveUserName;

    final lines = <StChatLine>[];
    for (final message in messages) {
      lines.add(
        StChatLine(
          name: message.role == 'user' ? userName : assistantName,
          text: message.content,
          isUser: message.role == 'user',
          isSystem: message.role == 'system',
          sentAt: message.timestamp,
        ),
      );
    }
    final content = buildStChatJsonl(
      userName: userName,
      characterName: assistantName,
      lines: lines,
    );
    await saveExportTextWithPicker(
      context,
      filename: '${_safeFileName(picked.title)}.jsonl',
      content: content,
      allowedExtensions: const ['jsonl', 'json'],
    );
  }

  Future<void> _importChatJsonl() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['jsonl', 'json'],
      withData: false,
    );
    if (result == null || result.files.isEmpty) return;
    final path = result.files.first.path;
    if (path == null) return;
    String source;
    try {
      source = await File(path).readAsString();
    } catch (error) {
      _toast('读取失败：$error');
      return;
    }
    final parsed = parseStChatJsonl(source);
    if (!parsed.ok) {
      _toast(parsed.error ?? '文件格式不对');
      return;
    }
    final chat = context.read<ChatService>();
    final title = parsed.characterName.trim().isEmpty
        ? '酒馆聊天 ${DateTime.now().toString().substring(0, 16)}'
        : parsed.characterName.trim();
    final conversation = await chat.createConversation(title: title);
    for (final line in parsed.lines) {
      await chat.addMessage(
        conversationId: conversation.id,
        role: line.role,
        content: line.text,
      );
    }
    if (!mounted) return;
    _toast('已导入 ${parsed.lines.length} 条消息');
  }

  static String _safeFileName(String title) {
    final cleaned = title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
    if (cleaned.isEmpty) return 'tavern-chat';
    return cleaned.length > 60 ? cleaned.substring(0, 60) : cleaned;
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }
}
