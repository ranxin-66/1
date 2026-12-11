import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:sillytavern_core/sillytavern_core.dart';
import 'package:provider/provider.dart';

import '../../../core/models/assistant.dart';
import '../../../core/providers/assistant_provider.dart';
import '../../../core/providers/tag_provider.dart';
import '../../../icons/lucide_adapter.dart';
import '../../../shared/widgets/action_sheet.dart';
import '../../../shared/widgets/snackbar.dart';
import '../../assistant/st_import_launcher.dart';
import '../../home/controllers/chat_actions.dart';
import '../../home/widgets/assistant_avatar.dart';
import '../../home/widgets/assistant_entry_actions.dart';

/// Card shelf: every assistant that was imported from a SillyTavern card.
///
/// Import used to live only inside assistant settings, so finding "the card I
/// just imported" meant digging through a settings list. This page lists them
/// as a SillyTavern-style wall of cards, keeps the import flow one tap away and
/// makes switching a one-tap action.
class StCharacterLibraryPage extends StatefulWidget {
  const StCharacterLibraryPage({super.key});

  @override
  State<StCharacterLibraryPage> createState() => _StCharacterLibraryPageState();
}

/// Ordering options of the wall. "最新" needs no timestamp: imports append to
/// the assistant list, so reversing the provider order puts new cards first.
enum _CardSort { recent, name }

