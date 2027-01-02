//
//  DEMReliefShaders.metal
//  ZhishengWeather / Terrain
//
//  Phase 3 引擎 C：真实 DEM 3D 物理浮雕着色器。
//  支持双风格：
//    0 = 自然物理浮雕（海拔/坡度分层地表 + 积雪 + 降雨湿润高光）
//    1 = 3D 白模等高线浮雕（石膏建筑沙盘 + 抗锯齿主/次等高线）
//  所有结构体与函数统一加 DEM / dem_ 前缀，避免与 AtmosphereShaders.metal 冲突。
//

#include <metal_stdlib>
using namespace metal;

struct DEMVertexIn {
    float4 posElev [[attribute(0)]];     // xyz = position, w = elevationMeters
    float4 normalSlope [[attribute(1)]]; // xyz = normal, w = slope (0...1)
};

struct DEMUniforms {
    float4x4 viewProjection;
    float4 cameraPosStyle;     // xyz = cameraPos, w = styleMode (0=自然, 1=白模)
    float4 lightDirIntensity;  // xyz = 指向光源归一化方向, w = 主光强度
    float4 lightColorFlash;    // rgb = 太阳/月光颜色, w = 雷暴闪光强度
    float4 ambientSkyColor;    // rgb = 半球天光环境色, w = 地面反弹系数
    float4 fogColorDensity;    // rgb = 雾色, w = 雾浓度 0...1
    float4 weatherParams;      // x = rainWetness, y = snowStrength, z = isDay, w = timeSeconds
    float4 elevationParams;    // x = minElevation, y = maxElevation, z = contourInterval, w = isMoonlight
};

struct DEMVaryings {
    float4 position [[position]];
    float3 worldPos;
    float3 worldNormal;
    float elevation;
    float slope;
};

vertex DEMVaryings dem_terrain_vertex(DEMVertexIn in [[stage_in]],
                                      constant DEMUniforms& uniforms [[buffer(1)]]) {
    DEMVaryings out;
    float3 pos = in.posElev.xyz;
    out.position = uniforms.viewProjection * float4(pos, 1.0);
    out.worldPos = pos;
    out.worldNormal = normalize(in.normalSlope.xyz);
    out.elevation = in.posElev.w;
    out.slope = clamp(in.normalSlope.w, 0.0, 1.0);
    return out;
}

static inline float dem_hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static inline float3 dem_value_noise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = dem_hash21(i);
    float b = dem_hash21(i + float2(1.0, 0.0));
    float c = dem_hash21(i + float2(0.0, 1.0));
    float d = dem_hash21(i + float2(1.0, 1.0));
    // x = value, yz = analytic gradient. The same four taps serve both.
    float2 derivative = 6.0 * f * (1.0 - f);
    float lo = mix(a, b, u.x);
    float hi = mix(c, d, u.x);
    return float3(mix(lo, hi, u.y), derivative * float2(mix(b - a, d - c, u.y), hi - lo));
}

static inline float3 dem_fbm(float2 p) {
    float3 acc = float3(0.0);
    float freq = 1.0;
    float amp = 0.5;
    float2 shift = float2(17.3, 31.7);
    for (int i = 0; i < 3; ++i) {
        acc += amp * float3(1.0, freq, freq) * dem_value_noise(p);
        freq *= 2.07;
        p = p * 2.07 + shift;
        amp *= 0.5;
    }
    return acc / 0.875;
}

static inline float3 dem_natural_albedo(float elevNorm,
                                        float elevMeters,
                                        float slope,
                                        float snowStrength) {
    // 克制电影级自然色板：拉开低海拔明度与冷暖层次（暖灰沙岸 → 柔润橄榄平原 → 深冷松林 → 暖苔高地 → 冷灰岩壁 → 素白积雪）
    float3 shore = float3(0.24, 0.25, 0.22);
    float3 lowland = float3(0.19, 0.24, 0.19);
    float3 forest = float3(0.10, 0.165, 0.155);
    float3 highland = float3(0.32, 0.28, 0.225);
    float3 rock = float3(0.27, 0.29, 0.33);
    float3 snowCol = float3(0.84, 0.87, 0.92);

    float3 baseCol = mix(shore, lowland, smoothstep(0.0, 0.10, elevNorm));
    baseCol = mix(baseCol, forest, smoothstep(0.08, 0.40, elevNorm));
    baseCol = mix(baseCol, highland, smoothstep(0.38, 0.76, elevNorm));

    // 陡坡暴露冷灰岩壁
    float rockMask = smoothstep(0.14, 0.44, slope);
    baseCol = mix(baseCol, rock, rockMask);

    // 高海拔或降雪条件下在平缓处积雪
    float alpineSnow = smoothstep(1800.0, 3000.0, elevMeters) * (1.0 - smoothstep(0.26, 0.60, slope));
    float weatherSnow = snowStrength * (0.30 + 0.70 * elevNorm) * (1.0 - smoothstep(0.32, 0.70, slope));
    float snowMask = clamp(max(alpineSnow, weatherSnow), 0.0, 1.0);
    baseCol = mix(baseCol, snowCol, snowMask);
    return baseCol;
}

