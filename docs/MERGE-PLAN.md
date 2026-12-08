# Kelivo × SillyTavern 合并方案

> 目标：**以 Kelivo 为底子，把 SillyTavern 的全部功能原生化搬进去。**
> 不是套壳、不是 WebView、不是并排跑两个程序。
>
> 本文档记录已验证的事实、选定的架构、已完成的部分，以及剩余工作量。
> 所有结论都来自两个仓库的真实源码（Kelivo 1.3.9+92 / SillyTavern 1.19.1）。

---

## 一、先说结论：三条路，只有一条能走

| 路线 | 做法 | 为什么不行 / 行 |
|---|---|---|
| A. 把 ST 服务端塞进 App | Kelivo 启动内置 Node，跑 `server.js` | 移动端起 Node 进程不现实；ST 的 UI 是浏览器页面，等于 App 里套两个界面；而且 ST 的价值全在服务端 prompt 引擎，套壳等于放弃 |
| B. WebView 里跑 ST 前端 | 用 Kelivo 已有的 integrated browser | 两套 UI 抢方向盘；ST 的 prompt 装配在服务端做，WebView 只拿到渲染结果，Agent/工作区/MCP 全部用不上 |
| **C. 把 ST 的引擎用 Dart 重写，嵌进 Kelivo** | 纯 Dart 兼容层 + Kelivo 原生 UI | **唯一符合原话的路**。Kelivo 已经有世界书、正则、快捷短语、指令注入、记忆这些 ST 的骨架，缺的是角色卡、宏引擎、prompt manager 三块硬骨头 |

选定 **C**。

---

## 二、两个项目的真实差距（不是猜的，是 grep 出来的）

### Kelivo 已经具备、不用重造（11 项）

1. ST 独立 World Info JSON 导入 —— `lib/features/world_book/utils/world_book_import.dart` 已完整映射位置/角色/扫描深度/计时器，且对不支持的规则做了**降级禁用 + 计数**。
2. 世界书五位置注入（before/after system、top/bottom of chat、at depth，含 depth 分组与避让 tool 段）。
3. sticky / cooldown / delay 计时器 + 分支失效。
4. 世界书分组。
5. 正则三时机引擎（persist / send / visual）。
6. 会话级 prompt 覆盖（systemPrompt / instructionIds / worldBookIds）。
7. 上下文分段预览 UI（`ContextAssemblyPreview` 字段已齐）。
8. 请求体日志（`ContextLogger.logPrepared`）。
9. 完整导入器范式（确认→选文件→isolate 解析→落库→结果弹窗）。
10. `extrasJson` 扩展点。
11. l10n 工具链。

### Kelivo 完全没有、必须新写（10 项）

1. PNG 角色卡解析（`chara` / `ccv3` chunk）—— `lib/` 下**零命中**。
2. 卡字段落点：`description` / `personality` / `scenario` / `first_mes` / `alternate_greetings` / `mes_example` / `creator_notes` / `post_history_instructions`。
3. ST 宏引擎（`{{char}}` `{{user}}` `{{if}}` `{{random::}}` 全套）。
4. prompt manager（`prompts[]` + `prompt_order[]` + marker）。
5. 世界书缺 `keysecondary` / `selective` / `selectiveLogic` / `probability` / `group` / `groupWeight` / `automationId` 等字段。
6. 世界书 role 只有 user/assistant，没有 system。
7. 正则只能表达 user/AI 两种时机，且 `RegExp(pattern)` 裸构造，**不解析 `/.../flags`** —— ST 导入的正则会大面积失效。
8. ST 备份目录结构解析（`characters/` `worlds/` `chats/*.jsonl` `settings.json`）。
9. 群聊 / 多角色。
10. ST 后端 API 直连（Kelivo 是纯客户端）。

### 一句话判断

> **差距不在"功能数量"，在"提示词控制粒度的那一层"。** Kelivo 的提示词顺序硬编码在
> `lib/core/services/chat/message_generation_service.dart:302-400` 这一百行里；
> ST 是数据驱动的 `prompt_order`。合并的核心动作，就是把这一百行抽成执行计划。

