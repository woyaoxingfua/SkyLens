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
    float x = 0.5 + 0.40 * sin(az - 3.14159265) * cos(alt);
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

// MARK: - Sky

float3 skyGradient(float2 uv, constant AtmosphereUniforms &u) {
    float aspect = u.viewportTime.x / max(u.viewportTime.y, 1.0);
    float sinAlt = sin(toRadians(u.sun.x));
    float day = smoothstep(-0.16, 0.16, sinAlt);
    float golden = smoothstep(-0.22, 0.02, sinAlt)
        * (1.0 - smoothstep(0.035, 0.38, sinAlt));
    float h = clamp((kHorizonY - uv.y) / kHorizonY, 0.0, 1.0);
    float hCurve = pow(h, 0.55);

    float3 nightTop = float3(0.004, 0.008, 0.030);
    float3 nightHorizon = float3(0.028, 0.055, 0.125);
    float3 dayTop = float3(0.045, 0.21, 0.55);
    float3 dayHorizon = float3(0.56, 0.79, 0.95);
    float3 goldTop = float3(0.035, 0.055, 0.19);
    float3 goldMid = float3(0.48, 0.19, 0.23);
    float3 goldHorizon = float3(1.24, 0.48, 0.11);

    float3 daySky = mix(dayHorizon, dayTop, hCurve);
    float3 nightSky = mix(nightHorizon, nightTop, pow(h, 0.45));
    float3 goldLower = mix(goldHorizon, goldMid, smoothstep(0.0, 0.58, h));
    float3 goldSky = mix(goldLower, goldTop, smoothstep(0.42, 0.96, h));

    float3 color = mix(nightSky, daySky, day);
    color = mix(color, goldSky, golden * 0.92);

    // 太阳方向的 Mie 前向散射（低角度时暖色，正午偏白）
    float2 sunPos = celestialPosition(u.sun.x, u.sun.y);
    float2 glowCenter = float2(sunPos.x, min(sunPos.y, kHorizonY));
    float2 delta = (uv - glowCenter) * float2(aspect, 1.0);
    float dist = length(delta);
    float3 glowColor = mix(float3(1.0, 0.82, 0.58),
                           float3(1.0, 0.32, 0.09), golden);
    float glow = exp(-dist * 7.5) * 0.42 + exp(-dist * 20.0) * 0.48;
    float dragon = exp(-max(sinAlt, 0.0) * 13.0) * 0.30 * smoothstep(-0.19, 0.0, sinAlt);
    color += glowColor * glow * (day * 0.35 + golden * 1.0 + dragon);

    // 能见度 / AQI 浑浊雾（贴近地平线）
    float visibility = clamp(u.wind.z / 22000.0, 0.0, 1.0);
    float lowVis = 1.0 - smoothstep(0.0, 0.36, visibility);
    float pollution = clamp(u.wind.w / 220.0, 0.0, 1.0);
    float hazeBand = exp(-max(kHorizonY - uv.y, 0.0) * 5.2);
    float3 hazeColor = mix(float3(0.58, 0.68, 0.76),
                           float3(0.64, 0.53, 0.40), pollution);
    float hazeAmount = clamp(lowVis * 0.58 * hazeBand
                             + pollution * 0.10 * hazeBand, 0.0, 0.72);
    color = mix(color, hazeColor * mix(0.11, 1.0, max(day, golden)), hazeAmount);

    // 阴天压低饱和度，避免塑料蓝天
    float overcast = clamp(u.weather.x, 0.0, 1.0);
    float luma = dot(color, float3(0.30, 0.59, 0.11));
    color = mix(color, float3(luma) * float3(0.82, 0.86, 0.92), overcast * 0.25);
    float stormSky = clamp(u.weather.x * 0.55 + u.weather.w * 0.45, 0.0, 1.0);
    color *= mix(1.0, 0.32, stormSky);
    return max(color, float3(0.0));
}

