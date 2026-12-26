import SwiftUI

@MainActor
private enum ForecastText {
    static func precip(_ raw: String?) -> String? {
        guard let raw else { return nil }
        return ["rain": "雨", "snow": "雪", "ice": "冰粒或冻雨", "mixed": "混合降水",
                "none": "无降水", "unknown": "类型未知"][raw] ?? raw
    }

    static func time(_ raw: String?, _ zone: TimeZone, full: Bool = false) -> String? {
        guard let raw, let date = WeatherTimeFormatter.parseISO8601(raw) else { return nil }
        return WeatherTimeFormatter.string(from: date, format: full ? "M月d日 HH:mm" : "HH:mm", timeZone: zone)
    }

    static func number(_ value: Double?, _ unit: String = "") -> String? {
        guard let value, value.isFinite else { return nil }
        return String(format: value.rounded() == value ? "%.0f" : "%.2f", value) + unit
    }

    static func quantity(_ quantity: QWeatherQuantity?) -> String? {
        number(quantity?.value, quantity?.unit.map { " " + $0 } ?? "")
    }

    static func percent(_ fraction: Double?) -> String? {
        fraction.map { String(format: "%.0f%%", $0 * 100) }
    }
}

struct ObservationSummary: View {
    let detail: QWeatherObservation
    let snapshot: WeatherSnapshot
    let timeZone: TimeZone

    var body: some View {
        let first = [
            ForecastText.time(detail.validTime, timeZone).map { "实况 " + $0 },
            ForecastText.number(detail.windScale, "级").map { "风力 " + $0 },
            ForecastText.number(snapshot.uvIndex).map { "紫外线 " + $0 }
        ].compactMap { $0 }
        let second = [
            ForecastText.precip(detail.precipitationType),
            ForecastText.number(snapshot.precipitation, " mm").map { "降水量 " + $0 },
            ForecastText.quantity(detail.intensity).map { "强度 " + $0 }
        ].compactMap { $0 }
        VStack(alignment: .leading, spacing: 4) {
            if !first.isEmpty { Text(first.joined(separator: " · ")) }
            if !second.isEmpty { Text(second.joined(separator: " · ")) }
            ForEach(detail.attributions, id: \.self) { item in
                if let url = URL(string: item), url.scheme == "https" {
                    Link("和风天气 · 数据来源与声明", destination: url)
                } else { Text(item) }
            }
        }
        .font(.caption)
        .foregroundStyle(Theme.secondaryText)
    }
}

/// Details are constructed only for the selected date or hour.
struct ForecastExplorer: View {
    let model: QWeatherCardModel
    let timeZone: TimeZone
    let latitude: Double
    let longitude: Double
    @State private var hourly = false
    @State private var extended = QWeatherCardModel()
    @State private var wantsLongRange = false
    @State private var selectedDay = 0
    @State private var selectedHour = 0
    private var days: [QWeatherDay] { extended.days.count > model.days.count ? extended.days : model.days }
    private var hours: [QWeatherHour] { extended.hours.count > model.hours.count ? extended.hours : model.hours }