---

## 三、交付物：`kelivo_st_core`（纯 Dart，零依赖，194 项检查全绿）

位置：`/root/workspace/merge/kelivo_st_core/`

选纯 Dart 是有意的：它能在手机的 Linux 沙箱里、在离线 CI 里、在没有 Flutter SDK 的机器上直接编译和测试。
本机上 `dart run tool/verify.dart` → **PASS 194 checks**。

```
kelivo_st_core/
├── pubspec.yaml                    零运行时依赖
├── lib/
│   ├── sillytavern_core.dart        桶文件
│   └── src/
│       ├── png/png_chunks.dart      PNG tEXt/iTXt 读写 + CRC32（不依赖任何图片库）
│       ├── card/chara_card.dart     角色卡 V1/V2/V3 统一模型
│       ├── worldinfo/character_book.dart  卡内嵌 lorebook（snake_case 那套）
│       ├── worldinfo/world_info.dart      独立 World Info（uid 键控那套）
│       ├── regex/st_regex_script.dart     正则脚本 + JS 正则字面量解析 + $1/$& 替换
│       ├── preset/st_preset.dart          生成预设 + prompt_order
│       ├── macro/macro_engine.dart        {{宏}} 引擎（62 个宏）
│       ├── prompt/st_prompt_pipeline.dart 提示词装配管线
│       └── adapter/kelivo_adapter.dart    → Kelivo 模型的映射层
├── tool/verify.dart                 194 项自检（零依赖，不装 test 包也能跑）
└── test/fixtures/
    ├── eldoria.json                 真实 ST 世界书
    └── st_openai_default.json       真实 ST 1.19.1 预设
```

### 每一层的实测结论

**PNG / 角色卡** —— 对着 `src/character-card-parser.js` 逐行核对过：

- ST **只认 `tEXt`**，`read()` 里 `chunks.filter(chunk => chunk.name === 'tEXt')`。
  所以 `ccv3` 也必须写成 `tEXt`，写成 `iTXt` ST 直接读不到。本实现按此修正（一开始写错了）。
- 读取优先级 **ccv3 > chara**；写入时两份都写，顺序 `... chara ccv3 IEND`。
- base64 的是 **UTF-8 字节**，不是 UTF-16、不是 URL-safe。
- 未知字段全部保留在 `unknown` / `extensions` 里 —— 一个作者塞进卡里的自定义数据，过一遍 Kelivo 不能消失。

**世界书** —— 两种形态分开建模（卡内嵌 `snake_case` + 独立文件 `uid` 键控），
因为合成一个模型的结果是"每个字段都可空、每个字段都不可信"。
独立文件支持三种真实形态：`{"entries":{...}}` / `{"entries":[...]}` / 裸 uid→entry 映射；
uid 重复时**重新编号而不是丢数据**。

**宏引擎** —— 62 个宏，逐个对着 `public/scripts/macros/definitions/*.js` 实现。
几个容易做错的点：

- `{{if}}` 的假值只有三种：空串、`off`、`false`、`0`（`utils.js:1019`）。**一个没注册的普通词是"真"**，不是假。
- `{{if}}` 是 scoped 宏，`{{else}}` 只在深度 0 分隔；嵌套靠 `{{/if}}` 计数。
- `{{trim}}` 非 scoped 用法返回标记，靠后处理吃掉前后换行。
- `{{pick}}` 必须对同一 chat 同一位置稳定 —— 用 FNV-1a 哈希 chatId+内容+偏移；和 ST 的 seedrandom 具体取值不同，但"稳定"这个性质一致（已在 `differencesFromSt` 里写明）。
- 未知宏**原样输出**，不吞掉 —— 这是 ST 的行为，吞掉会让调试变成噩梦。

**预设 / prompt 管线** —— 用真实的 `Default.json` 测：12 个 prompt 块、两套 `prompt_order`（100000 默认 / 100001 群聊）、
装配后 `{{char}}`/`{{user}}` 全部展开、世界书按 before/after 注入、chatHistory 插在正确的槽位、
`atDepth` 按深度回插、正则按 prompt 通道过滤后应用。

