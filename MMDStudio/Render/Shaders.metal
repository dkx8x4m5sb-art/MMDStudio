#include <metal_stdlib>
using namespace metal;

struct Light {
    float4 positionOrDirection;
    float4 color;
    float4 params;          // x: type 0 sun / 1 point / 2 ambient / 3 spot
    float4 direction;       // xyz: normalized spot direction
    float4 spotParams;      // x: outer cosine, y: inner cosine
};

struct SceneUniforms {
    float4x4 viewProjection;
    float4x4 view;
    float4x4 model;
    float4x4 normalMatrix;
    float4 lightDirection;
    float4 lightColor;
    float4 ambientColor;
    float4 cameraPosition;
    float4 params;          // x: groundY, y: gridSpacing, z: edgeScale, w: style index
    float4 lightParams;     // x: ambient, y: fill, z: rim, w: exposure
    float4 lightCount;      // x: active lights, y: ambient strength, z: exposure, w: toon steps
    float4 viewportSize;    // x/y: drawable size
    float4 gradeParams;     // x: contrast, y: bloom, z: vignette, w: reflection
    float4 toonParams;      // x: terminator softness, y: shadow lift, z: rim, w: reserved
    float4 toonShadowTint;  // rgb: shadow tint, a: tint strength
    float4 worldParams;     // x: wrap scattering, y: world intensity
    float4 worldSkyColor;
    float4 worldGroundColor;
    // x: 描边宽度（像素），y: 高光强度，z: 皮肤透光，
    // w: 阴影色相偏移。
    float4 renderParams;
    Light lights[8];
    // 风格化光效参数（与 MMDRenderTypes.swift 的 MMDSceneUniforms 末尾一致）
    float4 styleLight;      // x 轮廓光指数, y 高光阈值, z 高光指数倍率, w 头发高光
    float4 styleRimColor;   // rgb 主轮廓光, a 受光侧/两侧混合
    float4 styleSecondRim;  // rgb 副轮廓光, a 副轮廓光强度
    float4 stylePost;       // x 泛光阈值, y 色调映射, z 高光染色, w 保留
    float4 styleOutline;    // x 描边宽度倍率, y 贴图染色, z 不透明度, w 保留
};

struct MaterialUniforms {
    float4 diffuse;
    float4 specular;        // rgb: color, w: power
    float4 ambient;
    float4 edgeColor;
    float4 textureTint;
    float4 sphereTint;
    float4 toonTint;
    // x: 高光强度倍率，y: 金属度，z: 皮肤标记，
    // w: 描边宽度倍率。
    float4 toonControl;
    // 风格化材质规则（与 MMDMaterialUniforms 一致）
    float4 styleRamp;        // x 阶数, y 柔和度, z 阴影提亮, w 阴影染色强度
    float4 styleShadow;      // rgb 阴影色, a 高光增益
    float4 styleSpecularRim; // x 高光指数缩放, y 轮廓光增益, z 轮廓光指数缩放, w 透光
    float4 styleMaterial;    // x 金属度, y 描边倍率, z 自发光, w 材质类别
    float edgeSize;
    float alphaTest;
    int sphereMode;
    uint flags;
    int renderMode;
};

constant uint kFlagHasTexture = 1;
constant uint kFlagHasSphere = 2;
constant uint kFlagHasToon = 4;
constant uint kFlagDoubleSided = 8;
constant uint kFlagOpaque = 16;

struct MeshVertexOut {
    float4 position [[position]];
    float3 worldPosition;
    float3 normal;
    float3 viewNormal;
    float2 uv;
    float edgeScale;
    float3 viewPosition;
};

/// 蒙皮辅助函数。主体与描边两个 pass 共用，
/// 保证两边看到的形变表面完全一致。
static inline float4 mmdSkinPosition(uint vid,
                                     float3 position,
                                     device const uint4 *boneIndices,
                                     device const float4 *weights,
                                     device const float4x4 *palette,
                                     device const float4 *sdef,
                                     float sdefEnabled) {
    uint4 bi = boneIndices[vid];
    float4 w = weights[vid];
    float4 center = sdef[vid * 3 + 0];
    // SDEF 是可选路径。只有转换器把 C/R0/R1 写在模型空间时，
    // 球面解算才正确；几个流行导出器写成骨骼局部值或零，
    // 用它们会把裙子和袖口撕开。
    if (center.w > 0.5 && sdefEnabled > 0.5) {
        // SDEF：顶点骑在一个随两根骨骼移动的球面上。
        // 把它们当普通 BDEF2 处理（旧行为）会让裙子和袖口
        // 在腿动的时候塌进身体。
        float4 r0 = sdef[vid * 3 + 1];
        float4 r1 = sdef[vid * 3 + 2];
        // SDEF 把顶点形变到以 C 为球心的球面上。上一版
        // 用仍带骨骼平移的矩阵去变换 `v - C`，
        // 静止时整片面片就平移了 -C（几十厘米），
        // 裙子、袖口和胸口全凹进身体里。
        //
        // 给球心加权、只取纯旋转，再旋转偏移量。
        // 静止时（所有 palette 为单位阵）正好还原成 v。
        float4x4 m0 = palette[bi.x];
        float4x4 m1 = palette[bi.y];
        float3 center0 = (m0 * float4(center.xyz + r0.xyz, 1.0)).xyz;
        float3 center1 = (m1 * float4(center.xyz + r1.xyz, 1.0)).xyz;
        float3 sphereCenter = w.x * center0 + w.y * center1;
        // Metal 没有 float4x4 → float3x3 的转换；按列取
        // 左上 3x3，把平移留在外面。
        float3x3 rot0 = float3x3(m0[0].xyz, m0[1].xyz, m0[2].xyz);
        float3x3 rot1 = float3x3(m1[0].xyz, m1[1].xyz, m1[2].xyz);
        float3x3 rotation = w.x * rot0 + w.y * rot1;
        float3 offset = position - center.xyz - (w.x * r0.xyz + w.y * r1.xyz);
        return float4(sphereCenter + rotation * offset, 1.0);
    }
    return w.x * (palette[bi.x] * float4(position, 1.0))
         + w.y * (palette[bi.y] * float4(position, 1.0))
         + w.z * (palette[bi.z] * float4(position, 1.0))
         + w.w * (palette[bi.w] * float4(position, 1.0));
}

