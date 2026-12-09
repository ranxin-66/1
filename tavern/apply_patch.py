#!/usr/bin/env python3
"""把酒馆内核补丁应用到一份 Kelivo 源码上。

用法：
    python3 tavern/apply_patch.py app

`app` 是 Kelivo 仓库根目录（有 pubspec.yaml 与 lib/ 的那一层）。

做的事情只有四件，全部可回滚：
  1. 复制 packages/kst_core 和 packages/kst_bridge
  2. 复制 lib/core/services/tavern_world_book_activation.dart
  3. pubspec.yaml 增加一条 path 依赖
  4. message_builder_service.dart 里把世界书激活换成酒馆引擎，并补一行 import

重复执行是安全的（幂等）。
"""
import re
import shutil
import sys
from pathlib import Path

PATCH_ROOT = Path(__file__).resolve().parent


def fail(msg: str) -> None:
    print(f"[x] {msg}")
    sys.exit(1)


def ok(msg: str) -> None:
    print(f"[+] {msg}")


def main() -> None:
    if len(sys.argv) < 2:
        fail("用法: python3 tavern/apply_patch.py <kelivo-repo>")
    repo = Path(sys.argv[1]).resolve()
    if not (repo / "pubspec.yaml").is_file():
        fail(f"{repo} 不像 Kelivo 仓库根目录（找不到 pubspec.yaml）")

    # 1. 内核包 -------------------------------------------------------------
    for pkg in ("kst_core", "kst_bridge"):
        src = PATCH_ROOT / "packages" / pkg
        dst = repo / "packages" / pkg
        if not src.is_dir():
            fail(f"补丁缺少 packages/{pkg}")
        if dst.exists():
            shutil.rmtree(dst)
        shutil.copytree(
            src,
            dst,
            ignore=shutil.ignore_patterns(".dart_tool", "pubspec.lock", ".packages"),
        )
        ok(f"packages/{pkg}")

    # 2. 替换实现 -----------------------------------------------------------
    integration_src = PATCH_ROOT / "integration" / "tavern_world_book_activation.dart"
    integration_dst = repo / "lib" / "core" / "services" / "tavern_world_book_activation.dart"
    if not integration_src.is_file():
        fail("补丁缺少 integration/tavern_world_book_activation.dart")
    integration_dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy(integration_src, integration_dst)
    ok(f"lib/core/services/{integration_dst.name}")

    # 3. pubspec -----------------------------------------------------------
    pubspec = repo / "pubspec.yaml"
    text = pubspec.read_text(encoding="utf-8")
    if "kst_bridge:" in text:
        ok("pubspec.yaml 已包含 kst_bridge（跳过）")
    else:
        new_text, n = re.subn(
            r"^dependencies:\s*\n",
            "dependencies:\n  kst_bridge:\n    path: packages/kst_bridge\n",
            text,
            count=1,
            flags=re.M,
        )
        if n == 0:
            fail("pubspec.yaml 里找不到 dependencies: 段")
        pubspec.write_text(new_text, encoding="utf-8")
        ok("pubspec.yaml 已加入 kst_bridge 依赖")

    # 4. 调用点 ------------------------------------------------------------
    builder = repo / "lib" / "features" / "home" / "services" / "message_builder_service.dart"
    if not builder.is_file():
        fail("找不到 message_builder_service.dart，Kelivo 结构可能变了")
    source = builder.read_text(encoding="utf-8")

    before = source.count("WorldBookActivation.evaluate(")
    if before == 0:
        if "TavernWorldBookActivation.evaluate(" in source:
            ok("调用点已经切换过（跳过）")
        else:
            fail("message_builder_service.dart 里找不到 WorldBookActivation.evaluate( 调用")
    else:
        source = source.replace("WorldBookActivation.evaluate(", "TavernWorldBookActivation.evaluate(")
        ok(f"调用点已切换（{before} 处）")

    import_line = "import '../../../core/services/tavern_world_book_activation.dart';"
    if "tavern_world_book_activation.dart" not in source:
        lines = source.split("\n")
        import_indexes = [i for i, line in enumerate(lines) if line.startswith("import ")]
        if not import_indexes:
            fail("message_builder_service.dart 里找不到 import 段")
        lines.insert(import_indexes[-1] + 1, import_line)
        source = "\n".join(lines)
        ok("import 已补")

    builder.write_text(source, encoding="utf-8")

    # 5. 自检 --------------------------------------------------------------
    checks = {
        "pubspec 依赖": "kst_bridge:" in pubspec.read_text(encoding="utf-8"),
        "替换文件": integration_dst.is_file(),
        "调用点": "TavernWorldBookActivation.evaluate(" in builder.read_text(encoding="utf-8"),
        "import": "tavern_world_book_activation.dart" in builder.read_text(encoding="utf-8"),
        "内核": (repo / "packages" / "kst_core" / "lib" / "kst_core.dart").is_file(),
        "桥接": (repo / "packages" / "kst_bridge" / "lib" / "kst_bridge.dart").is_file(),
    }
    missing = [k for k, v in checks.items() if not v]
    if missing:
        fail(f"补丁不完整: {missing}")

    print("\n[✓] 补丁应用完成。下一步: flutter pub get && flutter build apk --release")


if __name__ == "__main__":
    main()
