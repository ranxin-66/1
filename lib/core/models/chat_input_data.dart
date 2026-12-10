import 'composer_draft.dart' show DraftSubmission;
import 'quote_ref.dart';
import 'package:Kelivo/features/intelligent_ui/models/ui_context_attachment.dart';

class DocumentAttachment {
  final String path; // absolute file path
  final String fileName;
  final String mime; // e.g. application/pdf, text/plain

  const DocumentAttachment({
    required this.path,
    required this.fileName,
    required this.mime,
  });
}

class ChatInputData {
  final String text;
  final List<QuoteRef> quotes;
  final List<String> imagePaths; // absolute file paths or data URLs
  final List<DocumentAttachment> documents; // selected files
  final DraftSubmission? draftSubmission;
  final UiContextAttachment? uiContext;

  /// Assistant text used as a prefill when this send is a continuation.
  ///
  /// SillyTavern's "continue" ends the request with an assistant turn so the
  /// model keeps writing instead of answering again. Kelivo's send path always
  /// appends a user turn, so the caller passes the text here and the request is
  /// rewritten just before it leaves.
  final String? continuePrefill;

  /// Message the continuation extends, so the reply can be stitched back.
  final String? continueSourceMessageId;

  const ChatInputData({
    required this.text,
    this.quotes = const [],
    this.imagePaths = const [],
    this.documents = const [],
    this.draftSubmission,
    this.uiContext,
    this.continuePrefill,
    this.continueSourceMessageId,
  });

  bool get isContinuation =>
      continuePrefill != null && continuePrefill!.trim().isNotEmpty;

  String quotedText(String Function(int) quoteMarker) =>
      formatQuotedMessage(text, quotes, quoteMarker: quoteMarker);

  bool get isEmpty =>
      text.trim().isEmpty &&
      imagePaths.isEmpty &&
      documents.isEmpty &&
      uiContext == null;
}

enum ChatInputSubmissionResult { sent, queued, rejected }

class QueuedChatInput {
  final String conversationId;
  final ChatInputData input;

  const QueuedChatInput({required this.conversationId, required this.input});
}