static inline float3 mmdSkinNormal(uint vid,
                                   float3 normal,
                                   device const uint4 *boneIndices,
                                   device const float4 *weights,
                                   device const float4x4 *palette,
                                   device const float4 *sdef,
                                   float sdefEnabled) {
    uint4 bi = boneIndices[vid];
    float4 w = weights[vid];
    float4 center = sdef[vid * 3 + 0];
    if (center.w > 0.5 && sdefEnabled > 0.5) {
        float3 n0 = (palette[bi.x] * float4(normal, 0.0)).xyz;
        float3 n1 = (palette[bi.y] * float4(normal, 0.0)).xyz;
        return w.x * n0 + w.y * n1;
    }
    return w.x * (palette[bi.x] * float4(normal, 0.0)).xyz
         + w.y * (palette[bi.y] * float4(normal, 0.0)).xyz
         + w.z * (palette[bi.z] * float4(normal, 0.0)).xyz
         + w.w * (palette[bi.w] * float4(normal, 0.0)).xyz;
}

// MARK: - 网格

vertex MeshVertexOut mmd_mesh_vertex(uint vid [[vertex_id]],
                                     device const float3 *positions [[buffer(0)]],
                                     device const float3 *normals [[buffer(1)]],
                                     device const float2 *uvs [[buffer(2)]],
                                     device const uint4 *boneIndices [[buffer(3)]],
                                     device const float4 *weights [[buffer(4)]],
                                     device const float *edgeScales [[buffer(5)]],
                                     constant SceneUniforms &scene [[buffer(6)]],
                                     device const float4x4 *palette [[buffer(7)]],
                                     device const float4 *sdef [[buffer(8)]]) {
    float3 skinned = mmdSkinPosition(vid, positions[vid], boneIndices, weights, palette, sdef, scene.renderParams.w).xyz;
    float3 skinnedNormal = mmdSkinNormal(vid, normals[vid], boneIndices, weights, palette, sdef, scene.renderParams.w);

    float4 world = scene.model * float4(skinned, 1.0);
    float3 worldNormal = normalize((scene.normalMatrix * float4(skinnedNormal, 0.0)).xyz);
    float4 view = scene.view * world;

    MeshVertexOut out;
    out.position = scene.viewProjection * world;
    out.worldPosition = world.xyz;
    out.normal = worldNormal;
    out.viewNormal = normalize((scene.view * float4(worldNormal, 0.0)).xyz);
    out.uv = uvs[vid];
    out.edgeScale = edgeScales[vid];
    out.viewPosition = view.xyz;
    return out;
}

/// 带抗锯齿台阶的卡通 ramp。`fwidth` 让明暗交界
/// 在任何分辨率下都保持一像素宽，两色着色才不会
/// 在头发和手指上看起来像锯齿模板。
static inline float mmdToonRamp(float value, float steps, float softness) {
    float scaled = clamp(value, 0.0, 1.0) * steps;
    float level = floor(scaled);
    float fraction = scaled - level;
    float aa = max(fwidth(scaled) * 1.2, max(softness * 0.5, 0.001));
    float blend = smoothstep(0.5 - aa, 0.5 + aa, fraction);
    return clamp((level + blend) / max(steps, 1.0), 0.0, 1.0);
}

/// 柔和肩部色调映射：抬高暗部、压住高光，对应原神的明亮通透。
static inline float mmdSoftTone(float x) {
    return 1.0 - exp(-max(x, 0.0) * 1.18);
}

/// ACES 电影曲线近似，用于星穹铁道与写实。
static inline float mmdACES(float x) {
    const float a = 2.51;
    const float b = 0.03;
    const float c = 2.43;
    const float d = 0.59;
    const float e = 0.14;
    float v = max(x, 0.0);
    return saturate((v * (a * v + b)) / (v * (c * v + d) + e));
}

