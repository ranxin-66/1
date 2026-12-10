import 'assistant.dart';

/// Prompt overrides owned by a conversation, persisted in its Drift extras.
class ConversationPromptSettings {
  static const systemPromptKey = 'prompt.system';
  static const instructionIdsKey = 'prompt.instructionIds';
  static const worldBookIdsKey = 'prompt.worldBookIds';

  /// Group-chat roster. When non-empty the conversation is a group chat and the
  /// speaker rotates through these assistants.
  static const groupAssistantIdsKey = 'group.assistantIds';

  /// Message id → assistant id, so each bubble can show who said it.
  static const groupSpeakersKey = 'group.speakers';

  /// How many turns have been produced, to know whose turn is next.
  static const groupTurnKey = 'group.turn';

  /// Members that stay in the roster but never get the turn.
  static const groupMutedKey = 'group.muted';

  /// `sequential` (default) or `random`.
  static const groupOrderKey = 'group.order';

  final String systemPrompt;
  final List<String> instructionIds;
  final List<String> worldBookIds;
  final List<String> groupAssistantIds;
  final List<String> groupMutedIds;

  /// `sequential` walks the roster in order; `random` picks a fresh speaker
  /// each turn (avoids the same member answering twice in a row).
  final String groupOrder;

  const ConversationPromptSettings({
    this.systemPrompt = '',
    this.instructionIds = const [],
    this.worldBookIds = const [],
    this.groupAssistantIds = const [],
    this.groupMutedIds = const [],
    this.groupOrder = 'sequential',
  });

  bool get groupIsRandom => groupOrder == 'random';

  /// Roster minus muted members — who can actually speak.
  List<String> get speakingGroupIds =>
      groupAssistantIds.where((id) => !groupMutedIds.contains(id)).toList();

  bool get isGroupChat => groupAssistantIds.length > 1;

  factory ConversationPromptSettings.fromExtras(Map<String, dynamic> extras) {
    List<String> ids(String key) {
      final raw = extras[key];
      return raw is List ? raw.whereType<String>().toSet().toList() : const [];
    }

    return ConversationPromptSettings(
      systemPrompt: extras[systemPromptKey] is String
          ? extras[systemPromptKey] as String
          : '',
      instructionIds: ids(instructionIdsKey),
      worldBookIds: ids(worldBookIdsKey),
      groupAssistantIds: ids(groupAssistantIdsKey),
      groupMutedIds: ids(groupMutedKey),
      groupOrder: (extras[groupOrderKey] as String?) == 'random'
          ? 'random'
          : 'sequential',
    );
  }

  String effectiveSystemPrompt(Assistant? assistant) =>
      assistant?.allowConversationSystemPrompt == true &&
          systemPrompt.trim().isNotEmpty
      ? systemPrompt
      : assistant?.systemPrompt ?? '';

  Map<String, dynamic> applyTo(Map<String, dynamic> extras) {
    final next = Map<String, dynamic>.from(extras);
    for (final key in [
      systemPromptKey,
      instructionIdsKey,
      worldBookIdsKey,
      groupAssistantIdsKey,
      groupMutedKey,
      groupOrderKey,
    ]) {
      next.remove(key);
    }
    if (systemPrompt.isNotEmpty) next[systemPromptKey] = systemPrompt;
    if (instructionIds.isNotEmpty) {
      next[instructionIdsKey] = List<String>.from(instructionIds);
    }
    if (worldBookIds.isNotEmpty) {
      next[worldBookIdsKey] = List<String>.from(worldBookIds);
    }
    return next;
  }
}
