"""把 tools/hongan/rules_516.txt 生成 lib/common/hongan_rules.g.dart。

规则来源：红岸加速器「进阶配置 → 附加规则」页面导出的 516 条（见 README）。
重新导出：pwsh -File tools/hongan/export_rules_uia.ps1 -OutFile tools/hongan/rules_516.txt
再生成：  python tools/hongan/gen_rules_dart.py
"""
import datetime
import hashlib
import io
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
SRC = os.path.join(HERE, "rules_516.txt")
OUT = os.path.join(ROOT, "lib", "common", "hongan_rules.g.dart")

rules = [l.strip() for l in io.open(SRC, encoding="utf-8-sig") if l.strip()]
if not rules:
    sys.exit("rules_516.txt is empty")

digest = hashlib.sha256("\n".join(rules).encode("utf-8")).hexdigest()[:16]
version = "%s · %d rules · sha256:%s" % (
    datetime.date.today().isoformat(),
    len(rules),
    digest,
)

lines = [
    "// GENERATED FILE - do not edit by hand.",
    "//",
    "// 红岸加速器订阅配置里的 `rules:` 段，按服务端下发顺序原样保留。",
    "// 导出：tools/hongan/export_rules_uia.ps1　生成：tools/hongan/gen_rules_dart.py",
    "",
    "/// 这份规则表的来源与指纹；模板一变，这里就能看出是不是没跟着更新。",
    "const String honganRulesVersion =",
    "    '%s';" % version,
    "",
    "/// 红岸配置的规则表（不含局域网/私网前置规则）。",
    "const List<String> honganRules = <String>[",
]
for r in rules:
    lines.append("  '%s'," % r.replace("\\", "\\\\").replace("'", "\\'"))
lines.append("];")
lines.append("")

io.open(OUT, "w", encoding="utf-8", newline="\n").write("\n".join(lines))

dart = shutil.which("dart")
if dart:
    subprocess.run([dart, "format", OUT], check=True)
else:
    print("dart not on PATH; skipped format")

print("wrote %s (%d rules, %s)" % (OUT, len(rules), digest))
