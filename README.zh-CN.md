# 健康导入（HealthImporter）：把苹果健康导出的 export.xml 写回 iPhone（免费开源）

[![CI](https://github.com/kjapce-ship-it/apple-health-importer/actions/workflows/ci.yml/badge.svg)](https://github.com/kjapce-ship-it/apple-health-importer/actions/workflows/ci.yml) [![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE) ![Platform](https://img.shields.io/badge/platform-iOS%2017%2B-lightgrey) ![HealthKit](https://img.shields.io/badge/HealthKit-write-red)

**[English → README.md](README.md)**

苹果健康只能「导出所有健康数据」，**没有任何官方导入入口**。导出来的 `export.xml` 只能看，不能回灌。
这是一个极简的自制 iOS 应用：流式解析导出 XML，走 HealthKit 标准接口把记录写回装它的那台 iPhone。
它免费开源，用免费的 Apple ID 就能自己编译安装，全程只在本机处理、不联网。

**每个结论、每个坑都是在真 iPhone、真 Apple Watch 上跑出来的，不是模拟器推演。** 它已实际用于大规模的全量历史导入，
**写入失败 0 条**，每块都按「扫描 = 写入 + 跳过 + 失败」逐条对平。[更新日志](CHANGELOG.md) 里每一版修的问题都是真机上撞出来的。

## 什么时候用

- 健康数据在另一个 Apple 账号或另一台设备上，iCloud 健康同步带不过来（同步只跟同一账号走）。
- 想把 export.xml 导回去，又不想付费。付费导入器一样写不进下面那些类型。

**不适合**：两台手机能登同一个 Apple 账号时，等 iCloud 健康同步更省事，还能保留原始来源。

## 能导什么、导不了什么（真机实测结论）

原始样本类型都能写回。写不进的，是 HealthKit 不给任何第三方应用写权限的类型，一申请授权就抛异常。

| 结果 | 类型 |
|---|---|
| ✅ 能写 | 心率、静息心率、HRV、血氧、呼吸率、步数、步行跑步距离、活动/基础能量、睡眠分期（卧床/睡着/清醒/核心/深睡/REM）、体重、最大摄氧量、身体活动量、血压、血糖、体温、训练记录本体（类型、时长、能量、距离） |
| ❌ 系统派生/保留 | 步行速度、步长、双脚支撑占比、步行不对称、站立时间、**锻炼时间**、**步行平均心率**、日照时间、上下楼速度、腕温、环境/耳机音频暴露、音频暴露事件、环境声音削减、洗手、**站立小时**、睡眠呼吸紊乱、房颤负担、步行稳定性 |
| ❌ 只读类别值 | 睡眠「未分类」AsleepUnspecified（值 6）、正念 NotApplicable |
| ❌ 不是样本 | 睡眠时长目标 `HKDataTypeSleepDurationGoal`、听力图 `HKDataTypeIdentifierAudiogram` |
| ❌ 不在记录流里或没接口 | 活动圆环摘要、奖章、训练 GPS 轨迹、心电图波形、健康档案字段（生日、性别、血型，只能手动填） |

写不进的都是「算出来的结果」，原始测量数据全都能进；新数据进来后，系统会重新算派生值。

另外：
- 导入的样本来源显示为本应用（设备为空），每条样本附带的额外信息（如 HRV 逐拍列表）不保留。
- 本应用写入的数据可以一键全部删除（见下文「回滚」）。

## 上手步骤

需要：一台装了 Xcode 的 Mac（免费）、一个免费 Apple ID、数据线、Python 3（跑辅助脚本）。

### 一、导出并准备 XML（Mac 上）

1. 源手机：健康 App → 头像 → **导出所有健康数据**，把 export.zip 隔空投送到 Mac 解压。
   用主文件（英文系统叫 `export.xml`，中文系统叫 `导出.xml`）。**`export_cda.xml` 不用**，它是临床文档格式的重复副本。
2. **先普查再动手**。它按和应用完全相同的规则，预报每类会写入还是跳过：
   ```bash
   python3 tools/healthxml.py census 导出.xml
   ```
   如果提示 `units the app does not know`，说明这些记录会被静默跳过。先把单位补进
   `HealthImporter/HealthImporter.swift` 的 `unit(for:)` 再导。能量单位 `Cal` 的坑（活动/基础能量整类被静默跳过）就是这么发现的。
3. **切块**。块小了有检查点，重试也快。可以按来源、日期过滤：
   ```bash
   # 全量历史，每块约 20 万条
   python3 tools/healthxml.py split 导出.xml --out chunks --prefix 2025a
   # 只要某段时间的手表记录（--until 那天不含）
   python3 tools/healthxml.py split 导出.xml --out chunks --prefix watch-mar \
           --source 'Watch' --since 2025-03-01 --until 2025-04-01
   ```
   来源要用正则匹配，别用普通子串。设备名里可能有**不换行空格**（`Apple Watch`），
   用普通 "Apple Watch" 子串匹配会把这些记录静默漏掉。

### 二、编译安装（Xcode，免费 Personal Team）

1. 双击打开 `HealthImporter.xcodeproj`。
2. 点左侧蓝色工程图标 → Target「HealthImporter」→「Signing & Capabilities」：
   勾选 *Automatically manage signing*，**Team** 选你自己的账号（没有就点 *Add an Account* 登录任意 Apple ID，免费）；
   确认列表里有 **HealthKit**。Bundle ID 会自动带上你的 Team ID，不会和别人撞。
3. 数据线连手机，Xcode 顶部选中这台手机，点 **▶ 运行**。
   第一次要在手机上打开**开发者模式**（设置 → 隐私与安全性），并信任开发者证书（设置 → 通用 → VPN与设备管理）。
4. 走 Xcode 图形界面装。在 SSH 会话里用 `xcodebuild` 签名会报 `errSecInternalComponent`（会话用不了登录钥匙串），
   这不是证书坏了。
5. 免费账号签名的应用 7 天后打不开，属正常现象，已导入的数据不受影响。还要用就从 Xcode 再装一次。

### 三、导入

1. 传文件到手机：**隔空投送到手机 → 落在「文件」App 的「下载」文件夹 → 在应用里选择**。
   应用自己的数据容器在「文件」里看不见，别往那里塞。
2. 先导**最小的一块**，验通全链路，再导其余的。
3. 每块：**先强退重开应用** →「1 · 选择 XML 文件」→「2 · 扫描」→「3 · 授权并开始导入」。
   授权页把列出的类型全打开，「开始导入」只点一次，导入时保持应用在前台（程序已设屏幕常亮）。
4. 导完先对账：扫描 = 写入 + 跳过 + 失败，再和普查预报逐类比对，每条跳过都要能对上名字。
   出现说不清的差额就停下查，不要带着差额导下一块。

### 回滚

健康 App → 头像 → **App** →「健康导入」→ **删除全部数据**。
这只删本应用写入的数据，其他来源不受影响。**删掉应用本身不会删数据。**
删干净的判据：到对应指标页看到「无数据」。

## 保命规则

- **天然幂等**：每条样本都带 `HKMetadataKeySyncIdentifier = "<文件名>-<文件内序号>"`、`SyncVersion = 1`。
  **同一个文件重导不会产生重复**，卡住、闪退了直接再导一遍就行。HealthKit 没有事务回滚，这是唯一可靠的后悔药。
- 标识里带文件名，所以：**文件名不同、内容重叠的两个文件不能都导**，会重复；**同一个文件名不能装不同内容**，
  HealthKit 认为这个标识已经有了，会丢掉新记录。每次切块都换一个新的 `--prefix`。
- **授权不闪退、不卡死**：ObjC 的 `@try/@catch`（`AuthGuard`）接住「类型禁止写入」异常，再二分定位被禁的类型；
  授权一律在主线程发（后台线程发会丢授权页、永远等不到回执），每个请求都有超时。
  有类型试探超时，该文件就不上锁，之后可以重导补齐。
- 授权「没弹窗直接报未通过」时，**强退重开应用**，实测每次都能解决。
- **只导原件，副本严禁导回**：如果导出的那台手机里有以前导入进去的数据，导出包里就混着一份副本，
  再导回去就会重复。先分清哪些是原件、副本、增量，再决定导哪些。

## 常见问题

**苹果健康导出的数据（export.xml）能导回 iPhone 吗？**
苹果没有官方导入功能，但第三方应用可以通过 HealthKit 写入，本应用就是免费干这个的。原始样本类型都能写回；
系统独占的类型（见上表）任何应用都写不进。

**换了新 iPhone、登的是另一个 Apple 账号，健康数据怎么搬？**
iCloud 健康同步只在同一账号内生效。在旧机导出，再用本应用在新机导入。

**导两次会重复吗？**
同一个文件不会：每条样本带由文件名生成的同步标识，HealthKit 会自动去重。但文件名不同、内容重叠的文件会重复；
之前导进去的副本，也千万别再导回。

**为什么「锻炼分钟」「站立小时」「步行速度」等导不进去？**
HealthKit 不给任何第三方应用写这些类型的权限，一申请授权就抛异常。付费导入器也一样。

**为什么活动能量、静息能量全被跳过了？**
旧版导入器不认苹果导出的能量单位 `Cal`，本版已修复。导入前先跑 `tools/healthxml.py census`，就能看到应用会跳过哪些单位。

**要付费开发者账号吗？**
不用。Xcode 里登免费 Apple ID（Personal Team）就行。应用 7 天后打不开，但已导入的数据还在。

**数据会上传吗？**
不会。应用里没有任何联网代码，见 [SECURITY.md](SECURITY.md)。

## 仓库结构

```
HealthImporter/              SwiftUI 应用（v1.9 定版，含 Cal 单位修复）
  HealthImporter.swift       流式解析、类型/单位映射、授权试探、分批写入
  ContentView.swift          界面与导入流程（计数、日志、文件锁、断点续导）
  AuthGuard.h/.m             用 ObjC @try/@catch 包住 requestAuthorization
HealthImporter.xcodeproj/    Xcode 工程（不含 Team ID，自己选）
tools/healthxml.py           普查 + 切块小工具（Python 3，只用标准库）
tests/                       基于合成样例的单元测试（不含真实数据）
```

## 一起来改

欢迎任何人参与：改代码，或者贡献你自己的导入实测。最有价值的是**真机上「普查预报」和「应用实际计数」对不上的报告**，
本项目每个修复都是从这种对不上开始的。动手前请先看 [CONTRIBUTING.md](CONTRIBUTING.md)，**Issue 里绝不要贴真实健康数据**。
使用问题和迁移经验请到 [Discussions](https://github.com/kjapce-ship-it/apple-health-importer/discussions)。

这是个人自用工具，刻意做得极简，不作任何保证：导入前请先备份导出包，先拿小块试导。与苹果公司无关，不是医疗软件。

## 许可

[MIT](LICENSE)