static inline float3 mmdApplyTone(float3 color, float curve) {
    if (curve < 0.5) {
        return color;
    }
    if (curve < 1.5) {
        return float3(mmdSoftTone(color.r), mmdSoftTone(color.g), mmdSoftTone(color.b)) * 1.04;
    }
    if (curve < 2.5) {
        return float3(mmdACES(color.r), mmdACES(color.g), mmdACES(color.b));
    }
    // 高反差 S 曲线：保留色相，把中间调推向两端，像漫画分镜。
    float3 x = saturate(color);
    float3 s = x * x * (3.0 - 2.0 * x);
    return mix(color, s, 0.55);
}

fragment float4 mmd_mesh_fragment(MeshVertexOut in [[stage_in]],
                                  bool frontFacing [[front_facing]],
                                  constant SceneUniforms &scene [[buffer(0)]],
                                  constant MaterialUniforms &mat [[buffer(1)]],
                                  texture2d<float> baseMap [[texture(0)]],
                                  texture2d<float> sphereMap [[texture(1)]],
                                  texture2d<float> toonMap [[texture(2)]]) {
    constexpr sampler repeatSampler(address::repeat, filter::linear, mip_filter::linear);
    constexpr sampler clampSampler(address::clamp_to_edge, filter::linear, mip_filter::linear);

    // 画风索引：0 MMD 标准 / 1 原神 / 2 星穹铁道 / 3 绝区零 / 4 写实。
    int styleIndex = int(clamp(scene.params.w + 0.5, 0.0, 4.0));

    float4 base = mat.diffuse;
    if ((mat.flags & kFlagHasTexture) != 0) {
        float4 texel = baseMap.sample(repeatSampler, in.uv);
        base *= texel;
    }
    base.rgb *= mat.textureTint.rgb;

    float3 N = normalize(in.normal);
    if ((mat.flags & kFlagDoubleSided) != 0 && !frontFacing) {
        N = -N;
    }
    float3 V = normalize(scene.cameraPosition.xyz - in.worldPosition);

    // 球面贴图按材质编写。各画风对它的依赖不同：MMD 原样保留，
    // 风格化预设只把它当作金属/高光的补充，避免盖掉手绘贴图的色块。
    if ((mat.flags & kFlagHasSphere) != 0) {
        float2 sphereUV = in.viewNormal.xy;
        sphereUV = sphereUV * 0.5 + 0.5;
        sphereUV.y = 1.0 - sphereUV.y;
        float4 sphere = sphereMap.sample(clampSampler, sphereUV);
        sphere.rgb *= mat.sphereTint.rgb * clamp(scene.gradeParams.w, 0.0, 2.0);
        float sphereStrength = styleIndex == 0 ? 1.0
            : (styleIndex == 1 ? 0.72 : (styleIndex == 2 ? 0.88 : (styleIndex == 3 ? 0.55 : 0.80)));
        if (mat.sphereMode == 1) {
            base.rgb *= mix(float3(1.0), sphere.rgb, sphereStrength);
        } else if (mat.sphereMode == 2 || mat.sphereMode == 3) {
            base.rgb += sphere.rgb * sphereStrength;
        }
    }

    float ambientStrength = clamp(scene.lightCount.y, 0.05, 1.0);
    float exposure = clamp(scene.lightCount.z, 0.5, 2.0);
    float3 ambientLight = scene.ambientColor.rgb * ambientStrength;
    float hemisphere = clamp(N.y * 0.5 + 0.5, 0.0, 1.0);
    ambientLight += mix(scene.worldGroundColor.rgb, scene.worldSkyColor.rgb, hemisphere)
                  * scene.worldParams.y;
    float3 directLight = float3(0.0);
    float3 specularSum = float3(0.0);
    float mainNdl = 0.0;
    float3 keyLightColor = scene.lightColor.rgb;

    // 最多求值八盏用户光源。卡通模式只让第一束主光
    // 参与 ramp，其余当作带色的环境/补光，避免第二个硬交界。
    bool toonOnly = mat.renderMode == 0;
    bool mainSunSet = false;
    int lightCount = min(8, max(0, int(scene.lightCount.x)));
    for (int i = 0; i < 8; ++i) {
        if (i >= lightCount) { break; }
        Light light = scene.lights[i];
        if (light.params.w < 0.5) { continue; }
        int type = int(light.params.x);
        if (type == 2) {
            ambientLight += light.color.rgb * light.params.y;
            continue;
        }
        if (toonOnly && type != 0) {
            ambientLight += light.color.rgb * light.params.y * 0.18;
            continue;
        }
        float3 toLight;
        float attenuation = 1.0;
        if (type == 0) {
            float3 d = light.positionOrDirection.xyz;
            if (length(d) < 0.0001) { continue; }
            toLight = normalize(d);
        } else {
            float3 offset = light.positionOrDirection.xyz - in.worldPosition;
            float dist = length(offset);
            if (dist < 0.0001) { continue; }
            toLight = offset / dist;
            float range = max(light.params.z, 0.01);
            float ratio = clamp(1.0 - dist / range, 0.0, 1.0);
            attenuation = ratio * ratio;
            if (type == 3) {
                float coneDot = dot(-toLight, normalize(light.direction.xyz));
                attenuation *= smoothstep(light.spotParams.x, light.spotParams.y, coneDot);
            }
        }
        float wrap = clamp(scene.worldParams.x, 0.0, 0.85);
        float ndl = max((dot(N, toLight) + wrap) / (1.0 + wrap), 0.0);
        if (toonOnly) {
            if (!mainSunSet) {
                mainNdl = clamp(dot(N, toLight), -1.0, 1.0);
                keyLightColor = light.color.rgb * light.params.y;
                mainSunSet = true;
            }
        } else {
            mainNdl = max(mainNdl, ndl);
            directLight += light.color.rgb * light.params.y * ndl * attenuation;
            float3 halfDirection = normalize(toLight + V);
            specularSum += mat.specular.rgb * light.color.rgb
                         * pow(max(dot(N, halfDirection), 0.0), max(mat.specular.w, 1.0))
                         * light.params.y * attenuation * 0.18;
        }
    }

    if (lightCount == 0 || (toonOnly && !mainSunSet)) {
        float3 L0 = normalize(scene.lightDirection.xyz);
        mainNdl = clamp(dot(N, L0), -1.0, 1.0);
        directLight = scene.lightColor.rgb * max(mainNdl, 0.0);
        keyLightColor = scene.lightColor.rgb;
        ambientLight = scene.ambientColor.rgb * ambientStrength;
    }

    float3 L = normalize(scene.lightDirection.xyz);
    float3 color = base.rgb;
    float emission = 0.0;

    if (mat.renderMode == 2) {
        color = base.rgb;
    } else if (mat.renderMode == 3) {
        color = N * 0.5 + 0.5;
    } else if (mat.renderMode == 4) {
        float2 grid = floor(in.uv * 12.0);
        float checker = fmod(grid.x + grid.y, 2.0);
        color = base.rgb * (0.35 + checker * 0.45) + float3(0.08, 0.18, 0.24);
    } else if (mat.renderMode == 5) {
        color = float3(0.20, 0.80, 1.0);
    } else if (mat.renderMode == 1) {
        // MARK: 写实光照（GGX + 半球环境 + 皮肤透光）
        float3 H = normalize(L + V);
        float ndh = saturate(dot(N, H));
        float ndl = saturate(dot(N, L));
        float metal = clamp(mat.styleMaterial.x, 0.0, 1.0);
        float power = max(mat.specular.w, 1.0);
        float roughness = clamp(1.0 - power / 96.0, 0.10, 0.92);
        roughness = clamp(roughness - metal * 0.12, 0.06, 0.95);
        float a = roughness * roughness;
        float a2 = a * a;
        float denom = ndh * ndh * (a2 - 1.0) + 1.0;
        float ggx = a2 / max(3.14159 * denom * denom, 0.0001);
        float3 F0 = mix(float3(0.04), max(mat.specular.rgb, float3(0.04)), metal);
        float fresnelTerm = pow(1.0 - saturate(dot(V, H)), 5.0);
        float3 F = F0 + (1.0 - F0) * fresnelTerm;
        float specStrength = max(mat.styleShadow.a, 0.0) * (0.25 + 0.75 * metal);
        float3 specular = F * ggx * specStrength * ndl;

        float3 diffuseLight = directLight * 0.88 + ambientLight * 0.92;
        color = base.rgb * diffuseLight * (1.0 - metal * 0.35) + specular * scene.lightColor.rgb;

        float rim = pow(1.0 - saturate(dot(N, V)), max(scene.styleLight.x, 1.0));
        color += scene.styleRimColor.rgb * rim * mat.styleSpecularRim.y * 0.32
               * saturate(ndl + 0.25);

        float sub = clamp(mat.styleSpecularRim.w, 0.0, 1.0)
                  * (int(mat.styleMaterial.w + 0.5) == 1 ? 1.0 : 0.0);
        color += base.rgb * float3(1.0, 0.45, 0.32) * sub
               * pow(1.0 - ndl, 2.0) * 0.22;
        emission = max(mat.styleMaterial.z, 0.0);
    } else {
        // MARK: 风格化赛璐璐（原神 / 星穹铁道 / 绝区零 / MMD 标准）
        //
        // 四个预设共用一条骨架，但各自的「动画感信号」来自不同参数：
        // 色阶级数与交界硬度、暗部色相、主/副轮廓光、阶梯高光阈值、
        // 头发双段高光、次表面透光以及描边。参数由 MMDStyleCatalog 给出，
        // 这里只按材质规则组合，不写死任何单一预设。
        float steps = max(2.0, mat.styleRamp.x);
        float softness = clamp(mat.styleRamp.y, 0.0, 0.45);
        float lift = clamp(mat.styleRamp.z, 0.0, 1.0);
        float tintStrength = clamp(mat.styleRamp.w, 0.0, 1.0);
        float3 shadowTint = mat.styleShadow.rgb;
        float specScale = max(mat.styleShadow.a, 0.0);
        float metalness = clamp(mat.styleMaterial.x, 0.0, 1.0);
        int matClass = int(mat.styleMaterial.w + 0.5);
        bool isSkin = matClass == 1;
        bool isHair = matClass == 2;
        bool isEye = matClass == 6;
        bool isEmissive = matClass == 7;
        emission = max(mat.styleMaterial.z, isEmissive ? 0.35 : 0.0);

        float litRaw = mainNdl * 0.5 + 0.5;
        float ramp = mmdToonRamp(litRaw, steps, softness);
        // 作者写的 toon 渐变贴图仍带着模型原意。MMD 标准以它为准，
        // 风格化预设只借它一点层次，不抹平预设的色阶。
        if ((mat.flags & kFlagHasToon) != 0) {
            float authored = clamp(toonMap.sample(clampSampler, float2(litRaw, 0.5)).r
                                   * mat.toonTint.r, 0.0, 1.0);
            float authoredMix = styleIndex == 0 ? 0.65
                : (styleIndex == 1 ? 0.25 : (styleIndex == 2 ? 0.14 : 0.06));
            ramp = mix(ramp, authored, authoredMix);
        }
        // 金属受光侧始终有一点底色亮度；眼睛不被阴影压死。
        ramp = mix(ramp, max(ramp, 0.60), metalness * 0.5);
        ramp = mix(ramp, max(ramp, 0.62), isEye ? 0.35 : 0.0);

        // 暗部：保留固有色相并染上画风阴影色，再按 lift 抬起地板。
        float3 shadowColor = base.rgb * mix(float3(1.0), shadowTint, tintStrength)
                           * (0.35 + 0.60 * lift);
        // 阴影饱和度：绝区零最浓、星穹次之，MMD 标准最克制。
        float shadowSat = styleIndex == 3 ? 0.92
            : (styleIndex == 2 ? 0.70 : (styleIndex == 1 ? 0.58 : 0.35));
        float shadowLuma = dot(shadowColor, float3(0.299, 0.587, 0.114));
        shadowColor = mix(float3(shadowLuma), shadowColor, shadowSat);

        float3 litColor = base.rgb * (0.97 + 0.06 * ramp);
        litColor *= mix(float3(1.0), keyLightColor, styleIndex == 3 ? 0.16 : 0.34);
        color = mix(shadowColor, litColor, ramp);

        // 环境项：原神的暗部更通透，绝区零更黑，星穹居中。
        float ambientGain = styleIndex == 1 ? 0.40
            : (styleIndex == 2 ? 0.26 : (styleIndex == 3 ? 0.20 : 0.28));
        color += base.rgb * ambientLight * ambientGain;

        // 阶梯高光：阈值与指数由画风决定。
        float3 H = normalize(L + V);
        float ndh = saturate(dot(N, H));
        float specPower = max(mat.specular.w, 1.0) * max(mat.styleSpecularRim.x, 0.25);
        float specRaw = pow(ndh, specPower);
        float threshold = clamp(scene.styleLight.y, 0.05, 0.95);
        float specAA = max(fwidth(specRaw) * 1.5, 0.015);
        float specMask = smoothstep(threshold - 0.06 - specAA,
                                    threshold + 0.06 + specAA, specRaw);
        if (styleIndex == 3) {
            // 绝区零：叠一层更小更硬的波普光斑。
            float glint = smoothstep(0.78, 0.84, pow(ndh, specPower * 2.6));
            specMask = max(specMask, glint * 0.9);
        }
        float specFacing = smoothstep(-0.12, 0.35, ramp);
        float3 specTint = mix(float3(1.0), keyLightColor, 0.35);
        if (styleIndex == 2) {
            specTint = mix(specTint, float3(0.78, 0.90, 1.0), 0.5);
        }
        color += mat.specular.rgb * specTint * specMask * specScale
               * (0.35 + 0.65 * specFacing) * (1.0 + metalness * 1.2);

        // 头发双段高光：原神与星穹的头发在受光侧有一条上抬的亮带。
        float hairAmount = isHair && (styleIndex == 1 || styleIndex == 2)
            ? scene.styleLight.w : 0.0;
        if (hairAmount > 0.001) {
            float3 Hh = normalize(L + V + float3(0.0, 0.18, 0.0));
            float band = pow(saturate(dot(N, Hh)), max(mat.specular.w * 0.55, 4.0));
            float bandMask = smoothstep(0.28, 0.56, band) * smoothstep(0.05, 0.45, ramp);
            color += base.rgb * float3(1.0, 0.97, 0.90) * bandMask * hairAmount * 0.55;
        }

        // 轮廓光：边缘菲涅耳 + 画风遮罩。原神只亮受光侧；
        // 星穹从反侧再勾一道冷光；绝区零是两侧硬边。
        float fresnel = 1.0 - saturate(dot(N, V));
        float rimPower = max(scene.styleLight.x * max(mat.styleSpecularRim.z, 0.1), 0.5);
        float rimRaw = pow(fresnel, rimPower);
        float rimAmount = max(mat.styleSpecularRim.y, 0.0);
        float rimMask;
        if (styleIndex == 3) {
            rimMask = smoothstep(0.55, 0.62, rimRaw) * (0.55 + 0.45 * saturate(ramp * 2.0));
        } else {
            float litSide = saturate(ramp * 1.7 - 0.15);
            float mask = mix(litSide, 0.65 + 0.35 * litSide, clamp(scene.styleRimColor.a, 0.0, 1.0));
            rimMask = smoothstep(0.45, 0.92, rimRaw) * mask;
        }
        float3 backDir = normalize(float3(-L.x, 0.25, -L.z));
        float rimSide = saturate(dot(N, backDir) * 0.5 + 0.5);
        float3 rimColor = mix(scene.styleRimColor.rgb, scene.styleSecondRim.rgb, rimSide * 0.65);
        color += rimColor * rimMask * rimAmount * (styleIndex == 3 ? 1.25 : 0.95);
        if (styleIndex == 2) {
            float backRaw = pow(fresnel, max(rimPower * 0.7, 0.5)) * (1.0 - rimSide);
            float backMask = smoothstep(0.35, 0.80, backRaw)
                           * saturate(dot(N, normalize(float3(-L.x, 0.1, -L.z))) * 0.6 + 0.6);
            color += scene.styleSecondRim.rgb * backMask * rimAmount
                   * clamp(scene.styleSecondRim.a, 0.0, 1.0) * 0.8;
        }

        // 次表面：皮肤与瞳孔在明暗交界处透出暖光。
        float subMask = isSkin ? 1.0 : (isEye ? 0.5 : 0.0);
        float sub = clamp(mat.styleSpecularRim.w, 0.0, 1.0) * subMask;
        if (sub > 0.001) {
            float bleed = (1.0 - ramp) * smoothstep(0.02, 0.72, litRaw)
                        * (0.35 + 0.65 * fresnel);
            float3 subColor = styleIndex == 3 ? float3(1.0, 0.42, 0.30)
                                              : float3(1.0, 0.54, 0.42);
            color += base.rgb * subColor * bleed * sub * (styleIndex == 2 ? 0.42 : 0.60);
        }

        if (isEye) {
            color = mix(color, base.rgb, 0.22);
        }
    }

    // 自发光：常规材质靠滑杆，发光类材质自动带基础亮度。
    if (emission > 0.001) {
        color += base.rgb * emission;
    }

    // 摄影/画面调色，所有模式共用。饱和度和对比度来自设置，
    // 画风切换时已经写入与预设匹配的数值，这里不再额外乘系数。
    float saturation = clamp(scene.ambientColor.a, 0.4, 2.0);
    float luma = dot(color, float3(0.299, 0.587, 0.114));
    color = mix(float3(luma), color, saturation);
    float contrast = clamp(scene.gradeParams.x, 0.70, 1.60);
    color = (color - 0.5) * contrast + 0.5;
    color = max(color, 0.0);

    // 画风色调映射、高光染色与泛光。
    color = mmdApplyTone(color, scene.stylePost.y);
    color += max(color - 0.74, 0.0) * clamp(scene.stylePost.z, 0.0, 0.5);
    float bloom = clamp(scene.gradeParams.y, 0.0, 2.0);
    float bloomThreshold = clamp(scene.stylePost.x, 0.20, 1.20);
    color += max(color - bloomThreshold, 0.0) * bloom * 0.85;
    if (emission > 0.001) {
        color += base.rgb * emission * bloom * 0.35;
    }

    float2 screenUV = in.position.xy / max(scene.viewportSize.xy, float2(1.0, 1.0));
    float vignette = smoothstep(0.34, 0.86, length(screenUV - 0.5));
    color *= 1.0 - vignette * clamp(scene.gradeParams.z, 0.0, 1.4);
    color *= exposure * (styleIndex == 1 ? 1.02 : 1.0);
    color = max(color, 0.0);

    float alpha = base.a;
    if (mat.renderMode >= 2) { alpha = 1.0; }
    if (alpha < mat.alphaTest) { discard_fragment(); }
    return float4(color, alpha);
}

