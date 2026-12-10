import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/models/assistant.dart';
import '../../../core/models/assistant_regex.dart';
import '../../../core/providers/assistant_provider.dart';
import '../../../core/services/sillytavern/st_import_committer.dart';
import '../../../core/services/sillytavern/st_preset_store.dart';
import '../../../core/services/sillytavern/st_import_service.dart';
import '../../../core/services/sillytavern/st_prompt_assembly_service.dart';
import '../../../icons/lucide_adapter.dart';

/// 预设：全局预设库。
///
/// 预设不再挂在某个助手上——导入后进池子，选中的那个对所有聊天生效；
/// 角色卡自带预设仍然优先（见 `StPromptAssemblyService`）。
class StPresetsPage extends StatefulWidget {
  const StPresetsPage({super.key});

  @override
  State<StPresetsPage> createState() => _StPresetsPageState();
}

class _StPresetsPageState extends State<StPresetsPage> {
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    await StPresetStore.instance.load();
    if (!mounted) return;
    setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final store = StPresetStore.instance;
    final entries = store.entries;
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Lucide.ArrowLeft),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: const Text('预设'),
        actions: <Widget>[
          IconButton(
            tooltip: '导入预设 JSON',
            icon: const Icon(Lucide.Download),
            onPressed: () async {
              await _pickStFiles(context, wantPreset: true);
              await _reload();
            },
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : entries.isEmpty
          ? _EmptyHint(
              icon: Lucide.FileText,
              title: '还没有导入预设',
              body:
                  '点右上角导入酒馆的预设 JSON（openai preset / 预设导出）。\n'
                  '预设进全局库，选中的那个对所有聊天生效；角色卡自带的预设仍然优先。',
              actionLabel: '导入预设',
              onAction: () async {
                await _pickStFiles(context, wantPreset: true);
                await _reload();
              },
            )
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
              itemCount: entries.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final entry = entries[index];
                final selected = store.selectedEntry?.id == entry.id;
                return InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () async {
                    await store.select(entry.id);
                    await _reload();
                  },
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
                    decoration: BoxDecoration(
                      color: selected
                          ? cs.primary.withValues(alpha: 0.16)
                          : cs.surfaceContainerHighest.withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(14),
                      border: selected
                          ? Border.all(
                              color: cs.primary.withValues(alpha: 0.45),
                            )
                          : null,
                    ),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                entry.name.isEmpty ? '未命名预设' : entry.name,
                                style: TextStyle(
                                  color: cs.onSurface,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                '${entry.preset.prompts.length} 个提示词块'
                                '${selected ? ' · 当前使用' : ''}',
                                style: TextStyle(
                                  color: cs.onSurfaceVariant,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: '删除',
                          icon: Icon(
                            Icons.delete_outline,
                            size: 18,
                            color: cs.error,
                          ),
                          onPressed: () async {
                            await store.remove(entry.id);
                            await _reload();
                          },
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}

class _PresetCard extends StatelessWidget {
  const _PresetCard({required this.assistant});

  final Assistant assistant;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final card = assistant.stCard ?? const <String, dynamic>{};
    final preset = (card[StPromptAssemblyService.presetKey] as Map?)
        ?.cast<String, dynamic>();
    final prompts = preset?['prompts'];
    final blockCount = prompts is List ? prompts.length : 0;
    final order = preset?['prompt_order'];
    final orderEntries = <String>[];
    if (order is List) {
      for (final group in order) {
        if (group is! Map) continue;
        final slots = group['order'];
        if (slots is! List) continue;
        for (final slot in slots) {
          if (slot is! Map) continue;
          if (slot['enabled'] == false) continue;
          orderEntries.add('${slot['identifier']}');
        }
        if (orderEntries.isNotEmpty) break;
      }
    }

    return Container(
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(14),
      ),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  assistant.name,
                  style: TextStyle(
                    color: cs.onSurface,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Switch.adaptive(
                value: assistant.stPromptOrderEnabled,
                onChanged: (value) async {
                  final provider = context.read<AssistantProvider>();
                  await provider.updateAssistant(
                    assistant.copyWith(stPromptOrderEnabled: value),
                  );
                },
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '$blockCount 个提示词块 · ${assistant.stPromptOrderEnabled ? '按卡片顺序装配' : '使用 Kelivo 默认顺序'}',
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontSize: 12,
            ),
          ),
          if (orderEntries.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: <Widget>[
                for (final id in orderEntries.take(10))
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: cs.primary.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      id,
                      style: TextStyle(color: cs.primary, fontSize: 11),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// 正则：把所有助手上的正则规则摊平，逐条开关。
class StRegexLibraryPage extends StatelessWidget {
  const StRegexLibraryPage({super.key});

  @override
  Widget build(BuildContext context) {
    final assistants = context
        .watch<AssistantProvider>()
        .assistants
        .where((a) => a.regexRules.isNotEmpty)
        .toList(growable: false);

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Lucide.ArrowLeft),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: const Text('正则'),
        actions: <Widget>[
          IconButton(
            tooltip: '导入正则 JSON',
            icon: const Icon(Lucide.Download),
            onPressed: () => _pickStFiles(context, wantPreset: false),
          ),
        ],
      ),
      body: assistants.isEmpty
          ? _EmptyHint(
              icon: Lucide.Code,
              title: '还没有正则规则',
              body:
                  '点右上角导入酒馆正则扩展的导出 JSON，会追加到当前助手。\n'
                  '导入角色卡时，同一批文件里的正则也会自动挂上去。',
              actionLabel: '导入正则',
              onAction: () => _pickStFiles(context, wantPreset: false),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
              children: <Widget>[
                for (final assistant in assistants)
                  _AssistantRegexGroup(assistant: assistant),
              ],
            ),
    );
  }
}

class _AssistantRegexGroup extends StatelessWidget {
  const _AssistantRegexGroup({required this.assistant});

  final Assistant assistant;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(14),
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 4),
            child: Text(
              '${assistant.name} · ${assistant.regexRules.length} 条',
              style: TextStyle(
                color: cs.onSurface,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          for (final rule in assistant.regexRules)
            _RegexRow(assistant: assistant, rule: rule),
        ],
      ),
    );
  }
}

