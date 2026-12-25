# SkyLens / 枳生天气 iOS 重构交接（2026-12-23）

> 本文件记录本次会话完成的内容、验证结果、踩坑与续接方式。下个会话先读本页，不要重做已完成部分。

## 1. 环境与真源

- 真源仓库在 SSH Mac：`macos-vm`（`127.0.0.1:8022`，用户 `hao`）上的 `~/ZhishengWeatherIOS`（不是 `~/Documents/ZhishengWeather`，后者是更旧的 git 副本）。
- Windows 沙箱连接需显式指定配置并提权：
  `ssh -F "C:\Users\Lenovo\.ssh\config" macos-vm "..."`
  `scp -F "C:\Users\Lenovo\.ssh\config" ... macos-vm:...`
- 本地工作副本：`C:\Users\Lenovo\OneDrive\文档\ChatGPT\天气`（由 Mac 源码同步而来，`.git` 为空仓库）。编辑本地后用 `tar` 打包 + `scp` 到 Mac `/tmp`，再在 `~/ZhishengWeatherIOS` 解压同步；注意排除 `.git`、`build`、`*.xcodeproj`、`*.DS_Store`。
- 工具链：Xcode 16.1，`xcodegen` 在 `/Users/hao/local/xcodegen/bin/xcodegen`（需显式加 PATH），模拟器 `iPhone 16 Pro` / `iPhone 16 Plus`（iOS 18.1）。
- 构建/测试命令（Mac）：
  ```bash
  export PATH="/Users/hao/local/xcodegen/bin:/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  cd ~/ZhishengWeatherIOS
  xcodegen generate --spec project.yml
  /bin/bash qa-static-check.sh
  xcodebuild build-for-testing -project ZhishengWeather.xcodeproj -scheme ZhishengWeather -destination "platform=iOS Simulator,name=iPhone 16 Pro" -derivedDataPath /tmp/skylens-dd CODE_SIGNING_ALLOWED=NO
  xcodebuild test-without-building -project ZhishengWeather.xcodeproj -scheme ZhishengWeather -destination "platform=iOS Simulator,name=iPhone 16 Pro" -derivedDataPath /tmp/skylens-dd
  ```
- 注意：`qa-static-check.sh` 必须在 Mac 上用 `/bin/bash`（bash 3.2）验证通过；之前已修复脚本中 `$var` 紧跟中文导致的 `unbound variable`（现均用 `${var}`）。本次清理已删除 `/tmp/skylens-*` 临时缓存与 DerivedData，下次需重新 build。

## 2. 本次已完成（代码已落盘并验证）

### 数据/定位
- `Core/Models/LocationInfo.swift`：末尾追加可选字段 `country/administrativeArea/locality/subLocality/street`；计算属性 `displayCityTitle`（直辖市去重为「北京 · 朝阳区」，普通市「深圳市 · 南山区」，缺省回退 name）、`displayStreetSubtitle`。
- `Core/Models/City.swift`：末尾追加 `locality/subLocality/street`；`City.locationInfo` 透传地址字段。
- `Core/Logic/CityDirectory.swift`：`upsertCurrentLocation` 更新当前位置条目 name=displayCityTitle 及行政区/街道元数据。
- `ZhishengWeather/LocationProvider.swift`：`desiredAccuracy = kCLLocationAccuracyHundredMeters`；`CLGeocoder.reverseGeocodeLocation(preferredLocale: zh_CN)`，2.5s 独立超时（TaskGroup + 线程安全续体盒），500m 缓存复用；失败/超时回退 `name:"当前位置"` + 真实经纬度，不阻塞后续定位超时网。
- 已认证旧缓存兼容：`WeatherSnapshot.elevation`、`OpenMeteoResponse.elevation`、`SharedWeatherPayload.terrainProfile`、`WeatherActivityAttributes.ContentState.streetName` 均追加在结构体末尾、可选、默认 nil，无手写 `init(from:)`、无 payloadVersion。