// MARK: - 描边（反向外壳，剔除正面，恒定像素宽）

struct EdgeVertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex EdgeVertexOut mmd_edge_vertex(uint vid [[vertex_id]],
                                     device const float3 *positions [[buffer(0)]],
                                     device const float3 *normals [[buffer(1)]],
                                     device const float2 *uvs [[buffer(2)]],
                                     device const uint4 *boneIndices [[buffer(3)]],
                                     device const float4 *weights [[buffer(4)]],
                                     device const float *edgeScales [[buffer(5)]],
                                     constant SceneUniforms &scene [[buffer(6)]],
                                     constant MaterialUniforms &mat [[buffer(7)]],
                                     device const float4x4 *palette [[buffer(8)]],
                                     device const float4 *sdef [[buffer(9)]]) {
    float3 skinned = mmdSkinPosition(vid, positions[vid], boneIndices, weights, palette, sdef, scene.renderParams.w).xyz;
    float3 skinnedNormal = normalize(mmdSkinNormal(vid, normals[vid], boneIndices, weights, palette, sdef, scene.renderParams.w));

    float4 world = scene.model * float4(skinned, 1.0);
    float4 clip = scene.viewProjection * world;
    float3 viewNormal = normalize((scene.view * float4(skinnedNormal, 0.0)).xyz);

    // 在屏幕空间把外壳推出去，线宽因此在任何相机距离下一致。
    float2 direction = viewNormal.xy;
    float magnitude = length(direction);
    direction = magnitude > 0.0001 ? direction / magnitude : float2(0.0, 1.0);
    // 宽度按 1080p 标定；再乘画风宽度倍率与材质类别倍率。
    float resolutionScale = max(0.5, scene.viewportSize.y / 1080.0);
    float pixels = max(0.4, scene.renderParams.x * resolutionScale)
                 * clamp(mat.edgeSize, 0.25, 4.0)
                 * clamp(edgeScales[vid], 0.15, 4.0)
                 * clamp(scene.params.z, 0.0, 4.0)
                 * clamp(scene.styleOutline.x, 0.25, 3.0)
                 * clamp(mat.styleMaterial.y, 0.25, 2.5);
    float2 viewport = max(scene.viewportSize.xy, float2(1.0, 1.0));
    clip.xy += direction * (pixels * 2.0 / viewport) * clip.w;

    EdgeVertexOut out;
    out.position = clip;
    out.uv = uvs[vid];
    return out;
}