float3 addStars(float3 color, float2 uv, constant AtmosphereUniforms &u) {
    float aspect = u.viewportTime.x / max(u.viewportTime.y, 1.0);
    float time = u.viewportTime.z;
    float sinAlt = sin(toRadians(u.sun.x));
    float night = 1.0 - smoothstep(-0.12, 0.08, sinAlt);
    float horizonFade = 1.0 - smoothstep(0.28, kHorizonY, uv.y);
    float visibility = clamp(u.wind.z / 22000.0, 0.0, 1.0);
    float clarity = smoothstep(0.35, 0.9, visibility) * (1.0 - clamp(u.weather.x, 0.0, 1.0) * 0.65);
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
    float2 moonPos = celestialPosition(u.moon.x, u.moon.y);
    float2 mp = (uv - moonPos) * axis;
    float dist = length(mp);
    float illumination = saturate(u.moon.w);
    float visibility = smoothstep(-1.0, 2.0, u.moon.x)
        * (1.0 - smoothstep(-5.0, 2.0, u.sun.x))
        * (1.0 - smoothstep(0.67, 1.0, u.weather.x));
    if (visibility < 0.001 || dist > 0.26) { return color; }

    // Use a continuous glow across the terminator so the unlit side blends into the sky.
    float radius = 0.0095;
    float aa = 0.75 / max(u.viewportTime.y, 1.0);
    float edge = max(dist - radius, 0.0);
    float3 tint = mix(float3(1.0, 0.69, 0.43), float3(0.95, 0.97, 1.0),
                      smoothstep(0.0, 16.0, u.moon.x));
    float halo = (0.14 * exp(-edge * 105.0) + 0.055 * exp(-edge * 21.0))
        * illumination * visibility * (1.0 - smoothstep(0.18, 0.26, dist));
    float3 sky = color + tint * halo * 0.72;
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
    if (altitude < -2.0) { return color; }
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

struct CloudSample {
    float density;
    float detail;
    float2 warped;
};

CloudSample sampleCloud(float2 plane, float time, constant AtmosphereUniforms &u) {
    float cover = clamp(u.weather.x, 0.0, 1.0);
    float windSpeed = clamp(u.wind.x, 0.0, 20.0);
    float2 windDir = float2(cos(u.wind.y), sin(u.wind.y));
    float drift = time * (0.22 + windSpeed * 0.062);
    float2 q = plane + windDir * drift;

    // 低频域扭曲打散噪声格点，再用大形 FBM + 细部 FBM 侵蚀云缘。
    float2 warp = float2(noise2(q * 0.55 + float2(4.3, 7.1)),
                         noise2(q * 0.55 + float2(11.7, 2.9))) - 0.5;
    float2 warped = q + warp * 0.48 + float2(2.7, 1.9);
    float large = fbm2_4(warped);
    float detail = fbm2_3(q * 1.85 + warp * 0.35 + float2(7.1, 4.4));
    float shape = large + (detail - 0.5) * mix(0.21, 0.15, cover);
    float threshold = mix(0.700, 0.285, pow(cover, 0.82));
    float softness = mix(0.185, 0.235, cover);
    float density = smoothstep(threshold, threshold + softness, shape);
    float erosion = smoothstep(0.25, 0.75, detail);
    density *= mix(0.90, 1.0, erosion);

    // 较高空的薄云幔：给下层主体云提供后方纵深，不抢主体轮廓。
    float veil = noise2(q * 0.56 + float2(9.0, 3.0) + warp * 0.30);
    float veilMask = smoothstep(0.55, 0.82, veil)
        * smoothstep(0.08, 0.55, cover) * (1.0 - cover * 0.55);
    density = max(density, veilMask * 0.16);

    CloudSample out;
    out.density = clamp(density, 0.0, 1.0);
    out.detail = detail;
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
    if (density <= 0.002) { return color; }

    // 朝真实日/月方向偏移采样，得到迎光亮边与背光自阴影厚度。
    float sinSun = sin(toRadians(u.sun.x));
    float dayFactor = smoothstep(-0.16, 0.03, sinSun);
    float golden = smoothstep(-0.18, 0.015, sinSun)
        * (1.0 - smoothstep(0.04, 0.34, sinSun));
    float lightAz = mix(u.moon.y, u.sun.y, dayFactor);
    float lightAltitude = mix(u.moon.x, u.sun.x, dayFactor);
    float2 lightPos = celestialPosition(lightAltitude, lightAz);
    float2 sunDelta = (lightPos - uv) * float2(aspect, 1.0);
    // 将屏幕光向通过平面投影的局部导数转换到云层采样空间。
    float dy = sunDelta.y * depth * 0.64 / kHorizonY;
    float2 projected = float2(sunDelta.x + (uv.x - 0.5) * aspect * dy, dy);
    float2 screenLight = projected * rsqrt(max(dot(projected, projected), 1e-8));
    float planeOffset = mix(0.15, 0.25, cover) * depth;
    // Reuse the domain warp. Shadowing only needs the broad cloud shape.
    float shadow = fbm2_4(mainSample.warped + screenLight * planeOffset);
    float cutoff = mix(0.700, 0.285, pow(cover, 0.82));
    float towardSun = smoothstep(cutoff, cutoff + 0.21, shadow);
    float rim = pow(clamp(1.0 - towardSun, 0.0, 1.0), 1.55)
        * smoothstep(0.03, 0.55, density);
    float thick = density * (1.0 - towardSun * 0.55);
    float trans = exp(-towardSun * 2.4);
    float lighting = clamp(0.15 + trans * 0.68 + rim * 0.36
                           + mainSample.detail * 0.24 - thick * 0.10,
                           0.0, 1.12);

    float moonIllumination = clamp(u.moon.w, 0.0, 1.0);
    float3 litDay = mix(float3(0.94, 0.97, 1.0),
                        float3(1.34, 0.74, 0.36), golden);
    litDay = mix(litDay, float3(0.60, 0.67, 0.78),
                 clamp(cover * 0.55, 0.0, 0.55));
    float3 shadeDay = mix(float3(0.30, 0.42, 0.60),
                          float3(0.24, 0.12, 0.27), golden);
    float3 litMoon = float3(0.36, 0.47, 0.72) * (0.30 + 0.70 * moonIllumination);
    float3 lit = mix(litMoon, litDay, dayFactor);
    float3 shade = mix(float3(0.018, 0.027, 0.060), shadeDay, dayFactor);
    float3 cloudColor = mix(shade, lit, clamp(lighting, 0.0, 1.0));
    cloudColor *= 0.82 + 0.34 * mainSample.detail;

    float storm = clamp(u.weather.x * 0.42 + u.weather.y * 0.20
                        + u.weather.z * 0.10 + u.weather.w * 0.48, 0.0, 1.0);
    cloudColor *= mix(1.0, 0.27, storm);

    float periodicFlash = pow(max(sin(time * 1.65 + 0.8), 0.0), 22.0)
        * 0.78 * step(0.5, u.weather.w);
    float flash = u.motion.w > 0.001 ? u.motion.w : periodicFlash;
    if (flash > 0.002 && u.weather.w > 0.5) {
        float flashNoise = fbm2_4(plane * 1.15 + float2(3.1, 7.7)
                                  + float2(time * 0.07, time * 0.03));
        float sheet = smoothstep(0.40, 0.76, flashNoise);
        float flashShape = pow(density, 0.75) * (0.20 + 0.80 * sheet);
        cloudColor += float3(0.50, 0.67, 1.0) * flash * flashShape
            * (0.48 + rim * 0.58) * mix(0.62, 1.0, dayFactor);
    }

    float horizonFade = smoothstep(0.0, 0.11, height);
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
        float3 rainAccum = float3(0.0);
        for (int i = 0; i < 3; i++) {
            float depth = float(i) / 2.0;
            float cells = mix(55.0, 19.0, depth);
            float fallSpeed = mix(9.0, 4.6, depth);
            float2 q = float2(dot(p, sideDir), dot(p, fallDir)) * cells;
            q.y -= time * fallSpeed;
            float colId = floor(q.x);
            float rnd = hash11(colId + 17.1 + float(i) * 31.3);
            float seed = hash21(float2(colId, floor(q.y * 0.22 + rnd * 9.0)) + float(i));
            float fx = fract(q.x) - 0.5 - (seed - 0.5) * 0.78;
            float phase = fract(q.y * 0.22 + rnd * 9.0);
            float len = mix(0.13, 0.29, depth) * (0.60 + 0.65 * seed) * (0.55 + 0.65 * rain);
            float width = mix(0.026, 0.050, depth) * (0.72 + 0.25 * rain);
            float streak = (1.0 - smoothstep(0.0, width, abs(fx)))
                * smoothstep(0.0, 0.10, phase)
                * (1.0 - smoothstep(len, len + 0.12, phase));
            float alpha = streak * mix(0.15, 0.46, depth) * (0.40 + 0.60 * rain);
            rainAccum += float3(0.62, 0.78, 0.98) * alpha;
        }
        color += rainAccum * 0.38;
    }

    if (snow > 0.01) {
        float3 snowAccum = float3(0.0);
        float2 snowWind = float2(cos(u.wind.y), sin(u.wind.y))
            * clamp(u.wind.x / 9.0, 0.0, 1.2);
        for (int i = 0; i < 3; i++) {
            float depth = float(i) / 2.0;
            float cells = mix(34.0, 19.0, depth);
            float2 base = float2(uv.x * aspect, uv.y) * cells;
            base += float2(snowWind.x * time * 0.85 - snowWind.y * time * 0.35,
                           -time * mix(1.15, 2.0, depth));
            float2 cell = floor(base);
            float2 f = fract(base);
            float rnd = hash21(cell + float(i) * 17.3);
            float radius = mix(0.038, 0.095, depth)
                * (0.58 + 0.58 * rnd) * (0.52 + 0.48 * snow);
            float2 center = float2(hash21(cell + 3.1), hash21(cell + 7.7)) * 0.65 + 0.17;
            center.x += sin(time * 1.2 + rnd * 6.28) * 0.07;
            center.y += cos(time * 0.8 + rnd * 4.3) * 0.035;
            float d = length(f - center);
            float flake = 1.0 - smoothstep(radius * 0.72, radius, d);
            float halo = (1.0 - smoothstep(radius, radius * 2.2, d)) * 0.24;
            float alpha = (flake + halo) * mix(0.34, 0.86, depth) * snow;
            snowAccum += float3(0.89, 0.94, 1.0) * alpha;
        }
        color += snowAccum * 0.82;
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

float3 addGround(float3 color, float2 uv, constant AtmosphereUniforms &u) {
    float time = u.viewportTime.z;
    float aspect = u.viewportTime.x / max(u.viewportTime.y, 1.0);
    float sinAlt = sin(toRadians(u.sun.x));
    float day = smoothstep(-0.16, 0.18, sinAlt);
    float golden = smoothstep(-0.20, 0.02, sinAlt)
        * (1.0 - smoothstep(0.04, 0.38, sinAlt));
    float storm = clamp(u.weather.x * 0.45 + u.weather.w * 0.45, 0.0, 1.0);
    float moonIllum = clamp(u.moon.w, 0.0, 1.0);
    float parallax = clamp(u.motion.x, -2.5, 2.5);
    float pitchShift = 0.0;
    float baseHorizon = kHorizonY + pitchShift;

    // Most sky pixels are above the highest possible silhouette.
    if (uv.y < baseHorizon - 0.15) { return color; }

    // 采样真实天际线颜色作为空气透视基准，确保山峦与天空浑然一体。
    float3 haze = skyGradient(float2(uv.x, clamp(baseHorizon - 0.015, 0.05, 0.95)), u);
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
        crops = mix(crops, float3(0.80, 0.86, 0.93), saturate(u.weather.z * 1.6));
        float3 field = mix(nearBase * (0.7 + 0.52 * seed), crops * rimTint, skyLight);
        field = mix(field, haze, 0.58 * exp(-depth * 5.8));
        return mix(scene, field, smoothstep(0.009, 0.014, y));
    }

    float waterLine = clamp(0.835 + pitchShift * 0.72, 0.72, 0.92);
    float baseRidge = ridgeAt(uv.x, u);
    float3 result = color;

    // 第一层：极远山（高度融合地平线雾气，加入细腻山脊微起伏）
    float x0 = uv.x + parallax * 0.024;
    float micro0 = (fbm2_3(float2(x0 * 7.5, 1.3)) - 0.5) * 0.016;
    float r0 = (baseHorizon - 0.030) - baseRidge * 0.062 - dem_layered_wave(x0, 5.2, 0.6) * 0.026 + micro0;
    float m0 = smoothstep(r0 - 0.008, r0 + 0.012, uv.y);
    float d0 = clamp((uv.y - r0) / 0.18, 0.0, 1.0);
    float3 c0 = mix(mix(farBase, haze, 0.78), haze, smoothstep(0.36, 1.0, d0) * 0.44);
    result = mix(result, c0, m0);

    // 远中谷雾带
    float mist0 = exp(-pow((uv.y - (r0 + 0.048)) / 0.048, 2.0)) * 0.48;
    result = mix(result, haze, mist0);

    // 第二层：远山（带轻微背光轮廓与微脊纹理）
    float x1 = uv.x + parallax * 0.052;
    float micro1 = (fbm2_3(float2(x1 * 10.5, 4.7)) - 0.5) * 0.014;
    float r1 = (baseHorizon + 0.016) - ridgeAt(x1 * 0.92 + 0.04, u) * 0.052
        - dem_layered_wave(x1, 6.8, 2.4) * 0.032 + micro1;
    float m1 = smoothstep(r1 - 0.004, r1 + 0.007, uv.y);
    float d1 = clamp((uv.y - r1) / 0.20, 0.0, 1.0);
    float3 c1 = mix(mix(farBase, haze, 0.46), mix(midBase, haze, 0.58), smoothstep(0.0, 0.85, d1));
    float crest1 = exp(-max(uv.y - r1, 0.0) * 62.0) * m1;
    c1 += rimTint * crest1 * 0.16;
    result = mix(result, c1, m1);

    // 第三层：中景山脊（层次自然 + 柔和山谷雾）
    float x2 = uv.x + parallax * 0.088;
    float micro2 = (fbm2_3(float2(x2 * 13.0, 8.9)) - 0.5) * 0.011;
    float r2 = (baseHorizon + 0.070) - dem_layered_wave(x2, 8.6, 4.1) * 0.029 - 0.013 * sin(x2 * 3.14159) + micro2;
    float m2 = smoothstep(r2 - 0.003, r2 + 0.006, uv.y);
    float d2 = clamp((uv.y - r2) / 0.22, 0.0, 1.0);
    float3 c2 = mix(mix(midBase, haze, 0.26), mix(nearBase, haze, 0.34), smoothstep(0.0, 0.9, d2));
    float crest2 = exp(-max(uv.y - r2, 0.0) * 70.0) * m2;
    c2 += rimTint * crest2 * 0.18;
    result = mix(result, c2, m2);

    // 山脚与水面之间的柔雾过渡带（消除硬黑水岸横线）
    float valleyMist = exp(-pow((uv.y - (waterLine - 0.010)) / 0.058, 2.0)) * 0.52;
    result = mix(result, mix(haze, midBase, 0.25), valleyMist);

    // 第四层：静谧湖面/海湾倒影（实时镜像天空色温 + 日月碎光波纹）
    float waterMask = smoothstep(waterLine - 0.022, waterLine + 0.032, uv.y);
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
        float3 glintColor = (u.sun.x >= -2.0)
            ? mix(float3(1.0, 0.62, 0.26), float3(1.0, 0.97, 0.88), day)
            : float3(0.72, 0.84, 1.0);
        waterCol += glintColor * glitterMask * sparkle * bodyVisible * mix(0.78, 0.36, depth);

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
    if (u.sun.z > 0.0 && uv.y > u.sun.z + 0.13 &&
        u.weather.y + u.weather.z <= 0.01 && u.weather.w <= 0.01) {
        return float4(0.0);
    }
    float time = u.viewportTime.z;
    float2 skyUV = uv;
    if (u.sun.z <= 0.0) {
        // Move the celestial layer and foreground together, retaining depth parallax.
        skyUV.x += clamp(u.motion.x, -2.5, 2.5) * 0.083;
        skyUV.y -= clamp(u.motion.y, -1.2, 1.2) * 0.095;
    }
    // 对齐实景可见地平线，保留日月圆形与近地平线散射。
    if (u.sun.z > 0.0) { skyUV.y += (kHorizonY - u.sun.z - 0.035) * smoothstep(0.0, max(u.sun.z + 0.08, 0.34), uv.y); }
    float3 color = skyGradient(skyUV, u);
    // 全遮挡的平原前景无需计算体积云和天体。
    if (u.sun.z >= -0.5 || skyUV.y <= kHorizonY + 0.015) {
        color = addStars(color, skyUV, u);
        color = addMoon(color, skyUV, u, time);
        color = addSun(color, skyUV, u);
        color = addClouds(color, skyUV, u, time);
    }
    // 实景模式先把前景降水贡献存进离屏 alpha，第二遍再与真实地图合成。
    if (u.sun.z <= 0.0) { color = addGround(color, skyUV, u); }
    float3 dry = color;
    color = addPrecipitation(color, uv, u, time);
    float rainLight = saturate(max(color.b - dry.b, color.r - dry.r));


    // 轻微镜头曝光与柔和肩部压高光，避免塑料过曝。
    color = max(color, float3(0.0));
    color = color * 1.12;
    color = color / (1.0 + color * 0.34);
    color = clamp(color, 0.0, 1.0);
    color = pow(color, float3(0.95));

    // 8-bit 抖动，消除天空渐变色带。
    float2 fc = uv * u.viewportTime.xy;
    float dither = (hash11(dot(fc, float2(12.9898, 78.233)) + floor(time * 24.0)) - 0.5) / 255.0;
    if (u.sun.z <= 0.0 && u.weather.y <= 0.04 && u.weather.w < 0.5) {
        float2 offset = uv - 0.5;
        color *= 1.0 - dot(offset, offset) * 0.38;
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
    float3 color = sceneSample.rgb;
    float glass = 0.0;
    float wet = clamp(max(u.weather.y, u.weather.w * 0.86), 0.0, 1.0);

    if (wet > 0.04) {
        for (int layer = 0; layer < 2; layer++) {
            float depth = float(layer);
            float scale = mix(17.0, 28.0, depth);
            float2 q = float2(uv.x * aspect, uv.y) * scale;
            q.y -= time * mix(0.025, 0.06, depth) * wet;
            float2 cell = floor(q);
            float2 f = fract(q);
            float2 cellUv = float2((cell.x + 0.5) / scale / aspect,
                                   (cell.y + 0.5) / scale);
            float edge = min(min(cellUv.x, 1.0 - cellUv.x), cellUv.y);
            float edgeMask = max(1.0 - smoothstep(0.025, 0.145, edge),
                                 (1.0 - smoothstep(0.02, 0.17, cellUv.y)) * 0.78);
            float rnd = hash21(cell + float2(3.1 + depth * 19.0, 7.7));
            if (edgeMask > 0.02 && rnd > 0.42) {
                float2 center = float2(
                    0.5 + (hash21(cell + float2(2.3, 1.1)) - 0.5) * 0.50,
                    0.5 + (hash21(cell + float2(8.9, 4.7)) - 0.5) * 0.50
                );
                float2 d = f - center;
                d.y *= mix(0.84, 1.12, rnd);
                float radius = mix(0.105, 0.235, hash21(cell + float2(5.1, 9.3)))
                    * mix(0.74, 1.0, edgeMask);
                float len = length(d);
                float drop = 1.0 - smoothstep(radius * 0.86, radius, len);
                if (drop > 0.001) {
                    float2 normal = d / max(len, 0.001);
                    float radial = saturate(len / radius);
                    float strength = 1.65 * radial * (1.0 - radial * radial) * wet;
                    float2 refractUv = clamp(
                        uv - normal * float2(0.058 * strength / aspect, 0.058 * strength),
                        float2(0.001), float2(0.999)
                    );
                    float3 refracted = sceneTexture.sample(linearSampler, refractUv).rgb;
                    float3 dropColor = refracted * 1.06 + float3(0.015, 0.02, 0.035);
                    float3 caustic = float3(0.70, 0.84, 1.0)
                        * pow(max(1.0 - len / max(radius, 0.001), 0.0), 6.0) * 0.28;
                    float3 spec = float3(1.0, 0.97, 0.92)
                        * pow(max(0.0, dot(normal, normalize(float2(-0.55, -0.75)))), 18.0)
                        * 0.54 * smoothstep(0.28, 0.74, radial);
                    float rim = smoothstep(radius * 0.60, radius, len) * drop;
                    dropColor = mix(dropColor, dropColor * 0.56, rim * 0.48);
                    dropColor += caustic + spec;
                    glass = max(glass, drop * edgeMask * wet * 0.68);
                    color = mix(color, dropColor,
                                drop * 0.78 * edgeMask * clamp(wet + 0.15, 0.0, 1.0));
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
