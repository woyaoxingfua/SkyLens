# SkyLens（晴观天气 · 枳生天气）0.3.0 收尾交接与可复用踩坑手册

> 更新时间：**2026-12-25** | 版本：**`0.3.0 (300)`** | 分支：**`feat/skylens-0.3.0`**（commit `86e0c8d` 起）
> 静态门禁：**48/48 PASS，0 FAIL，0 WARN** | 全量单测：**1592/1592 通过（0 失败）**

---

## 1. 环境与真源定位

| 项 | 位置 / 值 |
| --- | --- |
| Mac 编译真源（无 `.git`） | `macos-vm:~/ZhishengWeatherIOS`（`127.0.0.1:8022`，用户 `hao`） |
| Windows Git 备份仓库 | `c:\Users\Lenovo\WorkBuddy\2026-09-10-23-21-44\ZhishengWeatherIOS`（分支 `feat/skylens-0.3.0`，原 `main` 停在 `ad4c678`） |
| 工具链 | Xcode 16.1（Swift 6.0.2 / iOS 18.1 SDK），`xcodegen` 在 `/Users/hao/local/xcodegen/bin/xcodegen` |
| 独立测试模拟器 | `iPhone 16 Pro`（避免干扰并行会话占用的 `iPhone 16`） |
| 无签名真机 IPA | `build/ZhishengWeather-unsigned.ipa`（**5.4 MB**，双二进制 `arm64`，无 `_CodeSignature` / `embedded.mobileprovision`） |

> 清理说明：2026-12-25 已清理 Mac `/tmp/skylens-*`、临时截图、`build/ZhishengWeather.xcarchive` 与 `build/Payload`；下次构建需重新生成 DerivedData。

---

## 2. 0.3.0 已落地功能总览

- **多源路由与定位**：彩云 + 和风（实况/逐时/逐日）+ Open-Meteo 自动融合与降级回落；`CLGeocoder` 街道级反地理编码（2.5s 超时 + 500m 缓存）；分歧告警；海拔与地貌分类。
- **Phase 1 · Metal GPU 大气舞台**（`ZhishengWeather/WeatherAtmosphere/`）：连续天光散射、体积云、雨雪与玻璃水珠折射、真实月相与临边昏暗日面。
- **Phase 2 · 引擎 A（MapKit 3D 实景航拍）**（`RealWorld3DMapScene.swift`）：卫星/白模双风格，默认高地平线对齐（`terrainBlendStart = 0.27`，地景高度 `0.78`），俯仰抬平 `+4°`、距离拉近 `18%`，手势支持 360° 偏航与 `45°–82°` 仰俯。
- **Phase 3 · 引擎 C（Metal 真实 DEM 3D 物理浮雕）**（`ElevationGridService.swift`、`DEMTerrainMeshBuilder.swift`、`DEMReliefShaders.metal`、`DEMReliefMetalRenderer.swift`、`DEMRelief3DScene.swift`）：9×9 Open-Meteo 高程网格 + 30 天缓存 + 离线确定性 `fallbackGrid`；65×65 渲染网格、双频岩脊侵蚀微法线、低海拔水域天光波光、白模抗锯齿主/次等高线；默认 `4.5°–8°` 平视观山，手势支持 360° 环绕与 `2°–28°` 俯仰。
- **Phase 4 · 引擎 B（电影级分层美术）**（`CinematicLayeredScene.swift`）：单 Pass 全屏渲染天穹、云海、4 层空气透视远山、谷雾与实时镜像天光水面/日月碎光波纹，零接缝、零水印、零杂字；拖拽驱动横移视差与视平线上下微移。
- **纯净二楼与交互**（`HomeContainerView.swift`、`PureWeatherSceneView.swift`）：二段深拉进二楼（`.medium` 触觉 + 进度胶囊）；底部毛玻璃栏直接切换 B / A / C 引擎、`实景 / 白模` 与视角复位；空白舞台拖拽调视角、双击复位；上滑退出收束至底部拉条；主屏 Dock 底部留白扩至 `128pt` + 64pt 渐隐遮罩。

---

## 3. 本轮沉淀的可复用踩坑（下次别再踩）

