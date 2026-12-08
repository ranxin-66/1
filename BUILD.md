# 构建 Kelivo × SillyTavern

这份仓库是 **Kelivo 1.3.9+92** 加上 SillyTavern 兼容层。改动全部集中在四处，其余是 vendored 包。

## 需要什么

| 项 | 版本 | 说明 |
|---|---|---|
| Flutter | **3.47.6**（Dart 3.13） | 与上游 CI 对齐，写死在 `pubspec.yaml` 的 sdk 约束里 |
| Android | SDK + JDK 17 | 打 APK |
| iOS | Xcode 15+、`brew install meson ninja llvm lld` | Xcode 构建会自动编译 iSH 沙箱与 Alpine 镜像 |
| 桌面 | Visual Studio（Win）/ clang·cmake·ninja·libgtk-3-dev（Linux）/ Xcode（macOS） | |

Android 侧额外需要 `python3`、`curl`、`tar`：Gradle 会自己下 PRoot 二进制。

## 拿到 APK 的两条路

### A. 任意一台 x86_64 电脑，一条命令

```bash
./build-apk.sh                  # arm64（绝大多数手机）
./build-apk.sh android-arm      # 32 位 ARM
./build-apk.sh android-x64      # 模拟器
```

脚本会依次跑：`pub get` → 兼容层 245 项自检 → `dart analyze lib` → 打包，
失败在哪一步停在哪一步。

### B. 打一个 tag，自动发 Release

仓库里已带 `.github/workflows/build-st-apk.yml`。推上 GitHub 之后：

```bash
git tag v1.3.9-st.1
git push origin v1.3.9-st.1
```

流水线会：跑兼容层 245 项自检 → `dart analyze lib`（只告警）→ 校验 tag 与
`pubspec.yaml` 版本一致 → 配置签名 → `flutter build apk --release --split-per-abi`
→ 重命名并生成 `SHA256SUMS.txt` → 建一个 GitHub Release，把三个 APK 和校验和挂上去。

手机端点 Release 里的链接直接装。`arm64-v8a` 是绝大多数机型要的。

标签里带 `-st.` / `-beta` / `-rc` 会被标成预发布。

**版本守卫**：`v1.3.9-st.1` 的 `1.3.9` 必须等于 `pubspec.yaml` 的版本号，
否则构建在第一步就停。要发新版先改 `pubspec.yaml`。

**手动触发**：Actions → Release APK → Run workflow，可以选是否发 Release、
填标签、标预发布、跳过版本检查。

### 签名密钥（可选，但强烈建议）

不配也能出 APK —— CI 会现生成一个一次性密钥，装得上、跑得了，但**每次构建签名都不同，
覆盖安装会失败**，得先卸载旧版。要跨版本升级，配四个 secret：

| Secret | 内容 |
|---|---|
| `SIGN_KEYSTORE_BASE64` | `key.jks` 的 base64：`base64 -w0 android/app/key.jks` |
| `KEYSTORE_PASSWORD` | storePassword |
| `KEY_ALIAS` | keyAlias |
| `KEY_PASSWORD` | keyPassword |

生成密钥对：

```bash
keytool -genkeypair -v -keystore android/app/key.jks -storetype JKS \
  -keyalg RSA -keysize 2048 -validity 10000 -alias kelivo-st
base64 -w0 android/app/key.jks   # 贴进 SIGN_KEYSTORE_BASE64
```

`android/key.properties` 在 `.gitignore` 里，CI 每次重建，不会进仓库。

### 还需要一个前提

仓库 Settings → Actions → General → Workflow permissions 要允许
**Read and write permissions**，否则创建 Release 会 403。

## 三步

```bash
git clone <this-repo> kelivo-st
cd kelivo-st
flutter pub get
```

`flutter pub get` 会把 `dependencies/sillytavern_core`（path 依赖）一起解析。它零运行时依赖，不会拉任何额外的东西。

```bash
# 只做类型检查，最快
dart analyze lib

# 跑单元测试
flutter test

# 打 Android APK（arm64 主力机型）
flutter build apk --release --target-platform android-arm64
# 产物：build/app/outputs/flutter-apk/app-release.apk
```

## 这次改了什么

```
dependencies/sillytavern_core/        新增  SillyTavern 兼容层（纯 Dart，12 个文件）
lib/core/services/sillytavern/        新增  导入规划服务
lib/core/models/assistant.dart        改动  +stCard 字段（6 处同步）
lib/utils/assistant_regex.dart        改动  /pattern/flags 解析
pubspec.yaml                          改动  +1 个 path 依赖
```

打补丁版本：`docs/kelivo-patches/kelivo-st-integration.patch`，可以直接 `git apply` 到干净的 Kelivo 上游。

## 先验兼容层（不需要 Flutter）

`dependencies/sillytavern_core` 是纯 Dart、零依赖，可以在只有 Dart SDK 的机器上单独验：

```bash
cd dependencies/sillytavern_core
dart analyze lib          # → No issues found!
dart run tool/verify.dart # → PASS 245 checks
```

245 项检查覆盖：PNG chunk 读写、角色卡 V1/V2/V3、卡内 lorebook、独立 World Info、
JS 正则字面量、生成预设与 prompt_order、62 个 ST 宏、EJS 模板引擎、
酒馆助手变量与脚本块、提示词装配管线、到 Kelivo 模型的映射与损失报告。

## 这一版接上了什么

- **导入入口**：备份页 → `从 SillyTavern 导入`。角色卡（PNG/JSON）、世界书、预设、正则、
  酒馆助手变量同一批选入，按字节嗅探类型。
- **提示词顺序**：`StPromptAssemblyService` 在 Kelivo 完成全部注入之后，
  按卡片的 `prompt_order` 重排 messages。开关是 assistant 的 `stPromptOrderEnabled`，
  导入带预设的卡片时自动打开；关掉就是原来的 Kelivo 顺序。

## 已知限制

1. **导入标签是硬编码中文**（`backup_page.dart`）。加 l10n 键要重生成 7 个语种，留到文案定稿。
2. **酒馆助手的 JavaScript 不执行。** 变量能导入，脚本块会被剥离，仅此而已。
3. **群聊没有。** Kelivo 的数据模型里没有群聊概念。
4. **本机没有 Flutter，`lib/` 只过了语法解析，没过类型检查。** 首次 `dart analyze lib`
   可能还需几处类型修正。

## 为什么不能在手机上直接打

两条独立的原因，任一都足够拦死：

1. **Flutter 官方不发 arm64 Linux 的 SDK。** 发行列表 755 个包里
   `arm64`/`aarch64` 命中数为 **0**，只有 `stable/linux/flutter_linux_<ver>-stable.tar.xz`（x86_64）。
2. **Android 的 `aapt2` 只有 x86_64 二进制。** 即使拿到 Flutter，Gradle 编译到
   资源打包这一步会因为无法执行 aapt2 而失败。这跟网络无关，是架构层面的。

所以这台手机只能生成源码，APK 必须在 x86_64 上打，或者交给 CI。

## 许可

上游 Kelivo 与 SillyTavern 均为 **AGPL-3.0**。这个合并产物继承同一许可：
分发二进制必须同时提供对应源码。
