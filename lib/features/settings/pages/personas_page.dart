import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../../core/models/user_persona.dart';
import '../../../core/providers/user_provider.dart';
import '../../../icons/lucide_adapter.dart';
import '../../../theme/app_font_weights.dart';

/// Manage the identities the model is told it is talking to.
///
/// Mirrors SillyTavern's persona list: several named identities, each with a
/// description that lands in the prompt as the persona block, and one selected
/// at a time.
class PersonasPage extends StatelessWidget {
  const PersonasPage({super.key});

  @override
  Widget build(BuildContext context) {
    final user = context.watch<UserProvider>();
    final personas = user.personas;
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Lucide.ArrowLeft),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: const Text('人设'),
        actions: <Widget>[
          IconButton(
            tooltip: '新建人设',
            icon: const Icon(Lucide.Plus),
            onPressed: () => _edit(context, user, null),
          ),
        ],
      ),
      body: personas.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      Icons.person_outline,
                      size: 42,
                      color: cs.onSurfaceVariant,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '还没有人设',
                      style: TextStyle(
                        color: cs.onSurface,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '人设决定模型眼里「你是谁」：名字进 {{user}}，描述进人设块。\n'
                      '建一个人设后，导入的角色卡会自动用上它。',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: cs.onSurfaceVariant,
                        fontSize: 12,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 18),
                    FilledButton.tonal(
                      onPressed: () => _edit(context, user, null),
                      child: const Text('新建人设'),
                    ),
                  ],
                ),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
              itemCount: personas.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final persona = personas[index];
                final selected = user.selectedPersona?.id == persona.id;
                return InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => user.selectPersona(persona.id),
                  onLongPress: () => _edit(context, user, persona),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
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
                                persona.name.isEmpty ? '未命名人设' : persona.name,
                                style: TextStyle(
                                  color: cs.onSurface,
                                  fontSize: 15,
                                  fontWeight: AppFontWeights.semibold,
                                ),
                              ),
                              if (persona.description.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  persona.description,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: cs.onSurfaceVariant,
                                    fontSize: 12,
                                    height: 1.4,
                                  ),
                                ),
                              ],
                              if (selected) ...[
                                const SizedBox(height: 6),
                                Text(
                                  '当前使用中',
                                  style: TextStyle(
                                    color: cs.primary,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: '编辑',
                          icon: Icon(
                            Lucide.Pencil,
                            size: 18,
                            color: cs.onSurfaceVariant,
                          ),
                          onPressed: () => _edit(context, user, persona),
                        ),
                        IconButton(
                          tooltip: '删除',
                          icon: Icon(Icons.delete_outline, size: 18, color: cs.error),
                          onPressed: () => _confirmDelete(context, user, persona),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
      floatingActionButton: personas.isEmpty
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _edit(context, user, null),
              icon: const Icon(Lucide.Plus, size: 18),
              label: const Text('新建人设'),
            ),
    );
  }

  Future<void> _confirmDelete(
    BuildContext context,
    UserProvider user,
    UserPersona persona,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除人设'),
        content: Text('「${persona.name}」将被删除，聊天记录不受影响。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              '删除',
              style: TextStyle(color: Theme.of(ctx).colorScheme.error),
            ),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await user.deletePersona(persona.id);
    }
  }

  Future<void> _edit(
    BuildContext context,
    UserProvider user,
    UserPersona? existing,
  ) async {
    final result = await showDialog<({String name, String description})>(
      context: context,
      builder: (_) => _PersonaEditor(persona: existing),
    );
    if (result == null) return;
    final persona = (existing ??
            UserPersona(id: const Uuid().v4(), name: '', description: ''))
        .copyWith(name: result.name, description: result.description);
    await user.upsertPersona(persona);
    if (existing == null) {
      await user.selectPersona(persona.id);
    }
  }
}

class _PersonaEditor extends StatefulWidget {
  const _PersonaEditor({this.persona});

  final UserPersona? persona;

  @override
  State<_PersonaEditor> createState() => _PersonaEditorState();
}

class _PersonaEditorState extends State<_PersonaEditor> {
  late final TextEditingController _name;
  late final TextEditingController _description;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.persona?.name ?? '');
    _description = TextEditingController(
      text: widget.persona?.description ?? '',
    );
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.persona == null ? '新建人设' : '编辑人设'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            TextField(
              controller: _name,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '名字',
                helperText: '会替换提示词里的 {{user}}',
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _description,
              minLines: 4,
              maxLines: 8,
              decoration: const InputDecoration(
                labelText: '描述',
                alignLabelWithHint: true,
                helperText: '写你是谁：身份、外貌、习惯。留空则不注入',
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            final name = _name.text.trim();
            if (name.isEmpty) return;
            Navigator.of(context).pop((
              name: name,
              description: _description.text.trim(),
            ));
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}
