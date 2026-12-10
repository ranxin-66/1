import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../../providers/settings_provider.dart';
import '../../network/provider_http_exception.dart';
import '../chat_api_helpers.dart';
import '../stream/sse_framing.dart';
import '../stream/stream_chunk.dart';
import '../stream/stream_chunk_emit.dart';
import '../stream/stream_chunk_ids.dart';

/// Raw prompt-completion transport for openai-kind providers whose
/// [ProviderConfig.completionApi] is not [CompletionApi.chat].
///
/// KoboldCpp, text-generation-webui, llama.cpp server and Ollama do not serve
/// `/chat/completions`, so the whole conversation is flattened into one prompt
/// string and the reply is streamed back as ordinary [StreamChunk]s. The chat
/// transport is untouched: nothing here runs while the mode is
/// [CompletionApi.chat].
Stream<StreamChunk> sendTextCompletionStream(
  http.Client client,
  ProviderConfig config,
  String modelId,
  List<Map<String, dynamic>> messages, {
  double? temperature,
  double? topP,
  int? maxTokens,
  bool stream = true,
}) async* {
  final prompt = buildTextCompletionPrompt(
    messages,
    template: config.completionPromptTemplate,
  );
  final headers = customHeaders(
    config,
    modelId,
    baseHeaders: <String, String>{
      'Authorization': 'Bearer ${apiKeyForRequest(config, modelId)}',
      'Content-Type': 'application/json',
      'Accept': stream ? 'text/event-stream' : 'application/json',
    },
  );
  if (config.completionApi == CompletionApi.koboldGenerate) {
    yield* _koboldGenerate(
      client,
      config,
      headers,
      prompt,
      temperature: temperature,
      topP: topP,
      maxTokens: maxTokens,
    );
  } else if (config.completionApi == CompletionApi.ollamaGenerate) {
    yield* _ollamaGenerate(
      client,
      config,
      headers,
      prompt,
      modelId: modelId,
      temperature: temperature,
      topP: topP,
      stream: stream,
    );
  } else {
    yield* _completionsSse(
      client,
      config,
      headers,
      prompt,
      temperature: temperature,
      topP: topP,
      maxTokens: maxTokens,
      stream: stream,
    );
  }
}

/// Flatten OpenAI-style [messages] into one prompt using [template].
///
/// `{{system}}` receives every system/developer message joined by a blank
/// line, `{{history}}` receives the earlier turns as `role: content` lines and
/// `{{prompt}}` receives the last message. An empty template falls back to a
/// plain `<|im_start|>` join so the feature still works without configuration.
String buildTextCompletionPrompt(
  List<Map<String, dynamic>> messages, {
  required String template,
}) {
  final systemParts = <String>[];
  final turns = <({String role, String content})>[];
  var prompt = '';
  var promptRole = 'user';
  for (var i = 0; i < messages.length; i++) {
    final message = messages[i];
    final role = (message['role'] ?? 'user').toString().trim();
    final content = messageText(message['content']).trim();
    if (content.isEmpty) continue;
    if (role == 'system' || role == 'developer') {
      systemParts.add(content);
      continue;
    }
    if (i == messages.length - 1) {
      prompt = content;
      promptRole = role.isEmpty ? 'user' : role;
      continue;
    }
    turns.add((role: role.isEmpty ? 'user' : role, content: content));
  }
  final system = systemParts.join('\n\n');
  if (template.trim().isEmpty) {
    return _fallbackChatMlPrompt(
      turns,
      system: system,
      prompt: prompt,
      promptRole: promptRole,
    );
  }
  final history = turns
      .map((turn) => '${turn.role}: ${turn.content}')
      .join('\n');
  final resolved = template
      .replaceAll('{{system}}', system)
      .replaceAll('{{history}}', history)
      .replaceAll('{{prompt}}', prompt);
  // Drop the leading blank lines an empty {{system}} leaves behind. The rest
  // of the prompt stays byte-for-byte as the user wrote it.
  return resolved.replaceFirst(RegExp(r'^\n+'), '');
}