### 视觉与图形（Metal / 透视）
1. **月亮尺寸与暗面挖黑**：月亮半径曾设为 `0.058`（面积为太阳近 6 倍）并用不透明灰黑圆盘 `mix` 遮盖夜空，产生极强压迫感。**正解**：保持自然克制比例（`0.021`），暗面改用柔和地球照**叠光**，绝不挖黑夜空。
2. **正午太阳发粉**：正午 `edgeNoon` 给过高橙红权重，在蓝天与冷灰云阴影对比下显粉。**正解**：正午过渡到纯净暖白金 `float3(1.04, 0.99, 0.91)`，仅低角度时混入橙色。
3. **天地拼贴割裂感 = 透视视平线错位**：MapKit 俯视 `70°–74°` 看屋顶时真实地平线在屏幕上方约 **27%–34%**；若强行给天空 55% 占比，会出现「地面仰望天空 + 高空俯拍屋顶」冲突。**正解**：不同机位对应不同 `terrainBlendStart`（航拍 `0.27` / 观山 `0.48` / 分层美术全屏单 Pass），并用顶部透明 `.mask` 宽幅羽化。
4. **Swift ↔ Metal 结构体零 padding 歧义**：严禁混用 `float3`；统一使用 `SIMD4<Float>` 与 `simd_float4x4`（16 字节对齐，32 字节顶点 `posElev + normalSlope`）。
5. **共享 Metal library 命名冲突**：`device.makeDefaultLibrary()` 会加载同一 target 下所有 `.metal` 文件；新增 shader 的所有结构体、辅助函数与入口函数必须加独立前缀（如 `DEM` / `dem_`）。

### Swift / SwiftUI / Xcode 16.1
6. **`@ViewBuilder` 内禁写裸可变语句**：在 `GeometryReader` 等 `@ViewBuilder` 闭包里对局部变量做 `var x = ...; x.field = ...` 会触发 `'buildExpression' is unavailable`；用立即执行闭包 `let x: T = { var tmp = ...; return tmp }()`。
7. **访问级别一致性**：`Coordinator` 内部的 `var` / `func` 不能标 `fileprivate` 同时引用同作用域内的 `private struct`（改 `struct` 即可）。
8. **Core 纪律与静态门禁**：Core 内仅允许 `import Foundation`（及 `simd`），禁 `UIKit`/`SwiftUI`/`Metal`/`Date()`/`try!`/`fatalError`/`as!`/`SourceCredential*`/`CredentialStore`，禁把局部变量命名为 `min`/`max`/`abs`/`stride`/`count` 遮蔽标准函数；每次改完必跑 `/bin/bash qa-static-check.sh`。
9. **向后兼容旧缓存与单测**：现有结构（如 `AtmosphereVisualState`）新增字段一律**追加末尾 + 默认值**；已有方法（如 `DEMTerrainMeshBuilder.camera`）新增参数一律**追加末尾 + 默认值**。

### Windows ↔ macOS SSH / Git 同步
10. **防 PowerShell 32KB 参数截断与引号吞 `$`**：
    - 大脚本切忌 Base64 拼进命令行；改为写本地 `.py` → `scp` → `python3 /tmp/xxx.py`（或通过 stdin 管道 `$py | ssh macos-vm "python3 -"`）。
    - 含 `$?` / `$rc` 的远端命令必须用 **PowerShell 单引号 `'...'`** 包裹，防止被本地提前展开。
11. **同步覆盖保护仓库元信息**：Mac 源码副本可能落后于 Windows `main` 的 `README.md` / `LICENSE`（如 `MITNC-1.0` 协议与「晴观天气 · SkyLens」更名）；同步时务必排除 `LICENSE`、`build/`、`.qweather/`、`.ci-tmp/`、`*.xcodeproj` 及含本机路径的 `tools/mac_ssh.py`，并用 `git diff` 复核 `README.md`。
12. **GitHub 邮箱隐私保护**：向 `woyaoxingfua` 推送的提交必须使用 noreply 邮箱 `166398578+woyaoxingfua@users.noreply.github.com`，避免 `GH007` 拒推。

### 真机分发证书限制
13. **自购分发证书下找不到小组件 / 不能换图标**：不是 IPA 包缺陷——Widget 必须同时用匹配的描述文件重签嵌套的 `ZhishengWeatherWidget.appex` 并保留 App Group `group.com.zhisheng.weather`，否则系统会直接隐藏小组件入口；备用图标同样依赖完整签入的 `Assets.car` 与一致的 Bundle ID。

---

## 4. 下次开场续接建议

- 如需推上 GitHub：在 Windows 仓库核对 `feat/skylens-0.3.0` 后推送（注意单次命令可带本地代理 `-c http.proxy=...`）。
- 如需继续打磨：真机反馈 `0.3.0` 自由视角手感、彩云/和风实测归因日志、或继续增强引擎 C 真实 DEM 海岸与岩石肌理。
