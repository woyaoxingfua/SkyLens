//
//  CityListView.swift
//  ZhishengWeather（主 App target）
//
//  沉浸式城市卡片墙：每张卡带该城市实时天空渐变、迷你地形剪影、
//  行政/街道信息与温度；星标、切换、添加、删除全部经既有 ViewModel 动作。
//

import SwiftUI
import MapKit

@MainActor
struct CityListView: View {

    let viewModel: WeatherViewModel
    @State private var searchModel: CitySearchModel
    @State private var showMinimumHint: Bool = false
    @State private var minimumHintTask: Task<Void, Never>?
    @State private var locating = false
    @State private var locationError: String?

    init(viewModel: WeatherViewModel) {
        self.viewModel = viewModel
        _searchModel = State(initialValue: CitySearchModel(provider: GeocodingService()))
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                HStack(spacing: 12) {
                    Button {
                        locating = true
                        Task {
                            locationError = await viewModel.useDeviceLocation()
                            locating = false
                        }
                    } label: {
                        Label(locating ? "定位中…" : "使用当前位置", systemImage: "location.fill")
                    }
                    .disabled(locating)
                    NavigationLink {
                        ScenePinPicker(city: viewModel.directory.selectedCity) { city in
                            Task { await viewModel.addAndSelect(city) }
                        }
                    } label: {
                        Label("地图选点", systemImage: "mappin.and.ellipse")
                    }
                    .disabled(locating)
                }
                .buttonStyle(.bordered)
                if let locationError {
                    Text(locationError).font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(viewModel.directory.displayCities) { city in
                    cityCard(city)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 72)
        }
        .scrollIndicators(.hidden)
        .background(
            LinearGradient(colors: [Theme.background,
                                    Theme.surface.opacity(0.92)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        )
        .navigationTitle("城市管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    CitySearchView(searchModel: searchModel,
                                   onPick: { city in
                                       Task { await viewModel.addAndSelect(city) }
                                   })
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .foregroundStyle(Theme.accent)
                }
                .accessibilityLabel("添加城市")
            }
        }
        .safeAreaInset(edge: .bottom) {
            footer
        }
    }

    // MARK: - 城市卡片

    private func cityCard(_ city: City) -> some View {
        let snapshot = viewModel.snapshotsByCity[city.id]
        let code = snapshot?.weatherCode ?? 2
        let isDay = snapshot?.isDay ?? true
        let palette = SolarSkyEngine.widgetGradient(weatherCode: code,
                                                    isDay: isDay,
                                                    isDark: false)
        let selected = viewModel.directory.selectedID == city.id
        let ridge = viewModel.terrainProfile?.ridgeProfile
            ?? TerrainProfileEngine.ridgeProfile(type: .urbanPlain,
                                                 relief: nil,
                                                 latitude: city.latitude,
                                                 longitude: city.longitude)

        return Button {
            Task { await viewModel.select(city.id) }
        } label: {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: palette.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [palette.glow.opacity(0.35), .clear],
                               center: .topTrailing, startRadius: 6, endRadius: 180)
                TerrainSilhouetteShape(profile: ridge, verticalScale: 0.62, baseline: 0.04)
                    .fill(
                        LinearGradient(colors: [palette.tint.opacity(0.55), palette.tint.opacity(0.95)],
                                       startPoint: .top, endPoint: .bottom)
                    )
                    .frame(height: 84)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .allowsHitTesting(false)

                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(city.name)
                                .font(.system(size: 19, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .shadow(color: .black.opacity(0.24), radius: 4, y: 1)
                            if city.isCurrentLocation {
                                Image(systemName: "location.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.9))
                            }
                            if selected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .accessibilityLabel("当前选中")
                            }
                        }
                        Text(subtitle(for: city, snapshot: snapshot))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.84))
                            .lineLimit(1)
                        if let snapshot {
                            Text(WMOCodeMapper.description(for: snapshot.weatherCode))
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.74))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 6) {
                        Button {
                            viewModel.toggleFavorite(city.id)
                        } label: {
                            Image(systemName: city.isFavorite == true ? "star.fill" : "star")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(city.isFavorite == true
                                                 ? Color(red: 1.0, green: 0.82, blue: 0.30)
                                                 : Color.white.opacity(0.82))
                                .frame(width: 30, height: 30)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(city.isFavorite == true ? "取消收藏" : "收藏")

                        Text(temperatureText(for: city))
                            .font(.system(size: 38, weight: .thin))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .shadow(color: .black.opacity(0.24), radius: 6, y: 2)
                    }
                }
                .padding(16)
            }
            .frame(height: 128)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(selected ? Color.white.opacity(0.92) : Color.white.opacity(0.28),
                            lineWidth: selected ? 1.8 : 0.8)
            )
            .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                viewModel.toggleFavorite(city.id)
            } label: {
                Label(city.isFavorite == true ? "取消收藏" : "收藏置顶", systemImage: "star")
            }
            Button(role: .destructive) {
                deleteCity(city)
            } label: {
                Label("删除城市", systemImage: "trash")
            }
        }
        .accessibilityLabel("\(city.name)，\(subtitle(for: city, snapshot: snapshot))，\(temperatureText(for: city))")
    }

    // MARK: - 删除 / 提示

    private func deleteCity(_ city: City) {
        guard viewModel.directory.displayCities.count > 1 else {
            triggerMinimumHint()
            return
        }
        Task { await viewModel.remove(city.id) }
    }

    private func triggerMinimumHint() {
        minimumHintTask?.cancel()
        showMinimumHint = true
        minimumHintTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            showMinimumHint = false
        }
    }

    private var footer: some View {
        VStack(spacing: 4) {
            if showMinimumHint {
                Text("至少保留一个城市")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.accentSecondary)
            } else {
                Text("左右滑动主屏切城 · 长按卡片收藏或删除")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }

    // MARK: - 取值

    private func subtitle(for city: City, snapshot: WeatherSnapshot?) -> String {
        if city.id.hasPrefix("pin:") { return String(city.id.dropFirst(4)) }
        if let snapshot {
            let title = snapshot.location.displayCityTitle
            if let street = snapshot.location.displayStreetSubtitle {
                return "\(title) · \(street)"
            }
            if !title.isEmpty { return title }
        }
        var parts: [String] = []
        if let country = city.country, !country.isEmpty { parts.append(country) }
        if let admin = city.admin1, !admin.isEmpty { parts.append(admin) }
        if parts.isEmpty, let tz = city.timeZoneIdentifier { parts.append(tz) }
        return parts.isEmpty ? "--" : parts.joined(separator: " · ")
    }

    private func temperatureText(for city: City) -> String {
        guard let snapshot = viewModel.snapshotsByCity[city.id],
              let celsius = snapshot.temperature, celsius.isFinite else { return "--°" }
        return "\(Int(celsius.rounded()))°"
    }
}