    var body: some View {
        List {
            Picker("预报类型", selection: $hourly) {
                Text("逐日 · \(days.count) 天").tag(false)
                Text("逐时 · \(hours.count) 小时").tag(true)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("forecast.tab")

            if hourly {
                if hours.indices.contains(selectedHour) {
                    let hour = hours[selectedHour]
                    Section {
                        Picker("当地时间", selection: $selectedHour) {
                            ForEach(hours.indices, id: \.self) { i in
                                Text(ForecastText.time(hours[i].forecastTime, timeZone, full: true) ?? "第 \(i + 1) 小时").tag(i)
                            }
                        }
                        .pickerStyle(.navigationLink)
                        stepper($selectedHour, count: hours.count)
                    }
                    Section("小时预报") {
                        field("天气", hour.condition?.text)
                        field("气温", ForecastText.quantity(hour.temperature))
                        field("体感", ForecastText.quantity(hour.feelsLike))
                        field("露点", ForecastText.quantity(hour.dewPoint))
                        field("紫外线指数", ForecastText.number(hour.uvIndex))
                        if let meters = QWeatherUnits.visibility(hour.visibility?.value, hour.visibility?.unit) {
                            field("能见度", WeatherDetailFeedView.visibilityText(meters))
                        }
                        common(hour.humidityFraction, hour.cloudCoverFraction, hour.pressure, hour.wind,
                               hour.windGust, hour.precipitation)
                    }
                } else { Text("当前时段没有逐时数据") }
            } else if days.indices.contains(selectedDay) {
                let day = days[selectedDay]
                Section {
                    Picker("当地日期", selection: $selectedDay) {
                        ForEach(days.indices, id: \.self) { i in
                            Text(QWeatherCard.dayText(days[i], timeZone: timeZone)).tag(i)
                        }
                    }
                    .pickerStyle(.navigationLink)
                    stepper($selectedDay, count: days.count)
                    field("最高气温", ForecastText.quantity(day.temperatureMax))
                    field("最低气温", ForecastText.quantity(day.temperatureMin))
                    field("平均气温", ForecastText.quantity(day.temperatureAvg))
                    field("紫外线峰值", ForecastText.number(day.uvIndexMax))
                }
                if let part = day.daytime { period("白天", part) }
                if let part = day.nighttime { period("夜间", part) }
                if let astro = day.astro {
                    Section("太阳与暮光 · 当地时间") {
                        time("日出", astro.sunrise)
                        time("太阳正午", astro.solarNoon)
                        time("日落", astro.sunset)
                        time("太阳午夜", astro.solarMidnight)
                        time("民用晨光", astro.civilDawn)
                        time("民用暮光", astro.civilDusk)
                        time("航海晨光", astro.nauticalDawn)
                        time("航海暮光", astro.nauticalDusk)
                        time("天文晨光", astro.astronomicalDawn)
                        time("天文暮光", astro.astronomicalDusk)
                    }
                    Section("月相与月球过境") {
                        field("月相", astro.moonPhaseText ?? astro.moonPhase)
                        time("月升", astro.moonrise)
                        time("月落", astro.moonset)
                        time("上中天", astro.moonTransit)
                        time("下中天", astro.moonUnderfoot)
                    }
                }
            } else { Text("当前日期没有逐日数据") }

            Section {
                if !wantsLongRange {
                    Button("请求更长预报 · 最多 30 天、240 小时") { wantsLongRange = true }
                    Text("仅点按后向和风追加一次逐日和一次逐时请求。可用范围及计费按你的服务账户执行。")
                } else if extended.isLoading {
                    ProgressView("正在扩展预报")
                } else {
                    if case .unavailable(let reason) = extended.state { Text("逐日未扩展 · " + reason) }
                    if case .unavailable(let reason) = extended.hourlyState { Text("逐时未扩展 · " + reason) }
                    Text("当前可查看 \(days.count) 天、\(hours.count) 小时。已保留可用数据。")
                }
                ForEach(Array(Set(model.attributions + extended.attributions)).sorted(), id: \.self) { item in
                    if let url = URL(string: item), url.scheme == "https" {
                        Link(item, destination: url)
                    } else { Text(item) }
                }
            } header: { Text("和风天气") }
            .font(.footnote)
        }
        .navigationTitle("和风预报详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task(id: wantsLongRange) {
            guard wantsLongRange else { return }
            await extended.load(latitude: latitude, longitude: longitude, days: 30, hours: 240)
        }
    }

    private func stepper(_ selection: Binding<Int>, count: Int) -> some View {
        Stepper("第 \(selection.wrappedValue + 1) / \(count) \(hourly ? "小时" : "天")",
                value: selection, in: 0...max(0, count - 1))
    }

    private func period(_ title: String, _ part: QWeatherDayPart) -> some View {
        Section(title) {
            time("开始", part.forecastStartTime)
            time("结束", part.forecastEndTime)
            field("天气", part.condition?.text)
            field("最高气温", ForecastText.quantity(part.temperatureMax))
            field("最低气温", ForecastText.quantity(part.temperatureMin))
            common(part.humidityFraction, part.cloudCoverFraction, part.pressure, part.wind,
                   part.windGustMax, part.precipitation)
        }
    }

    @ViewBuilder
    private func common(_ humidity: Double?, _ clouds: Double?, _ pressure: QWeatherQuantity?,
                        _ wind: QWeatherWind?, _ gust: QWeatherQuantity?, _ precip: QWeatherPrecipitation?) -> some View {
        field("湿度", ForecastText.percent(humidity))
        field("云量", ForecastText.percent(clouds))
        field("气压", ForecastText.quantity(pressure))
        field("风速", ForecastText.quantity(wind?.speed))
        field("风力", ForecastText.number(wind?.scale, "级"))
        if let degrees = wind?.direction?.degree, degrees.isFinite {
            field("风向", WindDirectionFormatter.text(from: degrees) + String(format: " %.0f°", degrees))
        } else if let compass = wind?.direction?.compass { field("风向", compass.uppercased()) }
        if let ms = QWeatherUnits.speed(gust?.value, gust?.unit) {
            field(hourly ? "阵风" : "最大阵风", WeatherDetailFeedView.windGustText(ms))
        }
        field("降水类型", ForecastText.precip(precip?.type))
        field("降水概率", ForecastText.percent(precip?.probability))
        field("降水量", ForecastText.quantity(precip?.amount))
        field("降水强度", ForecastText.quantity(precip?.intensity))
    }

    private func time(_ label: String, _ raw: String?) -> some View {
        field(label, ForecastText.time(raw, timeZone, full: true))
    }

    @ViewBuilder private func field(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty { LabeledContent(label, value: value) }
    }
}

/// The home feed keeps its compact strip. Long series are built only on navigation.
struct HourlyReadings: View {
    let points: [HourlyPoint]
    let timeZone: TimeZone

