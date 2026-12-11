/// Renders SillyTavern display-time constructs inside a message body.
///
/// SillyTavern does not show message text raw: the **酒馆助手 (TavernHelper)**
/// and **提示词模板 (ST-Prompt-Template)** extensions expand `{{macros}}` and
/// `<% ejs %>` blocks when the message is drawn. Kelivo only did that on the way
/// into the model, so a card whose greeting used `{{char}}` or a template block
/// showed the literal braces on screen.
///
/// This is display-only: the stored text stays untouched so regeneration and
/// exports are unaffected.
library;

import 'package:sillytavern_core/sillytavern_core.dart' as stc;

/// True when [text] contains anything this renderer would touch.
bool needsStDisplayRendering(String text) =>
    text.contains('{{') || text.contains('<%');

/// Expands macros and EJS tags the way SillyTavern's extensions do on screen.
///
/// [charName] is the speaking character (for group chats the caller passes the
/// message's own character), [userName] the active persona name. Failures fall
/// back to the input text — a broken template must never blank a message.
String renderStDisplayText(
  String text, {
  required String charName,
  required String userName,
  Map<String, Object?>? variables,
  Map<String, Object?>? globalVariables,
  DateTime? now,
  bool renderTemplates = true,
}) {
  if (text.isEmpty) return text;
  var result = text;

  // 提示词模板 (ST-Prompt-Template): EJS first, matching the pipeline's order.
  if (renderTemplates && result.contains('<%')) {
    try {
      result = stc.renderTemplate(
        result,
        stc.TemplateEnvironment(
          variables: variables ?? const <String, Object?>{},
          globalVariables: globalVariables ?? const <String, Object?>{},
        ),
      );
    } catch (_) {
      // Keep the raw text; a malformed template should not erase the message.
    }
  }

  // 酒馆助手: macros.
  if (result.contains('{{')) {
    try {
      result = stc.MacroEngine(
        stc.MacroContext(
          charName: charName.isEmpty ? 'Character' : charName,
          userName: userName.isEmpty ? 'User' : userName,
          now: now,
          localVariables: variables,
          globalVariables: globalVariables,
        ),
      ).expand(result);
    } catch (_) {}
  }

  // A template can legitimately evaluate to an empty string (or a failed EJS
  // block can swallow the body). An empty result is never better than the text
  // the user can still read, so fall back to the raw body.
  if (result.trim().isEmpty && text.trim().isNotEmpty) return text;
  return result;
}