private struct ScenePinPicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var position: MapCameraPosition
    @State private var point: CLLocationCoordinate2D
    @State private var name = ""
    @State private var saving = false
    @State private var lookup: Task<Void, Never>?
    let onPick: (City) -> Void

    init(city: City?, onPick: @escaping (City) -> Void) {
        let initial = city ?? .beijingDefault
        let coordinate = CLLocationCoordinate2D(latitude: initial.latitude, longitude: initial.longitude)
        _point = State(initialValue: coordinate)
        _position = State(initialValue: .region(MKCoordinateRegion(center: coordinate,
            latitudinalMeters: 6000, longitudinalMeters: 6000)))
        self.onPick = onPick
    }

    var body: some View {
        MapReader { proxy in
            Map(position: $position) {
                Marker("天气地点", coordinate: point)
            }
            .onTapGesture { pixel in
                if let target = proxy.convert(pixel, from: .local),
                   CLLocationCoordinate2DIsValid(target) { point = target }
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                Text("轻点地图移动标记，缩放可精确选点").font(.footnote)
                Text(String(format: "%.5f, %.5f", point.latitude, point.longitude))
                    .monospacedDigit()
                TextField("地点名称（可选）", text: $name).textFieldStyle(.roundedBorder)
                Button(saving ? "正在识别地点…" : "保存并查看天气") {
                    saving = true
                    let target = point
                    lookup = Task {
                        let location = CLLocation(latitude: target.latitude, longitude: target.longitude)
                        let geocoder = CLGeocoder()
                        let timeout = Task {
                            try? await Task.sleep(for: .seconds(4))
                            if !Task.isCancelled { geocoder.cancelGeocode() }
                        }
                        defer { timeout.cancel() }
                        let place = await withTaskCancellationHandler {
                            try? await geocoder.reverseGeocodeLocation(location).first
                        } onCancel: {
                            geocoder.cancelGeocode()
                        }
                        guard !Task.isCancelled else { return }
                        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let pin = City.pin(name: title.isEmpty ? (place?.name ?? "") : title,
                                              latitude: target.latitude, longitude: target.longitude,
                                              country: place?.country, timeZone: place?.timeZone?.identifier) {
                            onPick(pin)
                            dismiss()
                        }
                        saving = false
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding().background(.regularMaterial)
        }
        .disabled(saving)
        .onDisappear { lookup?.cancel() }
        .navigationTitle("地图选点")
    }
}
