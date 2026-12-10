# Security & privacy / 安全与隐私

## What the app does with your data / 应用怎么处理你的数据

- It reads the XML file you pick, on the phone, and writes samples to HealthKit on that same phone.
- It contains **no networking code** and no analytics. Nothing leaves the device.
- It asks only for HealthKit *write* permission for the types it finds in your file. The read set is empty.

应用只在手机本地读你选的 XML、写入本机 HealthKit；代码里没有任何联网和统计，只申请文件里出现的类型的写权限。

## Reporting a vulnerability / 报告漏洞

Please use GitHub's **private vulnerability reporting** (Security tab → *Report a vulnerability*)
rather than a public issue.

请通过 GitHub 的私密漏洞报告（Security → Report a vulnerability）提交，不要开公开 Issue。

## Never post health data / 不要公开健康数据

Issues and PRs are public. Do not attach exports, chunks or screenshots with personal values; see
[CONTRIBUTING.md](CONTRIBUTING.md). If you posted some by accident, edit it out and tell the maintainer so the
revision history can be purged.

Issue 和 PR 都是公开的，别贴导出文件、切块或带个人数值的截图。不小心贴了，先删掉，再告诉维护者清理编辑历史。