/// Plain text of a message `content` field (string or multimodal parts).
String messageText(dynamic content) {
  if (content is String) return content;
  if (content is List) {
    final buffer = StringBuffer();
    for (final part in content) {
      final String text;
      if (part is Map) {
        final value = part['text'];
        text = value is String ? value : '';
      } else if (part is String) {
        text = part;
      } else {
        text = '';
      }
      if (text.trim().isEmpty) continue;
      if (buffer.isNotEmpty) buffer.write('\n');
      buffer.write(text);
    }
    return buffer.toString();
  }
  if (content == null) return '';
  final value = content.toString();
  return value == 'null' ? '' : value;
}

String _fallbackChatMlPrompt(
  List<({String role, String content})> turns, {
  required String system,
  required String prompt,
  required String promptRole,
}) {
  final buffer = StringBuffer();
  if (system.isNotEmpty) {
    buffer.writeln('<|im_start|>system');
    buffer.writeln(system);
    buffer.writeln('<|im_end|>');
  }
  for (final turn in turns) {
    buffer.writeln('<|im_start|>${turn.role}');
    buffer.writeln(turn.content);
    buffer.writeln('<|im_end|>');
  }
  buffer.writeln('<|im_start|>$promptRole');
  buffer.writeln(prompt);
  buffer.writeln('<|im_end|>');
  buffer.write('<|im_start|>assistant\n');
  return buffer.toString();
}

/// `{baseUrl}/v1/completions`, tolerating a base URL that already ends in
/// `/v1` (llama.cpp / Ollama style) and a `/completions` chat-path override.
String textCompletionUrl(ProviderConfig config) {
  final base = _trimBase(config.baseUrl);
  final override = (config.chatPath ?? '').trim();
  final usableOverride =
      override.endsWith('/completions') &&
      !override.endsWith('/chat/completions');
  final path = usableOverride
      ? (override.startsWith('/') ? override : '/$override')
      : (base.endsWith('/v1') ? '/completions' : '/v1/completions');
  return '$base$path';
}

String _trimBase(String baseUrl) {
  final trimmed = baseUrl.trim();
  if (trimmed.endsWith('/')) {
    return trimmed.substring(0, trimmed.length - 1);
  }
  return trimmed;
}

Future<http.StreamedResponse> _postJson(
  http.Client client,
  String url,
  Map<String, String> headers,
  Map<String, dynamic> body,
) async {
  final request = http.Request('POST', Uri.parse(url));
  request.headers.addAll(headers);
  request.body = jsonEncode(body);
  final response = await client.send(request);
  if (response.statusCode < 200 || response.statusCode >= 300) {
    final errorBody = await decodeUtf8Stream(response.stream);
    throw ProviderHttpException(response, errorBody);
  }
  return response;
}

/// OpenAI-compatible `/v1/completions` over SSE (`choices[0].text`).
Stream<StreamChunk> _completionsSse(
  http.Client client,
  ProviderConfig config,
  Map<String, String> headers,
  String prompt, {
  double? temperature,
  double? topP,
  int? maxTokens,
  bool stream = true,
}) async* {
  final ids = StreamChunkIds('text-completion');
  final body = <String, dynamic>{
    'prompt': prompt,
    if (maxTokens != null) 'max_tokens': maxTokens,
    if (temperature != null) 'temperature': temperature,
    if (topP != null) 'top_p': topP,
    'stream': stream,
  };
  final response = await _postJson(
    client,
    textCompletionUrl(config),
    headers,
    body,
  );
  if (!stream) {
    final raw = await decodeUtf8Stream(response.stream);
    yield* emitText(_choiceText(raw, 'text'), ids: ids);
    yield* emitFinish(ids: ids, finishReason: 'stop');
    return;
  }
  await for (final event in parseSseEvents(response.stream)) {
    final data = event.data.trim();
    if (data.isEmpty) continue;
    if (data == '[DONE]') break;
    final text = _choiceText(data, 'text');
    if (text.isNotEmpty) {
      yield TextDelta(id: ids.text(), text: text);
    }
  }
  yield const Finish(finishReason: 'stop');
}

