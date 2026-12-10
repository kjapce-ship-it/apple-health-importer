# Contributing / 参与贡献

Thanks for helping! 欢迎一起改进。Issues and PRs in English or Chinese are both fine. 中英文都可以。

## The one hard rule / 唯一的硬规矩

**Never attach or commit real health data.** That includes `export.xml`, `export.zip`, chunk files, screenshots
showing values, and device or owner names. If you need to show a problem, post the *output of*
`python3 tools/healthxml.py census <file>` (counts per type × unit only) and the app's final counts.
Strip owner names from `sourceName` if you quote any XML.

**绝不上传真实健康数据**：export.xml、导出 zip、切块、带数值的截图、设备名或机主名都不行。报问题时，贴
`census` 的输出（只有类型×单位的条数）和应用最后的计数就够了。引用 XML 片段时，先把 `sourceName` 里的人名去掉。

## Reporting a result / 报告导入结果

The most valuable contribution is a **reconciled run** from a real device: `scanned = written + skipped + failed`,
plus the census prediction, your iPhone model and iOS version. A mismatch between the prediction and the real counts means
the app or the census rules are missing something, and that's how every fix in this project was found.
Use the *Import result / bug* issue template.

最有价值的贡献是**真机对过账的导入结果**：扫描 = 写入 + 跳过 + 失败，加上 census 预报、机型和 iOS 版本。
预报和实际对不上，就说明应用或普查规则漏了东西。本项目每个修复都是这么找出来的。

## Code changes / 改代码

1. Fork, branch, and open a PR against `main`. CI runs the Python tests and an unsigned Xcode build.
2. If you change a mapping rule in `HealthImporter/HealthImporter.swift` (reserved types, `unit(for:)`,
   `categoryValue`, workout types), **mirror it in `tools/healthxml.py`** and add a case to
   `tests/fixtures/sample-export.xml` and `tests/test_healthxml.py`. The census only stays trustworthy if the two agree.
3. Keep the sync-identifier scheme (`<file name>-<record #>`, version 1) unchanged. Changing it would make
   re-imports of already imported files create duplicates for every existing user.
4. Don't commit your Team ID: leave `DEVELOPMENT_TEAM = ""` in `project.pbxproj` before committing.
5. Add a line to `CHANGELOG.md`.

改映射规则（保留类型、单位表、类别值、训练类型）时，`tools/healthxml.py` 要同步改，并补测试样例；同步标识的格式不要动；
提交前把 `project.pbxproj` 里的 Team ID 清空；在 `CHANGELOG.md` 记一笔。

## Run the tests locally / 本地跑测试

```bash
python3 -m unittest discover -s tests -v
```

Building needs Xcode. An unsigned build checks that it compiles:
```bash
xcodebuild -project HealthImporter.xcodeproj -scheme HealthImporter \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```
