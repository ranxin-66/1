# Kelivo 集成指南

按这个顺序做，每步都能独立验证。全程**不改 Kelivo 现有逻辑**，只加依赖 + 加文件 + 换一个类名。

前提：已 `git clone https://github.com/Chevey339/kelivo` 并 `flutter pub get` 通过。

---

## 第 1 步：放入内核包

```
kelivo/
└─ packages/
   ├─ kst_core/      ← 从本交付复制
   └─ kst_bridge/    ← 从本交付复制（依赖 kst_core，路径已配好）
```

## 第 2 步：加依赖

`pubspec.yaml` 的 `dependencies:` 里加一行：

```yaml
dependencies:
  # … 原有的不动
  kst_bridge:
    path: packages/kst_bridge
```

```bash
flutter pub get
```

这一步之后 `import 'package:kst_bridge/kst_bridge.dart';` 就能用了。**此时 App 行为完全没变**，先跑一次 `flutter run` 确认没搞坏。

## 第 3 步：换掉世界书激活引擎（最小改动，效果最大）

Kelivo 现在的激活逻辑在 `lib/core/services/world_book_activation.dart`，只有一个调用点。

**3.1** 把本交付的 `integration/tavern_world_book_activation.dart` 复制到：

```
lib/core/services/tavern_world_book_activation.dart
```

**3.2** 改调用点 `lib/features/home/services/message_builder_service.dart:2482`：

```dart
// 改前
final result = WorldBookActivation.evaluate(
  books: books,
  scanMessages: scanMessages,
  history: historyMessages == null ? [...] : [...],
  previous: previous,
);

// 改后
final result = TavernWorldBookActivation.evaluate(
  books: books,
  scanMessages: scanMessages,
  history: historyMessages == null ? [...] : [...],
  previous: previous,
);
```

参数完全一致，`result.entries` 和 `result.state` 的结构也一致（`state` 仍然写进 `worldBook.activation` extras），所以**老会话的粘性/冷却记录不会丢**。

**3.3** 顶部加 import：

```dart
import '../../../core/services/tavern_world_book_activation.dart';
```

**3.4 验证**：

```bash
flutter analyze
```

然后跑一次带世界书的对话，对比三件事：

- 同一个条目还是照样能触发
- 关掉某个条目，下次发送立刻不出现
- 一个条目带 sticky 时，之后两条消息仍然带着它

回滚：把类名改回去，一个文件的改动。

### 这一步换来了什么

| 能力 | 改动前 | 改动后 |
|---|---|---|
| 次级键 + 四种选择逻辑 | ❌ | ✅ |
| 递归扫描（含排除/阻止/延迟） | ❌ | ✅ |
| 分组互斥 + 权重 | ❌ | ✅ |
| 每条目触发概率 | ❌ | ✅ |
| Token 预算（按优先级裁剪） | ❌ | ✅ |
| 条目级扫描深度 | 只有全局 | ✅ |
| 八种注入位置 | 5 种 | ✅（导入酒馆书时生效） |

## 第 4 步：提示词预览面板（可选，但强烈建议）

调试「为什么模型没记住设定」时最有用。

```dart
import 'package:kst_bridge/kst_bridge.dart';

final assembly = assembleForSend(
  kelivoBooks: worldBooks.map((b) => b.toJson()).toList(),
  kelivoMessages: apiMessages,          // [{role, content, ...}]
  characterData: card.toV2Json(),       // 酒馆格式的 Map
  personaName: 'Mira',
  personaDescription: persona.description,
  userInput: '',
  scanSettings: const WorldInfoSettings(scanDepth: 4, maxRecursionSteps: 2, tokenBudget: 1024),
  budget: const PromptBudget(maxContext: 8192, maxResponse: 1024),
);

// 逐条展示：role / 来源（main、worldInfoBefore、chatHistory…）/ 内容
for (final message in assembly.prompt.messages) {
  debugPrint('[${message.role.wire}] ${message.source} :: ${message.content}');
}

// 激活明细：哪条世界书被触发、为什么（key / constant / recursion）
debugPrint('${assembly.toDiagnostics()['activated']}');
```

建议落成一个「查看发送内容」的页面，挂在聊天页右上角菜单。

## 第 5 步：角色卡导入

Kelivo 目前没有角色卡库。最小可用版本：

```dart
import 'dart:typed_data';
import 'package:kst_bridge/kst_bridge.dart';

// bytes 来自文件选择器（.png 或 .json）
final result = importCardBytes(bytes);
final card = result.card;
if (result.warnings.isNotEmpty) debugPrint('${result.warnings}');

// card.data.description / personality / scenario / allGreetings / characterBook
// 内嵌世界书：card.data.characterBook → 存成 Kelivo 的 WorldBook
final worldBookJson = bookToKelivo(card.data.characterBook!);
```

写回 PNG（导出给别人用）：

```dart
final png = exportCardToPng(card, originalAvatarBytes);
File('$outDir/${card.name}.png').writeAsBytesSync(png);
```

写出来的卡同时含 `chara`(v2) 和 `ccv3` 两个块，原版酒馆能直接打开。

## 第 6 步：把内核测试接进 CI

`packages/kst_core` 和 `packages/kst_bridge` 都是纯 Dart，跑得很快：

```yaml
# .github/workflows/tavern.yml
name: tavern-engine
on: [push, pull_request]
jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: dart-lang/setup-dart@v1
      - run: cd packages/kst_core && dart pub get && dart analyze && dart run tool/selftest.dart
      - run: cd packages/kst_bridge && dart pub get && dart analyze && dart run tool/selftest.dart
      - uses: subosito/flutter-action@v2
      - run: flutter pub get && flutter analyze && flutter build apk --release
```

同时把 Flutter 构建也挂上，这样每次推代码都能拿到 APK 产物，不用在手机上搭 Android SDK。

---

## 常见坑

| 现象 | 原因 | 处理 |
|---|---|---|
| `kst_core` 报找不到 | 两个包要一起放，且 `kst_bridge` 的 path 是 `../kst_core` | 检查目录层级 |
| 世界书不触发了 | `WorldBook.enabled` 为 false，或条目 `enabled` 为 false | 转换时会把整本书置为 disable，检查数据 |
| 粘性/冷却错乱 | `previous` 没传，或 `state` 没持久化 | 确认 `persistActivation` 分支仍写 `worldBook.activation` |
| 中文游戏卡导进来乱码 | 卡片 PNG 用了 `iTXt` | 引擎两种块都读，若仍乱码说明源文件本身不是 UTF-8 |
| 输出里还有 `{{user}}` | 用了自己拼的 prompt，没走 assembler | 宏替换只在 `PromptAssembler` 里发生 |
