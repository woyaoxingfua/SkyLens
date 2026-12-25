# 下一轮开场话术（2026-12-23 SkyLens 重构）

```text
继续 SkyLens / 枳生天气 iOS 任务。先完整读交接文档：
C:\Users\Lenovo\OneDrive\文档\ChatGPT\天气\docs\handover\SKYLENS-REFACTOR-2026-12-23.md

真源仓库在可 SSH 的 Mac 主机 macos-vm 的 ~/ZhishengWeatherIOS（Windows 侧连接需
ssh -F "C:\Users\Lenovo\.ssh\config" macos-vm ...，scp 同理；xcodegen 在
/Users/hao/local/xcodegen/bin/xcodegen）。不要重做已完成的重构。

先按交接文档执行：
1) xcodegen generate --spec project.yml
2) /bin/bash qa-static-check.sh  （应 48/48 PASS）
3) xcodebuild build-for-testing + test-without-building（应 1538 tests 全过）
确认基线后，再继续处理交接文档 §5 的待真机/人工确认项或我的新需求。
```