fragment float4 mmd_edge_fragment(EdgeVertexOut in [[stage_in]],
                                  constant MaterialUniforms &mat [[buffer(0)]],
                                  constant SceneUniforms &scene [[buffer(1)]],
                                  texture2d<float> baseMap [[texture(0)]]) {
    constexpr sampler repeatSampler(address::repeat, filter::linear, mip_filter::linear);
    // 透明贴图（发片、睫毛、蕾丝）不该被描边包成一圈黑边，
    // 所以描边片元也做一次 alpha 测试。
    float4 texel = baseMap.sample(repeatSampler, in.uv);
    float alpha = texel.a * mat.diffuse.a;
    if (alpha < max(mat.alphaTest, 0.08)) {
        discard_fragment();
    }
    // 彩线描边：取贴图固有色压暗后与描边色混合，线稿会跟着发色、
    // 肤色走，而不是清一色黑线。
    float3 tinted = texel.rgb * mat.diffuse.rgb * mat.textureTint.rgb
                  * float3(0.40, 0.38, 0.46) + mat.edgeColor.rgb * 0.18;
    float colorMix = clamp(scene.styleOutline.y, 0.0, 1.0);
    float3 line = mix(mat.edgeColor.rgb, tinted, colorMix);
    float opacity = clamp(scene.styleOutline.z, 0.0, 1.0);
    return float4(max(line, 0.0), opacity);
}

