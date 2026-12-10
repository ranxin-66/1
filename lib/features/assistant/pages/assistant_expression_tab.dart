import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../../core/services/sillytavern/st_expressions.dart';

/// Assign one image per emotion for this assistant.
///
/// SillyTavern's Expressions extension ships these images inside the character
/// folder; Kelivo cards do not carry them, so the user points at their own files.
/// The renderer then swaps the portrait based on the reply's tone.
class AssistantExpressionTab extends StatefulWidget {
  const AssistantExpressionTab({super.key, required this.assistantId});

  final String assistantId;

  @override
  State<AssistantExpressionTab> createState() => _AssistantExpressionTabState();
}

class _AssistantExpressionTabState extends State<AssistantExpressionTab> {
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    await StExpressionStore.instance.load();
    if (!mounted) return;
    setState(() => _loading = false);
  }

  static const Map<StEmotion, String> _labels = <StEmotion, String>{
    StEmotion.joy: '开心',
    StEmotion.anger: '生气',
    StEmotion.sadness: '难过',
    StEmotion.fear: '害怕',
    StEmotion.surprise: '惊讶',
    StEmotion.disgust: '厌恶',
    StEmotion.neutral: '平静',
  };

  Future<void> _pick(StEmotion emotion) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.image,
      allowMultiple: false,
    );
    if (result == null || result.files.isEmpty) return;
    final path = result.files.first.path;
    if (path == null) return;
    await StExpressionStore.instance.setEmotion(
      widget.assistantId,
      emotion,
      path,
    );
    await _reload();
  }

  Future<void> _importFolder() async {
    final folder = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择立绘文件夹',
    );
    if (folder == null) return;
    final count = await StExpressionStore.instance.importFolder(
      widget.assistantId,
      folder,
    );
    await _reload();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          count == 0 ? '这个文件夹里没有能识别的表情图（joy/anger/难过…）' : '已识别 $count 种表情',
        ),
      ),
    );
  }

  Future<void> _clear(StEmotion emotion) async {
    await StExpressionStore.instance.setEmotion(
      widget.assistantId,
      emotion,
      null,
    );
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final map = StExpressionStore.instance.forAssistant(widget.assistantId);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: <Widget>[
        Text(
          '给每种情绪指定一张图。回复里出现对应情绪的词时，图会显示在消息旁边。\n'
          '这是外观提示，猜不出情绪就沿用上一张，不影响生成。',
          style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12, height: 1.5),
        ),
        const SizedBox(height: 12),
        _folderCard(cs),
        const SizedBox(height: 16),
        _displayCard(cs),
        const SizedBox(height: 16),
        for (final emotion in StEmotion.values)
          _row(emotion, map[emotion.name], cs),
      ],
    );
  }

  Widget _row(StEmotion emotion, String? path, ColorScheme cs) {
    final hasImage = path != null && path.isNotEmpty && File(path).existsSync();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _pick(emotion),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: <Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 48,
                  height: 48,
                  child: hasImage
                      ? Image.file(File(path!), fit: BoxFit.cover)
                      : ColoredBox(
                          color: cs.surfaceContainerHigh,
                          child: Icon(
                            Icons.image_outlined,
                            size: 20,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      _labels[emotion] ?? emotion.name,
                      style: TextStyle(color: cs.onSurface, fontSize: 14),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hasImage ? '已设置' : '点一下选图',
                      style: TextStyle(
                        color: cs.onSurfaceVariant,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              if (hasImage)
                IconButton(
                  icon: Icon(Icons.close, size: 18, color: cs.error),
                  onPressed: () => _clear(emotion),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _folderCard(ColorScheme cs) {
    final folder = StExpressionStore.instance.folderFor(widget.assistantId);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: _importFolder,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: cs.primaryContainer.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: <Widget>[
            Icon(Icons.folder_open, size: 20, color: cs.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '从文件夹自动识别',
                    style: TextStyle(color: cs.onSurface, fontSize: 14),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    folder == null
                        ? '酒馆的表情图放在 expressions/<角色>/ 里，选一次整个文件夹搞定'
                        : folder,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: cs.onSurfaceVariant, fontSize: 11),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: cs.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  Widget _displayCard(ColorScheme cs) {
    final store = StExpressionStore.instance;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                '立绘大小',
                style: TextStyle(color: cs.onSurface, fontSize: 13),
              ),
              const Spacer(),
              Text(
                '${store.portraitSize.round()} px',
                style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12),
              ),
            ],
          ),
          Slider(
            value: store.portraitSize.clamp(32.0, 160.0).toDouble(),
            min: 32,
            max: 160,
            divisions: 32,
            onChanged: (value) async {
              await store.setPortraitSize(value);
              if (mounted) setState(() {});
            },
          ),
          const SizedBox(height: 2),
          Text(
            '位置',
            style: TextStyle(color: cs.onSurface, fontSize: 13),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            children: <Widget>[
              for (final entry in const <String, String>{
                'topRight': '右上',
                'left': '左侧',
                'bottomLeft': '左下',
              }.entries)
                ChoiceChip(
                  label: Text(entry.value),
                  selected: store.portraitPosition == entry.key,
                  onSelected: (_) async {
                    await store.setPortraitPosition(entry.key);
                    if (mounted) setState(() {});
                  },
                ),
            ],
          ),
          const SizedBox(height: 6),
        ],
      ),
    );
  }
}