**适配层** —— 映射不是"尽量塞"，而是**带损失报告**。
每一个塞不进去的字段都产出一条 `StMappingNote`：`mes_example` 无落点、`post_history_instructions` 无专属字段、
群聊问候丢弃、tag 要另建实体、概率激活不支持、次级键不支持、system role 降级成 user……
导入界面可以直接把这张清单展示给用户，而不是静默删数据。

---

## 四、要动 Kelivo 哪里（精确落点）

| 需求 | 动作 | 文件 |
|---|---|---|
| 角色卡导入入口 | 加一种导入模式到 toolbox | `lib/core/services/backup/import_toolbox.dart` + `chatbox_importer.dart` 范式 |
| 落库 | 复用 `runBackupTask` → isolate 解析 → `commitParsedImport` | 同上 |
| 卡字段 | Assistant 加字段必须**同步 5 处**：声明 / 构造 / copyWith（可空要配 `clearXxx`）/ toJson / fromJson，外加在 `business_settings_router.dart:594-648` 登记 | `lib/core/models/assistant.dart` |
| 世界书绑定 | **不要加进 assistant payload**，走 preference `world_books_active_ids_by_assistant_v1` | `world_book_store.dart:11-22,139-167` |
| tag | 独立实体 + `assistant_tag_map_v1` | `AssistantTagStore` |
| 正则 flags | `RegExp(pattern)` 改成先剥 `/.../flags` 再带 flags 构造 —— **不改这里，ST 导入的正则全废** | `lib/utils/assistant_regex.dart:81` |
| 世界书正则 | ST placement=5 要对 entry content 生效，插在 `joinContents` 之后、`createMergedInjectionMessages` 之前 | `message_builder_service.dart:2535-2552` |
| **prompt manager** | 把硬编码顺序抽成执行计划 | `message_generation_service.dart:302-400` |
| 数据库 | 纯加文件字段**不用迁移**（业务实体是 id + sort_order + payload 三列）；要索引/外键才动 schema | `schema_migrations.dart:30-60` |
| 文案 | 7 个 arb + `translate.py`，生成产物要提交 | `lib/l10n/` |

---

## 五、剩余路线（诚实的工作量）

已完成的是**引擎层**：能读、能写、能算、能映射，194 项检查覆盖。
剩下的是**接线层**和**界面层**，这是纯工程量，没有未知的技术风险。

| 阶段 | 内容 | 量级 |
|---|---|---|
| L1 ✅ 已完成 | `kelivo_st_core` 全部解析器 + 宏引擎 + 装配管线 + 适配层 | 已完成并验证 |
| L2 | Kelivo 侧落地：import_toolbox 加 ST 模式、Assistant 加字段、正则 flags 修复、世界书补字段 | 2～3 天 |
| L3 | 把 `message_generation_service.dart:302-400` 换成 `StPromptPipeline` 驱动 + Prompt Manager 拖拽 UI | 4～6 天 |
| L4 | 角色卡库界面（网格 + PNG 预览 + 编辑）、世界书编辑器补字段、正则编辑补齐 | 5～7 天 |
| L5 | ST 备份目录整体迁移（`characters/` `worlds/` `chats/*.jsonl` `settings.json`） | 3～4 天 |
| L6 | 群聊 / 多角色 —— Kelivo 数据结构里目前没有这个概念，属于新子系统 | 1～2 周 |
| L7 | ST 第三方 JS 扩展 → 移动端跑不了 JS 沙箱，只能做 Dart 侧等效 hook | 按需 |

**L2 + L3 做完，就已经是"能用的 Kelivo × ST"** —— 角色卡能导入、世界书能带、宏能跑、提示词顺序可控。
L4 之后才是"用起来舒服"。L6 是唯一真正的架构级新增。

---

## 六、已知取舍（写出来，不藏着）