// MARK: - 地面阴影

struct ShadowOut {
    float4 position [[position]];
};

vertex ShadowOut mmd_shadow_vertex(uint vid [[vertex_id]],
                                       device const float3 *positions [[buffer(0)]],
                                       device const uint4 *boneIndices [[buffer(3)]],
                                       device const float4 *weights [[buffer(4)]],
                                       constant SceneUniforms &scene [[buffer(6)]],
                                       device const float4x4 *palette [[buffer(7)]]) {
    uint4 bi = boneIndices[vid];
    float4 w = weights[vid];
    float4 skinned = w.x * (palette[bi.x] * float4(positions[vid], 1.0))
                   + w.y * (palette[bi.y] * float4(positions[vid], 1.0))
                   + w.z * (palette[bi.z] * float4(positions[vid], 1.0))
                   + w.w * (palette[bi.w] * float4(positions[vid], 1.0));
    float4 world = scene.model * float4(skinned.xyz, 1.0);
    world.y = scene.params.x;
    ShadowOut out;
    out.position = scene.viewProjection * world;
    return out;
}

fragment float4 mmd_shadow_fragment() {
    return float4(0.0, 0.0, 0.0, 0.55);
}

// MARK: - 网格线

struct OverlayVertex {
    float3 position;
    float4 color;
};

