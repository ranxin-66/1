import 'package:flutter/material.dart';

import '../../../icons/lucide_adapter.dart';

/// Lets the user pick which opening line a freshly created chat starts with.
///
/// SillyTavern cards usually ship one `first_mes` plus a handful of
/// `alternate_greetings`; which one you start from changes the whole scene, so
/// the choice belongs at the start of the chat rather than buried in settings.
///
/// Returns the chosen greeting, or null when the sheet is dismissed.
Future<String?> showStGreetingSheet(
  BuildContext context,
  List<String> greetings, {
  int? currentIndex,
}) {
  if (greetings.isEmpty) return Future<String?>.value();
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => _StGreetingSheet(
      greetings: greetings,
      currentIndex: currentIndex,
    ),
  );
}

class _StGreetingSheet extends StatelessWidget {
  const _StGreetingSheet({required this.greetings, this.currentIndex});

  final List<String> greetings;
  final int? currentIndex;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final secondary = cs.onSurfaceVariant;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.7;

    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 12, 6),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '选择开场白',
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
          Flexible(
            child: ListView.separated(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
              itemCount: greetings.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final isCurrent = currentIndex == index;
                return InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => Navigator.of(context).pop(greetings[index]),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                    decoration: BoxDecoration(
                      color: isCurrent
                          ? cs.primary.withValues(alpha: 0.18)
                          : cs.surfaceContainerHighest.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(14),
                      border: isCurrent
                          ? Border.all(color: cs.primary.withValues(alpha: 0.5))
                          : null,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        SizedBox(
                          width: 18,
                          child: Text(
                            '${index + 1}',
                            style: TextStyle(
                              color: isCurrent ? cs.primary : secondary,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            greetings[index],
                            maxLines: 5,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: cs.onSurface,
                              fontSize: 13,
                              height: 1.45,
                            ),
                          ),
                        ),
                        if (isCurrent) ...<Widget>[
                          const SizedBox(width: 8),
                          Text(
                            '当前',
                            style: TextStyle(color: cs.primary, fontSize: 12),
                          ),
                        ],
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
  }
}
