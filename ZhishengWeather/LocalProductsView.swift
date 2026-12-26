import SwiftUI

struct LocalReading: Sendable {
    let title: String
    let lines: [String]
    init(_ title: String, _ lines: [String?]) {
        self.title = title
        self.lines = lines.compactMap { $0 }.filter { !$0.isEmpty }
    }
}

struct LocalReport: Sendable {
    let rows: [LocalReading]
    let sources: [String]
    let fetched: Date

    private struct Payload: Decodable {
        struct Metadata: Decodable { let attributions: [String]? }
        struct Reference: Decodable { let sources, license: [String]? }
        struct Minute: Decodable { let fxTime, precip, type: String? }
        struct Advice: Decodable { let generalPopulation, sensitivePopulation: String? }
        struct Health: Decodable { let effect: String?; let advice: Advice? }
        struct Amount: Decodable { let value: Double?; let unit: String? }
        struct Pollutant: Decodable { let name: String?; let concentration: Amount? }
        struct Index: Decodable {
            let name, category, aqiDisplay: String?
            let aqi: Double?
            let primaryPollutant: Pollutant?
            let health: Health?
        }
        struct Air: Decodable {
            let forecastTime, forecastStartTime: String?
            let indexes: [Index]?
            let pollutants: [Pollutant]?
        }
        struct Station: Decodable { let name: String? }
        struct Life: Decodable { let date, name, level, category, text: String? }
        struct Alert: Decodable {
            let headline, senderName, description, instruction, effectiveTime, expireTime: String?
        }
        let metadata: Metadata?
        let reference: Reference?
        let code, summary, updateTime: String?
        let minutely: [Minute]?
        let daily: [Life]?
        let alerts: [Alert]?
        let indexes: [Index]?
        let pollutants: [Pollutant]?
        let stations: [Station]?
        let hours, days: [Air]?
    }

    static func decode(_ data: Data, product: LocalProduct, zone: TimeZone, now: Date) throws -> Self {
        let p = try JSONDecoder().decode(Payload.self, from: data)
        if let code = p.code, code != "200" { throw WeatherError.badStatus(Int(code) ?? 500) }
        var rows = [LocalReading]()
        let iso = ISO8601DateFormatter()
        let compact = DateFormatter()
        compact.locale = Locale(identifier: "en_US_POSIX")
        compact.dateFormat = "yyyy-MM-dd'T'HH:mmXXXXX"
        let display = DateFormatter()
        display.locale = Locale(identifier: "zh_CN")
        display.timeZone = zone
        display.dateFormat = "M月d日 HH:mm"
        func local(_ raw: String?) -> String? {
            guard let raw else { return nil }
            guard let date = iso.date(from: raw) ?? compact.date(from: raw) else { return raw }
            return display.string(from: date)
        }
        func air(_ title: String, _ indexes: [Payload.Index]?, _ pollutants: [Payload.Pollutant]?) {
            for i in indexes ?? [] {
                let score = i.aqiDisplay ?? i.aqi.map { String(format: "%.0f", $0) } ?? "—"
                rows.append(LocalReading(title + " · " + (i.name ?? "AQI") + " " + score, [
                    i.category, i.primaryPollutant?.name.map { "首要污染物 " + $0 },
                    i.health?.effect, i.health?.advice?.generalPopulation.map { "一般人群 · " + $0 },
                    i.health?.advice?.sensitivePopulation.map { "敏感人群 · " + $0 }]))
            }
            let values = (pollutants ?? []).compactMap { item -> String? in
                guard let value = item.concentration?.value, let name = item.name else { return nil }
                return "\(name)  \(value) \(item.concentration?.unit ?? "")"
            }
            if !values.isEmpty { rows.append(LocalReading(title + " · 污染物浓度", values)) }
        }
        switch product {
        case .rain:
            if let summary = p.summary { rows.append(LocalReading(summary, [local(p.updateTime)])) }
            for m in p.minutely ?? [] {
                guard let t = local(m.fxTime), let amount = m.precip, let v = Double(amount), v.isFinite, v >= 0 else { continue }
                let kind = m.type == "rain" ? "雨" : m.type == "snow" ? "雪" : m.type ?? "降水"
                rows.append(LocalReading(t + " · " + amount + " mm", ["5 分钟累计 · " + kind]))
            }
        case .life:
            for i in p.daily ?? [] {
                guard let name = i.name else { continue }
                rows.append(LocalReading((i.date ?? "") + " · " + name,
                                         [i.category, i.level.map { "等级 " + $0 }, i.text]))
            }
        case .alert:
            if let alerts = p.alerts, alerts.isEmpty { rows.append(LocalReading("本次查询未返回生效预警", [])) }
            for a in p.alerts ?? [] {
                rows.append(LocalReading(a.headline ?? "气象预警", [a.senderName,
                    local(a.effectiveTime).map { "生效 " + $0 }, local(a.expireTime).map { "到期 " + $0 },
                    a.description, a.instruction]))
            }
        case .air:
            air("实况", p.indexes, p.pollutants)
            let stations = p.stations?.compactMap(\.name) ?? []
            if !stations.isEmpty { rows.append(LocalReading("监测站", stations)) }
        case .hours, .days:
            for a in (product == .hours ? p.hours : p.days) ?? [] {
                air(local(a.forecastTime ?? a.forecastStartTime) ?? "预报", a.indexes, a.pollutants)
            }
        }
        guard !rows.isEmpty else { throw WeatherError.dataMissing("暂无数据") }
        let refs = (p.reference?.sources ?? []) + (p.reference?.license ?? [])
        return Self(rows: rows, sources: (p.metadata?.attributions ?? []) + refs, fetched: now)
    }
}