    var body: some View {
        List(points) { point in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(WeatherTimeFormatter.string(from: point.time, format: "M月d日 HH:mm", timeZone: timeZone))
                    Spacer()
                    Text(WMOCodeMapper.description(for: point.weatherCode))
                    Text(String(format: "%.1f°", point.temperature))
                }
                .font(.headline)
                let thermal = [
                    ForecastText.number(point.apparentTemperature, "°").map { "体感 " + $0 },
                    ForecastText.number(point.dewPoint, "°").map { "露点 " + $0 },
                    point.humidity.map { "湿度 \($0)%" }
                ]
                let sky = [
                    point.visibility.map { "能见度 " + WeatherDetailFeedView.visibilityText($0) },
                    ForecastText.number(point.cloudCover, "%").map { "云量 " + $0 },
                    ForecastText.number(point.uvIndex).map { "紫外线 " + $0 }
                ]
                let wind = [
                    point.windSpeed.map { "风速 " + WeatherDetailFeedView.windMetricText(speed: $0, degrees: point.windDirection) },
                    point.windGusts.map { "阵风 " + WeatherDetailFeedView.windGustText($0) }
                ]
                let water = [
                    ForecastText.number(point.precipitation, " mm").map { "降水 " + $0 },
                    ForecastText.number(point.precipitationProbability, "%").map { "概率 " + $0 },
                    ForecastText.number(point.freezingLevelHeight, " m").map { "零度层 " + $0 }
                ]
                line(thermal)
                line(sky)
                line(wind)
                line(water)
                if let pressure = point.pressureMSL {
                    Text("气压 " + WeatherDetailFeedView.pressureText(pressure)).font(.subheadline)
                }
            }
            .monospacedDigit()
            .padding(.vertical, 5)
        }
        .navigationTitle("逐小时指标")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }

    @ViewBuilder private func line(_ values: [String?]) -> some View {
        let items = values.compactMap { $0 }
        if !items.isEmpty { Text(items.joined(separator: " · ")).font(.subheadline) }
    }
}
