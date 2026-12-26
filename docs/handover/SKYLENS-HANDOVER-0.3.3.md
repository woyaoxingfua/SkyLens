# SkyLens 0.3.3 (303) · 天气数据、实况对照和连续推演

## 续接

Mac 正式目录 ~/ZhishengWeatherIOS，验收目录 ~/SkyLens033，Release 源码副本 ~/SkyLens033/release5。Windows 续接目录为天气/SkyLens033。保留 0.3.2 源码和未签名包于 Mac 的 ~/SkyLens033/rollback。未操作 WorkBuddy 或推送远端。

用 xcodegen generate 生成常规工程，bash qa-static-check.sh 检查。测试方案为 ZhishengWeather。另用 xcodegen generate --spec scene-tests.yml 生成带 SceneChecks 的工程，运行界面测试后恢复常规工程。签名需处理主程序和内嵌的 ZhishengWeatherWidget.appex，并匹配 App Group。

## 数据路径

- 和风 v1 原始值先在 Core/Networking/QWeatherCurrentMapper.swift 统一单位。visibility 无单位按米，显式 km、mi 转米，无法识别或超范围时留空。18570 米显示为 18.57 km。湿度兼容比例和带百分号单位的值。风速、阵风统一为 m/s，阵风等级按阵风速度换算，常风等级另存。实况时间、天气描述、降水强度与类型、来源署名继续传给展示层。
- 进入首页的未来 24 小时区域，点“查看全部 … 小时指标”。列表根据实际可用值展示体感、露点、湿度、能见度、云量、紫外线、风、降水、零度层和气压等。Open-Meteo 逐时增加湿度、露点、气压和云量。
- 多源 → 和风天气预报 → 查看逐时、昼夜与天文详情。和风主源常规请求 10 天、72 小时，预报卡可在 5 分钟内复用同一坐标和配置版本的结果。逐日查看昼夜分段、温度、风、降水和日月事件。分段降水量只在昼夜齐全时合计，阵风取最大值，分段概率取最高值。点“请求更长预报”另向和风发一次逐日和一次逐时请求，最多 30 天、240 小时，实际受账户和地区限制，可能计费。扩展只影响详情，某一路失败保留原数据。
- 和风或彩云为主源时，ZhishengWeather/OpenMeteoReference.swift 独立请求 Open-Meteo 实况，超时 9 秒，拒绝偏离当前超过 90 分钟的时间戳。温度、湿度、风速、风向、阵风、露点、能见度、气压和云量可对照。仅将缺失的可选值补入展示副本，标明来源。对照表和主快照不改写。切城需核对名称、坐标及请求身份。对照失败不阻断主天气，限流、网络故障、缺少数据各自显示原因。
- 这批工作针对已接入的实况、逐时和逐日数据。没有启用服务商全部产品，未用私人密钥验证和风实况或扩展额度。Open-Meteo 公开接口在北京坐标实测成功，不能保证用户所在地始终可达。
- 官方说明 [和风实况](https://dev.qweather.com/docs/api/weather/weather-current/) · [逐时](https://dev.qweather.com/docs/api/weather/weather-hourly-forecast/) · [逐日](https://dev.qweather.com/docs/api/weather/weather-daily-forecast/) · [Open-Meteo](https://open-meteo.com/en/docs)

## 交互和性能

- 推演按实际经过时间推进，目标每秒更新 30 次，连续插值风向、云量、雨雪强度、能见度等，跨北向走短弧。缺测时段不外推。右上角菜单可开启“跟随手机转动”。分层美术使用相对姿态驱动天空和近远景。静态观景及系统减弱动态效果会限制运动。3D 航拍保留 MapKit 手动视角。
- 首页和多源减少材质模糊和阴影，风图合并至 Canvas，复用格式化器，解码移出主线程。固定数量的竖排卡片改为 VStack，横向长列表按需构建。实验中全页 LazyVStack 的长间隔较多。
- iPhone 16 Pro 模拟器 iOS 18.1，Debug 固定天气，SceneChecks.testScrollProfile。每页 6 个手势。实况上下滑动各三次，多源向上三次和短回拖三次。只记录拖动和减速时的 CADisplayLink 回调间隔。多源内容随版本变化。一次采样无法代表真机 GPU 最终呈现、传感器、网络或持续发热。

| 版本 / 页面 | 样本 | 平均 ms | P95 ms | 最长 ms | 超过 25 ms | 超过 50 ms |
|---|---:|---:|---:|---:|---:|---:|
| 0.3.2 / 首页 | 880 | 16.78 | 16.67 | 37.98 | 6 | 0 |
| 0.3.3 / 首页 | 884 | 16.83 | 16.67 | 41.04 | 8 | 0 |
| 0.3.2 / 多源 | 267 | 16.92 | 16.67 | 44.91 | 3 | 0 |
| 0.3.3 / 多源 | 266 | 17.04 | 16.67 | 40.31 | 6 | 0 |

本轮未测出整体滚动改善。新旧版两页的 P95 均为 16.67 毫秒。超过 25 毫秒的间隔在首页从 6 次增至 8 次，多源从 3 次增至 6 次。多源最长间隔变短，首页最长间隔变长。模拟器没有复现真机持续卡顿。 Windows 的 build/checks/scroll.csv 保留中途两轮和最终结果。若真机仍卡，优先用 Instruments 的 Animation Hitches 和 Time Profiler 分开录制首页、多源和纯净模式。核对正在刷新的卡片、手势捕获及主线程布局耗时。

## 验证

- 1,618 项测试和 9 项 UI 测试通过，静态检查 48 项。加入切城保护前，iPhone SE 第三代另过 2 项 UI 检查。截图为固定测试值，不能当作线上实况。
- Release 归档成功，存在 35 条警告日志，含重复编译项、Swift 6 并发与枚举穷举提示。主程序与小组件版本均为 0.3.3 (303)，arm64。已核对 CRC、Metal 库、主图标及两个备用图标。未签名，未真机安装。
- SkyLens-0.3.3-303-unsigned.ipa，5,799,656 字节，SHA-256 19df28b660e40aa1210e7fc8f0af1bda5d73a8d498c359a0cd01091cda5542f3。