class _StCharacterLibraryPageState extends State<StCharacterLibraryPage> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  _CardSort _sort = _CardSort.recent;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  /// Same picker the assistant settings page uses: one dialog for cards (PNG /
  /// JSON), world info, presets and regex bundles. It reports its own result.
  Future<void> _importCards() async {
    await pickAndImportSillyTavern(context);
  }

  /// The switch this page always performed: make the card the current
  /// assistant, then leave the settings stack so chat shows it.
  Future<void> _select(Assistant card) async {
    final provider = context.read<AssistantProvider>();
    await provider.setCurrentAssistant(card.id);
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  Future<void> _delete(Assistant card) async {
    final provider = context.read<AssistantProvider>();
    final tagProvider = context.read<TagProvider>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除角色卡'),
        content: Text('「${card.name}」和它的聊天记录会一起删除，这个操作不能撤销。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;

    // Deleting implies stopping: an in-flight generation for one of this
    // assistant's conversations must not keep running on a deleted row.
    await ChatActions.cancelActiveGenerationsForAssistant(card.id);
    if (!mounted) return;
    final ok = await provider.deleteAssistant(card.id);
    if (!mounted) return;
    if (!ok) {
      showAppSnackBar(
        context,
        message: '至少要保留一个助手',
        type: NotificationType.warning,
      );
      return;
    }
    try {
      await tagProvider.unassignAssistant(card.id);
    } catch (_) {}
  }

  Future<void> _showActions(Assistant card) async {
    final provider = context.read<AssistantProvider>();
    final selected = provider.currentAssistantId == card.id;
    await showMobileActionSheet(
      context,
      title: card.name.trim().isEmpty ? '未命名' : card.name.trim(),
      items: <ActionSheetItem>[
        ActionSheetItem(
          icon: Lucide.Check,
          label: '使用',
          subtitle: selected ? '当前正在使用' : null,
          checked: selected,
          onTap: () => _select(card),
        ),
        ActionSheetItem(
          icon: Lucide.Pencil,
          label: '查看详情',
          subtitle: '${_cardGreetingLabel(card)} · ${_shortDescription(card)}',
          onTap: () => _showCardDetail(card),
        ),
        ActionSheetItem(
          icon: Lucide.Download,
          label: '导出卡（PNG）',
          subtitle: '把这张卡连同立绘写回酒馆能读的 PNG',
          onTap: () => _exportCard(card),
        ),
        ActionSheetItem(
          icon: Lucide.Trash2,
          label: '删除',
          destructive: true,
          startsGroup: true,
          onTap: () => _delete(card),
        ),
      ],
    );
  }

  /// Read-only card sheet. It keeps the card description and greeting count
  /// that the old list tile printed, without shrinking the grid tile; the full
  /// editor is still one tap away.
  Future<void> _showCardDetail(Assistant card) async {
    final cs = Theme.of(context).colorScheme;
    final name = card.name.trim().isEmpty ? '未命名' : card.name.trim();
    final description = _fullDescription(card);
    final meta = '${_modelLabel(card)} · ${_cardGreetingLabel(card)}';

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: cs.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        final sheetCs = Theme.of(sheetContext).colorScheme;
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.8,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: sheetCs.onSurface.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: <Widget>[
                      AssistantAvatar(
                        assistant: card,
                        fallbackName: name,
                        size: 48,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: sheetCs.onSurface,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              meta,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: sheetCs.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text(
                    '角色描述',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: sheetCs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    description,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.6,
                      color: sheetCs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 18),
                  OutlinedButton.icon(
                    onPressed: () {
                      Navigator.of(sheetContext).pop();
                      AssistantEntryActions.openAssistantSettings(
                        context,
                        card.id,
                      );
                    },
                    icon: const Icon(Lucide.Pencil, size: 16),
                    label: const Text('打开助手设置'),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  List<Assistant> _visibleCards(List<Assistant> source) {
    final query = _query.trim().toLowerCase();
    final filtered = <Assistant>[
      for (final card in source)
        if (query.isEmpty || card.name.toLowerCase().contains(query)) card,
    ];
    if (_sort == _CardSort.name) {
      filtered.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
      return filtered;
    }
    return filtered.reversed.toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<AssistantProvider>();
    final cs = Theme.of(context).colorScheme;
    final allCards = provider.assistants
        .where((a) => a.stCard != null)
        .toList(growable: false);
    final cards = _visibleCards(allCards);
    final currentId = provider.currentAssistantId;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Lucide.ArrowLeft),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: const Text('角色卡'),
        actions: <Widget>[
          IconButton(
            tooltip: '导入角色卡',
            icon: const Icon(Lucide.Import2),
            onPressed: _importCards,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: _searchController,
                      textInputAction: TextInputAction.search,
                      style: TextStyle(fontSize: 13, color: cs.onSurface),
                      onChanged: (value) => setState(() => _query = value),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: '搜索角色卡',
                        hintStyle: TextStyle(
                          fontSize: 13,
                          color: cs.onSurfaceVariant,
                        ),
                        prefixIcon: Icon(
                          Icons.search,
                          size: 18,
                          color: cs.onSurfaceVariant,
                        ),
                        prefixIconConstraints: const BoxConstraints(
                          minWidth: 34,
                          minHeight: 34,
                        ),
                        suffixIcon: _query.isEmpty
                            ? null
                            : IconButton(
                                tooltip: '清除',
                                icon: Icon(
                                  Icons.close,
                                  size: 16,
                                  color: cs.onSurfaceVariant,
                                ),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 32,
                                  minHeight: 32,
                                ),
                                onPressed: () {
                                  _searchController.clear();
                                  setState(() => _query = '');
                                },
                              ),
                        filled: true,
                        fillColor: cs.surfaceContainerHighest.withValues(
                          alpha: 0.5,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 10,
                          horizontal: 4,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _SortToggle(
                    value: _sort,
                    onChanged: (mode) => setState(() => _sort = mode),
                  ),
                ],
              ),
            ),
            Expanded(
              child: allCards.isEmpty
                  ? _EmptyLibrary(onImport: _importCards)
                  : cards.isEmpty
                  ? const _NoSearchResult()
                  : GridView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 6, 12, 32),
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 170,
                            mainAxisSpacing: 10,
                            crossAxisSpacing: 10,
                            childAspectRatio: 0.72,
                          ),
                      itemCount: cards.length,
                      itemBuilder: (context, index) {
                        final card = cards[index];
                        return _CardTile(
                          assistant: card,
                          selected: card.id == currentId,
                          onTap: () => _select(card),
                          onMenu: () => _showActions(card),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
  /// Writes the card back out as a Tavern-readable PNG.
  ///
  /// The card JSON lives in the `chara` (V2) and `ccv3` (V3) text chunks; the
  /// picture is the one the importer saved for the avatar. Without a picture
  /// there is nothing to wrap, so the action explains that instead of writing a
  /// broken file.
  Future<void> _exportCard(Assistant card) async {
    final payload = card.stCard;
    if (payload == null) {
      showAppSnackBar(context, message: '这张卡不是从酒馆导入的', type: NotificationType.info);
      return;
    }
    Uint8List? baseBytes;
    final avatar = card.avatar ?? '';
    if (avatar.isNotEmpty && !avatar.startsWith('http') && !avatar.startsWith('data:')) {
      final file = File(avatar);
      if (file.existsSync()) {
        try {
          baseBytes = await file.readAsBytes();
        } catch (_) {
          baseBytes = null;
        }
      }
    }
    if (baseBytes == null) {
      showAppSnackBar(
        context,
        message: '这张卡没有原始立绘（旧版导入的卡重导一次即可）',
        type: NotificationType.warning,
      );
      return;
    }
    try {
      final rawCard = payload['card'] is Map
          ? Map<String, Object?>.from(payload['card'] as Map)
          : Map<String, Object?>.from(payload);
      final parsed = CharaCard.fromJson(rawCard);
      final v2 = base64Encode(utf8.encode(jsonEncode(parsed.toJson())));
      final v3 = base64Encode(
        utf8.encode(jsonEncode(parsed.toJson(asV3: true))),
      );
      final bytes = writeTextChunks(
        baseBytes,
        <String, String>{'chara': v2, 'ccv3': v3},
        asITXt: const <String>{'ccv3'},
      );
      final name = card.name.trim().isEmpty ? 'character' : card.name.trim();
      final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      final path = await FilePicker.platform.saveFile(
        fileName: '$safe.png',
        type: FileType.custom,
        allowedExtensions: const <String>['png'],
        bytes: bytes,
      );
      if (path == null) return;
      // Some platforms honour `bytes`, others only return a path.
      final target = File(path);
      if (!target.existsSync() || target.lengthSync() != bytes.length) {
        await target.writeAsBytes(bytes, flush: true);
      }
      if (!mounted) return;
      showAppSnackBar(
        context,
        message: '已导出 $safe.png',
        type: NotificationType.success,
      );
    } catch (error) {
      if (!mounted) return;
      showAppSnackBar(
        context,
        message: '导出失败：$error',
        type: NotificationType.error,
      );
    }
  }

}

/// 最新 / 名称 switch that sits next to the search field.
class _SortToggle extends StatelessWidget {
  const _SortToggle({required this.value, required this.onChanged});

  final _CardSort value;
  final ValueChanged<_CardSort> onChanged;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    Widget segment(String label, _CardSort mode) {
      final active = value == mode;
      return GestureDetector(
        onTap: () => onChanged(mode),
        behavior: HitTestBehavior.opaque,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: active
                ? cs.primary.withValues(alpha: 0.16)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
              color: active ? cs.primary : cs.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          segment('最新', _CardSort.recent),
          segment('名称', _CardSort.name),
        ],
      ),
    );
  }
}

class _CardTile extends StatelessWidget {
  const _CardTile({
    required this.assistant,
    required this.selected,
    required this.onTap,
    required this.onMenu,
  });

  final Assistant assistant;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onMenu;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final name = assistant.name.trim().isEmpty
        ? '未命名'
        : assistant.name.trim();
    final subtitle = _modelLabel(assistant);

    return Container(
      decoration: BoxDecoration(
        color: selected
            ? cs.primary.withValues(alpha: 0.14)
            : cs.surfaceContainerHighest.withValues(alpha: isDark ? 0.32 : 0.46),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: selected
              ? cs.primary.withValues(alpha: 0.7)
              : cs.outlineVariant.withValues(alpha: 0.5),
          width: selected ? 1.6 : 1,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(13),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            onLongPress: onMenu,
            child: Stack(
              children: <Widget>[
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          // Square avatar area; the shared avatar widget draws a
                          // circle inside it (AvatarImage always clips oval), so
                          // keep a small inset to avoid flat clipped edges.
                          final boxSize = math.min(
                            constraints.maxWidth,
                            constraints.maxHeight,
                          );
                          final avatarSize = boxSize > 20
                              ? boxSize - 10
                              : boxSize;
                          return DecoratedBox(
                            decoration: BoxDecoration(
                              color: cs.primary.withValues(
                                alpha: isDark ? 0.18 : 0.08,
                              ),
                            ),
                            child: Center(
                              child: AssistantAvatar(
                                assistant: assistant,
                                fallbackName: name,
                                size: avatarSize,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 5, 8, 7),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: cs.onSurface,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10.5,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (selected)
                  Positioned(
                    top: 6,
                    left: 6,
                    child: Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: cs.primary,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: Icon(Lucide.Check, size: 12, color: cs.onPrimary),
                    ),
                  ),
                Positioned(
                  top: 2,
                  right: 2,
                  child: IconButton(
                    tooltip: '更多操作',
                    icon: Icon(
                      Lucide.Ellipsis,
                      size: 16,
                      color: cs.onSurfaceVariant,
                    ),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 30,
                      minHeight: 30,
                    ),
                    onPressed: onMenu,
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

class _EmptyLibrary extends StatelessWidget {
  const _EmptyLibrary({required this.onImport});

  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: cs.primary.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: Icon(Lucide.Library, size: 28, color: cs.primary),
            ),
            const SizedBox(height: 14),
            Text(
              '还没有角色卡',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: cs.onSurface,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '从酒馆导出的 PNG 或 JSON 卡都可以导入',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onImport,
              icon: const Icon(Lucide.Import2, size: 16),
              label: const Text('导入角色卡'),
            ),
          ],
        ),
      ),
    );
  }
}

class _NoSearchResult extends StatelessWidget {
  const _NoSearchResult();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Lucide.SearchX, size: 26, color: cs.onSurfaceVariant),
          const SizedBox(height: 8),
          Text(
            '没有匹配的角色卡',
            style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

String _modelLabel(Assistant assistant) {
  final modelId = (assistant.chatModelId ?? '').trim();
  if (modelId.isNotEmpty) return modelId;
  final providerId = (assistant.chatModelProvider ?? '').trim();
  if (providerId.isNotEmpty) return providerId;
  return '酒馆角色卡';
}

Map<String, dynamic> _cardPayload(Assistant assistant) {
  final payload = assistant.stCard;
  if (payload == null) return const <String, dynamic>{};
  final raw = payload['card'];
  if (raw is Map) return raw.cast<String, dynamic>();
  return payload;
}

String _cardGreetingLabel(Assistant assistant) {
  final card = _cardPayload(assistant);
  final first = (card['first_mes'] ?? '').toString().trim();
  final alternates = card['alternate_greetings'];
  var count = first.isEmpty ? 0 : 1;
  if (alternates is List) {
    count += alternates
        .map((e) => e.toString().trim())
        .where((e) => e.isNotEmpty)
        .length;
  }
  return count > 1 ? '$count 条开场白' : '单一开场白';
}

String _fullDescription(Assistant assistant) {
  final card = _cardPayload(assistant);
  final text = (card['description'] ?? assistant.systemPrompt).toString().trim();
  return text.isEmpty ? '（没有描述）' : text;
}

String _shortDescription(Assistant assistant) {
  final source = _fullDescription(assistant).replaceAll(RegExp(r'\s+'), ' ');
  final chars = source.characters;
  if (chars.length <= 48) return source;
  return '${chars.take(48).toString()}…';
}
