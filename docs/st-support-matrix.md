# SillyTavern 支持矩阵（Kelivo ST 版）

对标对象：SillyTavern 1.13.x 与 rikkaST / CicaTavern 这类原生移植。
结论先写在这里：**酒馆的"创作层"（卡、世界书、预设、正则、人设、群聊、开场白、宏、EJS、STscript、酒馆助手变量）已经原生跑通；缺口集中在"分发与外观层"（扩展安装器、主题 CSS、角色资源包、聊天文件互操作）。**

图例：✅ 原生支持 · 🟡 部分/近似 · ❌ 未做 · ⛔ 架构上不做

## 1. 角色与卡

| 能力 | 状态 | 说明 |
|---|---|---|
| 角色卡 V1 / V2 / V3（PNG tEXt + JSON） | ✅ | `dependencies/sillytavern_core` 解析 `chara` / `ccv3` |
| 卡内嵌世界书（character_book） | ✅ | 导入时同时建世界书并绑定助手 |
| 卡内嵌正则（extensions.regex_scripts） | ✅ | 导入时挂到助手正则列表 |
| 开场白 + 多开场白 + 选择器 | ✅ | 主开场白 + alternate_greetings + group_only_greetings |
| 卡的**立绘**（PNG 本身）作为头像 | ✅（st.32 起） | 导入时写入 `avatars/st_card_<id>.png`，并打开"用角色头像/名字" |
| 卡导出回 PNG | ❌ | 需要 `writeTextChunks` 拼回 PNG，优先级中 |
| 卡内**资源包**（chub 的 assets/表情图集） | ❌ | 只有文件名索引，没有下载与映射 |
| 多角色卡（一张卡内多 persona） | ❌ | ST 也没有，低优先 |
| 角色卡分组 / 标签 | 🟡 | 卡墙有搜索与排序，无标签体系 |

## 2. 提示词与生成

| 能力 | 状态 | 说明 |
|---|---|---|
| 预设（Prompt Manager：prompts + prompt_order） | ✅ | 全局预设库，按卡 `prompt_order` 重排 |
| 世界书：全字段、关键字激活、递归（默认 2 轮）、`role: system` | ✅ | `world_book_activation` |
| 宏 `{{user}} {{char}} {{getvar::}} {{setvar::}} {{random::}} {{if}}` 等 | ✅ | `sillytavern_core/macro_engine`（约 100 个宏） |
| 提示词模板 `<% %>`（ST-Prompt-Template / EJS） | ✅ | 提示词组装 + 消息显示两处展开；可关 |
| 正则脚本（scoped / visual-only / onlyFormatPrompt） | ✅ | 卡内嵌 + 独立导入 |
| 人设 Persona（含描述、多套切换） | ✅ | `PersonasPage` |
| 作者注 Author's Note（内容 + 深度 + 角色） | ✅ | 会话级 |
| 群聊（轮转 / 随机 / 静音成员） | ✅ | `group_chat_sheet` |
| 续写 / 重新生成 / 滑动换版本 | ✅ | 版本 `1/3` 计数 |
| 生成预设采样参数（temp/top_p/max_tokens/stop） | ✅ | 走 Kelivo 模型覆盖 |
| Text Completion 后端（llama.cpp / KoboldCpp / Ollama） | ✅ | 服务商"接口模式" |
| ST 的 **NB/采样器**（min_p, tfs, typical, mirostat…） | ❌ | 需在补全模式请求体里加，中优先 |
| 上下文模板 / Instruct 模板（Alpaca、ChatML…） | 🟡 | 只有一条自定义模板 + ChatML 兜底 |
| 世界书**向量化检索**（ST 的向量扩展） | 🟡 | Kelivo 有自己的记忆/embedding 体系，不共用 ST 的向量库 |

## 3. 扩展

| 能力 | 状态 | 说明 |
|---|---|---|
| 提示词模板（ST-Prompt-Template） | ✅ 内置 | 开关 + 变量注入 |
| 酒馆助手（JS-Slash-Runner） | 🟡 内置 | 隐藏 WebView 跑卡的 `<script>`；shim 提供 `getContext / getVariables / replaceVariables / insertOrAssignVariables / triggerSlash / TavernHelper / toastr / eventOn`；变量回写到 `{{getvar}}` 可见 |
| 酒馆助手的 **DOM 渲染**（脚本画 UI） | ❌ | 气泡是原生组件，脚本改 DOM 不会回流；靠变量驱动 |
| 酒馆助手的 **iframe 沙箱 / st-context.js** | ⛔ | 需要完整浏览器上下文，原生不做 |
| 第三方扩展**安装器**（GitHub URL / 本地 zip） | ⛔ | JS 扩展本质是浏览器插件；装进来也无法全部运行 |
| Quick Replies（快捷回复） | ✅ 内置 | 输入框上方，可自定义、可持久化 |
| STscript | 🟡 | 变量 7 + 全局 4、`/if /else /while /break /pass /echo /sys /comment /send`；无 `/run /trigger /gen` |
| `{{setvar::}}` 这类宏副作用写变量 | 🟡 | 宏引擎支持，但只在与提示词组装同一条路径时落库 |

## 4. 会话与数据

| 能力 | 状态 | 说明 |
|---|---|---|
| 聊天导入/导出 `.jsonl`（ST 的 chats 格式） | ❌ | 缺；rikkaST 有，属于高价值缺口 |
| 世界书独立文件（World Info JSON）导入 | ✅ | |
| 预设文件（.json）导入 | ✅ | |
| 正则文件导入 | ✅ | |
| 酒馆助手变量导出（variables json）导入 | ✅ | `tavern_helper.dart` |
| 备份/恢复整库 | ✅ | Kelivo 原生备份 |
| 消息编辑 / 重发 / 删除 / 收藏 | ✅ | |

## 5. 外观

| 能力 | 状态 |
|---|---|
| 酒馆排版（无气泡 / 头像在左 / 整行 / 顶栏 / 1-of-N） | ✅ st.29–31 |
| 角色卡墙（网格 + 搜索 + 排序） | ✅ st.31 |
| **ST 主题 CSS**（第三方 theme） | ❌ 不做 CSS 引擎，只做等价配色 |
| 立绘（表情）自动切换 | ✅ 文件夹识别 + 关键词判定 |
| 自定义 CSS 注入 | ⛔ |

## 6. 下一步（按价值排序）

1. **PNG 卡头像**（已修）与卡导出回 PNG —— 往返不丢资产。
2. **聊天 `.jsonl` 导入导出** —— 与桌面酒馆迁移的必经路。
3. **立绘按角色文件夹自动匹配**（读到 `expressions/<char>/` 就整套上，不用手点）。
4. **STscript 补 `/gen /run /trigger`** 与 `{{setvar::}}` 宏落库，把脚本化玩法补齐。
5. **酒馆助手的变量面板渲染**：脚本只改变量时，让 `{{getvar}}` 与 `<div data-th>` 真正刷新（当前需要一次重建）。

## 7. 架构上不做的三件

- 完整 JS 扩展运行时（等于在 App 里塞一个酒馆）
- 任意 CSS / 主题注入
- iframe 沙箱级隔离

理由：这三件把原生 App 的价值换回 WebView 套壳。其余缺口都是可以逐条补齐的量级。