class _RegexRow extends StatelessWidget {
  const _RegexRow({required this.assistant, required this.rule});

  final Assistant assistant;
  final AssistantRegex rule;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final secondary = Theme.of(context).colorScheme.onSurfaceVariant;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () async {
        final provider = context.read<AssistantProvider>();
        final updated = <AssistantRegex>[
          for (final item in assistant.regexRules)
            if (item.id == rule.id)
              item.copyWith(enabled: !item.enabled)
            else
              item,
        ];
        await provider.updateAssistant(assistant.copyWith(regexRules: updated));
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
        child: Row(
          children: <Widget>[
            Icon(
              rule.enabled ? Lucide.CheckCircle : Lucide.XCircle,
              size: 18,
              color: rule.enabled ? cs.primary : secondary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    rule.name.isEmpty ? '未命名规则' : rule.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: cs.onSurface, fontSize: 13),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    rule.pattern,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: secondary,
                      fontSize: 11,
                      fontFamily: 'monospace',
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint({
    required this.icon,
    required this.title,
    required this.body,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String body;
  final String? actionLabel;
  final Future<void> Function()? onAction;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final secondary = Theme.of(context).colorScheme.onSurfaceVariant;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 42, color: secondary),
            const SizedBox(height: 12),
            Text(
              title,
              style: TextStyle(
                color: cs.onSurface,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              body,
              textAlign: TextAlign.center,
              style: TextStyle(color: secondary, fontSize: 12, height: 1.5),
            ),
            if (actionLabel != null && onAction != null) ...<Widget>[
              const SizedBox(height: 18),
              FilledButton.tonal(
                onPressed: () => onAction!(),
                child: Text(actionLabel!),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Picks one or more SillyTavern JSON files and applies them to the current
/// assistant. Presets land in `Assistant.stCard`, regex bundles are appended to
/// its rule list — matching where the card-import path already puts them.
Future<void> _pickStFiles(
  BuildContext context, {
  required bool wantPreset,
}) async {
  final provider = context.read<AssistantProvider>();
  final messenger = ScaffoldMessenger.of(context);

  void toast(String message) {
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  // Let the user pick the target instead of silently using whatever happens to
  // be selected — with several assistants, "current" is rarely the intended one.
  final assistant = await _pickTargetAssistant(context, provider);
  if (assistant == null) return;

  final result = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: const <String>['json'],
    allowMultiple: true,
    withData: true,
  );
  if (result == null || result.files.isEmpty) return;

  const service = StImportService();
  var applied = 0;
  final problems = <String>[];

  for (final file in result.files) {
    final bytes = file.bytes;
    if (bytes == null) {
      problems.add('${file.name}：读不到内容');
      continue;
    }
    final plan = service.plan(bytes, fileName: file.name);
    if (!plan.ok) {
      problems.add('${file.name}：${plan.error}');
      continue;
    }
    if (wantPreset) {
      if (plan.kind != StArtifactKind.preset || plan.preset == null) {
        problems.add('${file.name}：不是预设文件');
        continue;
      }
      // Presets go into the global pool instead of being welded to whichever
      // assistant happened to be selected.
      await StPresetStore.instance.add(
        StPresetEntry(
          id: '${DateTime.now().microsecondsSinceEpoch}_${plan.preset!.name}',
          name: plan.preset!.name,
          preset: plan.preset!,
        ),
      );
      applied++;
    } else {
      if (plan.kind != StArtifactKind.regexScripts) {
        problems.add('${file.name}：不是正则脚本文件');
        continue;
      }
      final outcome = await StImportCommitter.appendRegexToAssistant(
        assistantProvider: provider,
        assistantId: assistant.id,
        scripts: plan.regexScripts,
      );
      if (outcome.errors.isEmpty) {
        applied++;
      } else {
        problems.addAll(outcome.errors);
      }
    }
  }

  if (applied > 0) {
    toast('已导入 $applied 个文件到「${assistant.name}」');
  }
  if (problems.isNotEmpty) {
    toast(problems.first);
  }
}

/// Bottom sheet that asks which assistant a preset / regex bundle belongs to.
Future<Assistant?> _pickTargetAssistant(
  BuildContext context,
  AssistantProvider provider,
) {
  final all = provider.assistants;
  if (all.isEmpty) return Future<Assistant?>.value();
  final current = provider.currentAssistant;

  return showModalBottomSheet<Assistant>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) {
      final cs = Theme.of(sheetContext).colorScheme;
      final secondary = cs.onSurfaceVariant;
      return Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.6,
        ),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHigh,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '应用到哪个助手',
                      style: TextStyle(
                        color: cs.onSurface,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Lucide.CircleX, size: 20),
                    onPressed: () => Navigator.of(sheetContext).maybePop(),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
                itemCount: all.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final a = all[index];
                  final isCurrent = a.id == current?.id;
                  final hasCard = a.stCard != null;
                  return InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => Navigator.of(sheetContext).pop(a),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  a.name.isEmpty ? '未命名助手' : a.name,
                                  style: TextStyle(
                                    color: cs.onSurface,
                                    fontSize: 14,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  hasCard ? '已导入角色卡' : '没有角色卡（预设无法挂载）',
                                  style: TextStyle(
                                    color: hasCard ? secondary : cs.error,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (isCurrent)
                            Text(
                              '当前',
                              style: TextStyle(color: cs.primary, fontSize: 12),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      );
    },
  );
}