/// KoboldCpp `/api/v1/generate` (non-streaming JSON, `results[0].text`).
Stream<StreamChunk> _koboldGenerate(
  http.Client client,
  ProviderConfig config,
  Map<String, String> headers,
  String prompt, {
  double? temperature,
  double? topP,
  int? maxTokens,
}) async* {
  final ids = StreamChunkIds('kobold');
  final body = <String, dynamic>{
    'prompt': prompt,
    'max_length': maxTokens ?? 200,
    'temperature': temperature ?? 0.7,
    'top_p': topP ?? 0.92,
    'top_k': 0,
    'rep_pen': 1.1,
    'stop_sequence': const <String>['<|im_end|>', '<|eot_id|>'],
  };
  final response = await _postJson(
    client,
    '${_trimBase(config.baseUrl)}/api/v1/generate',
    headers,
    body,
  );
  final raw = await decodeUtf8Stream(response.stream);
  yield* emitText(_koboldText(raw), ids: ids);
  yield* emitFinish(ids: ids, finishReason: 'stop');
}

/// Ollama `/api/generate` (newline-delimited JSON, `response`).
Stream<StreamChunk> _ollamaGenerate(
  http.Client client,
  ProviderConfig config,
  Map<String, String> headers,
  String prompt, {
  required String modelId,
  double? temperature,
  double? topP,
  bool stream = true,
}) async* {
  final ids = StreamChunkIds('ollama');
  final options = <String, dynamic>{
    if (temperature != null) 'temperature': temperature,
    if (topP != null) 'top_p': topP,
  };
  final body = <String, dynamic>{
    'model': apiModelId(config, modelId),
    'prompt': prompt,
    'stream': stream,
    if (options.isNotEmpty) 'options': options,
  };
  final response = await _postJson(
    client,
    '${_trimBase(config.baseUrl)}/api/generate',
    headers,
    body,
  );
  if (!stream) {
    final raw = await decodeUtf8Stream(response.stream);
    yield* emitText(_ollamaText(raw), ids: ids);
    yield* emitFinish(ids: ids, finishReason: 'stop');
    return;
  }
  final lines = response.stream
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter());
  await for (final line in lines) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    final text = _ollamaText(trimmed);
    if (text.isNotEmpty) {
      yield TextDelta(id: ids.text(), text: text);
    }
    if (_ollamaDone(trimmed)) break;
  }
  yield const Finish(finishReason: 'stop');
}

Map<String, dynamic>? _decodeObject(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return decoded.cast<String, dynamic>();
    return null;
  } catch (_) {
    return null;
  }
}

String _choiceText(String raw, String field) {
  final decoded = _decodeObject(raw);
  if (decoded == null) return '';
  final choices = decoded['choices'];
  if (choices is List && choices.isNotEmpty) {
    final first = choices.first;
    if (first is Map) {
      final text = first[field];
      if (text is String) return text;
    }
  }
  return '';
}

String _koboldText(String raw) {
  final decoded = _decodeObject(raw);
  if (decoded == null) return '';
  final results = decoded['results'];
  if (results is List && results.isNotEmpty) {
    final first = results.first;
    if (first is Map) {
      final text = first['text'];
      if (text is String) return text;
    }
  }
  return '';
}

String _ollamaText(String raw) {
  final decoded = _decodeObject(raw);
  if (decoded == null) return '';
  final text = decoded['response'];
  return text is String ? text : '';
}

bool _ollamaDone(String raw) => _decodeObject(raw)?['done'] == true;
