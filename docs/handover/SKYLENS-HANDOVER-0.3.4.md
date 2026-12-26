# SkyLens 0.3.4 (304) · 滚动与和风专项查询

Mac 正式源码 ~/ZhishengWeatherIOS，当前 Windows 目录 天气/SkyLens034。独立验证目录 ~/SkyLens034/checks，Release 归档来自 ~/SkyLens034/release。保留上一版 IPA 和源码。未改动 WorkBuddy 或推送 GitHub。

## 滚动诊断

0.3.3 的量化测试只传了 -homePreview 和 -scrollSample。未传 -referencePreview，因此原滚动测试没有加载和风卡片数据。两版仅各跑一次的长间隔差异可能来自调度、布局、外部负载及界面自动化开销，不能直接推导出真机性能变差的原因。

在旧版模拟器进程滚动期间使用 sample 采样 23 秒。主线程 5923 个采样中 4716 个落在等待消息，247 个落在 UIKit 辅助功能查询的一个调用路径，183 个落在 CA 事务提交。只代表被测时段，测试框架本身也会查辅助功能树。未发现持续运行的天气解码或 Metal 绘制热点。

确定的额外工作在顶部下拉。旧版每 5 点写入 HomeContainerView 的状态，对整个列表做缩放、透明度和位移。新版 PullIndicator 单独观察进度，保留原生回弹和 70 / 142 点双阈值。小型固定指标网格改用 Grid，每日温度条省去未用的 GeometryReader。主程序声明 CADisableMinimumFrameDurationOnPhone，实际刷新率由系统和设备决定。

### 复核方法

在设置打开“滚动诊断”，开启“记录实况和多源滚动”。返回实况上下滑动，停稳后切多源重复。设置中查看每个手势的间隔、最长值、超过 25/50 ms 的次数及滚动容器桥接视图更新次数。只在滚动期间启用回调，保留本次进程内最近 20 条，可清空。诊断本身有开销。该计数不包括所有 SwiftUI 子视图更新，无法测出 GPU 实际呈现帧率。对持续掉帧还需真机 Instruments 的 Animation Hitches 和 Time Profiler。

### 对照测试

iOS 18.1 模拟器，iPhone 16 Pro，Debug。在独立测试副本内同时启用 -homePreview -referencePreview -scrollSample，把同一份和风样例按时间扩展到 10 天和 72 小时。主源实况与 Open-Meteo 对照使用固定值，不包含网络延迟。每轮实况三次上下滑，多源三次上滑和三次短回拖。统计拖动或减速期间 CADisplayLink 时间戳间隔。顺序为旧、新、新、旧。

复现实验可在两版源码外分别运行 python tools/scroll_benchmark.py prepare 源码目录 新测试目录，随后在各测试目录 xcodegen generate --spec scene-tests.yml，选择 SceneChecks，只运行 SceneUITests/SceneChecks/testScrollProfile。每轮单独保存模拟器应用数据容器 tmp 内本次新写入的 12 个 scroll-*.json。用 python tools/scroll_benchmark.py summary 目录1 目录2 导出 CSV。两轮合并如下。

| 页面 / 版本 | 样本 | 平均 ms | P95 ms | 最长 ms | 超 25 ms | 超 50 ms |
| --- | --- | --- | --- | --- | --- | --- |
| 首页 / 0.3.3 | 1683 | 16.9 | 16.67 | 50.2 | 22 | 1 |
| 首页 / 0.3.4 | 1688 | 16.89 | 16.67 | 63.6 | 21 | 1 |
| 多源 / 0.3.3 | 1326 | 16.86 | 16.67 | 42.2 | 14 | 0 |
| 多源 / 0.3.4 | 1404 | 16.92 | 16.67 | 39.33 | 21 | 0 |

未证实普通滚动整体改善。超过 25 ms 的间隔占比，首页由 1.31% 降到 1.24%，最长间隔却由 50.2 ms 升至 63.6 ms。多源页由 1.06% 升到 1.50%，最长间隔从 42.2 ms 降至 39.33 ms。新版多源两轮各出现 5 和 16 次长间隔，轮间波动大于版本差异。无法据此确定某次改动导致真机变慢，也不能宣称问题已解决。

## 和风专项查询

多源 → 和风天气预报 → 和风专项查询。按项点击，页面打开不取数。使用现有和风账户、API Host 和 Bearer 鉴权。以下缓存按经纬度、时区、产品和凭据版本隔离，在同一进程内合并并发请求，最多 32 条成功结果。无效与失败响应不会缓存。预警为手动查询，留意查询时间和有效期。

| 内容 | 接口 | 缓存 |
|---|---|---|
| 中国地区两小时降水，5 分钟累计量和雨雪类型 | /v7/minutely/5m | 5 分钟 |
| 生效预警，发布机构、时间、原文与防御指南 | /weatheralert/v1/current | 1 分钟 |
| 最多三天全部可用生活指数 | /v7/indices/3d，type=0 | 1 小时 |
| 实时空气质量，污染物原始单位、首要污染物、健康建议与监测站 | /airquality/v1/current | 15 分钟 |
| 24 小时和 3 天空气预报 | /airquality/v1/hourly 和 /airquality/v1/daily | 1 小时 |

[和风定价](https://dev.qweather.com/docs/finance/pricing/) 中天气和基础服务每月前 50,000 次免费。不能从本机判断整个账户的剩余额度。单击一项最多主动发出一次业务请求，超额可能收费。未拿用户凭据实调。其他专项产品未自动启用。

## 交付验证

1,623 项单元与集成测试、9 项界面测试、48 项静态检查通过。Release 编译有 35 条警告日志，含 Swift 6 兼容性提示。IPA 为 5,854,861 字节，主程序与小组件均为 0.3.4 (304) arm64，含 Metal 库和两个备用图标。SHA-256 0b8c9df6f887a5e068301a3b309c23fd5913d5fcd47a0e47eb7feffd72d10e3c。

标准工程由 xcodegen generate 生成。界面检查另用 xcodegen generate --spec scene-tests.yml 和 SceneChecks scheme。未签名包需要为主应用和内嵌小组件匹配签名及 App Group。