fragment float4 dem_terrain_fragment(DEMVaryings in [[stage_in]],
                                     constant DEMUniforms& uniforms [[buffer(1)]]) {
    // 双频程序化岩脊侵蚀微法线（雕刻真实岩石棱角，告别平滑绿泥感）
    float2 detailUV = in.worldPos.xz * 8.5;
    float2 ridgeUV = in.worldPos.xz * 21.0 + float2(5.2, 9.7);
    float3 hills = dem_fbm(detailUV);
    float hC = hills.x;
    float rC = 0.5;
    float2 gradient = hills.yz;
    if (uniforms.cameraPosStyle.w < 0.5) {
        float3 ridge = dem_fbm(ridgeUV);
        rC = abs(2.0 * ridge.x - 1.0);
        gradient += smoothstep(0.02, 0.19, in.slope) * sign(ridge.x - 0.5) * 0.9 * ridge.yz;
    }
    float microStrength = mix(0.022, 0.005, step(0.5, uniforms.cameraPosStyle.w));
    float3 detailPerturb = -microStrength * float3(gradient.x, 0.0, gradient.y);
    float3 nrm = normalize(in.worldNormal + detailPerturb);
    float3 lightDir = normalize(uniforms.lightDirIntensity.xyz);
    float3 viewDir = normalize(uniforms.cameraPosStyle.xyz - in.worldPos);

    float styleMode = uniforms.cameraPosStyle.w;
    float lightPower = uniforms.lightDirIntensity.w;
    float flash = clamp(uniforms.lightColorFlash.w, 0.0, 1.0);
    float rainWet = clamp(uniforms.weatherParams.x, 0.0, 1.0);
    float snowStrength = clamp(uniforms.weatherParams.y, 0.0, 1.0);
    float isDay = uniforms.weatherParams.z;
    float isMoon = uniforms.elevationParams.w;

    float minElev = uniforms.elevationParams.x;
    float maxElev = uniforms.elevationParams.y;
    float elevSpan = max(1.0, maxElev - minElev);
    float elevNorm = clamp((in.elevation - minElev) / elevSpan, 0.0, 1.0);
    float contourInterval = max(10.0, uniforms.elevationParams.z);

    // 半兰伯特漫反射，避免背阴面死黑
    float nDotL = dot(nrm, lightDir);
    float halfLambert = clamp(nDotL * 0.5 + 0.5, 0.0, 1.0);
    float wrapDiffuse = mix(halfLambert * halfLambert, max(nDotL, 0.0), 0.42);

    // 半球环境光（天空 + 地面反弹）
    float hemi = clamp(nrm.y * 0.5 + 0.5, 0.0, 1.0);
    float3 groundBounce = uniforms.ambientSkyColor.rgb * uniforms.ambientSkyColor.w;
    float3 ambient = mix(groundBounce, uniforms.ambientSkyColor.rgb, hemi);

    float3 albedo;
    float specularStrength = 0.04;
    float shininess = 18.0;

    if (styleMode < 0.5) {
        float slopeDetail = clamp(in.slope + (hC - 0.5) * 0.22 + (0.5 - rC) * 0.12, 0.0, 1.0);
        // Local normalization exaggerates a few metres of relief on a plain.
        float plains = (1.0 - smoothstep(35.0, 150.0, elevSpan)) * (1.0 - smoothstep(0.08, 0.21, in.slope));
        float biome = mix(elevNorm, 0.15 + hC * 0.24, plains);
        albedo = dem_natural_albedo(biome, in.elevation, slopeDetail, snowStrength);
        albedo += plains * float3(0.14, 0.096, 0.012) * smoothstep(0.36, 0.83, hC)
            * (1.0 - snowStrength) * (1.0 - smoothstep(1400.0, 2400.0, in.elevation));
        // 细微林地/岩石纹理起伏，增强真实沙盘质感
        float grain = 0.82 + 0.30 * hC + 0.08 * (1.0 - rC);
        albedo *= grain;
        // A local low point alone is not evidence of water.
        float waterZone = (1.0 - smoothstep(0.10, 0.65, abs(in.elevation)))
            * (1.0 - smoothstep(0.005, 0.035, in.slope)) * (1.0 - snowStrength);
        albedo = mix(albedo, mix(float3(0.06, 0.15, 0.20), uniforms.fogColorDensity.rgb, 0.30), waterZone);
        // 降雨润湿：反照率微压暗、镜面高光略升
        albedo *= mix(1.0, 0.78, rainWet);
        specularStrength = mix(0.06, 0.26, rainWet) + waterZone * 0.34;
        shininess = mix(18.0, 44.0, rainWet) + waterZone * 38.0;

        // 自然模式下使用平滑双层级等高线 alpha 混合，消除丘陵过渡带（elevSpan ∈ [35, 150]）的硬切换锯齿。
        float fineInterval = max(2.0, contourInterval * 0.12);
        float fineScaled = in.elevation / fineInterval;
        float fineDist = abs(fract(fineScaled - 0.5) - 0.5);
        float fineFW = fwidth(fineScaled);
        float fineVis = smoothstep(0.0002, 0.0025, fineFW) * (1.0 - smoothstep(0.14, 0.42, fineFW));
        float fineLine = (1.0 - smoothstep(0.0, max(fineFW, 0.001) * 1.4, fineDist)) * fineVis;

        float coarseInterval = max(10.0, contourInterval * 0.5);
        float coarseScaled = in.elevation / coarseInterval;
        float coarseDist = abs(fract(coarseScaled - 0.5) - 0.5);
        float coarseFW = fwidth(coarseScaled);
        float coarseVis = smoothstep(0.0002, 0.0025, coarseFW) * (1.0 - smoothstep(0.14, 0.42, coarseFW));
        float coarseLine = (1.0 - smoothstep(0.0, max(coarseFW, 0.001) * 1.4, coarseDist)) * coarseVis;

        float plainBlend = smoothstep(0.18, 0.78, plains);
        float natLine = clamp(mix(coarseLine, fineLine, plainBlend), 0.0, 1.0);
        float3 natContourTint = mix(float3(0.40, 0.56, 0.70), float3(0.18, 0.24, 0.22), isDay);
        albedo = mix(albedo, natContourTint, natLine * mix(0.24, 0.12, isDay));
    } else {
        // 白模等高线模式：柔和石膏沙盘 + 清晰抗锯齿主/次等高线
        float3 plasterLow = mix(float3(0.24, 0.27, 0.34), float3(0.72, 0.73, 0.77), isDay);
        float3 plasterHigh = mix(float3(0.48, 0.51, 0.58), float3(0.94, 0.93, 0.90), isDay);
        albedo = mix(plasterLow, plasterHigh, elevNorm) * (0.95 + 0.10 * hC);

        float scaled = in.elevation / contourInterval;
        float minorDist = abs(fract(scaled - 0.5) - 0.5);
        float lineVisibility = smoothstep(0.00002, 0.0008, fwidth(scaled));
        float minorFW = max(fwidth(scaled), 0.002);
        float minorLine = 1.0 - smoothstep(0.0, minorFW * 1.55, minorDist);

        float majorScaled = scaled / 5.0;
        float majorDist = abs(fract(majorScaled - 0.5) - 0.5);
        float majorFW = max(fwidth(majorScaled), 0.001);
        float majorLine = 1.0 - smoothstep(0.0, majorFW * 2.1, majorDist);

        // 夜间白模使用冷银浅灰等高线（略亮于暗石膏底色），提高夜间地形可读性。
        float3 lineColor = mix(float3(0.68, 0.74, 0.84), float3(0.22, 0.24, 0.29), isDay);
        float minorWeight = mix(0.32, 0.36, isDay);
        float majorWeight = mix(0.62, 0.68, isDay);
        albedo = mix(albedo, lineColor, minorLine * minorWeight * lineVisibility);
        albedo = mix(albedo, lineColor, majorLine * majorWeight * lineVisibility);
        specularStrength = 0.03;
    }

    // 漫反射与 Blinn-Phong 高光
    float3 halfVec = normalize(lightDir + viewDir);
    float spec = pow(max(dot(nrm, halfVec), 0.0), shininess) * specularStrength * max(nDotL, 0.0);

    // 低角度暖金轮廓光（或月夜银蓝边缘光）
    float fresnel = pow(1.0 - saturate(dot(nrm, viewDir)), 3.0);
    float rimWeight = mix(0.24, 0.16, isMoon);
    float3 rim = uniforms.lightColorFlash.rgb * fresnel * rimWeight * (0.45 + 0.55 * max(nDotL, 0.0));

    float3 lit = albedo * (ambient + uniforms.lightColorFlash.rgb * (wrapDiffuse * lightPower));
    lit += uniforms.lightColorFlash.rgb * spec + rim;

    // 雷暴闪光轻微提亮朝天山脊
    if (flash > 0.001) {
        float ridgeGlow = flash * (0.18 + 0.55 * elevNorm) * clamp(nrm.y, 0.1, 1.0);
        lit += float3(0.72, 0.78, 0.96) * ridgeGlow;
    }

    // 远景距离雾 + 谷底高度雾，前景保持锐利浮雕层次
    float dist = length(uniforms.cameraPosStyle.xyz - in.worldPos);
    float distFog = smoothstep(1.15, 2.75, dist);
    float heightFog = (1.0 - smoothstep(0.0, 0.32, elevNorm)) * 0.22;
    float fogFactor = clamp((distFog * 0.74 + heightFog) * (0.38 + 0.62 * uniforms.fogColorDensity.w), 0.0, 0.92);

    // 以视距控制山脊空气透视，保留近景的色差和等高线。
    // 夜间以坡面朝向和谷地遮蔽区分远近，不改高程几何或等高线。
    float nightSky = saturate(uniforms.elevationParams.w);
    float openness = saturate(0.40 + 0.44 * nrm.y + 0.22 * nrm.x + 0.10 * nrm.z);
    float slopeAccent = smoothstep(0.015, 0.22, in.slope);
    float lift = (0.28 + 0.72 * elevNorm) * openness + slopeAccent * 0.32;
    lit += nightSky * (float3(0.042, 0.068, 0.104) + float3(0.105, 0.145, 0.195) * lift);
    float3 finalRGB = mix(lit, uniforms.fogColorDensity.rgb, fogFactor);
    float reliefDepth = smoothstep(0.35, 1.85, dist);
    finalRGB *= 0.88 + 0.16 * reliefDepth;
    if (styleMode >= 0.5) {
        float minor = max(1.0, contourInterval * 0.2);
        float h = in.elevation / minor;
        float w = fwidth(h);
        float delta = abs(fract(h + 0.5) - 0.5);
        float vis = smoothstep(0.0005, 0.003, w) * (1.0 - smoothstep(0.12, 0.40, w));
        float microMask = vis * (1.0 - smoothstep(0.0, max(w, 0.0005), delta));
        // 日间压暗刻蚀线，夜间以冷银浅灰微提亮，保持夜视等高线层次清晰。
        float3 dayGroove = finalRGB * (1.0 - 0.20 * microMask);
        float3 nightRidge = finalRGB + float3(0.075, 0.09, 0.115) * microMask;
        finalRGB = mix(nightRidge, dayGroove, isDay);
        finalRGB += (hC - 0.5) * 0.041;
    }

    // 根据观察方向识别远边与近边，用径向圆角距离衰减柔和羽化外缘锯齿，同时保持主峰中段锐利。
    float2 camXZ = uniforms.cameraPosStyle.xz;
    float2 facing = length(camXZ) > 1e-4 ? normalize(camXZ) : float2(0.0, 1.0);
    float farDepth = -dot(in.worldPos.xz, facing);
    float radialEdge = length(in.worldPos.xz);
    float farFade = smoothstep(0.74, 1.02, radialEdge) * smoothstep(0.06, 0.62, farDepth);
    float nearFade = smoothstep(0.76, 1.01, radialEdge) * smoothstep(0.18, 0.78, -farDepth);
    finalRGB = mix(finalRGB, uniforms.fogColorDensity.rgb, nearFade * 0.72);
    float alpha = 1.0 - max(farFade, nearFade);
    return float4(finalRGB, alpha);
}
