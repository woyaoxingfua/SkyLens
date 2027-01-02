//
//  AtmosphereShaders.metal
//  ZhishengWeather（主 App target）
//
//  Phase 1 共享大气引擎：
//  · GPU 天穹（连续太阳高度角 + 能见度/AQI 散射与浊度）
//  · 临边昏暗太阳 / 球面真实月相（月海、环形山、地球照、月晕）
//  · 透视 FBM 体积云（迎光亮边、背光自阴影、风速驱动）
//  · 多层雨雪（风向斜率、景深）与第二 pass 玻璃水珠折射
//

#include <metal_stdlib>
using namespace metal;

struct AtmosphereUniforms {
    float4 viewportTime; // width, height, time, frame
    float4 sun;          // altDeg, azDeg, terrainBlendStart (-1 = inland plain), elevationNorm
    float4 moon;         // altDeg, azDeg, phaseRad, illumination
    float4 weather;      // cloudCover, rain, snow, thunderstorm
    float4 wind;         // speed, dirRad, visibilityMeters, aqi
    float4 motion;       // roll, pitch, isDay, lightningFlash
    float4 ridge0;
    float4 ridge1;
    float4 ridge2;
};

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

// MARK: - Vertex

vertex VertexOut atmosphereVertex(uint vertexID [[vertex_id]]) {
    float2 positions[3] = {
        float2(-1.0, -1.0),
        float2(3.0, -1.0),
        float2(-1.0, 3.0)
    };
    float2 p = positions[vertexID];
    VertexOut out;
    out.position = float4(p, 0.0, 1.0);
    out.uv = float2((p.x + 1.0) * 0.5, (1.0 - p.y) * 0.5);
    return out;
}

// MARK: - Hash / noise

float hash11(float p) {
    p = fract(p * 0.1031);
    p *= p + 33.33;
    p *= p + p;
    return fract(p);
}