### 多源接入与路由
- 新增 `SourceID.caiyun` 与 `SourceDescriptor` 彩云目录项（需要 Token、参与自动摘除、countsUsage=true）；和风能力新增 `.currentObservation`。
- 新增 `Core/Networking/CaiyunEndpoint.swift`、`Core/Models/CaiyunResponse.swift`、`Core/Networking/CaiyunMapper.swift`、`Core/Networking/CaiyunProviding.swift`：实况 / 2h 分钟级（聚合 8×15 分钟域）/ 逐时 / 逐日 / 预警；Token 由 App 层注入，Core 不读凭据。
- 新增和风实况：`Core/Models/QWeatherCurrent.swift`、`QWeatherCurrentResponse.swift`、`Core/Networking/QWeatherCurrentMapper.swift`；`QWeatherProviding` 增加带默认实现的 `fetchCurrent`（旧测试桩不破）。
- `ZhishengWeather/SourceCredentialStore.swift`：新增彩云 Token 键 `zs.weather.caiyun.token`、国内首选源键 `zs.weather.preferredDomesticSource`；保留既有 `zs.weather.qweather.*` 键与 Bundle ID `com.zhisheng.weather`。
- `ZhishengWeather/DomesticSourceCoordinator.swift`：App 层遍历彩云/和风凭据取数，适配成 `DomesticWeatherData`；和风实况/逐时/逐日映射。
- `Core/Models/DomesticWeatherData.swift`：`DomesticRealtime`、`DomesticWeatherData`、`DomesticSourcePreference`（automatic/caiyun/qWeather，默认优先 彩云 > 和风 > Open-Meteo）。
- `Core/Logic/PrimarySourceRouter.swift`：纯函数 `fuse(...)` + 带 `SourceHealthTracker` 的 `route(...)`/`resolve(...)`。国内主源逐字段融合（不取平均）：实况核心国内主源缺测按国内次源→Open-Meteo；2h 短时仅彩云优先否则 Open-Meteo minutely_15；逐时国内最多 72h + Open-Meteo 补尾；逐日国内前 7 天 + Open-Meteo 第 8–15 天顺延 + 国内补齐兜底；AQI 国内优先；分段标注 `SourceSegmentAttribution`、`fieldSources`、`usedSources`、`degradedSources`、`divergences`。401/403 立即现有健康账本摘除，429 冷却，非状态码失败经新增 `SourceHealthTracker.recordFetchFailure` 连续 3 次冷却；冷却/摘除后自动跳过回落 Open-Meteo。
- `WeatherViewModel` 接入路由：Open-Meteo 快照为底座 → `resolvePrimaryBundle` 融合 → `resolvedBundle` + 统一 snapshot 落盘共享容器与实时活动；`activePrimarySourceID` 供归属协调器；注入式 `terrainService` 仅生产入口 `ZhishengWeatherApp` 传入 `ElevationProfileService()`，单测默认不联网；国内 AQI 覆盖 airQuality，Open-Meteo 空气失败时仍可用国内 AQI。
- `SourceAttributionCoordinator.refresh` 新增默认参数 `primarySourceID`，不再硬编码 Open-Meteo。

### 分歧 / 地貌 / 天光
- `Core/Logic/SourceDivergenceEngine.swift`：温差 ≥3℃（实况或今日最高取较大者）与降水概率一方≥60%、另一方<20% 矛盾；nil 不当 0；`SourceDivergenceAlert`。
- `Core/Networking/ElevationProfileService.swift`：Open-Meteo `/v1/elevation` 9 点（中心+8 方位 10km）批量请求；`gridKey` 0.05° 格网；UserDefaults 缓存 30 天 TTL；`computeProfile` 输出 centerElevation/localRelief/dominantPeakBearing。
- `Core/Logic/TerrainProfileEngine.swift`：`TerrainType` 六类（coastal/alpine/mountainCity/riverValley/urbanPlain/aridDunes），`TerrainProfile`（ridgeProfile 12 点归一化，elevationMeters 为可选，缺测 tag 显示「海拔 --」），确定性山脊生成。
- `Core/UI/SolarSkyEngine.swift`：连续关键帧 RGB 插值（6 阶段 deepNight/dawn/morningGold/noonClear/goldenHour/blueHour），太阳高度角、日月弧线坐标；`widgetGradient` 供小组件。
- `Core/UI/TerrainSilhouetteShape.swift`：共享地形剪影 Shape；`Core/UI/Components/InfoPopoverButton.swift`。

