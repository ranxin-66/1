/// The single hidden `WebView` that hosts the 酒馆助手 JavaScript runtime.
///
/// It is one logical pixel wide, ignores every pointer and sits behind the
/// chat, so it costs nothing visually. Mounting it at the chat page root keeps
/// one page alive for the whole session instead of one per message.
library;

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../../core/services/sillytavern/tavern_js_runtime.dart';

class TavernJsHost extends StatefulWidget {
  const TavernJsHost({super.key});

  @override
  State<TavernJsHost> createState() => _TavernJsHostState();
}

class _TavernJsHostState extends State<TavernJsHost> {
  WebViewController? _controller;

  @override
  void initState() {
    super.initState();
    try {
      final controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(const Color(0x00000000))
        ..addJavaScriptChannel(
          'TavernBridge',
          onMessageReceived: (JavaScriptMessage message) {
            TavernJsRuntime.instance.handleBridgeMessage(message.message);
          },
        )
        ..loadHtmlString(TavernJsRuntime.bootstrapHtml);
      _controller = controller;
      TavernJsRuntime.instance.attach(controller);
    } catch (_) {
      // A platform without a WebView simply gets no 酒馆助手; the rest of the
      // app is unaffected.
      _controller = null;
    }
  }

  @override
  void dispose() {
    TavernJsRuntime.instance.detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) return const SizedBox.shrink();
    return IgnorePointer(
      child: SizedBox(
        width: 1,
        height: 1,
        child: WebViewWidget(controller: controller),
      ),
    );
  }
}
