# 晴观天气 · SkyLens

> 独立从零实现的原生 iOS 多视角天气 App。无广告、无账号、无埋点，零第三方依赖。

![平台](https://img.shields.io/badge/iOS-17.0%2B-3BA0F5?style=flat-square)
![Swift](https://img.shields.io/badge/Swift-5.9-FF6F1E?style=flat-square)
![依赖](https://img.shields.io/badge/dependencies-0-31C9DB?style=flat-square)
![许可](https://img.shields.io/badge/license-MITNC--1.0-31C9DB?style=flat-square)

SkyLens（晴观天气）是一个完全使用 **Swift + SwiftUI** 独立编写的原生 iOS 天气应用。采用动态天空渐变背景与统一玻璃态卡片，将天气信息拆分为 **实况 / 多源 / 雷达 / 观测** 四种浏览视角，既适合日常一眼看懂冷暖阴晴，也满足多源对照与深度气象观测需求。

> 说明：最初是在论坛看到 Android 开源项目 [zhishengplus/ZhishengWeather](https://github.com/zhishengplus/ZhishengWeather) 的分享贴才产生了做一个纯净、无广告原生 iOS 天气 App 的想法；本工程从零独立实现，未复用原项目代码，文末「致敬与致谢」保留了对原作者的真诚感谢。

---

## 核心功能

**纯净二楼与三套地景引擎**（主页深拉进入，支持底部直接切换电影分层美术 / 3D 实景航拍 / DEM 物理浮雕，拖拽自由环顾与仰俯视角、双击复位，附 24 小时推演时间轴）

**四种看天气视角**（顶部一键切换，状态自动记忆）

- **实况**： Hero 天气主卡（动态天空背景随天气码 / 昼夜 / 深浅色自适应）→ 24 小时逐时预报 → 3 / 7 / 15 天逐日预报 → 日出日落、月相、昨日对比、短时降水、生活指数与官方预警。
- **多源**：和风天气（可选配置个人凭据）、MET Norway 交叉校验与 Open-Meteo 集合预报不确定性对照，逐字段标注真实来源，不做无依据的平均融合。
- **雷达**：RainViewer 降雨雷达图、卫星云图与台风路径追踪。
- **观测**：逐时降水与风力图表、空气质量 24 小时趋势与污染物明细、潮汐、洪水、地震、历史天气与气候档案。

**灵动岛、小组件与个性化**

- **灵动岛 / 实时活动**：基于 iOS 17 `ActivityContent`，自动缓存最新快照，开启后即时显示温度、天气、城市与体感等核心字段。
- **桌面小组件**：支持小 / 中 / 大三种尺寸，提供「天空渐变 / 纯净实底 / 柔光磨砂」三种背景样式；采用 `StaticConfiguration` + `TimelineProvider`，在无签名与自签侧载环境下也能正常拉取实时天气数据。
- **三套现代图标**：默认 **晴空**，以及备用 **星夜**、**细雨**（可在设置中切换）。
- **精简设置页**：外观、单位、数据源与诊断分层清晰，默认不干扰主界面阅读。

<details>
<summary>完整字段清单（展开查看细节）</summary>

- **实况 18 项**：气温 / 体感 / 湿度 / 天气码 / 风速风向 / 昼夜 / 气压 / 能见度 / 露点 / 云量 / 阵风 / 降水量 / 雨 / 阵雨 / 降雪 / UV 指数
- **逐时 8 项序列**（24 小时，按城市当地时区渲染）：气温 / 天气码 / 降水概率 / 降水量 / 风速 / 阵风 / 体感温度 / 风向
- **逐日 17 项**：高低温 / 天气码 / 降水概率 / 降水合计 / 雨合计 / 降雪合计 / 最大风速 / 最大阵风 / 主导风向 / 昼长 / 日照时数 / 体感高低温
- **三档切换**：3 / 7 / 15 天，另有 15 天详情视图
- 月相、月出月落、昨日对比、决策摘要、雨伞提醒（本地通知）

</details>

---

## 下载与安装

本项目产出**未签名的 IPA**，可用 Sideloadly / AltStore / TrollStore 等工具重签后安装。**未上架 App Store，也无需付费开发者账号。**

1. 到 [Actions 页面](https://github.com/woyaoxingfua/SkyLens/actions) 下载未签名 IPA 产物（或从源码自行构建，见「开发者」一节）。
2. 使用上述工具重签安装。
3. **打开一次主 App** —— 触发首次取数并同步最新快照。
4. 确认版本：进入 **设置 → 关于**，版本号形如 `0.2.0 (200)`（括号内为构建号）。

### 从旧版自签包覆盖升级说明

- **数据兼容**：为保留早期自签用户的本地设置、收藏城市、API 凭据、卡片排序与历史记录，工程目前**继续沿用原 Bundle ID（`com.zhisheng.weather`）与全部既有 `zs.weather.*` 存储键**，以及旧版图标的内部 `rawValue`。只要不卸载旧版并使用相同 Bundle ID 覆盖安装，本地数据会完整保留。
- **小组件提示**：由于小组件已从 `AppIntentConfiguration` 切换为 `StaticConfiguration`，覆盖升级后请长按移除桌面上旧的小组件实例，再重新添加一次即可。

---

## 隐私

这几件事是刻意的选择：

- **不要账号**，没有登录流程，没有用户身份。
- **不采集、不上报**：没有分析 SDK、没有埋点、没有崩溃上报。
- **只连天气与观测接口**：核心免 Key 域名包括：

  | 域名 | 用途 |
  |---|---|
  | `api.open-meteo.com` | 主源：实况 / 逐时 / 逐日 |
  | `air-quality-api.open-meteo.com` | 空气质量 |
  | `archive-api.open-meteo.com` | 历史 / 气候档案 |
  | `ensemble-api.open-meteo.com` | 集合预报（不确定性） |
  | `geocoding-api.open-meteo.com` | 城市搜索 |
  | `api.sunrise-sunset.org` | 日出日落 / 昼长 |
  | `api.met.no` | MET Norway（交叉校验） |

  可选功能还会按需访问雷达、地震、洪水、潮汐及用户自行配置凭据的和风天气等公开接口。

- **定位权限**（`NSLocationWhenInUse`）**可以不给**。拒绝后会回退到默认城市（北京），手动搜索城市一样可用；定位仅用于确定当前位置，不上传存储。

---

## 数据来源

| 源 | 角色 | 提供 | 凭据 |
|---|---|---|---|
| **Open-Meteo forecast** | 主源 | 实况 / 逐时 / 逐日 / 短时降水 | 免 Key |
| Open-Meteo air-quality | 辅助 | 空气质量 | 免 Key |
| sunrise-sunset.org | 辅助 | 日出 / 日落 / 昼长 | 免 Key |
| **MET Norway** | 辅助 | 气温 / 气压 / 湿度 / 云量 / 风速 / 风向 | 免 Key |
| **和风天气（可选）** | 辅助 | 多源对照 / 实况与预报补充 | 用户自备 |

四条设计约定：

- **多源不是"取平均"**：主源某个字段有值，**绝不被备源覆盖**；也**绝不融合**——每个字段只选择并标注一个来源。
- **某源不可靠会自动退场**：连续缺失或 `401/403` 摘除，`429` 冷却 10 分钟。主源不参与自动摘除。
- **用量克制**：同源字段合并在单条 URL 请求中；集合预报走独立域名并节流；气候档案进入页面才请求并本地缓存。
- **扩展新源成本低**：详见 `docs/handover/ARCH-zhisheng-ios-multi-source.md`。

---

## 已知限制

- **逐日预报最多 15 天**：服务端在 `forecast_days=16` 时，第 16 天只填充到下午、其余为 `null`（其明文行为）。因此**接口取 16 天，UI 只承诺 15 天，第 16 天作为截断日不进 UI**。
- **无后台定时刷新**：数据在 App 前台刷新（冷启动 / 回前台节流 / 手动下拉 / 小组件深链强刷），以及由系统调度小组件 `TimelineProvider`。
- 月相为近似算法（±1.85 天量级），月出月落为本地近似（±10min），非天文精确值。
- 中国等非原生覆盖区的分钟级降水是逐小时插值，不是实况外推。
- 历史天气依赖 ERA5 再分析资料，有约 5 天滞后，非实况观测。

---

## 开发者

Windows 上也能修改代码，编译与测试需在 macOS + Xcode 环境下进行。

```bash
brew install xcodegen
xcodegen generate --spec project.yml   # 生成 ZhishengWeather.xcodeproj（project.yml 是唯一真源）
```

**工程结构**

```text
project.yml                  XcodeGen 工程定义（*.xcodeproj 不入库）
Core/                        ★ 主 App 与小组件共用编译：模型 / 逻辑 / 存储 / 网络
ZhishengWeather/             主 App：动态天空背景 / 四模式视图 / 设置 / 定位
ZhishengWeatherWidget/       小组件（StaticConfiguration）与灵动岛实时活动
ZhishengWeatherTests/        XCTest 单元测试（当前 1505 项通过）
qa-static-check.sh           静态门禁检查脚本
docs/                        架构与交接文档
```

> `Core/` 被两个 target 同时编译，禁止 `import UIKit`、禁止 `try!` / `fatalError` 与任何凭据读取。

**无签名 Release IPA 打包**（不使用 `xcodebuild -exportArchive`）：

```bash
xcodebuild archive \
  -project ZhishengWeather.xcodeproj \
  -scheme ZhishengWeather \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath build/ZhishengWeather.xcarchive \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
mkdir -p build/Payload
cp -R build/ZhishengWeather.xcarchive/Products/Applications/ZhishengWeather.app build/Payload/
(cd build && zip -qry ZhishengWeather-unsigned.ipa Payload)
```

---

## 致敬与致谢

- **特别致敬 [zhishengplus/ZhishengWeather](https://github.com/zhishengplus/ZhishengWeather)（MIT）**：最初正是在论坛看到作者的分享帖子，才萌生了在 iOS 上做一个纯净、无广告、支持多源对照的原生天气 App 的想法。虽然本项目从零以 Swift / SwiftUI 独立编写，并未复用原项目的代码，但非常感谢原作者带来的灵感启发与开源分享。
- **气象数据源致谢**：感谢 [Open-Meteo](https://open-meteo.com)、[MET Norway](https://api.met.no) 与 [sunrise-sunset.org](https://sunrise-sunset.org) 等免注册开放接口提供可靠的数据服务。
- **许可协议**：本项目使用 **MIT + NO CLAUDE License (MITNC-1.0)**（又称 MIT No Anthropic），见 [LICENSE](LICENSE)。
