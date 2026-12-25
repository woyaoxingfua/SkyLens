# SkyLens / 枳生天气 iOS · Phase 3（引擎 C）交接文档（2026-12-25）

> 真源目录：`macos-vm:~/ZhishengWeatherIOS`（SSH 别名 `macos-vm`，**非 Git 仓库**）。
> 本文件补记 2026-12-24 的 Phase 1 / Phase 2 成果与 2026-12-25 新完成的 Phase 3（引擎 C：真实 DEM 3D 物理浮雕）验证结果。旧交接文件均完整保留。

---

## 1. 当前已完成阶段

### Phase 1（2026-12-24，Codex 完成）
- Metal GPU 大气渲染引擎：`Core/Models/AtmosphereVisualState.swift`、`Core/Logic/AtmosphereStateBuilder.swift`、`ZhishengWeather/WeatherAtmosphere/AtmosphereShaders.metal`、`AtmosphereRenderer.swift`、`AtmosphereRendererView.swift`、`AtmospherePreviewView.swift`、`ZhishengWeatherTests/Phase1AtmosphereTests.swift`。

### Phase 2（2026-12-24，Codex 完成）
- 地景引擎 A（MapKit 真 3D 实景航拍）：`Core/Models/TerrainEngineMode.swift`（A/B/C 档位与 `zs.weather.sceneEngine` 持久化）、`ZhishengWeather/Terrain/TerrainScenePlan.swift`、`TerrainSceneRendering.swift`、`RealWorld3DMapScene.swift`、`PureWeatherStageView.swift`、`TerrainPreviewView.swift`、`ZhishengWeatherTests/Phase2TerrainTests.swift`。

### Phase 3（2026-12-25，已完成并实测通过）
- **Core 层**（严守仅 `import Foundation` / `simd`、无 `Date()` / `try!` / `fatalError` / `as!`）：
  - `Core/Networking/ElevationGridService.swift`：`ElevationGrid` + `ElevationGridService`（Open-Meteo `/v1/elevation` 9×9=81 点规则网格、0.05° 格网键、30 天 UserDefaults 缓存、离线确定性 `fallbackGrid(...)`）。
  - `Core/Logic/DEMTerrainMeshBuilder.swift`：`DEMTerrainMeshData` + `DEMCameraParameters` + `DEMTerrainMeshBuilder`（双线性插值网格、中心差分归一化法线、日月光照方向切换、沉浸式俯瞰相机与陀螺仪视差）。
- **Metal 渲染层**（`ZhishengWeather/Terrain/`）：
  - `DEMReliefShaders.metal`：`dem_terrain_vertex` / `dem_terrain_fragment`，自然物理浮雕（海拔/坡度分层 + 积雪 + 降雨湿润高光 + 微观 fBM 法线细节）与 3D 白模等高线（抗锯齿主/次等高线）双风格，远景雾化与天穹无缝衔接。
  - `DEMReliefMetalRenderer.swift`：`MTKViewDelegate`，16 字节对齐 `DEMUniforms` / 32 字节 `DEMPackedVertex`、深度缓冲 + Alpha 混合、65×65 渲染网格、省电闸门。
  - `DEMRelief3DScene.swift`：`UIViewRepresentable` + `TerrainSceneRendering`（`mode = .c`），首帧以 `fallbackGrid` 立即可见，后台异步拉取真实 9×9 DEM 热更新 GPU 缓冲，`dismantleUIView` 完整清理任务与观察者。
- **UI 接线**（保留全部现有成果）：
  - `ZhishengWeather/Terrain/PureWeatherStageView.swift`：新增可选 `previewMode: TerrainEngineMode? = nil`，`case .c` 接入 `DEMRelief3DScene.self`，并对引擎 C 调整外部雾层叠加权重以保留清晰浮雕与等高线层次。
  - `ZhishengWeather/Terrain/TerrainSceneRendering.swift`：新增 `TerrainEnginePicker`（支持 `.a`「3D 实景航拍」与 `.c`「DEM 物理浮雕」切换，兼容 `.b`）。
  - `ZhishengWeather/SettingsView.swift`：设置页接入 `TerrainEnginePicker()`，并在 `#if DEBUG` 高级区块新增 `TerrainPreviewView()` 入口。
  - `ZhishengWeather/Terrain/TerrainPreviewView.swift`：新增引擎 A / C 切换器并支持 `-engineA` / `-engineC` 启动参数。