private actor LocalCache {
    static let shared = LocalCache()
    struct Key: Hashable {
        let product: LocalProduct
        let lat, lon: Double
        let zone: TimeZone
        let revision: Int
    }
    private var entries = [Key: LocalReport]()
    private var pending = [Key: Task<LocalReport, Error>]()

    func fetch(_ key: Key, credentials: QWeatherCredentials) async throws -> LocalReport {
        let now = Date()
        entries = entries.filter { (0..<$0.key.product.ttl).contains(now.timeIntervalSince($0.value.fetched)) }
        if let hit = entries[key] { return hit }
        if let task = pending[key] { return try await task.value }
        let task = Task {
            let service = QWeatherService(credentials: credentials, now: { Date() })
            let bytes = try await service.fetchExtra(key.product, latitude: key.lat, longitude: key.lon)
            return try LocalReport.decode(bytes, product: key.product, zone: key.zone, now: Date())
        }
        pending[key] = task
        defer { pending[key] = nil }
        let report = try await task.value
        if entries.count >= 32, let oldest = entries.min(by: { $0.value.fetched < $1.value.fetched }) {
            entries[oldest.key] = nil
        }
        entries[key] = report
        return report
    }
}

struct LocalProductsView: View {
    let lat, lon: Double
    let zone: TimeZone
    let china: Bool
    @State private var selection: LocalProduct?
    @State private var fetching = false
    @State private var report: LocalReport?
    @State private var failure: String?
    var body: some View {
        List {
            Section {
                ForEach(LocalProduct.allCases.filter { china || $0 != .rain }) { item in
                    Button {
                        selection = item
                        fetching = true
                        report = nil
                        failure = nil
                        Task { await load(item) }
                    } label: {
                        HStack {
                            Label(item.rawValue, systemImage: item.icon)
                            Spacer()
                            if selection == item {
                                if fetching { ProgressView() } else { Image(systemName: "checkmark") }
                            }
                        }
                    }
                    .disabled(fetching)
                }
            } header: {
                Text(String(format: "和风天气 · %.2f, %.2f", lat, lon))
            } footer: {
                Text("点选一项最多发起一次请求，缓存命中不重复请求。账户共享免费额度，超额可能计费。预警为单次查询，点按可重新查询，1 分钟内复用结果。请以当地官方最新发布为准。")
            }
            if let failure { Text(failure).foregroundStyle(.secondary) }
            if let report, let selection {
                Section {
                    ForEach(report.rows.indices, id: \.self) { i in
                        let row = report.rows[i]
                        VStack(alignment: .leading, spacing: 6) {
                            Text(row.title).font(.headline)
                            ForEach(row.lines.indices, id: \.self) { j in
                                Text(row.lines[j]).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 4)
                    }
                } header: {
                    Text(selection.rawValue + " · 查询于 " + WeatherTimeFormatter.string(from: report.fetched, format: "M月d日 HH:mm", timeZone: zone))
                } footer: {
                    Text((["和风天气"] + report.sources).joined(separator: " · "))
                }
            }
        }
        .navigationTitle("和风专项查询")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .onChange(of: SourceCredentialStore.shared.revision) { _, _ in report = nil }
    }

    @MainActor private func load(_ item: LocalProduct) async {
        defer { fetching = false }
        let store = SourceCredentialStore.shared
        guard let credentials = store.credentials() else { failure = "请先在设置中配置和风天气"; return }
        let key = LocalCache.Key(product: item, lat: lat, lon: lon, zone: zone, revision: store.revision)
        do {
            let result = try await LocalCache.shared.fetch(key, credentials: credentials)
            guard store.revision == key.revision else { failure = "配置已更改，请重新查询"; return }
            report = result
        } catch WeatherError.badStatus(let code) {
            failure = "和风返回 \(code)，请核对权限、覆盖范围与额度。"
        } catch { failure = "未取得有效数据，请检查网络或稍后再试。" }
    }
}
