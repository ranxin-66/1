import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../../core/providers/assistant_provider.dart';
import '../../core/providers/world_book_provider.dart';
import '../../core/services/sillytavern/st_import_committer.dart';
import '../../shared/widgets/snackbar.dart';

/// Entry point for importing SillyTavern artifacts.
///
/// Accepts character cards (`.png` and `.json`), world info exports, generation
/// presets, regex script bundles and 酒馆助手 variable exports in one picker —
/// the file type is sniffed from the bytes, so the user does not have to know
/// which kind of file they are holding.
///
/// Returns the outcome so a caller can show a detailed sheet; when [context] is
/// gone by the time the import finishes, the outcome is returned anyway.
Future<StImportOutcome?> pickAndImportSillyTavern(
  BuildContext context, {
  bool showToast = true,
}) async {
  final assistantProvider = context.read<AssistantProvider>();
  final worldBookProvider = context.read<WorldBookProvider>();

  final picked = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: const <String>['png', 'json', 'txt'],
    allowMultiple: true,
    withData: true,
  );
  if (picked == null || picked.files.isEmpty) return null;

  final files = <({String fileName, Uint8List bytes})>[];
  for (final file in picked.files) {
    final bytes = file.bytes;
    if (bytes == null || bytes.isEmpty) continue;
    files.add((fileName: file.name, bytes: bytes));
  }
  if (files.isEmpty) return null;

  final outcome = await StImportCommitter.commitFiles(
    files: files,
    assistantProvider: assistantProvider,
    worldBookProvider: worldBookProvider,
    context: context,
  );

  if (showToast && context.mounted) {
    final message = outcome.describe();
    showAppSnackBar(
      context,
      message: message,
      type: outcome.isEmpty
          ? NotificationType.warning
          : NotificationType.success,
      duration: Duration(seconds: outcome.notes.isEmpty ? 3 : 8),
    );
  }

  return outcome;
}