### UI / Widget / 实时活动
- `ZhishengWeather/ContentView.swift` 改为 20 余行薄入口；拆分：
  - `HomeContainerView.swift`：导航/深链/任务调度/二段下拉状态机（70pt 刷新 light 触觉；70–115pt 胶囊「继续深拉 · 沉入纯净天气」，卡片流渐隐下沉、底层实景放大；≥115pt 松手 medium 进入 Pure；支持横滑切城；底部极简悬浮 Dock 含 实况/多源/雷达/观测/纯净；`credentialStore.revision` 变化会刷新主数据）；保留旧根任务（Spotlight、共享容器、卡片并发加载，补了台风加载供情境卡使用）。
  - `PureWeatherSceneView.swift`：TimelineView(.animation)+Canvas、连续天光、3–4 层地形剪影（含 CoreMotion 视差）、风驱动云/雨雪斜率、visibility+AQI 雾化、真实月相 symbol、沿海/河谷水面波光；24h 拖动时间轴 + 播放按钮，按 hourly 插值温度/天气码；上滑/底部横条退出。
  - `WeatherDetailFeedView.swift`：顶部城市·区+街道；无 WeatherModeBar；情境卡按需（官方预警/活跃台风/2h 降水/多源分歧）；`HomeSectionOrder.current()` 与 hidden 真正生效；多源/雷达/观测模式内容；长免责收纳到 (i) 弹窗。
  - `SourceComparisonView.swift`：逐字段来源、分段来源、分歧详情。
- `ZhishengWeather/WeatherAtmosphereBackground.swift`：`WeatherGlassCardModifier` 升级 `.ultraThinMaterial` + 高光描边 + 阴影。
- `ZhishengWeather/CityListView.swift`：改为沉浸式卡片墙（实时天空渐变 + 地形剪影 + 街道/行政区 + 温度 + 收藏/长按删除）。
- `ZhishengWeather/SettingsView.swift`：新增冷启动默认纯净实景 Toggle、国内首选源 Picker、彩云 Token 配置页。
- `ZhishengWeather/HomeDisplayPreferences.swift`：`zs.weather.coldStartPure` 与下拉阈值常量。
- `ZhishengWeather/WeatherDetailFeedView` + `DailyForecastRow/Section/FifteenDayView`：全周归一化蓝→橙温度区间条。
- `Core/UI/Components/HourlyStrip.swift`：修复 `isDaytime` 使用传入时区 + sunrise/sunset；上方加平滑温度折线与渐变填充；调用方透传 sunrise/sunset。
- `Core/UI/Theme.swift` + `RootView.swift`：新增 `\.weatherTheme` 环境值，RootView 移除 `.id(id)` 整树强刷；保留 `Theme.activePalette` 仅供旧测试/旧视图兼容。
- `ZhishengWeatherWidget/WidgetBackground.swift`：`backgroundView` 真正使用 weatherCode/isDay/colorScheme + terrain 剪影；后三档样式均接入；Small/Medium/Large 传 `terrain: entry.payload?.terrainProfile` 并显示街道副标题；`WidgetProvider` 重写为 `AppIntentTimelineProvider`，`ZhishengWidgetBundle` 使用唯一 `AppIntentConfiguration`（满足 SC-39/40/41）。
- `WeatherActivityAttributes.ContentState` 追加 `streetName`；`WeatherActivityContentBuilder`、`WeatherActivityManager`、`WeatherLiveActivity` 透传并在锁屏/展开态显示 `城市 · 街道`。
- 更新 `ZhishengWeatherTests/DataAttributionTests.swift` 一条旧守卫：彩云从「未接入禁列」改为「已接入必须署名」（测试函数数不变）。

## 3. 验证结果（本次实测）

- `xcodegen generate --spec project.yml`：exit 0
- `/bin/bash qa-static-check.sh`：**48/48 PASS，0 FAIL，0 WARN**
- 全量单测：**1538/1538 通过**（既有 1505 + 新增 33；新增文件：LocationInfoDisplayTests、PrimarySourceRouterTests、SourceDivergenceEngineTests、TerrainProfileTests、HourlyStripTimezoneTests、CaiyunSourceTests）
- iPhone 16 Plus 模拟器干净安装、授权定位、设置深圳坐标、启动 `com.zhisheng.weather` 成功；首屏显示新版顶栏、Dock、玻璃卡片，并成功补全「本地海拔 47m」；Simulator GUI 已在 Mac 打开（两个设备窗口，Plus 为本次构建）。
- 说明：干净安装默认选中城市仍为北京（`CityDirectory.initial()` 语义，本次未改自动切城市，以免破坏既有测试/行为）；当前位置项在定位成功并 upsert 后已带真实「城市·区/街道」，切到“当前位置”即可看到。截图时另一共享模拟器有其他会话的 App 干扰，已改用独立 iPhone 16 Plus 验证。

## 4. 踩坑与纪律（下次别再踩）