- **单元测试**：
  - `ZhishengWeatherTests/Phase3DEMTerrainTests.swift`（新增 9 条用例，涵盖格网键、9×9 采样与高纬钳制、URL 校验、缺失/非有限兜底、确定性回退、30 天缓存与过期重拉、33×33 网格/法线/振幅、昼夜光照、相机防抖与非法值）。

---

## 2. 验证结果（2026-12-25 实测）

- `xcodegen generate --spec project.yml`：exit 0
- `/bin/bash qa-static-check.sh`：**48/48 PASS，0 FAIL，0 WARN**（用例总数 **1591**）
- `xcodebuild build-for-testing`（`iPhone 16 Pro`, Xcode 16.1）：`** TEST BUILD SUCCEEDED **`（Phase 3 文件零错误、零警告）
- `xcodebuild test-without-building`：`Executed 1591 tests, with 0 failures (0 unexpected) in 81.710 (84.774) seconds`
- **模拟器截屏实测（`iPhone 16 Pro`）**：
  - `-terrainPreview -engineC coast -terrainClean`（自然物理浮雕）：地形横向满幅铺开无方片边界，与蓝天太阳自然融合，山体明暗层次清晰。
  - `-terrainPreview -engineC sunset`（3D 白模等高线）：晚霞天光与暖白石膏山脊无缝衔接，抗锯齿主/次等高线清晰锐利。
  - 首轮截屏发现的方片边缘与纹理偏平问题已通过相机拉近 + 65×65 网格 + fBM 微法线 + 等高线对比度强化修复并复测通过。

---

## 3. 剩余待办与建议下一步

1. **Phase 4（引擎 B：电影级分层美术）**：`PureWeatherStageView` 中 `case .b` 目前暂回落引擎 A（`RealWorld3DMapScene`），待实现分层美术地景引擎后接入。
2. **真机 / 人工交互验收**（沿用 2026-12-23 交接 §5）：真实彩云/和风凭据联调、二段下拉与 24h 时间轴触控体验、Widget 桌面添加、灵动岛、侧载重签下 App Group 容器行为、真机 `CLGeocoder` 街道级解析。
3. **版本控制与同步**：Mac 真源目录 `~/ZhishengWeatherIOS` 目前无 `.git`；如需推送回 GitHub，请先确认同步策略并避免覆盖 Windows 旧副本。
4. **备注**：本轮构建产物仍留在 `/tmp/skylens-dd`（增量编译快）；`iPhone 16 Pro` 验证后已关机，未干扰 `iPhone 16`。

---

## 4. 2026-12-25 晚间增量：Phase 4（引擎 B）+ 透视对齐 + Dock 精修 + 无签名真机 IPA

- **Phase 4 引擎 B（电影级分层美术）**：新增 `ZhishengWeather/Terrain/CinematicLayeredScene.swift`（单 Pass 全屏渲染天穹、云海、4 层空气透视远山、谷雾与实时天光水面倒影）。
- **视觉问题根治（`AtmosphereShaders.metal`）**：
  - 月亮半径由 `0.058` 缩至 `0.021`（面积缩约 87%），暗面改为通透地球照叠光，消除黑洞眼球压迫感。
  - 正午太阳边缘修正为纯净暖白金，消除透云粉色光环伪影。
  - 移除水面两侧对称半圆阴影（`bankMask`），柔化山脚谷雾与水岸交界。
- **物理透视视平线对齐（`PureWeatherStageView.swift` / `DEMTerrainMeshBuilder.swift`）**：
  - 引擎 A（MapKit 俯视 70°–74°）：`terrainBlendStart = 0.27`，地景高度 `0.78`，顶部平滑透明渐隐 `.mask`；天空占比收至约 30%。
  - 引擎 C（DEM 物理浮雕）：`terrainBlendStart = 0.48`，相机俯角压低为 `6.5°–10.5°` 平视观山机位；`DEMReliefShaders.metal` 自然色板降饱和优化。
