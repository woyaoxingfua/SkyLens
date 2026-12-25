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

static inline float dem_value_noise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = dem_hash21(i);
    float b = dem_hash21(i + float2(1.0, 0.0));
    float c = dem_hash21(i + float2(0.0, 1.0));
    float d = dem_hash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static inline float dem_fbm(float2 p) {
    float acc = 0.0;
    float amp = 0.5;
    float2 shift = float2(17.3, 31.7);
    for (int i = 0; i < 4; ++i) {
        acc += amp * dem_value_noise(p);
        p = p * 2.07 + shift;
        amp *= 0.5;
    }
    return acc;
}

static inline float3 dem_natural_albedo(float elevNorm,
                                        float elevMeters,
                                        float slope,
                                        float snowStrength) {
    // 克制电影级自然色板：低饱和青蓝水岸 → 冷松绿谷地 → 暖苔高地 → 冷灰岩壁 → 素白积雪
    float3 shore = float3(0.11, 0.19, 0.25);
    float3 lowland = float3(0.14, 0.22, 0.19);
    float3 forest = float3(0.11, 0.18, 0.16);
    float3 highland = float3(0.28, 0.26, 0.23);
    float3 rock = float3(0.27, 0.29, 0.33);
    float3 snowCol = float3(0.84, 0.87, 0.92);

    float3 baseCol = mix(shore, lowland, smoothstep(0.0, 0.12, elevNorm));
    baseCol = mix(baseCol, forest, smoothstep(0.10, 0.44, elevNorm));
    baseCol = mix(baseCol, highland, smoothstep(0.42, 0.78, elevNorm));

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
    float eps = 0.035;
    float hC = dem_fbm(detailUV);
    float hX = dem_fbm(detailUV + float2(eps, 0.0));
    float hZ = dem_fbm(detailUV + float2(0.0, eps));
    float rC = abs(dem_fbm(ridgeUV) * 2.0 - 1.0);
    float rX = abs(dem_fbm(ridgeUV + float2(eps, 0.0)) * 2.0 - 1.0);
    float rZ = abs(dem_fbm(ridgeUV + float2(0.0, eps)) * 2.0 - 1.0);
    float microStrength = mix(0.42, 0.16, step(0.5, uniforms.cameraPosStyle.w));
    float3 detailPerturb = float3(((hC - hX) + (rC - rX) * 0.45) * microStrength / eps * 0.05,
                                  0.0,
                                  ((hC - hZ) + (rC - rZ) * 0.45) * microStrength / eps * 0.05);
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
        albedo = dem_natural_albedo(elevNorm, in.elevation, slopeDetail, snowStrength);
        // 细微林地/岩石纹理起伏，增强真实沙盘质感
        float grain = 0.82 + 0.30 * hC + 0.08 * (1.0 - rC);
        albedo *= grain;
        // 低海拔平缓区域增加柔和海湾/湖面天光反射与微弱水波
        float waterZone = (1.0 - smoothstep(0.03, 0.10, elevNorm))
            * (1.0 - smoothstep(0.04, 0.14, in.slope));
        if (waterZone > 0.01) {
            float wave = sin(in.worldPos.x * 58.0 + uniforms.weatherParams.w * 1.4)
                * cos(in.worldPos.z * 46.0 - uniforms.weatherParams.w * 1.1);
            float3 waterTint = mix(float3(0.08, 0.16, 0.24), uniforms.fogColorDensity.rgb, 0.42);
            albedo = mix(albedo, waterTint + float3(0.02, 0.03, 0.04) * wave, waterZone * 0.78);
            nrm = normalize(mix(nrm, normalize(float3(wave * 0.025, 1.0, wave * 0.02)), waterZone));
        }
        // 降雨润湿：反照率微压暗、镜面高光略升
        albedo *= mix(1.0, 0.78, rainWet);
        specularStrength = mix(0.06, 0.26, rainWet) + waterZone * 0.34;
        shininess = mix(18.0, 44.0, rainWet) + waterZone * 38.0;
    } else {
        // 白模等高线模式：柔和石膏沙盘 + 清晰抗锯齿主/次等高线
        float3 plasterLow = mix(float3(0.24, 0.27, 0.34), float3(0.72, 0.73, 0.77), isDay);
        float3 plasterHigh = mix(float3(0.48, 0.51, 0.58), float3(0.94, 0.93, 0.90), isDay);
        albedo = mix(plasterLow, plasterHigh, elevNorm) * (0.95 + 0.10 * hC);

        float scaled = in.elevation / contourInterval;
        float minorDist = abs(fract(scaled - 0.5) - 0.5);
        float minorFW = max(fwidth(scaled), 0.002);
        float minorLine = 1.0 - smoothstep(0.0, minorFW * 1.55, minorDist);

        float majorScaled = scaled / 5.0;
        float majorDist = abs(fract(majorScaled - 0.5) - 0.5);
        float majorFW = max(fwidth(majorScaled), 0.001);
        float majorLine = 1.0 - smoothstep(0.0, majorFW * 2.1, majorDist);

        float3 lineColor = mix(float3(0.10, 0.12, 0.18), float3(0.22, 0.24, 0.29), isDay);
        albedo = mix(albedo, lineColor, minorLine * 0.36);
        albedo = mix(albedo, lineColor, majorLine * 0.68);
        specularStrength = 0.03;
    }

    // 漫反射与 Blinn-Phong 高光
    float3 halfVec = normalize(lightDir + viewDir);
    float spec = pow(max(dot(nrm, halfVec), 0.0), shininess) * specularStrength * max(nDotL, 0.0);

    // 低角度暖金轮廓光（或月夜银蓝边缘光）
    float fresnel = pow(1.0 - max(dot(nrm, viewDir), 0.0), 3.0);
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

    float3 finalRGB = mix(lit, uniforms.fogColorDensity.rgb, fogFactor);

    // 仅在远端地平线（z → -1）柔和淡入天穹雾色，前景满幅展开无方片切边
    float farFactor = clamp((in.worldPos.z + 1.0) * 0.5, 0.0, 1.0);
    float farAlpha = smoothstep(0.02, 0.34, farFactor);
    float sideFade = 1.0 - smoothstep(0.92, 1.0, abs(in.worldPos.x));
    float alpha = clamp(farAlpha * mix(0.65, 1.0, sideFade), 0.0, 1.0);

    return float4(finalRGB, alpha);
}