struct OverlayOut {
    float4 position [[position]];
    float4 color;
    float3 worldPosition;
};

vertex OverlayOut mmd_grid_vertex(uint vid [[vertex_id]],
                                  device const OverlayVertex *vertices [[buffer(0)]],
                                  constant SceneUniforms &scene [[buffer(1)]]) {
    OverlayVertex v = vertices[vid];
    OverlayOut out;
    out.position = scene.viewProjection * float4(v.position, 1.0);
    out.color = v.color;
    out.worldPosition = v.position;
    return out;
}

fragment float4 mmd_grid_fragment(OverlayOut in [[stage_in]],
                                  constant SceneUniforms &scene [[buffer(0)]]) {
    float spacing = max(scene.params.y, 0.05);
    float2 coord = in.worldPosition.xz / spacing;
    float2 derivative = fwidth(coord);
    float2 grid = abs(fract(coord - 0.5) - 0.5) / max(derivative, float2(0.0001));
    float line = min(grid.x, grid.y);
    float alpha = (1.0 - min(line, 1.0)) * 0.45;

    float2 majorCoord = in.worldPosition.xz / (spacing * 10.0);
    float2 majorDerivative = fwidth(majorCoord);
    float2 majorGrid = abs(fract(majorCoord - 0.5) - 0.5) / max(majorDerivative, float2(0.0001));
    float majorLine = min(majorGrid.x, majorGrid.y);
    float majorAlpha = (1.0 - min(majorLine, 1.0)) * 0.55;

    float3 color = float3(0.42, 0.45, 0.5);
    color = mix(color, float3(0.6, 0.65, 0.7), float3(majorAlpha / 0.55));

    float distanceToCamera = distance(in.worldPosition, scene.cameraPosition.xyz);
    float fade = clamp(1.0 - distanceToCamera / (spacing * 90.0), 0.0, 1.0);
    alpha = max(alpha, majorAlpha) * fade;
    return float4(color, alpha);
}