float hash21(float2 p) {
    float3 p3 = fract(float3(p.x, p.y, p.x) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

float hash31(float3 p) {
    p = fract(p * 0.1031);
    p += dot(p, p.yzx + 33.33);
    return fract((p.x + p.y) * p.z);
}

float noise2(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

float2 rotateNoise(float2 p) {
    return float2(p.x * 0.80 - p.y * 0.60, p.x * 0.60 + p.y * 0.80);
}

float fbm2(float2 p) {
    float amplitude = 0.5;
    float sum = 0.0;
    for (int i = 0; i < 4; i++) {
        sum += amplitude * noise2(p);
        p = rotateNoise(p) * 2.03 + float2(17.1, 9.2);
        amplitude *= 0.5;
    }
    return sum / 0.9375;
}

float fbm2_3(float2 p) {
    float amplitude = 0.5;
    float sum = 0.0;
    for (int i = 0; i < 3; i++) {
        sum += amplitude * noise2(p);
        p = rotateNoise(p) * 2.07 + float2(9.1, 13.7);
        amplitude *= 0.5;
    }
    return sum / 0.875;
}

float fbm2_4(float2 p) {
    float amplitude = 0.5;
    float sum = 0.0;
    for (int i = 0; i < 4; i++) {
        sum += amplitude * noise2(p);
        p = rotateNoise(p) * 2.05 + float2(13.7, 4.1);
        amplitude *= 0.5;
    }
    return sum / 0.9375;
}

float fbm2_5(float2 p) {
    float amplitude = 0.5;
    float sum = 0.0;
    for (int i = 0; i < 5; i++) {
        sum += amplitude * noise2(p);
        p = rotateNoise(p) * 2.05 + float2(11.3, 6.9);
        amplitude *= 0.5;
    }
    return sum / 0.96875;
}

float noise3(float3 p) {
    float3 i = floor(p);
    float3 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float n000 = hash31(i + float3(0.0, 0.0, 0.0));
    float n100 = hash31(i + float3(1.0, 0.0, 0.0));
    float n010 = hash31(i + float3(0.0, 1.0, 0.0));
    float n110 = hash31(i + float3(1.0, 1.0, 0.0));
    float n001 = hash31(i + float3(0.0, 0.0, 1.0));
    float n101 = hash31(i + float3(1.0, 0.0, 1.0));
    float n011 = hash31(i + float3(0.0, 1.0, 1.0));
    float n111 = hash31(i + float3(1.0, 1.0, 1.0));
    return mix(mix(mix(n000, n100, f.x), mix(n010, n110, f.x), f.y),
               mix(mix(n001, n101, f.x), mix(n011, n111, f.x), f.y), f.z);
}

float fbm3(float3 p) {
    float amplitude = 0.5;
    float sum = 0.0;
    for (int i = 0; i < 3; i++) {
        sum += amplitude * noise3(p);
        p = p * 2.07 + float3(11.3, 5.7, 17.9);
        amplitude *= 0.5;
    }
    return sum;
}

// MARK: - Geometry helpers

constant float kHorizonY = 0.68;

float toRadians(float degrees) {
    return degrees * 0.017453292519943295;
}

float2 celestialPosition(float altitudeDegrees, float azimuthDegrees) {
    float alt = toRadians(altitudeDegrees);
    float az = toRadians(azimuthDegrees);
    float x = 0.5 + 0.40 * sin(az) * cos(alt);
    float y = kHorizonY - sin(alt) * 0.56;
    return float2(x, y);
}

float ridgeAt(float x, constant AtmosphereUniforms &u) {
    float values[12] = {
        u.ridge0.x, u.ridge0.y, u.ridge0.z, u.ridge0.w,
        u.ridge1.x, u.ridge1.y, u.ridge1.z, u.ridge1.w,
        u.ridge2.x, u.ridge2.y, u.ridge2.z, u.ridge2.w
    };
    float f = clamp(x, 0.0, 1.0) * 11.0;
    int i = min(int(floor(f)), 10);
    float t = fract(f);
    t = t * t * (3.0 - 2.0 * t);
    return mix(values[i], values[i + 1], t);
}

// MARK: - Shared atmosphere helpers (fog / lightning / tonemap)

// 统一的雾 / 霾参数：能见度（米）驱动雾浓度，AQI 驱动重霾浊度。
struct AtmosphereFog {
    float fogAmount;      // 0..1 雾浓度
    float hazePollution;  // 0..1 重霾浊度
};

AtmosphereFog atmosphereFog(constant AtmosphereUniforms &u) {
    // 安全钳位：缺测 / 0 / 异常能见度回落到 22km 晴空基准，避免除零或 NaN 传播。
    float visRaw = u.wind.z;
    float vis = (visRaw > 1.0 && visRaw < 1.0e7) ? visRaw : 22000.0;
    vis = clamp(vis, 30.0, 30000.0);
    // 约 1.2km 以下接近浓雾、12km 以上基本通透，中间平滑过渡。
    float fogAmount = 1.0 - smoothstep(1200.0, 12000.0, vis);
    fogAmount = pow(fogAmount, 1.15);

    float aqiRaw = u.wind.w;
    float aqi = (aqiRaw > 0.0 && aqiRaw < 1.0e5) ? aqiRaw : 0.0;
    float pollution = smoothstep(70.0, 260.0, aqi);
    // 重霾浊度由 AQI 主导，低能见度时叠加少量湿浊成分。
    float hazePollution = clamp(pollution + fogAmount * 0.22, 0.0, 1.0);
    AtmosphereFog terms;
    terms.fogAmount = fogAmount;
    terms.hazePollution = hazePollution;
    return terms;
}

// 雷暴程序化分叉闪电：分段哈希时间窗，产生不规则间隔 + 双闪 / 余闪（restrike）。
float lightningPulse(float time, float thunder) {
    if (thunder < 0.5) { return 0.0; }
    const float rate = 0.43;
    float slot = floor(time * rate);
    float rnd = hash11(slot * 13.37 + 2.1);
    if (rnd < 0.34) { return 0.0; }
    float local = fract(time * rate);
    float onset = 0.08 + 0.52 * hash11(slot * 5.71 + 8.3);
    float dt = (local - onset) / rate;
    if (dt < 0.0) { return 0.0; }
    // 主闪：陡升快降
    float mainEnv = smoothstep(0.0, 0.025, dt) * exp(-max(dt - 0.025, 0.0) * 16.0);
    // 双闪 / 余闪：主闪后 90~220ms 的二次脉冲
    float restrikeDelay = 0.09 + 0.13 * hash11(slot * 3.17 + 9.1);
    float rdt = dt - restrikeDelay;
    float restrikeEnv = smoothstep(0.0, 0.018, rdt) * exp(-max(rdt - 0.018, 0.0) * 22.0);
    float strength = 0.62 + 0.38 * hash11(slot * 11.9 + 1.3);
    return clamp((mainEnv + restrikeEnv * 0.68) * strength, 0.0, 1.0);
}

// 轻量 ACES Filmic 近似色调映射：保留夜景暗部可读性与日落高光暖橙饱和度。
float3 acesFilmicTone(float3 color) {
    float3 x = max(color * 0.70, float3(0.0));
    float3 mapped = (x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14);
    // ACES 暗部 toe 会压黑夜景，这里用线性响应对暗部托底。
    float luma = dot(x, float3(0.2126, 0.7152, 0.0722));
    float3 linear = x * 0.92;
    mapped = mix(max(mapped, linear), mapped, smoothstep(0.012, 0.20, luma));
    // 仅对偏暖高光提升彩度并少量回混原色，保住日落暖橙；蓝天 / 夜景不受影响。
    float toneLuma = dot(mapped, float3(0.2126, 0.7152, 0.0722));
    float warm = smoothstep(0.0, 0.12, mapped.r - mapped.b)
        * smoothstep(0.25, 0.65, toneLuma);
    mapped = saturate(float3(toneLuma) + (mapped - float3(toneLuma)) * (1.0 + 0.18 * warm));
    mapped = saturate(mix(mapped, saturate(color * 0.82), warm * 0.22));
    return mapped;
}

// MARK: - Sky

float3 skyGradient(float2 uv, constant AtmosphereUniforms &u) {
    float aspect = u.viewportTime.x / max(u.viewportTime.y, 1.0);
    float sinAlt = sin(toRadians(u.sun.x));
    float day = smoothstep(-0.16, 0.16, sinAlt);
    float golden = smoothstep(-0.22, 0.02, sinAlt)
        * (1.0 - smoothstep(0.035, 0.38, sinAlt));
    float h = clamp((kHorizonY - uv.y) / kHorizonY, 0.0, 1.0);
    float hCurve = pow(h, 0.55);

    // 夜空更深邃：降低地平线过度提亮。
    float3 nightTop = float3(0.016, 0.034, 0.082);
    float3 nightHorizon = float3(0.095, 0.152, 0.245);
    float3 dayTop = float3(0.045, 0.21, 0.55);
    float3 dayHorizon = float3(0.56, 0.79, 0.95);

    // 太阳水平方位角向阳因子：向阳侧暖金橙，背阳侧柔和粉紫维纳斯带 + 冷蓝地球影。
    float2 sunPos = celestialPosition(u.sun.x, u.sun.y);
    float sunScreenAz = asin(clamp((sunPos.x - 0.5) / 0.40, -1.0, 1.0));
    float viewAz = asin(clamp((uv.x - 0.5) / 0.50, -1.0, 1.0));
    float azDelta = viewAz - sunScreenAz;
    float facing = smoothstep(-0.3, 0.85, cos(azDelta));

    float3 warmHorizon = float3(1.24, 0.48, 0.11);
    float3 venusHorizon = float3(0.86, 0.42, 0.46);
    float3 goldHorizon = mix(venusHorizon, warmHorizon, facing);
    float3 goldMid = mix(float3(0.32, 0.22, 0.42), float3(0.48, 0.19, 0.23), facing);
    float3 goldTop = mix(float3(0.045, 0.065, 0.20), float3(0.035, 0.055, 0.19), facing);

    float3 daySky = mix(dayHorizon, dayTop, hCurve);
    float3 nightSky = mix(nightHorizon, nightTop, pow(h, 0.45));
    float3 goldLower = mix(goldHorizon, goldMid, smoothstep(0.0, 0.58, h));
    float3 goldSky = mix(goldLower, goldTop, smoothstep(0.42, 0.96, h));

    float3 color = mix(nightSky, daySky, day);
    color = mix(color, goldSky, golden * 0.92);

    // 背阳侧低空冷蓝地球影（维纳斯带下方）
    float earthQ = min(h, 1.0) / 0.16;
    float earthShadow = (1.0 - facing) * golden * exp(-earthQ * earthQ);
    color = mix(color, float3(0.10, 0.14, 0.30), earthShadow * 0.42);

    // 太阳方向的 Mie 前向散射（低角度时暖色，正午偏白）
    float2 glowCenter = float2(sunPos.x, min(sunPos.y, kHorizonY));
    float2 delta = (uv - glowCenter) * float2(aspect, 1.0);
    float dist = length(delta);
    float3 glowColor = mix(float3(1.0, 0.82, 0.58),
                           float3(1.0, 0.32, 0.09), golden);
    glowColor = mix(glowColor, float3(0.86, 0.40, 0.52), (1.0 - facing) * golden * 0.55);
    // 太阳低于地平线时，余晖沿地平线横向延展为宽余晖带，消除硬钉在 kHorizonY 的圆斑。
    float below = 1.0 - smoothstep(-0.14, 0.02, sinAlt);
    float glow = exp(-dist * 7.5) * 0.42 + exp(-dist * 20.0) * 0.48;
    float2 wideDelta = float2(delta.x * 0.38, delta.y * 1.12);
    float wideGlow = exp(-length(wideDelta) * 5.4) * 0.30;
    float horizQ = (uv.y - kHorizonY) / 0.11;
    float bandGlow = exp(-horizQ * horizQ) * exp(-abs(delta.x) * 1.25) * 0.26;
    float dragon = exp(-max(sinAlt, 0.0) * 13.0) * 0.30 * smoothstep(-0.19, 0.0, sinAlt);
    float glowGain = day * 0.35 + golden * 1.0 + dragon;
    color += glowColor * (glow * mix(1.0, 0.32, below)
                          + (wideGlow + bandGlow) * below * (0.45 + 0.55 * facing)) * glowGain;

    // 能见度 / AQI 统一雾霾：大雾时天顶也柔和雾化，重霾时低空叠加克制的灰黄暖浊散射。
    AtmosphereFog fog = atmosphereFog(u);
    float fogAmount = fog.fogAmount;
    float hazePollution = fog.hazePollution;

    float lowBand = exp(-max(kHorizonY - uv.y, 0.0) * 5.2);
    float3 fogColorDay = mix(float3(0.62, 0.69, 0.76), float3(0.76, 0.74, 0.68), hazePollution);
    float3 fogColorDusk = mix(float3(0.52, 0.45, 0.47), float3(0.64, 0.49, 0.38), hazePollution);
    float3 fogColorNight = mix(float3(0.045, 0.064, 0.095), float3(0.090, 0.090, 0.090), hazePollution);
    float3 fogColor = mix(fogColorNight, mix(fogColorDusk, fogColorDay, day), max(day, golden * 0.75));
    float fogVertical = mix(0.30, 0.92, lowBand);
    color = mix(color, fogColor, clamp(fogAmount * fogVertical, 0.0, 0.92));

    // 重霾：低空灰黄暖浊散射（保持克制，高 AQI 才明显）。
    float hazeBand = exp(-max(kHorizonY - uv.y, 0.0) * 6.4);
    float3 hazeWarm = mix(float3(0.58, 0.62, 0.64), float3(0.66, 0.56, 0.38), hazePollution);
    float hazeLight = mix(0.10, 1.0, max(day, golden * 0.85));
    color = mix(color, hazeWarm * hazeLight, clamp(hazePollution * 0.34 * hazeBand, 0.0, 0.40));

    // 阴天压低饱和度，但白昼纯阴天保持明亮柔和的漫射天光，不再被风暴项双重压暗。
    float overcast = clamp(u.weather.x, 0.0, 1.0);
    float rain = clamp(u.weather.y, 0.0, 1.0);
    float thunder = clamp(u.weather.w, 0.0, 1.0);
    float precip = max(rain, thunder);
    float luma = dot(color, float3(0.30, 0.59, 0.11));
    float3 overcastTint = mix(float3(luma) * float3(0.83, 0.87, 0.93),
                              float3(luma) * float3(0.97, 0.99, 1.03),
                              day * (1.0 - precip));
    color = mix(color, overcastTint, overcast * mix(0.26, 0.52, day * (1.0 - precip)));
    // 仅降雨 / 雷暴显著压暗；纯阴天仅保留极轻微衰减。
    float stormSky = clamp(rain * 0.55 + thunder * 0.65 + overcast * 0.12, 0.0, 1.0);
    float stormDark = mix(0.16, 0.36, day);
    color *= mix(1.0, stormDark, stormSky);
    // 湿润低空保留散射天光，越接近地平线越亮；晴夜仅保留少量以加深夜空。
    float nightAir = (1.0 - max(day, golden)) * hazeBand
        * mix(0.35, 1.0, max(overcast, fogAmount));
    color += float3(0.06, 0.077, 0.094) * nightAir * (0.32 + 0.68 * overcast);
    return max(color, float3(0.0));
}

float3 addStars(float3 color, float2 uv, constant AtmosphereUniforms &u) {
    float aspect = u.viewportTime.x / max(u.viewportTime.y, 1.0);
    float time = u.viewportTime.z;
    float sinAlt = sin(toRadians(u.sun.x));
    float night = 1.0 - smoothstep(-0.12, 0.08, sinAlt);
    float horizonFade = 1.0 - smoothstep(0.28, kHorizonY, uv.y);
    float visibility = clamp(u.wind.z / 22000.0, 0.0, 1.0);
    AtmosphereFog fog = atmosphereFog(u);
    float clarity = smoothstep(0.35, 0.9, visibility)
        * (1.0 - clamp(u.weather.x, 0.0, 1.0) * 0.65)
        * (1.0 - 0.75 * fog.fogAmount)
        * (1.0 - 0.35 * fog.hazePollution);
    if (night * horizonFade * clarity < 0.005) { return color; }

    float3 stars = float3(0.0);
    for (int layer = 0; layer < 2; layer++) {
        float scale = layer == 0 ? 32.0 : 51.0;
        float2 grid = float2(uv.x * aspect, uv.y) * scale;
        float2 cell = floor(grid);
        float2 f = fract(grid);
        float rnd = hash21(cell + float2(float(layer) * 19.7, 7.3));
        if (rnd > 0.805) {
            float2 center = float2(hash21(cell + 1.7), hash21(cell + 9.1)) * 0.68 + 0.16;
            float d = length(f - center);
            float radius = layer == 0 ? 0.046 : 0.028;
            float twinkle = 0.74 + 0.26 * sin(time * (1.20 + rnd * 3.8) + rnd * 55.0);
            float star = (1.0 - smoothstep(0.0, radius, d)) * twinkle;
            float temp = hash21(cell + 3.3);
            float3 tint = mix(float3(0.68, 0.81, 1.0),
                              float3(1.0, 0.85, 0.66), temp);
            float magnitude = 0.28 + 0.84 * pow(clamp((rnd - 0.76) / 0.24, 0.0, 1.0), 2.1);
            // 极亮星叠加克制的细微十字衍射星芒。
            float2 sd = f - center;
            float spike = (exp(-abs(sd.y) * 96.0) * exp(-abs(sd.x) * 15.0)
                         + exp(-abs(sd.x) * 96.0) * exp(-abs(sd.y) * 15.0))
                         * smoothstep(0.72, 1.0, magnitude);
            star = max(star, spike * 0.42 * twinkle);
            stars += tint * star * magnitude * (layer == 0 ? 1.05 : 0.50);
        }
    }

    // 极淡银河尘埃带
    float bandCoord = uv.x * aspect * 1.35 - uv.y * 0.62 - 0.06;
    float band = exp(-bandCoord * bandCoord * 22.0);
    float dust = fbm2(float2(uv.x * aspect, uv.y) * 6.5 + float2(13.1, 4.2));
    stars += float3(0.10, 0.13, 0.23) * band
        * smoothstep(0.32, 0.86, dust) * 0.85;
    return color + stars * night * horizonFade * clarity;
}

float3 addMoon(float3 color, float2 uv, constant AtmosphereUniforms &u, float time) {
    float aspect = u.viewportTime.x / max(u.viewportTime.y, 1.0);
    float2 axis = float2(aspect, 1.0);
    if (cos(toRadians(u.moon.y)) < 0.0) { return color; }
    float2 moonPos = celestialPosition(u.moon.x, u.moon.y);
    float2 mp = (uv - moonPos) * axis;
    float dist = length(mp);
    float illumination = saturate(u.moon.w);
    float visibility = smoothstep(-1.0, 2.0, u.moon.x)
        * (1.0 - smoothstep(-5.0, -1.0, u.sun.x))
        * (1.0 - smoothstep(0.67, 1.0, u.weather.x));
    if (visibility < 0.001 || dist > 0.26) { return color; }

    // Use a continuous glow across the terminator so the unlit side blends into the sky.
    // 适度放大月面半径，让月海纹理更清晰。
    float radius = 0.0155;
    float aa = 0.75 / max(u.viewportTime.y, 1.0);
    float edge = max(dist - radius, 0.0);
    float3 tint = mix(float3(1.0, 0.69, 0.43), float3(0.95, 0.97, 1.0),
                      smoothstep(0.0, 16.0, u.moon.x));
    float halo = (0.14 * exp(-edge * 105.0) + 0.055 * exp(-edge * 21.0))
        * illumination * visibility * (1.0 - smoothstep(0.18, 0.26, dist));
    // 薄云月华：围绕月面的柔和内晕 + 淡环。
    float cover = clamp(u.weather.x, 0.0, 1.0);
    float thinCloud = smoothstep(0.05, 0.42, cover) * (1.0 - smoothstep(0.70, 0.94, cover));
    float ringQ = (dist - radius * 1.85) / (radius * 0.62);
    float corona = exp(-ringQ * ringQ) * 0.085 * thinCloud;
    float aureole = exp(-edge * 26.0) * 0.14 * thinCloud;
    float coronaFade = 1.0 - smoothstep(0.20, 0.28, dist);
    float3 coronaTint = mix(float3(0.76, 0.84, 1.0), tint, 0.35);
    float3 sky = color + tint * halo * 0.72
        + coronaTint * (corona + aureole) * illumination * visibility * coronaFade;
    if (dist >= radius + aa) { return sky; }

    float2 q = mp / radius;
    float z = sqrt(max(1.0 - dot(q, q), 0.0));
    float3 n = float3(q.x, -q.y, z);
    float theta = u.moon.z;
    float3 light = float3(sin(theta) * 0.978, sin(theta) * 0.209, -cos(theta));
    float incidence = dot(n, light);
    float penumbra = aa / radius;
    float lit = smoothstep(-penumbra, penumbra, incidence);
    float disc = 1.0 - smoothstep(radius - aa, radius + aa, dist);
    // A fixed, mottled near-side albedo, projected over the lunar sphere.
    float grain = fbm3(n * 6.3 + 8.1);
    float basins = fbm3(n * 2.3 + float3(4.2, 1.3, 7.7));
    float maria = smoothstep(0.40, 0.62, basins + n.y * 0.08 + (grain - 0.5) * 0.17);
    float reflectance = 1.07 - 0.36 * maria + 0.14 * (grain - 0.5);
    float scatter = saturate(2.0 * max(incidence, 0.0) / max(0.05, incidence + z));
    float3 bright = tint * reflectance * (0.64 + 0.48 * scatter);
    float3 dim = sky + float3(0.009, 0.015, 0.026) * (1.0 - illumination) * reflectance;
    return mix(sky, mix(dim, bright, lit), disc * visibility);
}

float3 addSun(float3 color, float2 uv, constant AtmosphereUniforms &u) {
    float aspect = u.viewportTime.x / max(u.viewportTime.y, 1.0);
    float altitude = u.sun.x;
    if (altitude < -2.0 || cos(toRadians(u.sun.y)) < 0.0) { return color; }
    float2 sp = celestialPosition(altitude, u.sun.y);
    float2 delta = (uv - sp) * float2(aspect, 1.0);
    float dist = length(delta);
    float radius = 0.014;
    float aa = 3.0 / max(u.viewportTime.y, 1.0);
    float sinAlt = sin(toRadians(altitude));
    float visible = smoothstep(-1.6, 1.2, altitude);
    if (visible <= 0.001) { return color; }

    float cover = clamp(u.weather.x, 0.0, 1.0);
    float overcastDim = mix(1.0, 0.035, smoothstep(0.58, 0.94, cover));
    // 雾 / 霾按浓度衰减太阳光盘与光晕。
    AtmosphereFog fog = atmosphereFog(u);
    float fogAtten = clamp(1.0 - (fog.fogAmount * 0.86 + fog.hazePollution * 0.38), 0.05, 1.0);
    overcastDim *= fogAtten;
    float disc = 1.0 - smoothstep(radius * 0.82, radius + aa * 2.0, dist);
    float mu = sqrt(max(1.0 - clamp((dist / radius) * (dist / radius), 0.0, 1.0), 0.0));

    // 正午采用纯净暖白金，彻底消除透云时的粉色边缘伪影。
    float dayLevel = smoothstep(0.0, 0.36, sinAlt);
    float3 edgeLow = float3(1.08, 0.56, 0.20);
    float3 edgeNoon = float3(1.04, 0.99, 0.91);
    float3 edgeColor = mix(edgeLow, edgeNoon, dayLevel);
    float3 coreLow = float3(1.24, 0.94, 0.52);
    float3 coreNoon = float3(1.22, 1.21, 1.16);
    float3 coreColor = mix(coreLow, coreNoon, smoothstep(0.02, 0.38, sinAlt));
    float3 limbColor = mix(edgeColor, coreColor, pow(mu, 0.72));
    float sunMask = disc * visible * overcastDim;

    float3 haloColor = mix(float3(1.0, 0.56, 0.24),
                           float3(1.0, 0.98, 0.92),
                           smoothstep(0.02, 0.36, sinAlt));
    float corona = exp(-dist * 24.0) * 0.42
        + exp(-dist * 8.0) * 0.22
        + exp(-dist * 2.9) * 0.075;
    float3 scattered = haloColor * corona * visible * overcastDim;
    color += scattered;
    return mix(color, max(limbColor, color), sunMask);
}

// MARK: - Perspective FBM volumetric clouds

// 团块状 Billow 噪声：1 - |2n - 1| 产生鼓包脊线，用于塑造积云轮廓。
float billow2_3(float2 p) {
    float amplitude = 0.5;
    float sum = 0.0;
    for (int i = 0; i < 3; i++) {
        float n = noise2(p);
        sum += amplitude * (1.0 - abs(2.0 * n - 1.0));
        p = rotateNoise(p) * 2.07 + float2(5.3, 11.9);
        amplitude *= 0.5;
    }
    return sum / 0.875;
}

struct CloudSample {
    float density;
    float detail;
    float cirrus;
    float2 warped;
};

CloudSample sampleCloud(float2 plane, float time, constant AtmosphereUniforms &u) {
    float cover = clamp(u.weather.x, 0.0, 1.0);
    float windSpeed = clamp(u.wind.x, 0.0, 20.0);
    float2 windDir = float2(cos(u.wind.y), sin(u.wind.y));
    float drift = time * (0.22 + windSpeed * 0.062);
    float2 q = plane + windDir * drift;

    // 低频域扭曲打散噪声格点，再用大形 FBM + Billow 团块 + 高频细节侵蚀云缘。
    float2 warp = float2(noise2(q * 0.55 + float2(4.3, 7.1)),
                         noise2(q * 0.55 + float2(11.7, 2.9))) - 0.5;
    float2 warped = q + warp * 0.48 + float2(2.7, 1.9);
    float large = fbm2_4(warped);
    float billow = billow2_3(warped * 0.94 + float2(3.7, 8.2));
    // 中低云以 Billow 鼓包为主；高覆盖阴天时回落到更厚重平缓的层积云形态。
    float coverHigh = smoothstep(0.55, 0.95, cover);
    float billowMix = mix(0.46, 0.24, coverHigh);
    float detail = fbm2_3(q * 1.85 + warp * 0.35 + float2(7.1, 4.4));
    float fine = noise2(q * 4.6 + warp * 0.55 + float2(1.9, 6.3));

    float shape = mix(large, billow, billowMix);
    shape += (detail - 0.5) * mix(0.20, 0.14, cover);
    shape += (fine - 0.5) * mix(0.080, 0.045, cover);
    // 高覆盖时叠加大尺度起伏，形成厚重层积云/阴云的云底层次。
    if (cover > 0.55) {
        float deck = fbm2_3(warped * 0.58 + float2(5.9, 2.4));
        shape += (deck - 0.5) * coverHigh * 0.18;
    }

    float threshold = mix(0.700, 0.285, pow(cover, 0.82));
    float softness = mix(0.160, 0.245, cover);
    float density = smoothstep(threshold, threshold + softness, shape);
    // 高频细节刻碎云缘：只削弱低细节的薄边，保持云团内部密实。
    float erosion = smoothstep(0.22, 0.72, detail * 0.72 + fine * 0.28);
    density *= mix(0.64, 1.0, erosion);

    // 高空卷云层：柔和风向拉丝（避免过度拉伸在透视地平线上产生平行放射斜条纹）。
    float cirrus = 0.0;
    float cirrusActive = smoothstep(0.05, 0.18, cover)
        * (1.0 - smoothstep(0.58, 0.78, cover));
    cirrusActive *= 1.0 - 0.78 * smoothstep(0.55, 0.92,
                                            max(u.weather.w, u.weather.y * 0.90));
    if (cirrusActive > 0.001) {
        float2 perp = float2(-windDir.y, windDir.x);
        float along = dot(q, windDir) * 0.78;
        float across = dot(q, perp) * 1.45;
        float2 cirrusP = float2(along, across) + warp * 0.65;
        float streak = fbm2_3(cirrusP + float2(4.1, 9.7));
        float filament = noise2(float2(along * 2.1, across * 1.15)
                                + warp * 0.36 + float2(6.2, 1.4));
        float cirrusShape = streak * 0.74 + filament * 0.26;
        float cirrusBody = smoothstep(0.52, 0.82, cirrusShape);
        cirrusBody *= mix(0.55, 1.0, smoothstep(0.28, 0.74, filament));
        cirrus = cirrusBody * cirrusActive * mix(0.32, 0.18, cover);
    }

    CloudSample out;
    out.density = clamp(density, 0.0, 1.0);
    out.detail = detail;
    out.cirrus = clamp(cirrus, 0.0, 1.0);
    out.warped = warped;
    return out;
}

float3 addClouds(float3 color, float2 uv, constant AtmosphereUniforms &u, float time) {
    float aspect = u.viewportTime.x / max(u.viewportTime.y, 1.0);
    float height = kHorizonY - uv.y;
    if (height <= 0.0) { return color; }
    float cover = clamp(u.weather.x, 0.0, 1.0);
    if (cover <= 0.005) { return color; }

    // 平云层射线求交：越靠地平线，透视深度越大，云体自然压缩变小。
    // 高空保持近各向同性噪声尺度，避免云团被拉成竖直火焰；地平线附近再收紧。
    float altitude = clamp(height / kHorizonY, 0.0, 1.0);
    float depth = 1.0 / mix(0.36, 1.0, altitude);
    float2 plane = float2((uv.x - 0.5) * aspect * depth * 7.0,
                          depth * 7.0 + 0.37);
    plane += float2(u.motion.x, u.motion.y) * 0.15;
    CloudSample mainSample = sampleCloud(plane, time, u);
    float density = mainSample.density;
    float cirrus = mainSample.cirrus;
    if (density <= 0.002 && cirrus <= 0.001) { return color; }

    // 朝真实日/月方向偏移采样，得到迎光亮边与背光自阴影厚度。
    float sinSun = sin(toRadians(u.sun.x));
    float dayFactor = smoothstep(-0.16, 0.03, sinSun);
    float golden = smoothstep(-0.18, 0.015, sinSun)
        * (1.0 - smoothstep(0.04, 0.34, sinSun));
    float moonIllumination = clamp(u.moon.w, 0.0, 1.0);
    // 阴天与暴风雨解耦：云量不再等同于风暴，仅降雨 / 雷暴显著压暗云体。
    float rainCover = clamp(u.weather.y, 0.0, 1.0);
    float thunder = clamp(u.weather.w, 0.0, 1.0);
    float storm = clamp(rainCover * 0.58 + thunder * 0.62
                        + clamp(u.weather.z, 0.0, 1.0) * 0.08, 0.0, 1.0);
    float overcastSoft = smoothstep(0.60, 1.0, cover) * (1.0 - storm);
    float horizonFade = smoothstep(0.0, 0.11, height);

    // 高空卷云层位于主体积云之后，轻薄通透，受日照/暮色/月光着色。
    if (cirrus > 0.001) {
        float cirrusHaze = smoothstep(0.0, 0.22, height);
        float3 cirrusLit = mix(float3(0.34, 0.44, 0.66)
                               * (0.34 + 0.66 * moonIllumination),
                               float3(0.93, 0.96, 1.0), dayFactor);
        cirrusLit = mix(cirrusLit, float3(1.16, 0.70, 0.42), golden * 0.88);
        cirrusLit *= mix(1.0, 0.48, storm);
        float cirrusAlpha = clamp(cirrus * cirrusHaze * 0.68, 0.0, 0.34);
        color = mix(color, cirrusLit, cirrusAlpha);
    }
    if (density <= 0.002) { return color; }

    float lightAz = mix(u.moon.y, u.sun.y, dayFactor);
    float lightAltitude = mix(u.moon.x, u.sun.x, dayFactor);
    float2 lightPos = celestialPosition(lightAltitude, lightAz);
    float2 sunDelta = (lightPos - uv) * float2(aspect, 1.0);
    // 将屏幕光向通过平面投影的局部导数转换到云层采样空间。
    float dy = sunDelta.y * depth * 0.64 / kHorizonY;
    float2 projected = float2(sunDelta.x + (uv.x - 0.5) * aspect * dy, dy);
    float2 screenLight = projected * rsqrt(max(dot(projected, projected), 1e-8));
    // 紧致光向偏移：限制 depth 放大上限，避免低太阳角在地平线附近拉出离散放射状条纹。
    float planeOffset = min(mix(0.10, 0.15, cover) * depth, 0.20);
    float cutoff = mix(0.700, 0.285, pow(cover, 0.82));
    float coverHigh = smoothstep(0.55, 0.95, cover);
    float shadowBillowMix = mix(0.46, 0.24, coverHigh);

    // 3 步紧致朝向光源采样，与主云形保持一致，消除硬边重影射线。
    float opticalDepth = 0.0;
    {
        float marchSteps[3] = { 0.05, 0.13, 0.24 };
        float marchWeights[3] = { 0.60, 0.85, 1.00 };
        for (int i = 0; i < 3; i++) {
            float2 sp = mainSample.warped + screenLight * (planeOffset * marchSteps[i]);
            float shadowLarge = fbm2_3(sp);
            float shadowBillow = billow2_3(sp * 0.94 + float2(3.7, 8.2));
            float shadowShape = mix(shadowLarge, shadowBillow, shadowBillowMix);
            float shadowDensity = smoothstep(cutoff, cutoff + 0.24, shadowShape);
            opticalDepth += shadowDensity * marchWeights[i];
        }
    }
    // Beer 透射 + 粉状散射：晴空云顶亮白，云底自然冷灰阴影。
    float beer = exp(-opticalDepth * 1.30);
    float powder = 1.0 - exp(-opticalDepth * 2.0);

    // Henyey-Greenstein 近似前向散射：利用屏幕光向与视线夹角近似。
    float2 viewDir = normalize(float2((uv.x - 0.5) * aspect,
                                      max(kHorizonY - uv.y, 0.02)) + float2(0.0, 1e-4));
    float cosPhase = clamp(dot(viewDir, screenLight), -1.0, 1.0);
    float hgG = 0.58;
    float hgG2 = hgG * hgG;
    float hg = (1.0 - hgG2)
        / pow(max(1.0 + hgG2 - 2.0 * hgG * cosPhase, 0.04), 1.5);
    float forward = clamp(hg * 0.16, 0.0, 1.4);

    float sunlit = clamp(1.0 - opticalDepth * 0.38, 0.0, 1.0);
    float rim = pow(sunlit, 1.6) * smoothstep(0.03, 0.50, density);
    float thick = density * (1.0 - beer * 0.55);
    float lighting = 0.15
        + beer * (0.60 + 0.28 * powder) * (0.78 + 0.22 * mainSample.detail)
        + rim * (0.22 + 0.40 * forward)
        + mainSample.detail * 0.20
        - thick * 0.10;
    lighting = clamp(lighting, 0.0, 1.22);

    float3 litDay = mix(float3(0.94, 0.97, 1.0),
                        float3(1.34, 0.74, 0.36), golden);
    litDay = mix(litDay, float3(0.60, 0.67, 0.78),
                 clamp(cover * 0.55, 0.0, 0.55));
    float3 shadeDay = mix(float3(0.30, 0.42, 0.60),
                          float3(0.24, 0.12, 0.27), golden);
    float3 litMoon = float3(0.36, 0.47, 0.72) * (0.30 + 0.70 * moonIllumination);
    float3 lit = mix(litMoon, litDay, dayFactor);
    float3 shade = mix(float3(0.055, 0.095, 0.165), shadeDay, dayFactor);
    float3 cloudColor = mix(shade, lit, clamp(lighting, 0.0, 1.0));
    cloudColor *= 0.82 + 0.34 * mainSample.detail;

    // 白昼纯阴天：厚云底保持银灰层次起伏，而不是被压成深蓝黑。
    float3 overcastDay = mix(float3(0.44, 0.50, 0.60), float3(0.66, 0.71, 0.78),
                             clamp(mainSample.detail * 0.70 + 0.30 * lighting, 0.0, 1.0));
    float3 overcastNight = mix(float3(0.075, 0.10, 0.15), float3(0.14, 0.18, 0.25),
                               clamp(mainSample.detail, 0.0, 1.0));
    float3 overcastCloud = mix(overcastNight, overcastDay, dayFactor);
    overcastCloud = mix(overcastCloud, float3(0.72, 0.48, 0.40) * (0.35 + 0.65 * dayFactor),
                        golden * 0.35);
    cloudColor = mix(cloudColor, overcastCloud, overcastSoft * 0.62);

    // 迎光镶边（silver / gold lining）：低太阳时偏暖金，夜间偏冷月光。
    float3 rimColor = mix(float3(0.55, 0.72, 1.0),
                          mix(float3(1.05, 1.04, 0.98),
                              float3(1.38, 0.82, 0.40), golden),
                          dayFactor);
    rimColor = mix(rimColor, float3(0.30, 0.36, 0.48),
                   clamp(cover * 0.35, 0.0, 0.35));
    cloudColor += rimColor * rim * (0.10 + 0.40 * forward)
        * mix(0.58, 1.0, dayFactor) * mix(1.0, 0.45, storm);

    cloudColor *= mix(1.0, mix(0.49, 0.27, dayFactor), storm);
    cloudColor += float3(0.05, 0.075, 0.095) * (1.0 - dayFactor) * smoothstep(0.22, kHorizonY, uv.y);

    // 分段哈希时间窗驱动的非周期闪电（含双闪 / 余闪），替代原固定周期的正弦脉冲。
    float flash = u.motion.w > 0.001 ? clamp(u.motion.w, 0.0, 1.0)
                                     : lightningPulse(time, u.weather.w);
    if (flash > 0.002 && u.weather.w > 0.5) {
        float flashNoise = fbm2_4(plane * 1.15 + float2(3.1, 7.7)
                                  + float2(time * 0.07, time * 0.03));
        float sheet = smoothstep(0.40, 0.76, flashNoise);
        float flashShape = pow(density, 0.75) * (0.20 + 0.80 * sheet);
        cloudColor += float3(0.50, 0.67, 1.0) * flash * flashShape
            * (0.48 + rim * 0.58) * mix(0.62, 1.0, dayFactor);
    }

    float extinction = mix(1.25, 2.65, cover);
    float alpha = (1.0 - exp(-density * extinction)) * horizonFade;
    float horizonMix = smoothstep(0.0, 0.19, height);
    float3 horizonHaze = mix(float3(0.035, 0.060, 0.130),
                             float3(0.54, 0.74, 0.92), dayFactor);
    horizonHaze = mix(horizonHaze, float3(0.86, 0.42, 0.18), golden * 0.80);
    horizonHaze *= mix(1.0, 0.36, storm);
    cloudColor = mix(horizonHaze, cloudColor, mix(0.38, 1.0, horizonMix));
    alpha *= mix(0.54, 1.0, horizonMix);
    color = mix(color, cloudColor, alpha);
    return color;
}

// MARK: - Procedural branched lightning

// 主电弧折线横向偏移：沿 y 分段哈希，形成明显折角而非平滑曲线。
float lightningBoltJag(float y, float topY, float span, float seed) {
    float t = clamp((y - topY) / max(span, 0.001), 0.0, 1.0) * 9.0;
    float i = floor(t);
    float f = fract(t);
    float r0 = hash11(i * 7.31 + seed * 17.3) - 0.5;
    float r1 = hash11((i + 1.0) * 7.31 + seed * 17.3) - 0.5;
    return mix(r0, r1, f) * 0.085;
}

// 雷暴程序化分叉闪电：1 条主折线电弧 + 1~2 条细分支 + 云内爆亮点。
float3 addLightning(float3 color, float2 uv, constant AtmosphereUniforms &u,
                    float time, float flash) {
    float thunder = clamp(u.weather.w, 0.0, 1.0);
    if (flash < 0.002 || thunder < 0.5) { return color; }
    float aspect = u.viewportTime.x / max(u.viewportTime.y, 1.0);
    float aa = 1.5 / max(u.viewportTime.y, 1.0);
    // 同一时间窗内保持电弧形状稳定（与 lightningPulse 的时间窗速率一致）。
    float slot = floor(time * 0.43);
    float seed = hash11(slot * 3.73 + 4.1);
    float topY = 0.20 + 0.10 * hash11(slot * 9.1 + 2.6);
    float bottomY = min(kHorizonY - 0.012, 0.668);
    float xt = 0.16 + 0.68 * hash11(slot * 5.17 + 7.9);
    float span = bottomY - topY;
    float strength = clamp(flash, 0.0, 1.0);
    float vertical = smoothstep(topY - 0.015, topY + 0.03, uv.y)
        * (1.0 - smoothstep(bottomY - 0.035, bottomY + 0.01, uv.y));

    // 亮白核心 + 克制紫蓝外晕
    float3 coreColor = float3(0.94, 0.96, 1.0);
    float3 haloColor = float3(0.56, 0.48, 1.0);
    float mainX = xt + lightningBoltJag(uv.y, topY, span, seed);
    float dx = abs(uv.x - mainX) * aspect;
    float core = 1.0 - smoothstep(0.0, aa + 0.0011, dx);
    float glow = exp(-dx * 190.0) * 0.36 + exp(-dx * 46.0) * 0.14;
    float3 bolt = (coreColor * core * 1.35 + haloColor * glow) * vertical;

    // 1~2 条细分支：从主电弧随机节点斜向分叉
    for (int b = 0; b < 2; b++) {
        float branchChance = hash11(slot * 6.3 + float(b) * 29.7 + 1.1);
        if (b == 1 && branchChance < 0.42) { continue; }
        float by0 = mix(topY, bottomY, 0.20 + 0.28 * hash11(slot * 4.9 + float(b) * 17.1));
        float blen = 0.10 + 0.10 * hash11(slot * 8.3 + float(b) * 11.9 + 3.7);
        float bt = (uv.y - by0) / blen;
        if (bt < 0.0 || bt > 1.0) { continue; }
        float side = hash11(slot * 2.7 + float(b) * 5.3 + 8.8) < 0.5 ? -1.0 : 1.0;
        float baseMainX = xt + lightningBoltJag(by0, topY, span, seed);
        float branchJag = (hash11(floor(bt * 6.0) * 5.7 + float(b) * 23.3 + seed * 7.0) - 0.5) * 0.030;
        float branchX = baseMainX
            + side * (0.022 + 0.045 * hash11(slot * 3.1 + float(b) * 9.7)) * bt
            + branchJag * bt;
        float bdx = abs(uv.x - branchX) * aspect;
        float bCore = 1.0 - smoothstep(0.0, aa + 0.0006, bdx);
        float bGlow = exp(-bdx * 120.0) * 0.22;
        float bFade = (1.0 - bt) * smoothstep(0.0, 0.08, bt);
        bolt += (coreColor * bCore * 0.85 + haloColor * bGlow) * bFade * 0.75 * vertical;
    }
    color += bolt * strength;

    // 云内爆亮点：电弧起点附近的柔和散射亮斑
    float topX = xt + lightningBoltJag(topY, topY, span, seed);
    float2 burstCenter = float2(topX, topY + 0.015);
    float2 bd = (uv - burstCenter) * float2(aspect, 1.0);
    float burstR = length(bd);
    float burst = exp(-burstR * 7.5) * 0.34 + exp(-burstR * 22.0) * 0.22;
    color += float3(0.78, 0.86, 1.0) * burst * strength * (0.70 + 0.30 * thunder);
    return color;
}

// MARK: - Multi-depth rain / snow

float3 addPrecipitation(float3 color, float2 uv, constant AtmosphereUniforms &u, float time) {
    float aspect = u.viewportTime.x / max(u.viewportTime.y, 1.0);
    float rain = clamp(u.weather.y, 0.0, 1.0);
    float snow = clamp(u.weather.z, 0.0, 1.0);
    if (rain + snow <= 0.01) { return color; }

    float2 p = float2(uv.x * aspect, uv.y);
    float windSide = cos(u.wind.y) * clamp(u.wind.x / 12.0, 0.0, 1.4);
    float2 fallDir = normalize(float2(windSide * 0.9, 1.0));
    float2 sideDir = float2(-fallDir.y, fallDir.x);

    if (rain > 0.01) {
        float sinRainSun = sin(toRadians(u.sun.x));
        float rainDay = smoothstep(-0.14, 0.12, sinRainSun);
        float rainDusk = smoothstep(-0.18, 0.02, sinRainSun)
            * (1.0 - smoothstep(0.04, 0.34, sinRainSun));

        // 远景雨幕雾化（Rain Shaft）：雨势明显时在天空下半部叠加横向漂移的冷灰蓝斜向雨雾。
        if (rain > 0.15) {
            float shaftStrength = smoothstep(0.15, 0.95, rain);
            float slope = cos(u.wind.y) * clamp(u.wind.x / 12.0, 0.0, 1.4);
            float drift = fbm2_3(float2(p.x * 2.7 + time * 0.030, p.y * 1.9));
            float2 shaftCoord = float2(p.x * 4.6 - p.y * 2.2 * slope + drift * 1.8,
                                       p.y * 1.15 + drift * 0.85)
                + float2(time * 0.045, -time * 0.020);
            float curtain = fbm2_3(shaftCoord);
            float lowerSky = smoothstep(0.16, 0.62, uv.y)
                * (1.0 - 0.30 * smoothstep(kHorizonY, 1.0, uv.y));
            float shaftMask = lowerSky * shaftStrength
                * (0.48 + 0.52 * curtain) * (0.64 + 0.36 * drift);
            float3 shaftColor = mix(float3(0.11, 0.16, 0.23),
                                    float3(0.56, 0.64, 0.73), rainDay);
            shaftColor = mix(shaftColor, float3(0.68, 0.46, 0.35), rainDusk * 0.50);
            float shaftAlpha = clamp(shaftMask * mix(0.10, 0.26, shaftStrength), 0.0, 0.26);
            shaftAlpha *= mix(0.70, 1.0, rainDay);
            color = mix(color, shaftColor, shaftAlpha);
        }

        // 三层纤细斜落雨丝：远层极细密且淡、中层适中、近层略长带轻微尾迹衰减。
        float3 rainAccum = float3(0.0);
        for (int i = 0; i < 3; i++) {
            float depth = float(i) / 2.0;
            float cells = mix(84.0, 26.0, depth);
            float fallSpeed = mix(11.0, 5.2, depth);
            float2 q = float2(dot(p, sideDir), dot(p, fallDir)) * cells;
            q.y -= time * fallSpeed;
            float colId = floor(q.x);
            float rnd = hash11(colId + 17.1 + float(i) * 31.3);
            float segment = floor(q.y * 0.22 + rnd * 9.0);
            float seed = hash21(float2(colId, segment) + float(i) * 13.7);
            float fx = fract(q.x) - 0.5 - (seed - 0.5) * 0.92 - (rnd - 0.5) * 0.12;
            // 轻微横向摆动 + 每段随机横向抖动，消除规律条纹感。
            fx += sin(time * (1.7 + rnd * 1.1) + seed * 19.0) * (0.012 + 0.018 * depth);
            float phase = fract(q.y * 0.22 + rnd * 9.0 + seed * 0.31);
            float len = mix(0.11, 0.30, depth) * (0.55 + 0.70 * seed) * (0.55 + 0.65 * rain);
            float width = mix(0.018, 0.032, depth) * (0.78 + 0.22 * rain);
            float streak = (1.0 - smoothstep(0.0, width, abs(fx)))
                * smoothstep(0.0, 0.09, phase)
                * (1.0 - smoothstep(len, len + 0.11, phase));
            // 近层尾迹衰减：头部略亮，尾部柔淡。
            float trail = pow(clamp(1.0 - phase / max(len + 0.11, 0.001), 0.0, 1.0), 1.4);
            float trailWeight = 0.30 + 0.45 * depth;
            streak *= mix(1.0, 0.42 + 0.58 * trail, trailWeight);
            float alpha = streak * mix(0.085, 0.40, depth) * (0.35 + 0.65 * rain);
            // 雨丝按昼夜 / 黄昏动态着色：白天柔和亮银灰、黄昏微暖、夜间冷灰。
            float3 rainTint = mix(float3(0.46, 0.52, 0.63), float3(0.78, 0.83, 0.90), rainDay);
            rainTint = mix(rainTint, float3(0.88, 0.72, 0.58), rainDusk * 0.60);
            rainAccum += rainTint * alpha;
        }
        color += rainAccum * 0.38;
    }

    if (snow > 0.01) {
        float sinSnowSun = sin(toRadians(u.sun.x));
        float snowDay = smoothstep(-0.14, 0.12, sinSnowSun);
        float snowDusk = smoothstep(-0.20, 0.02, sinSnowSun)
            * (1.0 - smoothstep(0.05, 0.36, sinSnowSun));
        // 雪粒颜色乘以环境天光 / 夜色：夜雪不再发白发光。
        float3 snowLight = mix(float3(0.28, 0.37, 0.54), float3(0.90, 0.94, 1.0), snowDay);
        snowLight = mix(snowLight, float3(1.0, 0.80, 0.66), snowDusk * 0.50);
        snowLight *= mix(1.0, 0.72, clamp(u.weather.x, 0.0, 1.0));

        float3 snowAccum = float3(0.0);
        float2 snowWind = float2(cos(u.wind.y), sin(u.wind.y))
            * clamp(u.wind.x / 9.0, 0.0, 1.2);
        for (int i = 0; i < 3; i++) {
            float depth = float(i) / 2.0; // 0 远景 → 1 近景
            float cells = mix(72.0, 17.0, depth);
            float2 base = float2(uv.x * aspect, uv.y) * cells;
            base += float2(snowWind.x * time * 0.85 - snowWind.y * time * 0.35,
                           -time * mix(1.05, 1.9, depth));
            float2 cell = floor(base);
            float2 f = fract(base);
            float rnd = hash21(cell + float(i) * 17.3);
            float rnd2 = hash21(cell + float(i) * 29.7 + 5.1);
            float radius = mix(0.016, 0.050, depth)
                * (0.55 + 0.55 * rnd) * (0.55 + 0.45 * snow);
            float2 center = float2(hash21(cell + 3.1), hash21(cell + 7.7)) * 0.62 + 0.19;
            // 双频正弦湍流摇曳
            center.x += sin(time * (1.5 + rnd * 1.3) + rnd * 6.28) * mix(0.10, 0.055, depth)
                      + sin(time * (3.0 + rnd2 * 2.2) + rnd2 * 11.0) * mix(0.045, 0.022, depth);
            center.y += cos(time * (1.0 + rnd * 0.8) + rnd * 4.3) * mix(0.055, 0.030, depth)
                      + sin(time * (2.6 + rnd2 * 1.8) + rnd * 7.3) * mix(0.024, 0.014, depth);
            float d = length(f - center);
            // 中近景小半径锐利雪粒；远景为细密柔和小点 + 薄雾。
            float edge = mix(0.55, 0.88, depth);
            float flake = 1.0 - smoothstep(radius * edge, radius, d);
            float twinkle = 0.80 + 0.20 * sin(time * (3.2 + rnd2 * 5.0) + rnd * 31.0);
            float alpha;
            if (i == 0) {
                alpha = flake * 0.20 * (0.55 + 0.45 * rnd) * snow;
            } else {
                alpha = flake * mix(0.44, 0.78, depth) * snow * twinkle;
            }
            snowAccum += snowLight * alpha;
        }
        // 远景飞雪薄雾：低频 fbm 沿风向缓慢漂移。
        float mistNoise = fbm2_3(float2(uv.x * aspect * 2.2, uv.y * 2.6)
                                 + float2(snowWind.x, -1.0) * time * 0.03);
        float mistMask = smoothstep(0.16, 0.68, uv.y)
            * (1.0 - 0.35 * smoothstep(kHorizonY, 1.0, uv.y));
        snowAccum += snowLight * mistMask * (0.06 + 0.10 * mistNoise) * snow * 0.55;
        color += snowAccum;
    }
    return color;
}

// MARK: - Horizon silhouette / ground

float dem_layered_wave(float x, float freq, float phase) {
    return sin(x * freq + phase) * 0.52
        + sin(x * freq * 2.13 - phase * 1.37) * 0.28
        + sin(x * freq * 4.07 + phase * 0.71) * 0.13
        + sin(x * freq * 7.83 - phase * 2.09) * 0.07;
}

float3 addGround(float3 color, float2 uv, constant AtmosphereUniforms &u,
                 float lightningFlash, float3 skyBase) {
    float time = u.viewportTime.z;
    float aspect = u.viewportTime.x / max(u.viewportTime.y, 1.0);
    float sinAlt = sin(toRadians(u.sun.x));
    float day = smoothstep(-0.16, 0.18, sinAlt);
    float golden = smoothstep(-0.20, 0.02, sinAlt)
        * (1.0 - smoothstep(0.04, 0.38, sinAlt));
    // 与天空解耦：纯阴天不显著压暗地面，仅降雨 / 雷暴压暗。
    float storm = clamp(u.weather.y * 0.55 + u.weather.w * 0.52
                        + u.weather.x * 0.08, 0.0, 1.0);
    float flashLight = clamp(lightningFlash, 0.0, 1.0) * clamp(u.weather.w, 0.0, 1.0);
    float moonIllum = clamp(u.moon.w, 0.0, 1.0);
    float parallax = clamp(u.motion.x, -2.5, 2.5);
    float pitchShift = 0.0;
    float baseHorizon = kHorizonY + pitchShift;

    // Most sky pixels are above the highest possible silhouette.
    if (uv.y < baseHorizon - 0.15) { return color; }

    AtmosphereFog fog = atmosphereFog(u);
    float fogAmount = fog.fogAmount;
    float hazePollution = fog.hazePollution;

    // 复用调用方已计算的 skyGradient 结果作为空气透视基准，避免重复计算。
    float3 haze = skyBase;
    float3 rimTint = mix(float3(0.46, 0.60, 0.88) * (0.35 + 0.65 * moonIllum),
                         float3(0.95, 0.97, 1.0),
                         day);
    rimTint = mix(rimTint, float3(1.18, 0.62, 0.28), golden * 0.95);
    rimTint *= mix(1.0, 0.42, storm);

    float3 farBase = mix(float3(0.040, 0.062, 0.120), float3(0.26, 0.39, 0.56), day);
    farBase = mix(farBase, float3(0.42, 0.24, 0.27), golden * 0.78);
    float3 midBase = mix(float3(0.024, 0.040, 0.084), float3(0.14, 0.24, 0.36), day);
    midBase = mix(midBase, float3(0.24, 0.14, 0.19), golden * 0.72);
    float3 nearBase = mix(float3(0.014, 0.024, 0.052), float3(0.075, 0.140, 0.215), day);
    nearBase = mix(nearBase, float3(0.14, 0.085, 0.125), golden * 0.62);
    farBase *= mix(1.0, 0.45, storm);
    midBase *= mix(1.0, 0.42, storm);
    nearBase *= mix(1.0, 0.40, storm);

    float night = 1.0 - max(day, golden);
    farBase += night * float3(0.095, 0.145, 0.210);
    midBase += night * float3(0.050, 0.093, 0.148);
    nearBase += night * float3(0.018, 0.046, 0.080);

    if (u.sun.z < -0.5) {
        // A shallow alluvial plain. Distant woods are separated by humid air.
        float x = uv.x + parallax * 0.046;
        float y = uv.y - baseHorizon;
        if (y < -0.056) { return color; }
        float skyLight = saturate(day + 0.28 * golden);
        float farLine = 0.025 * noise2(float2(x * 3.0, 1.8))
                      + 0.006 * noise2(float2(x * 14.0, 2.1));
        float ridge = smoothstep(-0.003, 0.002, y + farLine + 0.016);
        float3 scene = mix(color, mix(farBase, haze, 0.65), ridge * 0.75);
        float3 forest = mix(nearBase, float3(0.13, 0.24, 0.17) * rimTint, skyLight);
        // 降雪时树林覆上冷银霜雪，告别大雪天绿油油树带。
        float snowCover = smoothstep(0.05, 0.45, clamp(u.weather.z, 0.0, 1.0));
        float3 frostedForest = mix(float3(0.42, 0.49, 0.60), float3(0.76, 0.81, 0.87), day);
        forest = mix(forest, frostedForest, snowCover * 0.72);
        for (int i = 0; i < 2; ++i) {
            float xi = (x + float(i) * (3.19 + parallax * 0.026)) * aspect;
            float crown = noise2(float2(xi * 32.0, 4.3)) * 0.011
                        + noise2(float2(xi * 110.0, 1.6)) * 0.006
                        + noise2(float2(xi * 420.0, 7.3)) * 0.002;
            float tree = y + crown - float(i) * 0.012 + 0.008;
            float3 trees = mix(forest, haze, (i == 0 ? 0.51 : 0.24) + 0.06 * storm);
            scene = mix(scene, trees, smoothstep(-0.0009, 0.0009, tree));
        }
        if (y < 0.009) { return scene; }

        // Unequal horizontal terraces and rotated field boundaries prevent radial streaks.
        float depth = saturate((y - 0.009) / 0.35);
        float sx = (uv.x - 0.47) * aspect;
        float2 p = float2(sx * 1.65, 1.0) / (depth + 0.14);
        p.x += parallax * 0.32;
        // Wind-cut field edges and long irregular bands, with a few narrow hedgerows.
        float2 farm = float2(p.x * 1.24 + p.y * 0.68, p.y * 3.7 - p.x * 0.86);
        float breeze = noise2(p * float2(11.0, 6.0) + float2(time * 0.06, 0.0));
        farm.y += 0.53 * noise2(p * 1.24) + 0.19 * sin(farm.x * 1.6);
        farm.x += 0.18 * sin(farm.y * 0.9) + hash11(floor(farm.y)) * 3.0;
        float2 tile = floor(farm);
        float seed = hash21(tile);
        float grain = noise2(p * float2(128.0, 310.0));
        float fine = hash21(floor(p * float2(480.0, 630.0)));
        float variation = noise2(p * float2(3.0, 4.2));
        float3 green = mix(float3(0.20, 0.31, 0.12), float3(0.56, 0.60, 0.24),
                           0.38 * seed + 0.62 * variation);
        float harvest = smoothstep(0.36, 0.86, hash21(tile + 73.5) * 0.52 + variation * 0.48);
        float3 crops = mix(green, float3(0.76, 0.60, 0.26), harvest);
        float2 edgeDistance = abs(fract(farm) - 0.5);
        float bank = smoothstep(0.487, 0.50, max(edgeDistance.x, edgeDistance.y));
        crops *= 0.69 + 0.33 * grain + 0.14 * fine + 0.14 * breeze;
        crops *= 1.0 - 0.22 * bank;
        float shadow = smoothstep(0.24, 0.70, noise2(p * 1.75 + time * 0.009));
        crops *= mix(0.65, 1.09, shadow);
        float edgeBand = fract(farm.y);
        float thicket = noise2(float2(p.x * 16.0, tile.y + 4.2));
        float hedge = smoothstep(0.43, 0.62, thicket) * smoothstep(0.34, 0.61, seed);
        float top = 0.06 + 0.16 * thicket + 0.05 * grain;
        float leaves = (1.0 - smoothstep(top - 0.028, top, edgeBand)) * hedge;
        crops = mix(crops, float3(0.10, 0.20, 0.095) * (0.6 + grain + edgeBand), leaves);
        if (snowCover > 0.001) {
            // 雪原保留地块起伏、风吹雪纹与冬季枯枝树篱深色轮廓，避免一刀切死灰纯白平面。
            float snowDrift = fbm2_3(p * float2(1.4, 2.2) + float2(0.0, time * 0.01));
            float snowSparkle = noise2(p * float2(42.0, 66.0));
            float3 snowFieldBase = mix(float3(0.56, 0.63, 0.74), float3(0.84, 0.88, 0.94), day);
            float3 snowPlain = snowFieldBase * (0.78 + 0.22 * snowDrift + 0.04 * (snowSparkle - 0.5));
            snowPlain *= 1.0 - 0.16 * bank;
            float3 winterHedge = mix(float3(0.18, 0.22, 0.27), float3(0.42, 0.47, 0.55), day);
            snowPlain = mix(snowPlain, winterHedge, leaves * 0.72);
            crops = mix(crops, snowPlain, snowCover * 0.86);
        }
        // 保留地块、田埂和树篱的明暗关系。雨后漫反射偏冷，掠射角下湿地反光更强。
        float cropLuma = dot(crops, float3(0.25, 0.63, 0.12));
        float moonUp = smoothstep(-2.0, 15.0, u.moon.x) * moonIllum * (1.0 - u.weather.x);
        float3 nightField = nearBase * (0.60 + 0.48 * seed)
            + float3(0.15, 0.28, 0.32) * cropLuma * (0.84 + 0.55 * moonUp);
        float wetStripe = smoothstep(0.50, 0.88, seed) * (1.0 - bank) * (1.0 - leaves);
        nightField += haze * u.weather.y * wetStripe * (0.18 + 0.50 * (1.0 - depth));
        float3 field = mix(nightField, crops * rimTint, skyLight);
        field = mix(field, haze, 0.58 * exp(-depth * 5.8));
        return mix(scene, field, smoothstep(0.009, 0.014, y));
    }

    float waterLine = clamp(0.835 + pitchShift * 0.72, 0.72, 0.92);
    float waterMask = smoothstep(waterLine - 0.022, waterLine + 0.032, uv.y);
    float3 result = color;

    // 完全被湖面覆盖的区域跳过三层山体的冗余 fbm2_3 计算。
    if (waterMask < 0.999) {
        float baseRidge = ridgeAt(uv.x, u);
        float flashBoost = flashLight * 0.55;
        // 降雪覆雪参数：大雪天不被能见度雾压暗覆雪，保留冷青灰山谷与柔白雪脊层次。
        float snowFall = smoothstep(0.02, 0.40, clamp(u.weather.z, 0.0, 1.0));
        float3 snowTint = mix(float3(0.50, 0.59, 0.74), float3(0.90, 0.94, 0.99), day);
        snowTint = mix(snowTint, float3(1.0, 0.80, 0.64), golden * 0.45);
        snowTint *= mix(1.0, 0.78, storm);
        float3 snowFar = mix(farBase, mix(float3(0.22, 0.28, 0.38), float3(0.70, 0.75, 0.82), day), snowFall * 0.75);
        float3 snowMid = mix(midBase, mix(float3(0.17, 0.22, 0.31), float3(0.58, 0.64, 0.72), day), snowFall * 0.70);
        float3 snowNear = mix(nearBase, mix(float3(0.12, 0.16, 0.24), float3(0.46, 0.52, 0.61), day), snowFall * 0.65);

        // 第一层：极远山（高度融合地平线雾气，加入细腻山脊微起伏）
        float x0 = uv.x + parallax * 0.024;
        float micro0 = (fbm2_3(float2(x0 * 7.5, 1.3)) - 0.5) * 0.016;
        float r0 = (baseHorizon - 0.030) - baseRidge * 0.062 - dem_layered_wave(x0, 5.2, 0.6) * 0.026 + micro0;
        float m0 = smoothstep(r0 - 0.008, r0 + 0.012, uv.y);
        float d0 = clamp((uv.y - r0) / 0.18, 0.0, 1.0);
        // 空气透视混合系数由雾浓度 / 重霾浊度动态驱动，不再硬编码。
        float fogMix0 = clamp(0.78 + fogAmount * 0.18 + hazePollution * 0.10, 0.0, 0.98);
        float depthFog0 = clamp(0.44 + fogAmount * 0.24 + hazePollution * 0.08, 0.0, 0.82);
        float3 c0 = mix(mix(snowFar, haze, fogMix0), haze, smoothstep(0.36, 1.0, d0) * depthFog0);
        float crest0 = exp(-max(uv.y - r0, 0.0) * 58.0) * m0;
        c0 += float3(0.56, 0.68, 0.98) * crest0 * flashBoost * 0.16;
        if (snowFall > 0.001) {
            float elev0 = 1.0 - smoothstep(0.0, 0.11, uv.y - r0);
            float snowN0 = noise2(float2(x0 * 21.0, uv.y * 37.0)) * 0.62
                         + noise2(float2(x0 * 53.0, uv.y * 71.0)) * 0.38;
            float snowM0 = smoothstep(0.20, 0.62, elev0 * 0.72 + snowN0 * 0.42) * snowFall;
            c0 = mix(c0, snowTint * (0.76 + 0.24 * snowN0), clamp(snowM0 * 0.78, 0.0, 1.0));
        }
        result = mix(result, c0, m0);

        // 远中谷雾带
        float mistQ = (uv.y - (r0 + 0.048)) / 0.048;
        float mist0 = exp(-mistQ * mistQ) * clamp(0.48 + fogAmount * 0.28, 0.0, 0.78);
        result = mix(result, haze, mist0);

        // 第二层：远山（带轻微背光轮廓与微脊纹理）
        float x1 = uv.x + parallax * 0.052;
        float micro1 = (fbm2_3(float2(x1 * 10.5, 4.7)) - 0.5) * 0.014;
        float r1 = (baseHorizon + 0.016) - ridgeAt(x1 * 0.92 + 0.04, u) * 0.052
            - dem_layered_wave(x1, 6.8, 2.4) * 0.032 + micro1;
        float m1 = smoothstep(r1 - 0.004, r1 + 0.007, uv.y);
        float d1 = clamp((uv.y - r1) / 0.20, 0.0, 1.0);
        float fogMix1 = clamp(0.46 + fogAmount * 0.30 + hazePollution * 0.14, 0.0, 0.94);
        float depthFog1 = clamp(0.58 + fogAmount * 0.22 + hazePollution * 0.08, 0.0, 0.86);
        float3 c1 = mix(mix(snowFar, haze, fogMix1), mix(snowMid, haze, depthFog1),
                        smoothstep(0.0, 0.85, d1));
        float crest1 = exp(-max(uv.y - r1, 0.0) * 62.0) * m1;
        c1 += rimTint * crest1 * 0.16;
        c1 += float3(0.60, 0.72, 1.0) * crest1 * flashBoost * 0.30;
        if (snowFall > 0.001) {
            float elev1 = 1.0 - smoothstep(0.0, 0.14, uv.y - r1);
            float snowN1 = noise2(float2(x1 * 25.0, uv.y * 43.0)) * 0.60
                         + noise2(float2(x1 * 61.0, uv.y * 83.0)) * 0.40;
            float snowM1 = smoothstep(0.18, 0.60, elev1 * 0.72 + snowN1 * 0.44) * snowFall;
            c1 = mix(c1, snowTint * (0.78 + 0.22 * snowN1), clamp(snowM1 * 0.84, 0.0, 1.0));
        }
        result = mix(result, c1, m1);

        // 第三层：中景山脊（层次自然 + 柔和山谷雾）
        float x2 = uv.x + parallax * 0.088;
        float micro2 = (fbm2_3(float2(x2 * 13.0, 8.9)) - 0.5) * 0.011;
        float r2 = (baseHorizon + 0.070) - dem_layered_wave(x2, 8.6, 4.1) * 0.029 - 0.013 * sin(x2 * 3.14159) + micro2;
        float m2 = smoothstep(r2 - 0.003, r2 + 0.006, uv.y);
        float d2 = clamp((uv.y - r2) / 0.22, 0.0, 1.0);
        float fogMix2 = clamp(0.26 + fogAmount * 0.36 + hazePollution * 0.14, 0.0, 0.88);
        float depthFog2 = clamp(0.34 + fogAmount * 0.30 + hazePollution * 0.10, 0.0, 0.80);
        float3 c2 = mix(mix(snowMid, haze, fogMix2), mix(snowNear, haze, depthFog2),
                        smoothstep(0.0, 0.9, d2));
        float crest2 = exp(-max(uv.y - r2, 0.0) * 70.0) * m2;
        c2 += rimTint * crest2 * 0.18;
        c2 += float3(0.60, 0.72, 1.0) * crest2 * flashBoost * 0.34;
        if (snowFall > 0.001) {
            float elev2 = 1.0 - smoothstep(0.0, 0.16, uv.y - r2);
            float snowN2 = noise2(float2(x2 * 29.0, uv.y * 49.0)) * 0.62
                         + noise2(float2(x2 * 67.0, uv.y * 89.0)) * 0.38;
            float snowM2 = smoothstep(0.16, 0.56, elev2 * 0.70 + snowN2 * 0.45) * snowFall;
            c2 = mix(c2, snowTint * (0.80 + 0.20 * snowN2), clamp(snowM2 * 0.88, 0.0, 1.0));
        }
        result = mix(result, c2, m2);

        // 山脚与水面之间的柔雾过渡带（消除硬黑水岸横线）
        float vmQ = (uv.y - (waterLine - 0.010)) / 0.058;
        float valleyMist = exp(-vmQ * vmQ) * clamp(0.52 + fogAmount * 0.26, 0.0, 0.80);
        result = mix(result, mix(haze, snowMid, 0.25), valleyMist);
    }

    // 第四层：静谧湖面/海湾倒影（实时镜像天空色温 + 日月碎光波纹）
    if (waterMask > 0.001) {
        float depth = clamp((uv.y - waterLine) / max(1.0 - waterLine, 0.01), 0.0, 1.0);
        float rippleFreq = mix(92.0, 34.0, depth);
        float waveA = sin(uv.y * rippleFreq + time * 1.15 + sin(uv.x * 16.0 + time * 0.6) * 1.4);
        float waveB = sin(uv.y * rippleFreq * 0.63 - time * 0.85 + uv.x * 23.0);
        float ripple = (waveA * 0.6 + waveB * 0.4) * mix(0.0025, 0.012, depth);

        float mirrorY = clamp(waterLine - (uv.y - waterLine) * 1.45 + ripple, 0.04, kHorizonY - 0.01);
        float2 mirrorUV = float2(clamp(uv.x + ripple * 1.6, 0.0, 1.0), mirrorY);
        float3 skyRefl = skyGradient(mirrorUV, u);
        skyRefl = mix(skyRefl, haze, 0.28);

        float3 waterBody = mix(float3(0.015, 0.028, 0.056), float3(0.06, 0.14, 0.22), day);
        waterBody = mix(waterBody, float3(0.14, 0.08, 0.11), golden * 0.55);
        waterBody *= mix(1.0, 0.48, storm);

        float fresnel = mix(0.80, 0.34, pow(depth, 0.72));
        float3 waterCol = mix(waterBody, skyRefl, fresnel);

        // 日/月水面碎光柱
        float2 bodyPos = (u.sun.x >= -2.0) ? celestialPosition(u.sun.x, u.sun.y)
                                           : celestialPosition(u.moon.x, u.moon.y);
        float shimmerWidth = mix(0.012, 0.044, depth);
        float dx = (uv.x - bodyPos.x + ripple * 5.8) * aspect;
        float glitterMask = exp(-(dx * dx) / max(shimmerWidth * shimmerWidth, 0.0002));
        // Short, discontinuous highlights rather than parallel rings.
        float2 waterUV = float2(uv.x * aspect, log(1.0 + depth * 3.0));
        float swell = noise2(waterUV * float2(14.0, 41.0) + float2(0.0, time * 0.12));
        float cap = noise2(waterUV * float2(58.0, 87.0) + float2(time * 0.21, swell * 2.2));
        float sparkle = smoothstep(0.43, 0.86, 0.36 * swell + 0.64 * cap);
        waterCol *= 0.91 + 0.16 * swell + 0.08 * cap;
        float bodyVisible = (u.sun.x >= -2.0)
            ? smoothstep(-1.5, 2.0, u.sun.x) * (1.0 - smoothstep(0.55, 0.90, u.weather.x))
            : smoothstep(-1.0, 3.0, u.moon.x) * moonIllum * (1.0 - smoothstep(0.60, 0.95, u.weather.x));
        bodyVisible *= smoothstep(0.0, 0.12, cos(toRadians(u.sun.x >= -2.0 ? u.sun.y : u.moon.y)));
        float3 glintColor = (u.sun.x >= -2.0)
            ? mix(float3(1.0, 0.62, 0.26), float3(1.0, 0.97, 0.88), day)
            : float3(0.72, 0.84, 1.0);
        waterCol += glintColor * glitterMask * sparkle * bodyVisible * mix(0.78, 0.36, depth);

        // 雷暴瞬态闪光：湖面反光轻微提亮
        waterCol += float3(0.58, 0.72, 1.0) * flashLight
            * (0.10 + 0.16 * sparkle + 0.10 * fresnel);

        // 降雨时叠加 2 层轻量径向扩散雨滴涟漪
        float rainRipple = clamp(max(u.weather.y, u.weather.w), 0.0, 1.0);
        if (rainRipple > 0.25) {
            float rippleStrength = smoothstep(0.25, 0.85, rainRipple);
            float2 rippleUV = float2(uv.x * aspect, uv.y) * 17.0;
            for (int layer = 0; layer < 2; layer++) {
                float layerScale = layer == 0 ? 1.0 : 1.71;
                float2 rp = rippleUV * layerScale;
                float2 rcell = floor(rp);
                float2 rf = fract(rp) - 0.5;
                float rr = hash21(rcell + float(layer) * 37.1);
                float2 dropCenter = (float2(hash21(rcell + 4.7), hash21(rcell + 9.3)) - 0.5) * 0.44;
                float t = fract(time * (0.55 + 0.35 * rr) + rr * 5.0);
                float ringRadius = t * 0.40;
                float rq = (length(rf - dropCenter) - ringRadius) * 26.0;
                float ring = exp(-rq * rq) * (1.0 - t) * (1.0 - t);
                float ringGlint = ring * (0.38 + 0.62 * (1.0 - depth));
                waterCol += float3(0.72, 0.82, 0.94) * ringGlint * rippleStrength
                    * mix(0.34, 0.70, day) * 0.42;
                waterCol *= 1.0 - ring * 0.055 * rippleStrength;
            }
        }

        // 大雪天将死灰镜面湖泊过渡为柔润带雪纹与风吹起伏的冬日冰原雪地，消除硬水平灰带。
        float snowSurface = smoothstep(0.08, 0.48, clamp(u.weather.z, 0.0, 1.0));
        if (snowSurface > 0.01) {
            float2 snowUV = float2((uv.x + parallax * 0.10) * aspect * 3.8, depth * 7.2 + 0.8);
            float drift = fbm2_3(snowUV + float2(0.0, time * 0.015));
            float sparkleFrost = noise2(snowUV * 7.5 + float2(2.3, 6.1));
            float3 snowBase = mix(float3(0.46, 0.54, 0.68), float3(0.76, 0.81, 0.88), day);
            float3 snowLight = mix(float3(0.62, 0.70, 0.82), float3(0.92, 0.95, 0.99), day);
            float3 snowField = mix(snowBase, snowLight, smoothstep(0.24, 0.78, drift) * (0.86 + 0.14 * sparkleFrost));
            float bankMist = exp(-depth * 7.5) * 0.55;
            snowField = mix(snowField, haze, bankMist);
            waterCol = mix(waterCol, snowField, snowSurface * 0.90);
        }

        // 微妙的底部暗角收尾，保持水面开阔通透无对称弧影
        waterCol *= mix(1.0, 0.72, smoothstep(0.42, 1.0, depth));
        result = mix(result, waterCol, waterMask);
    }

    return result;
}

// MARK: - Atmosphere pass

fragment float4 atmosphereFragment(VertexOut in [[stage_in]],
                                   constant AtmosphereUniforms &u [[buffer(0)]]) {
    float2 uv = in.uv;
    // Below the DEM feather no colour is sampled unless precipitation or glass is active.
    if (u.sun.z > 0.0 && u.sun.z < 0.005) {
        float3 drops = addPrecipitation(float3(0.0), uv, u, u.viewportTime.z);
        return float4(drops, saturate(max(drops.r, drops.b)));
    }
    if (u.sun.z > 0.0 && uv.y > u.sun.z + 0.13 &&
        u.weather.y + u.weather.z <= 0.01 && u.weather.w <= 0.01) {
        return float4(0.0);
    }
    float time = u.viewportTime.z;
    float2 skyUV = uv;
    if (u.sun.z <= 0.0) {
        // Celestial azimuth is already camera-relative. Apply horizontal parallax only to terrain.
        skyUV.y -= clamp(u.motion.y, -1.2, 1.2) * 0.095;
    }
    // 对齐实景可见地平线，保留日月圆形与近地平线散射。
    if (u.sun.z > 0.0) { skyUV.y += (kHorizonY - u.sun.z - 0.035) * smoothstep(0.0, max(u.sun.z + 0.08, 0.34), uv.y); }
    float lightningFlash = u.motion.w > 0.001 ? clamp(u.motion.w, 0.0, 1.0)
                                              : lightningPulse(time, u.weather.w);
    float3 skyBase = skyGradient(skyUV, u);
    float3 color = skyBase;
    // 全遮挡的平原前景无需计算体积云和天体。
    if (u.sun.z >= -0.5 || skyUV.y <= kHorizonY + 0.015) {
        color = addStars(color, skyUV, u);
        color = addMoon(color, skyUV, u, time);
        color = addSun(color, skyUV, u);
        color = addClouds(color, skyUV, u, time);
        // 雷暴分叉闪电：绘制在云层之后、地面之前，由前景山体自然遮挡底端。
        color = addLightning(color, skyUV, u, time, lightningFlash);
    }
    // 实景模式先把前景降水贡献存进离屏 alpha，第二遍再与真实地图合成。
    if (u.sun.z <= 0.0) {
        float2 groundUV = skyUV;
        groundUV.x += clamp(u.motion.x, -2.5, 2.5) * 0.083;
        color = addGround(color, groundUV, u, lightningFlash, skyBase);
    }
    float3 dry = color;
    color = addPrecipitation(color, uv, u, time);
    float rainLight = saturate(max(color.b - dry.b, color.r - dry.r));


    // 轻量 ACES Filmic 色调映射：保留夜景暗部可读性与日落高光暖橙饱和度。
    color = acesFilmicTone(max(color, float3(0.0)) * 1.12);
    color = clamp(color, 0.0, 1.0);
    color = pow(color, float3(0.95));

    // 8-bit 抖动，消除天空渐变色带。
    float2 fc = uv * u.viewportTime.xy;
    float dither = (hash11(dot(fc, float2(12.9898, 78.233)) + floor(time * 24.0)) - 0.5) / 255.0;
    if (u.sun.z <= 0.0 && u.weather.y <= 0.35 && u.weather.w < 0.5) {
        float2 offset = uv - 0.5;
        color *= clamp(1.0 - dot(offset, offset) * 0.38, 0.78, 1.0);
    }
    return float4(clamp(color + dither, 0.0, 1.0), u.sun.z > 0.0 ? rainLight : 1.0);
}

// MARK: - Glass surface pass (refraction droplets)

fragment float4 surfaceFragment(VertexOut in [[stage_in]],
                                constant AtmosphereUniforms &u [[buffer(0)]],
                                texture2d<float> sceneTexture [[texture(0)]],
                                sampler linearSampler [[sampler(0)]]) {
    float2 uv = in.uv;
    float aspect = u.viewportTime.x / max(u.viewportTime.y, 1.0);
    float time = u.viewportTime.z;
    float4 sceneSample = sceneTexture.sample(linearSampler, uv);
    if (u.sun.z > 0.0 && u.sun.z < 0.005) { return sceneSample; }
    float3 color = sceneSample.rgb;
    float glass = 0.0;
    float wet = clamp(max(u.weather.y, u.weather.w * 0.86), 0.0, 1.0);

    // 仅在强降雨时于屏幕最外缘窄带出现极克制、稀疏的微水痕；中央 85% 区域保持通透。
    if (wet > 0.35) {
        float edgeDistance = min(min(uv.x * aspect, (1.0 - uv.x) * aspect),
                                 min(uv.y, 1.0 - uv.y));
        float edgeMask = 1.0 - smoothstep(0.015, 0.070, edgeDistance);
        if (edgeMask > 0.01) {
            float wetness = smoothstep(0.35, 0.85, wet);
            // 极淡边缘湿润反光，不遮挡内容。
            color += float3(0.66, 0.78, 0.94) * edgeMask * wetness * 0.012;
            float2 q = float2(uv.x * aspect, uv.y) * 54.0;
            q.y -= time * 0.016 * wet;
            float2 cell = floor(q);
            float2 f = fract(q);
            float rnd = hash21(cell + float2(4.7, 9.1));
            if (rnd > 0.88) {
                float2 center = 0.5
                    + (float2(hash21(cell + float2(1.3, 5.9)),
                              hash21(cell + float2(6.7, 2.1))) - 0.5) * 0.42;
                float2 d = f - center;
                d.y *= 0.62; // 轻微纵向拉长
                float radius = 0.10 + 0.05 * hash21(cell + float2(2.9, 8.3));
                float len = length(d);
                float drop = 1.0 - smoothstep(radius * 0.50, radius, len);
                if (drop > 0.001) {
                    float radial = saturate(len / max(radius, 0.001));
                    float2 normal = d / max(len, 1e-4);
                    float strength = (1.0 - radial) * wetness;
                    float2 refractUv = clamp(
                        uv - normal * float2(0.011 * strength / aspect,
                                             0.015 * strength),
                        float2(0.001), float2(0.999));
                    float3 refracted = sceneTexture.sample(linearSampler, refractUv).rgb;
                    float3 micro = refracted * 1.02;
                    micro += float3(1.0, 0.98, 0.94)
                        * pow(saturate(1.0 - radial), 3.0) * 0.045;
                    float a = drop * edgeMask * wetness * 0.13;
                    glass = max(glass, drop * edgeMask * wetness * 0.10);
                    color = mix(color, micro, a);
                }
            }
        }
    }

    float2 vuv = uv - float2(0.5);
    float vignette = clamp(1.0 - dot(vuv, vuv) * 0.38, 0.78, 1.0);
    color *= vignette;
    if (u.sun.z > 0.0) {
        float sky = 1.0 - smoothstep(max(0.0, u.sun.z - 0.04), min(1.0, u.sun.z + 0.12), uv.y);
        float precip = sceneSample.a;
        float opacity = saturate(glass + precip);
        float3 front = mix(float3(0.70, 0.82, 0.98) * precip, color, glass);
        return float4(mix(front, color, sky), mix(opacity, 1.0, sky));
    }
    float dither = (hash11(dot(in.position.xy, float2(12.9898, 78.233))
                          + u.viewportTime.z) - 0.5) / 255.0;
    return float4(clamp(color + dither, 0.0, 1.0), 1.0);
}

// Live terrain extension · vector tiles and current weather

// Horizon study. Sky rendered first. Geometry writes opaque colour and depth.
fragment float4 localSky(VertexOut in [[stage_in]], constant AtmosphereUniforms &u [[buffer(0)]]) {
    float aspect=u.viewportTime.x/max(u.viewportTime.y,1.);
    float time=u.viewportTime.z;
    // 视角偏航：与 lowVertex 的 a = toRadians(u.ridge0.y) 同号旋转，把相机射线转到世界方向，
    // 云层 / 星空 / 日月随视角一起转动，而不是钉死在屏幕上。
    float yaw=toRadians(u.ridge0.y);
    float3 local=normalize(float3((in.uv.x-.5)*aspect,u.sun.z-in.uv.y,.86));
    float3 dir=float3(local.x*cos(yaw)+local.z*sin(yaw),local.y,local.z*cos(yaw)-local.x*sin(yaw));
    // u.sun.y / u.moon.y 均为相机相对方位（solarAz - yaw），旋转 dir 到世界后加回 yaw 还原世界方位。
    float alt=toRadians(u.sun.x),az=toRadians(u.sun.y)+yaw-u.ridge1.z;
    float3 sun=float3(sin(az)*cos(alt),sin(alt),cos(az)*cos(alt));
    float facing=saturate(dot(dir,sun)), h=saturate(dir.y);
    float day=smoothstep(-8.,7.,u.sun.x);
    float gold=(1.-smoothstep(2.,16.,abs(u.sun.x)))*smoothstep(-10.,-2.,u.sun.x);
    float cover=saturate(u.weather.x);
    float rain=saturate(u.weather.y);
    float snow=saturate(u.weather.z);
    float thunder=saturate(u.weather.w);
    // 阴天与风暴解耦：纯阴天不再被 storm 双重压暗，仅降雨 / 雷暴 / 降雪显著压暗。
    float storm=saturate(rain*.55+thunder*.65+snow*.10+cover*.08);
    float flash=clamp(u.motion.w,0.,1.);
    // 能见度 / AQI 雾霾参数：复用 Wave 1 的统一辅助函数，微调地平线雾霾厚度。
    AtmosphereFog fogTerms=atmosphereFog(u);
    float fogAmount=fogTerms.fogAmount;
    float hazePollution=fogTerms.hazePollution;

    // 天穹渐变：白昼清澈、暮色暖散射、夜间冷蓝；阴天保持柔和明亮的漫射天光。
    float3 zenith=mix(float3(.014,.033,.089),float3(.075,.285,.575),day);
    float3 horizon=mix(float3(.105,.160,.265),float3(.72,.84,.925),day);
    horizon=mix(horizon,float3(1.,.475,.17),gold*(.38+.62*facing));
    zenith=mix(zenith,float3(.14,.10,.23),gold*.89);
    float hLuma=dot(horizon,float3(.30,.59,.11));
    float zLuma=dot(zenith,float3(.30,.59,.11));
    float3 overcastHorizon=mix(float3(.075,.10,.145),float3(.66,.72,.79),day);
    float3 overcastZenith=mix(float3(.045,.065,.10),float3(.46,.53,.62),day);
    horizon=mix(horizon,mix(float3(hLuma)*float3(.88,.92,.97),overcastHorizon,.55),cover*.30);
    zenith=mix(zenith,mix(float3(zLuma)*float3(.84,.89,.95),overcastZenith,.55),cover*.38);
    horizon*=mix(1.,.60,storm);
    zenith*=mix(1.,.56,storm);
    float3 col=mix(horizon,zenith,1.-exp(-h*3.65));
    // 贴地平线的湿雾/霾带，衔接云底与山脊；能见度低或 AQI 高时自然增厚。
    float bandThick=mix(15.,6.5,clamp(fogAmount+hazePollution*.7,0.,1.));
    float horizonBand=exp(-h*bandThick);
    col=mix(col,horizon*1.04,horizonBand*.28);
    float3 hazeTint=mix(float3(.62,.69,.76),float3(.68,.62,.50),hazePollution);
    hazeTint*=0.16+0.84*max(day,gold*.75);
    col=mix(col,hazeTint,clamp((fogAmount*.55+hazePollution*.40)*horizonBand,0.,.74));

    // Billow 鼓包 + FBM 大形混合雕刻柔和立体云团，域扭曲打散格点。
    float2 windDir=float2(sin(u.wind.y),cos(u.wind.y));
    float drift=time*(.012+clamp(u.wind.x,0.,25.)*.0010);
    float2 p=dir.xz/(.10+h)*1.7+windDir*drift+float2(3.1,1.7);
    float2 warp=float2(fbm2_3(p*.70+float2(4.3,7.1)),
                       fbm2_3(p*.70+float2(11.7,2.9)))-.5;
    float2 q=p+warp*.50;
    float billow=billow2_3(q*1.03+float2(5.3,2.1));
    float large=fbm2_3(q*1.36+float2(1.7,8.4));
    float detail=fbm2_3(q*3.10+warp*.55+float2(7.1,4.4));
    float fine=noise2(q*6.2+warp*.70+float2(time*.015,0.));
    float shape=mix(large,billow,.62)+(detail-.5)*.20+(fine-.5)*.07;
    float threshold=mix(.70,.295,pow(cover,.82));
    float softness=mix(.185,.235,cover);
    float density=smoothstep(threshold,threshold+softness,shape);
    density*=mix(.58,1.,smoothstep(.25,.72,detail*.72+fine*.28));
    density*=smoothstep(0.,.05,cover)*smoothstep(0.,.115,h);

    // 柔和立体光照：Billow 受光面亮、凹处保留冷灰阴影，与主引擎 B 云系一致。
    float relief=saturate((billow-.5)*1.65+.5);
    float litCore=saturate(.40+.56*relief+.22*(shape-threshold)+.18*facing);
    float3 shade=mix(float3(.055,.078,.125),float3(.34,.41,.54),day);
    shade=mix(shade,float3(.30,.17,.24),gold*.75);
    shade*=mix(1.,.70,storm);
    float3 lit=mix(float3(.078,.105,.17),float3(.93,.956,1.),day);
    lit=mix(lit,float3(1.,.56,.32),gold*(.56+.44*facing));
    lit*=mix(1.,.70,storm);
    float3 cloudCol=mix(shade,lit,litCore);
    // 厚阴云：银灰层次、柔和明亮漫射天光，而不是被压成深蓝黑。
    float overcastSoft=smoothstep(.55,.95,cover)*(1.-storm);
    float3 silver=mix(float3(.10,.13,.19),float3(.72,.76,.82),day);
    cloudCol=mix(cloudCol,silver*(.80+.35*relief),overcastSoft*.52);
    float silverRim=pow(facing,7.)*smoothstep(threshold-.10,threshold+.12,shape);
    cloudCol+=mix(float3(.42,.60,1.),float3(1.06,.84,.54),gold)*silverRim*(.16+.34*day)*(1.-storm*.6);

    float glow=pow(facing,32.);
    col+=float3(1.,.62,.24)*glow*gold*.6;
    col+=float3(1.,.84,.52)*(pow(facing,460.)*.42+1.4*(1.-smoothstep(.008,.0105,length(dir-sun))))*smoothstep(-2.,2.,u.sun.x);
    float2 star=dir.xz/(1.+h)*500.;
    float twinkle=.72+.28*sin(time*2.1+hash21(floor(star))*37.);
    float starClarity=(1.-day)*h*twinkle*(1.-cover*.75)
        *(1.-.85*fogAmount)*(1.-.45*hazePollution);
    col+=step(.997,hash21(floor(star)))*(1.-smoothstep(.06,.42,length(fract(star)-.5)))*starClarity;
    float ma=toRadians(u.moon.x),mb=toRadians(u.moon.y)+yaw-u.ridge1.z;
    float3 moon=float3(sin(mb)*cos(ma),sin(ma),cos(mb)*cos(ma));
    float md=length(dir-moon);
    col+=(1.-day)*float3(.9,.94,1.)*(exp(-md*23.)*.26+u.moon.w*(1.-smoothstep(.011,.012,md)))
        *(1.-cover*.4)*(1.-.55*fogAmount);
    col=mix(col,cloudCol,density*.92);
    col=mix(col,lit*.66,smoothstep(.56,1.,cover)*.52*(1.-density*.4));
    // 云底与地平线融合，避免云层生硬截断。
    col=mix(col,horizon,exp(-h*22.)*.30*(1.-density*.45));
    // 雷暴云内爆亮：lightningFlash 时轻微提亮云团与天空。
    if(flash>0.001){
        float burst=density*(.35+.65*saturate(.5+.5*facing));
        col+=float3(.52,.68,1.)*flash*(.04+.26*burst);
    }
    return float4(addPrecipitation(col,in.uv,u,u.viewportTime.z),1);
}
// Local coordinates east, north, up in metres.
struct LV { float4 pos [[position]]; float3 world; float material [[flat]]; float2 leaf; };
vertex LV lowVertex(uint id [[vertex_id]],device const float4* mesh [[buffer(1)]],constant AtmosphereUniforms& u [[buffer(0)]]) {
 float4 v=mesh[id];float3 p=v.xyz-float3(0,0,u.ridge0.x);
 float a=toRadians(u.ridge0.y),t=toRadians(u.ridge0.z);
 float x=p.x*cos(a)-p.y*sin(a),y=p.y*cos(a)+p.x*sin(a);
 float z=y*cos(t)-p.z*sin(t);
 float4 pos=float4(x*1.72*u.viewportTime.y/u.viewportTime.x,(p.z*cos(t)+y*sin(t))*1.72,(z-1.5)*1.00024,z);
 // 立体树（material >= 20）把角点编号 0..3 解码为叶面四角 (0/1, 0/1)；其它材质明确置零，避免负数位移位。
 int code=int(v.w);
 int corner=code-20;
 float2 leaf=code>=20?float2(float(corner&1),float((corner>>1)&1)):float2(0.,0.);
 return {pos,v.xyz,v.w,leaf};
}
fragment float4 lowFragment(LV in [[stage_in]],constant AtmosphereUniforms& u [[buffer(0)]],
 texture2d<float> land [[texture(0)]],texture2d<float> heights [[texture(1)]],texture2d<float> sky [[texture(2)]],texture2d<float> detail [[texture(3)]]) {
 constexpr sampler lin(coord::normalized,filter::linear,address::clamp_to_edge);
 constexpr sampler nearS(coord::normalized,filter::nearest,address::clamp_to_edge);
 float3 p=in.world,eye=float3(0,0,u.ridge0.x);
 float2 uv=in.pos.xy/u.viewportTime.xy;
 float time=u.viewportTime.z;
 float2 st=float2(.5)+p.xy/6144.;
 float3 normal=normalize(cross(dfdx(p),dfdy(p)));
 if(dot(normal,eye-p)<0.)normal=-normal;
 float range=length(p-eye);
 float rain=u.weather.y, snow=u.weather.z, dusk=1.-smoothstep(1.,17.,u.sun.x);
 float night=1.-smoothstep(-5.,4.,u.sun.x);
 float cover=saturate(u.weather.x);
 float thunder=saturate(u.weather.w);
 float flash=clamp(u.motion.w,0.,1.);
 // 能见度 / AQI 雾霾参数：与主大气共用统一辅助函数。
 AtmosphereFog fogTerms=atmosphereFog(u);
 float fogAmount=fogTerms.fogAmount;
 float hazePollution=fogTerms.hazePollution;
 float az=toRadians(u.ridge0.w),alt=toRadians(u.sun.x);
 float3 sun=float3(sin(az)*cos(alt),cos(az)*cos(alt),sin(alt));
 // 月光主方向：u.moon.y 是相机相对方位（moonAz - yaw），加回 yaw 还原世界方位。
 float ma=toRadians(u.moon.x),mb=toRadians(u.moon.y+u.ridge0.y);
 float3 moon=float3(sin(mb)*cos(ma),cos(mb)*cos(ma),sin(ma));
 float3 tint=land.sample(lin,st).rgb;
 int m=int(land.sample(nearS,st).a*255.+.5);
 int kind=int(in.material);
 float f=fract(in.material);
 float3 c;
 float2 local=(p.xy*float2(1,-1)+float2(512,896))/1024.;
 float4 detailMap=detail.sample(lin,st);
 float edgeFade=1.;
 float leaves=0.;
 float3 emissive=float3(0.);
 if(kind>=20){
  float2 q=in.leaf*2.-1.;
  q.y=(q.y-.21)*1.34;
  q.x*=.99+.32*f;
  float2 branch=q+float2(f*15.,f*8.);
  leaves=fbm2_3(branch*6.)*.74+noise2(branch*31.)*.28;
  float outline=length(q)+.20*noise2(branch*3.)+.38*leaves;
  bool trunk=abs(q.x)<.032&&q.y<0.;
  if(outline>1.13&&!trunk)discard_fragment();
  if(trunk&&q.y<-.64)leaves=-1.;
  normal=normalize(float3(q.x,-.57,q.y+.53));
 }
 // 昼夜平滑混合太阳 / 月光方向：夜间以柔和月光起伏代替恒为 0 的直射光。
 float dayMix=smoothstep(-6.,4.,u.sun.x);
 float litSun=saturate(dot(normal,sun));
 float moonStrength=saturate(u.moon.w)*smoothstep(-4.,6.,u.moon.x);
 float litMoon=saturate(dot(normal,moon))*moonStrength;
 // 阴天直射光衰减：阴云散射为主，建筑阴影柔和不生硬。
 float lit=mix(litMoon*.62,litSun,dayMix)*mix(1.,.35,cover);
 float shade=0.;
 // 仅地表需要 16 步高度图射线阴影；建筑 / 道路 / 树木跳过冗余纹理采样。
 if(kind==0){
  for(int j=1;j<=16;j++){
   float d=3.*float(j)+.32*float(j*j);
   float dh=heights.sample(lin,st+sun.xy*d/6144.).r-d*sun.z;
   shade=max(shade,smoothstep(1.2,4.,dh)*(1.-.018*j));
  }
 }
 float grain=hash21(floor(p.xy*1.65));
 if(kind==0) {
  // 统一色温的地表：低饱和青绿、暖灰街区与柔和农田。
  float patchwork=fbm2_3(p.xy*.065);
  int zone=m&7;
  float3 base=zone==3?mix(float3(.35,.43,.26),float3(.57,.55,.34),.35+.40*patchwork)
            :zone==2?mix(float3(.39,.38,.36),float3(.54,.52,.48),patchwork)
                    :mix(float3(.25,.39,.28),float3(.38,.47,.32),patchwork);
  if(zone==2)base=mix(float3(.28,.38,.27),base,smoothstep(.25,.62,patchwork));
  c=mix(base,tint,.42)*(.84+.05*grain+.18*patchwork);
  if(zone==3){
   float2 field=float2(p.x*.942+p.y*.336,p.y*.942-p.x*.336);
   float2 parcel=field/float2(32,90);
   parcel.x+=.028*sin(field.y*.024)+.45*hash21(float2(floor(parcel.y),1.));
   float seed=hash21(floor(parcel));
   float2 edge=abs(fract(parcel)-.5);
   c=mix(c,mix(float3(.31,.41,.29),float3(.54,.53,.41),seed),.34);
   float furrow=sin(field.x*4.8+seed*9.+.5*sin(field.y*.12));
   c*=.96+.06*seed+.03*furrow*(1.-smoothstep(120.,380.,range))-.14*smoothstep(.465,.497,max(edge.x,edge.y));
   c+=.03*noise2(field*.85);
  }
  float rmask=mix((m&8)!=0?.80:0.,detailMap.r,edgeFade);
  // 标线 / 路灯掩码直接由 detailMap.g 驱动，不再只用东西向周期虚线（南北向道路也能自然呈现）。
  float markings=detailMap.g*edgeFade;
  float3 street=float3(.325,.33,.335)+.035*grain+.03*patchwork+.32*markings;
  // 清晰但克制的路缘线。
  float curb=smoothstep(.14,.30,rmask)*(1.-smoothstep(.36,.58,rmask));
  street+=.070*curb;
  float roadMask=smoothstep(.06,.44,rmask);
  // 夜间道路微光：仅在主干道路灯处输出稀疏暖色点光，避免整条道路标线发橙光。
  float lampGrid=noise2(p.xy*.11+float2(4.1,9.3));
  float lampDot=night*smoothstep(.66,.92,lampGrid)*smoothstep(.62,.92,detailMap.g);
  float lampFade=(1.-rain*.42)*(1.-smoothstep(900.,2300.,range));
  float roadGlow=night*smoothstep(.45,.90,detailMap.r)*pow(noise2(p.xy*.065+float2(1.7,3.3)),2.2);
  emissive+=float3(1.0,.78,.46)*(lampDot*.38+roadGlow*.08)*lampFade;
  c=mix(c,street,roadMask);
  if(u.ridge1.x<.5)c*=1.-.58*detailMap.b*edgeFade;
  float shore=detailMap.a+.06*(patchwork-.5);
  float water=smoothstep(.44,.56,shore);
  if(water>.001){
   // 水面：菲涅尔天光倒影 + 细波纹 + 日/月碎光。
   float3 vdir=normalize(eye-p);
   float grazing=1.-saturate(vdir.z);
   float fresnel=.04+.96*pow(grazing,4.5);
   float detailFade=1.-smoothstep(450.,1900.,range);
   float waveA=fbm2_3(p.xy*float2(.10,.22)+float2(time*.05,time*.03));
   float waveB=noise2(p.xy*float2(.52,1.05)+float2(-time*.09,time*.06));
   float wave=(waveA-.5)*.85+(waveB-.5)*.36*detailFade;
   // 水面倒影接入真实相机俯仰，拖动俯仰时倒影位置同步准确。
   float pitchRad=toRadians(u.ridge0.z);
   float reflectedY=.5-.86*tan(pitchRad+atan((uv.y-.5)/.86));
   float2 reflectUV=float2(uv.x+wave*.032,
                           clamp(reflectedY+.040*wave+.028*(waveB-.5),.001,.96));
   float3 reflection=sky.sample(lin,reflectUV).rgb;
   float3 zenith=sky.sample(lin,float2(.41,.055)).rgb;
   reflection=mix(zenith,reflection,smoothstep(-.035,.075,reflectedY));
   float3 waterBody=mix(float3(.045,.145,.195),float3(.085,.285,.325),.35+.40*waveA);
   float3 waterCol=mix(waterBody,reflection,mix(.26,.86,fresnel));
   float glint=smoothstep(.52,.92,waveA*.58+waveB*.52)*detailFade;
   waterCol+=reflection*glint*.16+float3(.48,.62,.68)*glint*.05;
   // 闪电瞬态在水面的冷白反光。
   waterCol+=float3(.55,.68,.92)*flash*(.10+.24*fresnel);
   waterCol*=.84+.16*smoothstep(.48,.95,shore);
   if(u.ridge1.x<.5)waterCol*=1.-.38*detailMap.r*edgeFade;
   c=mix(c,waterCol,water);
  }
  // 柔和岸线：水陆交界淡化硬边并带一点湿润浅石色。
  float bank=smoothstep(.36,.46,shore)*(1.-smoothstep(.46,.58,shore));
  c=mix(c,float3(.45,.44,.38),bank*.30);
  shade*=mix(1.,.25,water);
 } else if(kind==1){
  // 素雅现代屋面：暖灰 / 米白 / 浅石色 / 淡青灰，按 seed 轻微变化。
  float3 roof=mix(float3(.47,.47,.455),float3(.685,.665,.615),f);
  if(f>.68)roof=mix(roof,float3(.54,.60,.635),smoothstep(.68,.94,f));
  float roofLow=noise2(p.xy*.17+f*29.);
  float roofFine=noise2(p.xy*float2(1.9,.85)+f*7.);
  roof*=.93+.10*roofLow+.035*(roofFine-.5);
  // 细微屋面材质：低频接缝/板带，远处随距离淡出避免摩尔纹。
  float seamFade=1.-smoothstep(350.,1000.,range);
  float seam=abs(fract((p.x+p.y*.35)/(2.6+f*1.5))-.5);
  roof*=.94+.06*smoothstep(.015,.075,seam)*seamFade;
  // 挑檐/屋脊柔和暗边：掠射角处屋面外缘压暗，形成克制的檐口阴影。
  float3 vdir=normalize(eye-p);
  float grazing=1.-saturate(vdir.z);
  roof*=mix(1.,.82,smoothstep(.30,.92,grazing));
  c=roof;
 } else if(kind==2){
  // 素雅现代立面：暖灰 / 米白 / 浅石色 / 淡青灰。
  float3 wall=mix(float3(.55,.545,.52),float3(.82,.80,.75),f);
  if(f>.34&&f<.64)wall=mix(float3(.53,.61,.66),float3(.72,.75,.745),(f-.34)/.30);
  if(f>.80)wall=float3(.74,.705,.635);
  wall*=.93+.09*noise2(p.xy*.22+f*13.)+.03*noise2(p.xy*1.4);
  // 立面近地 AO：采样建筑高度通道（米）作尺度参考，并在高海拔山地自动降低对绝对 p.z 的依赖，
  // 结合 detailMap.b 近地阴影通道叠加底部柔和暗角；钳制下限确保不会整栋发黑。
  float buildH=clamp(heights.sample(lin,st).r,0.,400.);
  float lowGround=smoothstep(0.,22.,max(p.z,0.));
  float altitudeSoft=1.-smoothstep(60.,220.,max(p.z,0.));
  float heightAO=mix(1.,lowGround,altitudeSoft);
  float texAO=1.-(buildH>0.5?0.20:0.10)*saturate(detailMap.b);
  float ao=clamp(mix(.74,1.,heightAO)*texAO,.70,1.);
  wall*=ao;
  // 细腻克制的现代幕墙/条带窗。
  float2 n2=normal.xy;
  float nl=max(length(n2),1e-4);
  float2 tangent=float2(n2.y,-n2.x)/nl;
  float along=dot(p.xy,tangent);
  float floorH=3.25;
  float bayW=mix(1.25,1.75,f);
  float wy=p.z/floorH+f*.17;
  float wx=along/bayW;
  float bandDist=abs(fract(wy)-.5);
  float ribbon=1.-smoothstep(.265,.325,bandDist);
  float mullionDist=abs(fract(wx)-.5);
  float glassX=1.-smoothstep(.455,.492,mullionDist);
  // 屏幕空间导数 + 距离双重淡出，避免远景窗格闪烁摩尔纹。
  float fw=abs(dfdx(wx))+abs(dfdy(wx))+abs(dfdx(wy))+abs(dfdy(wy));
  float winFade=(1.-smoothstep(.22,.62,fw))*(1.-smoothstep(280.,900.,range));
  float winMask=ribbon*glassX*winFade;
  float2 cell=floor(float2(wx,wy));
  float paneRand=hash21(cell+f*37.);
  float3 pane=mix(float3(.15,.20,.25),float3(.37,.45,.52),.32+.42*paneRand);
  pane*=.86+.18*(1.-smoothstep(0.,.30,bandDist));
  // 夜间仅稀疏点亮约 8%–14% 的柔和暖色窗灯，色温收敛不过曝。
  float litGate=smoothstep(.35,.55,dusk);
  float cellRand=hash21(cell+f*97.+1.3);
  float litMask=smoothstep(.865,.905,cellRand)*litGate;
  float3 warm=mix(float3(.94,.76,.50),float3(1.0,.86,.64),hash21(cell+f*53.));
  pane=mix(pane,warm*.90,litMask*.82);
  c=mix(wall,pane,winMask);
  // 近景清晰窗格灯火 + 中远景稀疏柔和万家灯火（280m..1900m 不闪烁，避免 819 栋楼全黑）。
  float2 macroCell=floor(float2(along/5.2,p.z/4.5+f*7.1));
  float macroLit=smoothstep(.82,.94,hash21(macroCell+f*71.+3.7))*litGate;
  float macroBand=1.-smoothstep(.20,.44,abs(fract(p.z/4.5+f*7.1)-.5));
  float macroFade=smoothstep(220.,620.,range)*(1.-smoothstep(1550.,2400.,range));
  float nearEmissive=litMask*winMask*1.35;
  float farEmissive=macroLit*macroBand*macroFade*.52;
  emissive+=warm*(nearEmissive+farEmissive);
 } else if(kind>=4&&kind<20){
  c=kind==5?float3(.86,.83,.72):kind==6?float3(.47,.46,.43):float3(.31,.325,.34)+grain*.045;
  if(kind==4)c*=.96+.08*noise2(p.xy*.55)+.06*sin(p.x*3.);
  if(kind==7)c=float3(.17,.21,.25);
  if(kind==8)c=mix(float3(.84),float3(2.5,1.8,.72),dusk);
  if(kind==9)c=f<.1?float3(.78,.25,.13):f<.4?float3(.82,.84,.84):f<.55?float3(.14,.25,.33):float3(.64,.61,.54);
  shade=0.;
 } else {
  c=mix(float3(.08,.175,.135),float3(.30,.37,.17),f);
  // 树冠明暗层次略提亮下限，避免逆光或远景出现黑框；树干（leaves < 0）保持自然木质暖褐。
  c*=.56+.52*in.leaf.y+.42*leaves+.20*grain;
  if(leaves<0.)c=float3(.19,.15,.12);
 }
 if(kind!=0)shade=0.;
 float3 ambient=mix(float3(.53,.61,.71),float3(.41,.38,.51),dusk);
 float3 directDay=mix(float3(.67,.61,.49),float3(1.15,.55,.19),dusk);
 float3 directMoon=float3(.42,.52,.68)*(0.45+0.55*saturate(u.moon.w));
 float3 direct=mix(directMoon,directDay,dayMix);
 float3 light=ambient+direct*lit*(1.-shade*.90);
 // 阴天以漫射天光为主，适度压低直射光对比。
 light=mix(light,ambient*1.06,cover*.18);
 // 降雨 / 雷暴湿冷漫射光；夜间随夜色一并压暗。
 light=mix(light,mix(float3(.20,.25,.35),float3(.57,.65,.74),dayMix)*(1.-.20*shade),rain);
 // 闪电瞬态补光：轻提建筑轮廓、树冠边缘等朝上 / 掠射面。
 light+=float3(.52,.66,.95)*flash*(.12+.26*saturate(normal.z*.5+.5))*(.4+.6*thunder);
 if(kind==4||kind==5)c=mix(c,float3(.91,.94,.99),snow*.58);
 else if(kind==1||kind>=20||(kind==0&&detailMap.a<.46))c=mix(c,float3(.91,.94,.99),snow*(kind>=20?.38:.86));
 c*=light;
 // 远处树冠（> 1800m）稍微淡化对比，减弱亚像素闪烁与摩尔纹。
 if(kind>=20){
  float farTree=smoothstep(1800.,3000.,range);
  float treeLuma=dot(c,float3(.30,.59,.11));
  c=mix(c,float3(treeLuma),farTree*.42);
 }
 // 夜景色调衰减只作用于基础色（环境 / 漫射 / 雾化前），并叠加闪电瞬态微亮；
 // 自发光（窗灯 / 路灯）留到雾化之后单独叠加，避免被夜景冷蓝压暗。
 float nightTint=smoothstep(-7.,6.,u.sun.x);
 float3 nightGrade=mix(float3(.30,.40,.54),float3(1.),nightTint)+float3(.10,.15,.22)*flash;
 c*=nightGrade;
 // 大气透视：远景雾色按 uv.x 采样当天际线颜色（夕阳偏侧时左右雾色一致），并结合能见度 / AQI 指数雾。
 float3 air=sky.sample(lin,float2(clamp(uv.x,.002,.998),clamp(u.sun.z+.015,.02,.95))).rgb;
 air=mix(air,float3(.85,.84,.78),.20*(1.-dusk)*(1.-rain));
 float3 hazeColor=mix(float3(.06,.08,.11),float3(.68,.64,.54),dayMix);
 air=mix(air,hazeColor,clamp(hazePollution*.42,0.,.42));
 float fogRate=.00046+.0013*rain+.00078*snow+fogAmount*.0022+hazePollution*.0009;
 float fog=1.-exp(-range*fogRate);
 float farFade=smoothstep(1700.,3300.,range);
 // 地面网格超出 ±3072m 会被 clamp_to_edge 拉伸：在 2650..3050m 提前平滑融入天际线雾色，消除外圈放射条纹。
 float edgeOut=smoothstep(2650.,3050.,max(abs(p.x),abs(p.y)));
 fog=1.-(1.-fog)*(1.-farFade*.94)*(1.-edgeOut);
 c=mix(c,air,fog);
 // 自发光最后叠加，按雾 / 边缘衰减避免远景过曝；夜间窗灯与路灯保持通透温暖。
 c+=emissive*(1.-fog*.65)*(1.-edgeOut);
 return float4(addPrecipitation(saturate(c),uv,u,u.viewportTime.z),1.);
}