- **主屏 Dock 过渡精修（`HomeContainerView.swift`）**：底部滚动留白 `112 → 128`，增加 64pt 底部柔和渐隐 `.mask`。
- **UI 入口**：`TerrainEnginePicker` 与 `TerrainPreviewView` 已开放 A / B / C 三档切换。

### 最终复核与无签名真机 IPA 产物
- `/bin/bash qa-static-check.sh`：**48/48 PASS，0 FAIL，0 WARN**（用例总数 **1591**）
- `xcodebuild build-for-testing` + `test-without-building`（`iPhone 16 Pro`）：**`** TEST BUILD SUCCEEDED **` / 1591/1591 全部通过（0 失败）**
- `bash ./build-local.sh`：**`** ARCHIVE SUCCEEDED **`**
  - Mac 产物：`~/ZhishengWeatherIOS/build/ZhishengWeather-unsigned.ipa`（**5.3 MB**）
  - Windows 回传：`c:\Users\Lenovo\WorkBuddy\2026-09-10-23-21-44\ZhishengWeatherIOS\build\ZhishengWeather-unsigned.ipa`
  - 版本：`0.2.0 (200)`
  - 校验：主 App 与 Widget 扩展二进制均为 `Mach-O 64-bit executable arm64`，不含 `_CodeSignature` 与 `embedded.mobileprovision`。
  - 侧载提醒：使用 Sideloadly / AltStore / Feather 重签时请保留 App Group `group.com.zhisheng.weather`。

---

## 5. 2026-12-25 · 0.3.0 (300) 交互式视角 + 纯净二楼引擎切换栏 + 引擎 C 精修

- **自由视角控制与更低默认机位**：
  - `Core/Models/AtmosphereVisualState.swift`：末尾追加 `cameraYawOffsetDegrees`、`cameraPitchOffsetDegrees`（默认 0）。
  - `ZhishengWeather/Terrain/RealWorld3DMapScene.swift`（引擎 A）：默认俯仰抬平 `+4°`、距离拉近 `18%`，手势支持 360° 环顾与 `45°–82°` 仰俯。
  - `Core/Logic/DEMTerrainMeshBuilder.swift` + `DEMReliefMetalRenderer.swift`（引擎 C）：默认压低至 `4.5°–8°` 平视观山，支持 360° 环绕与 `2°–28°` 俯仰。
  - `ZhishengWeather/WeatherAtmosphere/AtmosphereRenderer.swift` + `AtmosphereShaders.metal`（引擎 B）：拖拽驱动 4 层远山横移视差与视平线上下微移。
- **引擎 C 自然细节精修**（`DEMReliefShaders.metal`）：双频岩脊侵蚀微法线 + 低海拔平缓区域海湾/湖面天光波光反射。
- **纯净二楼 UI 直接切引擎**（`PureWeatherSceneView.swift`）：底部 24h 时间轴上方新增毛玻璃切换栏（`分层美术 / 3D 航拍 / DEM 浮雕` + `实景 / 白模` + 视角复位按钮）；拖拽舞台调视角、双击复位；上滑退出收束至底部拉条。
- **二楼下拉手感升级**（`HomeContainerView.swift`）：跨入二楼段位触发 `.medium` 触觉反馈，胶囊新增动态图标与进度条。
- **版本与验证**：
  - `project.yml` 升至 **`0.3.0 (300)`**；`README.md` 补充纯净二楼与三套地景引擎说明。
  - `qa-static-check.sh`：**48/48 PASS，0 FAIL，0 WARN**（用例总数 **1592**）
  - `xcodebuild build-for-testing` + `test-without-building`（`iPhone 16 Pro`）：**`** TEST BUILD SUCCEEDED **` / 1592/1592 全部通过（0 失败）**
  - 无签名真机 IPA：`ZhishengWeather-unsigned.ipa`（**5.4 MB**，`0.3.0 (300)`，双二进制均为 `arm64`，无签名残余）。
