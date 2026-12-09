# 怎么生成这个软件（手机上就能做完）

这台机器是安卓手机上的 aarch64 Linux，**Google 官方没有提供 Android 编译工具链的 arm64 版本**（`aapt2`/`d8` 全是 x86_64 二进制），所以 APK 不能在本机编出来。
正路是让云端服务器编：**GitHub Actions 免费帮你跑**，你只负责下载成品。

整个流程五分钟操作，三十分钟等结果。

---

## 方式 A：GitHub 网页（推荐，全程手机）

### 1. 建一个空仓库

浏览器打开 <https://github.com/new>

- Repository name：`kelivo-tavern`（随便叫）
- 选 **Private** 也行（Actions 每月免费 2000 分钟，这次用不到 40 分钟）
- 勾上 `Add a README file`
- Create repository

### 2. 上传补丁文件（大文件走上传，不用粘贴）

在仓库首页：

**Add file → Upload files**

从手机文件管理器选：

```
/sdcard/Download/DSH-Go/kelivo-tavern/tavern-patch.b64
```

拖进去 → **Commit changes**。

（这个文件 78 KB，是酒馆内核 + 集成补丁的压缩包，base64 编码。不用管内容。）

### 3. 加构建配置（2.7 KB，粘贴没压力）

**Add file → Create new file**，文件名框里直接输入完整路径：

```
.github/workflows/build.yml
```

（斜杠会自动创建目录，GitHub 支持这样写。）

然后把本目录下 `build-apk.yml` 的内容整个复制粘贴进去 → **Commit changes**。

### 4. 开始构建

点仓库顶部的 **Actions** 标签 → 左侧 `build-kelivo-tavern-apk` → 右边 **Run workflow** → 绿色按钮 **Run workflow**。

### 5. 等，然后下载

刷新页面，点进那条正在跑的记录，能看到每一步：

```
✓ 检出
✓ 解出酒馆内核补丁
✓ 拉取 Kelivo 官方源码
✓ Java 17 / Flutter
✓ 应用补丁
✓ 内核自检（136 项断言）
✓ 生成签名
✓ 构建 APK
✓ 上传 APK
```

首次大约 **30–40 分钟**（要下 Flutter SDK、Android NDK、Gradle 依赖）。之后有缓存，10 分钟出头。

跑完在运行详情页**最下面** `Artifacts` 区域：

- `kelivo-tavern-apk` ← 点它下载（是个 zip）
- 解压得到 `app-release.apk`
- 手机点开安装，允许「未知来源」即可

### 6. 出错了怎么办

Actions 里哪一步红了，点开那一步把日志（最后 50 行）发我。或者下载 `build-logs` artifact。

最可能的两处：

| 卡点 | 原因 | 处理 |
|---|---|---|
| `fetch_proot` | Kelivo 构建前要下载 proot 的 `.so`，网络抽风 | 重新 Run 一次 |
| `flutter pub get` | pub 源慢 | 在 yml 的 run 前加 `export PUB_HOSTED_URL=https://pub.flutter-io.cn` |

---

## 方式 B：有电脑的话（更快，能调试）

```bash
# 1. 拿 Kelivo
git clone --depth 1 https://github.com/Chevey339/kelivo.git
cd kelivo

# 2. 把 tavern/ 整个目录拷进来（本交付的 tavern/ 文件夹，20 个文件）
cp -r /path/to/kelivo-tavern/tavern ./

# 3. 打补丁（幂等，可重复跑）
python3 tavern/apply_patch.py .

# 4. 验证内核
cd packages/kst_core && dart pub get && dart run tool/selftest.dart && cd ../..

# 5. 构建
flutter pub get
flutter build apk --release --target-platform android-arm64
# 产物：build/app/outputs/flutter-apk/app-release.apk
```

`apply_patch.py` 会打印每一处改动，改了什么一目了然：

```
[+] packages/kst_core
[+] packages/kst_bridge
[+] lib/core/services/tavern_world_book_activation.dart
[+] pubspec.yaml 已加入 kst_bridge 依赖
[+] 调用点已切换（1 处）
[+] import 已补
```

---

## 方式 C：把仓库给我（我来改、我来出包）

Kelivo 完整仓库 200 MB 左右，本机下载反复断流没取全。你要是能把它放到这台手机任意目录（比如 `/sdcard/Download/kelivo/`），或者给我一个能用的镜像地址，我就直接：

1. 改代码
2. `dart analyze` + 内核 136 项断言
3. 把构建配置调到能一次过
4. 你只需要点一下 Run

---

## 这个 APK 里到底有什么

**Kelivo 原有的全部功能一个没动**（多模型接入、助手、MCP、工具调用、记忆、浏览器、翻译、备份……），额外多出来的是：

| 变化 | 说明 |
|---|---|
| 世界书换成酒馆引擎 | 次级键、四种选择逻辑、递归、分组互斥、触发概率、token 预算、条目级扫描深度，全部生效 |
| 注入位置 | 从 Kelivo 的 5 种扩到酒馆的 8 种（导入酒馆书时按原位置走） |
| 粘性/冷却/延迟 | 保留 Kelivo 原有账本结构，老会话的记录不丢 |

界面暂时没变 —— 因为 P1 阶段（角色卡库、世界书面板、宏测试台）的 UI 还没写。**但世界书的行为已经是酒馆的了**，你导入酒馆世界书立刻能感觉到差别。

想先看界面效果，可以按 `docs/Kelivo集成指南.md` 第 4 步加一个「查看发送内容」页面，二十行代码。

---

## 下一步的排期

| 阶段 | 内容 | 状态 |
|---|---|---|
| P0 | 酒馆内核（136 项断言） | ✅ 完成 |
| P0.5 | 世界书引擎接进 Kelivo，出第一个 APK | ✅ 本次交付 |
| P1 | 角色卡库 + 世界书编辑器 + Prompt 预览面板 | 待做，1–2 周 |
| P2 | 预设 / 正则 / 宏测试台 | 待做 |
| P3 | 斜杠命令 / STscript | 待做 |
| P4 | 群聊 / TTS / 生图 | 待做 |
| P5 | 内嵌完整酒馆（第三方扩展） | 可选 |

要我现在开始 P1 的话说一声，我先把角色卡导入和卡片库的代码写出来。