1. **`{{pick}}` / `{{roll}}` 的随机值与 ST 不同。** 性质（稳定性、范围）一致，具体取值不同 —— 因为 ST 用 seedrandom，本实现用 FNV-1a。要完全一致需要移植 seedrandom 的 ARC4。
2. **moment.js 的本地化格式只做了子集。** `LT` / `LL` / `LLLL` 是近似值，不是 locale 精确值。
3. **卡里的三个字段被压进一个 systemPrompt。** 用 `### Description` 这种带标签的分段，让接缝在 UI 里可见可改，而不是假装无损。
4. **ST 的 provider 特有变换不在本包里**（Claude prefill、Gemini contents、logit bias、names behavior）—— 那些属于 Kelivo 自己的 provider 层，硬塞进来会打架。
5. **`iTXt` 压缩块不支持。** ST 从不产生，遇到就明确报错，不静默丢卡。

---

## 七、怎么自己验一遍

```bash
# 环境里没有 Flutter，但有 Dart（本机已装 /root/sdk/dart-sdk）
export PATH=/root/sdk/dart-sdk/bin:$PATH
cd /root/workspace/merge/kelivo_st_core

dart analyze lib          # → No issues found!
dart run tool/verify.dart # → PASS 194 checks
```

`tool/verify.dart` 不依赖 `package:test`，所以在没有 pub 网络的机器上照样能跑。

---

## 八、本版能力矩阵（导入 + 两个酒馆插件）

### 导入

| 输入 | 识别方式 | 产物 | 状态 |
|---|---|---|---|
| 角色卡 `.png` | `chara` / `ccv3` tEXt chunk | assistant + 卡内世界书 + 原始卡 | ✅ |
| 角色卡 `.json` | `spec` / `data` / `first_mes` | 同上 | ✅ |
| World Info `.json` | `entries` 映射或数组 | worldBook | ✅ |
| 生成预设 `.json` | `prompt_order` / `prompts` / `temperature` | StPreset（采样参数 + 块顺序） | ✅ |
| 正则脚本 `.json` | 数组 / `scripts` | List\<StRegexScript\> | ✅ |
| 酒馆助手变量 `.json` | `variables` / `chatVariables` / `globalVariables` | 变量集（chat/global/script/message 四域） | ✅ |

### 提示词模版（EJS）

`lib/src/template/ejs_template.dart` —— 不是 JS 引擎，是卡片里真实出现的那部分 EJS：

- 标签：`<% %>`、`<%= %>`、`<%- %>`、`<%# %>`、`<%%`、`-%>` 去尾换行
- 语句：`if / else if / else`、`for (const x of …)`、`for (let i…;…;i++)`、`while`、赋值
- 表达式：字面量、成员访问 `.`/`[]`、调用、`! - +`、`* / % + -`、比较、`&& || ??`、三元、数组/对象字面量
- 内建：`getvar` `setvar` `getglobalvar` `get_message_variable` `getVariables` `replaceVariables` `random` `pick` `range` `Math` `JSON` `console`、常用 String/Array 方法
- 不支持的语法：非 strict 模式记 warning 并渲染为空；strict 模式抛 `TemplateException`。**不会静默输出错误分支**

### 酒馆助手（Tavern Helper / JS-Slash-Runner）

- **变量**：`parseTavernHelperVariables()` 吃四种真实形态（`variables` / `chat+global` / `script:<id>` / 裸 map），值是 JSON 字符串时自动解一层
- **脚本块**：`findTavernHelperScriptBlocks()` 找出 ```html / ```xml 围栏与 `<script>` / `<style>` 标签；装配前 `stripTavernHelperScriptBlocks()` 换成可见标记，不让几 KB 的 `<div>` 挤占上下文
- **不做的**：执行它的 JavaScript。Kelivo 没有 JS 运行时，这条在导入报告里明说

### 装配管线里的顺序

```
内容 → ① 剥离酒馆助手脚本块 → ② EJS 模板 → ③ {{ST 宏}} → ④ 正则（prompt 通道）
```

顺序不能换：脚本块里可能带 `<%`，模板产出的文本里可能带 `{{`，正则吃的是最终文本。