1. **静态门禁**：`qa-static-check.sh` 的 SC-42a 禁止 Core 出现 `\bSourceCredential\w*\b` 或 `\bCredentialStore\b` 标识；SC-10 禁止 `try! / fatalError / as!`；SC-11 禁止 Core 非注释 `Date()`；SC-39 要求 widget 目录非注释 `AppIntentConfiguration(` 恰 1 处、`StaticConfiguration` 0 处；SC-43 DailyForecastSection 非注释代码不能出现裸 `16`。改代码后必须重跑脚本。
2. **macOS bash 3.2**：`$var` 后紧跟中文全角字符会被当成变量名一部分导致 `unbound variable`；脚本里一律 `${var}`。`LC_ALL=C.UTF-8` 在 Mac 无效但脚本仍能跑（关键是 brace）。
3. **Core 缓存兼容**：现有 1505 项大量直接调用结构体 memberwise init；新增字段只能追加末尾 + 可选 + 默认 `= nil`，不得改既有字段顺序/类型/默认值；禁止为新缓存模型手写 `init(from:)` 或 payloadVersion。
4. **Swift 并发坑**：默认参数不能求值 `@MainActor` 的 `.shared`（放在 init 体内）；`async let` 闭包是非隔离上下文，访问 MainActor 的 model 状态/`CardVisibilityStore` 会报 `expression is async`，必须在进入 async let 前在 MainActor 一次性读出 Bool/状态（台风任务已按此修）。
5. **SwiftUI 类型检查**：Canvas/GeometryReader 中混合 `Double * CGFloat` 容易 `ambiguous use of operator` 或 type-check 超时；拆出显式 `let x: CGFloat` / `Double(...)` 子表达式。避免局部变量命名为 `max` / `min` 遮蔽标准函数（曾导致 `Int(min(max(...)))` 报 non-function）。
6. **并发 UI 测试**：模拟器可能被其他并行会话占用/切前台；验证 UI 用独立设备（如 iPhone 16 Plus）并用 `xcrun simctl` 指定设备名，避免误判。
7. **模拟器定位**：`simctl privacy <dev> grant location <bundle>` 要在安装 App 后执行；`simctl location <dev> set lat,lon` 可用；`simctl bootstatus <dev> -b` 等待启动。
8. **Widget 构建门禁**：早期代码用 StaticConfiguration 但静态门禁要求 AppIntentConfiguration；当前已统一到 `AppIntentConfiguration(kind:intent:provider:)` + `WeatherProvider: AppIntentTimelineProvider`。`WidgetCityIntentBuildProductTests` 要求 `WidgetCityIntent.swift` 位于 `ZhishengWeatherWidget/`，不要在 Core 再放同名文件。
9. **测试数量**：本轮结束时全量 1538（不是旧交接的 1505/其他数）；改完测试先跑 `xcodebuild build-for-testing` 再 `test-without-building`，新增测试文件后必须重新 build-for-testing。
10. **旧 handover 文档已过期**：`docs/handover/HANDOVER-CURRENT.md` 等是 2026-10-08 旧状态（路径 `C:\Users\Lenovo\WorkBuddy\...`、GitHub Actions 为唯一门禁等），**不要照旧文档执行**；以本文件和当前 Mac 环境为准。

## 5. 仍待人工/真机确认

- 真机或手动模拟器触控验证二段下拉手势、纯净实景 24h 时间轴拖动/播放、横滑切城动画。
- 配置真实彩云 Token 与和风凭据后，确认主屏/逐时/逐日/Widget/实时活动实际消费国内源，以及 401/403/429 自动回落日志/归因。
- 真机，特别是 `CLGeocoder` 街道级解析（模拟器/网络环境可能与真机不同），Widget 添加到桌面，实时活动灵动岛，App Group 共享容器在侧载重签下的行为。
- 设置页彩云 Token 保存、国内首选源切换后的即时刷新体验。

## 6. 下个会话续接话术

直接新开会话说：

> 继续 SkyLens / 枳生天气 iOS 任务。先读 `C:\Users\Lenovo\OneDrive\文档\ChatGPT\天气\docs\handover\SKYLENS-REFACTOR-2026-12-23.md`，真源在 SSH 主机 `macos-vm` 的 `~/ZhishengWeatherIOS`（用 `ssh -F "C:\Users\Lenovo\.ssh\config" macos-vm`）。不要重做已完成部分；先按交接文档跑 xcodegen、qa-static-check 和全量单测确认基线，再处理“仍待人工/真机确认”或新需求。

如果新会话支持读取 Codex 记忆，也可以说：
> 搜索记忆里的 `SkyLens iOS refactor 2026-12-23 handoff`，按交接继续。