// MARK: - 骨骼叠加

vertex OverlayOut mmd_overlay_vertex(uint vid [[vertex_id]],
                                     device const OverlayVertex *vertices [[buffer(0)]],
                                     constant SceneUniforms &scene [[buffer(1)]]) {
    OverlayVertex v = vertices[vid];
    OverlayOut out;
    out.position = scene.viewProjection * float4(v.position, 1.0);
    out.color = v.color;
    out.worldPosition = v.position;
    return out;
}

fragment float4 mmd_overlay_fragment(OverlayOut in [[stage_in]]) {
    return in.color;
}

// MARK: - 摄影棚背景

struct BackdropUniforms {
    float4 topColor;
    float4 bottomColor;
    float4 glowColor;
    float4 params;          // x: glow strength, y: vignette
};

struct BackdropOut {
    float4 position [[position]];
    float2 uv;
};

vertex BackdropOut mmd_backdrop_vertex(uint vid [[vertex_id]]) {
    float2 p = float2(-1.0, -1.0);
    if (vid == 1) { p = float2(3.0, -1.0); }
    if (vid == 2) { p = float2(-1.0, 3.0); }
    BackdropOut out;
    // 把背景推到远平面；深度比较是 lessEqual，
    // 而且深度缓冲已清成 1.0，所以它仍然盖住清屏色，
    // 但永远不会遮挡角色。
    out.position = float4(p, 1.0, 1.0);
    out.uv = p * 0.5 + 0.5;
    return out;
}

fragment float4 mmd_backdrop_fragment(BackdropOut in [[stage_in]],
                                      constant BackdropUniforms &bg [[buffer(0)]]) {
    float2 uv = in.uv;
    float3 color = mix(bg.bottomColor.rgb, bg.topColor.rgb,
                       smoothstep(0.0, 1.0, uv.y));
    float2 centered = uv - 0.5;
    centered.x *= 1.25;
    float glow = exp(-dot(centered, centered) * 5.2);
    color += bg.glowColor.rgb * glow * clamp(bg.params.x, 0.0, 1.0) * 0.22;
    float vignette = smoothstep(0.34, 0.88, length(centered));
    color *= 1.0 - vignette * clamp(bg.params.y, 0.0, 1.0) * 0.62;
    return float4(max(color, 0.0), 1.0);
}

// 可选的导入背景图。按 aspect-fill 铺满画面，
// 深度与渐变背景一样留在远平面。
fragment float4 mmd_backdrop_image_fragment(BackdropOut in [[stage_in]],
                                            texture2d<float> image [[texture(0)]],
                                            constant float4 &params [[buffer(0)]]) {
    // 纹理上传时已经翻过行（decodeCGImage 里做的那次 translate/scale），
    // 内存第 0 行是图像的**底边**，与 GL/MMD 的 v=0 一致。这里再翻一次
    // 等于把照片上下颠倒 —— 导入的背景图整幅倒过来就是这个原因。
    float2 uv = in.uv;
    float imageAspect = max(0.0001, params.x);
    float viewAspect = max(0.0001, params.y);
    float2 scale = (imageAspect > viewAspect)
        ? float2(viewAspect / imageAspect, 1.0)
        : float2(1.0, imageAspect / viewAspect);
    uv = (uv - 0.5) * scale + 0.5;
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float4 color = image.sample(s, uv);
    return float4(color.rgb, 1.0);
}

// MARK: - 接触阴影

struct ContactShadowOut {
    float4 position [[position]];
    float2 uv;
};

vertex ContactShadowOut mmd_contact_shadow_vertex(
    uint vid [[vertex_id]],
    device const OverlayVertex *vertices [[buffer(0)]],
    constant SceneUniforms &scene [[buffer(1)]]) {
    OverlayVertex v = vertices[vid];
    ContactShadowOut out;
    out.position = scene.viewProjection * float4(v.position, 1.0);
    out.uv = v.color.xy;
    return out;
}

fragment float4 mmd_contact_shadow_fragment(ContactShadowOut in [[stage_in]]) {
    float2 p = (in.uv - 0.5) * 2.0;
    float d2 = dot(p, p);
    float alpha = exp(-d2 * 3.4) * 0.30;
    alpha *= smoothstep(0.0, 0.34, 1.0 - length(p));
    return float4(0.006, 0.008, 0.012, alpha);
}
