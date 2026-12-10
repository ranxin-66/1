class InstructionInjection {
  final String id;
  final String title;
  final String prompt;
  final String group;

  /// Where the block lands, mirroring SillyTavern's Author's Note.
  ///
  /// `0` keeps the original behaviour (appended to the system prompt). A value
  /// above `0` injects it `depth` messages above the end of the chat, which is
  /// what makes a note feel like a live instruction instead of a preamble.
  final int depth;

  /// `system` | `user` | `assistant` — the role used when [depth] > 0.
  final String role;

  const InstructionInjection({
    required this.id,
    required this.title,
    required this.prompt,
    this.group = '',
    this.depth = 0,
    this.role = 'system',
  });

  bool get isAtDepth => depth > 0;

  InstructionInjection copyWith({
    String? id,
    String? title,
    String? prompt,
    String? group,
    int? depth,
    String? role,
  }) {
    return InstructionInjection(
      id: id ?? this.id,
      title: title ?? this.title,
      prompt: prompt ?? this.prompt,
      group: group ?? this.group,
      depth: depth ?? this.depth,
      role: role ?? this.role,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'prompt': prompt,
    'group': group,
    'depth': depth,
    'role': role,
  };

  static InstructionInjection fromJson(Map<String, dynamic> json) =>
      InstructionInjection(
        id: (json['id'] as String?) ?? '',
        title: (json['title'] as String?) ?? '',
        prompt: (json['prompt'] as String?) ?? '',
        group: (json['group'] as String?) ?? '',
        depth: ((json['depth'] as int?) ?? 0).clamp(0, 200),
        role: (json['role'] as String?) ?? 'system',
      );
}
