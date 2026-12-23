#include <metal_stdlib>
using namespace metal;

// ---------------------------------------------------------------------------
// Shared structs – keep in sync with PipelineTypes.swift
// ---------------------------------------------------------------------------

struct ExposeUniforms {
    float3x3 matrix;       // scene RGB -> layer exposure
    float3 gains;          // stock colour balance
    float exposureScale;   // 2^EV / middle grey
    uint mono;
};

struct HalationUniforms {
    float3x3 layerWeights; // rows: receiving layer, cols: source channel
    float3 radiusWeights;
    float threshold;
    float strength;
    uint factor;           // downsample factor of the mask
};

struct LayerGPU {
    float cell;
    float radiusMean;
    float spread;
    float mu;
    float sigma;
    float sizeShift;
    float amplitude;
    float dMin;
    float maxRadius;
    uint count;
    uint layerSeed;
    uint channel;
    float fluctuation;     // 1/sqrt(independent crystal sheets)
    float range;           // full-development density
    float meanMu;          // r²-weighted mean threshold (log10 E)
    float meanSigma;       // spread of that threshold incl. size sensitivity
    uint reversal;         // 1 = dye forms at crystals the first developer left
    float fastShare;       // fast crystal population (0 = none)
    float fastMu;
    float fastSigma;
    float fastMeanMu;
    float fastMeanSigma;
};

struct DevelopUniforms {
    float umPerPixel;
    float pixelSigma;
    uint2 origin;
    uint2 imageSize;
    uint layerCount;
    uint mono;
    LayerGPU layers[3];
};

struct ScanUniforms {
    float3 maskDensity;
    float3 densityLow;
    float3 densityHigh;
    float3 densityShift;   // white balance + scan exposure, in density units
    float contrast;
    float blackPoint;
    float whitePoint;
    float saturation;
    uint mono;
    uint reversal;
    float viewRange;
    float silver;
    float3 printOffset;    // negative: printer grey balance; slide: density shown as white
    float paperDMin;
    float paperRange;
    float paperSigma;
    float flare;
    uint chroma;           // 1 = smoothed density bound at texture(3) for the colour channels
};

// ---------------------------------------------------------------------------
// Hashing – identical to FilmMath.swift
// ---------------------------------------------------------------------------

inline uint pcg(uint v) {
    uint state = v * 747796405u + 2891336453u;
    uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

// Standard normal CDF (logistic approximation, |error| < 2e-4).
inline float normcdf(float x) {
    return 1.0 / (1.0 + exp(-1.5976 * x * (1.0 + 0.04417 * x * x)));
}

inline float unitf(uint h) { return float(h >> 8) * (1.0 / 16777216.0); }

inline float gaussf(float u1, float u2) {
    return sqrt(-2.0 * log(max(u1, 1e-7))) * cos(2.0 * M_PI_F * u2);
}

inline float3 normcdf3(float3 x) { return float3(normcdf(x.x), normcdf(x.y), normcdf(x.z)); }

// ---------------------------------------------------------------------------
// Stage 1: spectral approximation -> layer exposure (relative to mid grey)
// ---------------------------------------------------------------------------

kernel void exposeKernel(texture2d<float, access::read> src [[texture(0)]],
                         texture2d<float, access::write> dst [[texture(1)]],
                         constant ExposeUniforms &u [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float3 rgb = max(src.read(gid).rgb, 0.0);
    float3 e = (u.matrix * (rgb * u.gains)) * u.exposureScale;
    e = max(e, 0.0);
    if (u.mono != 0) e = float3(e.x);
    dst.write(float4(e, 1.0), gid);
}

// ---------------------------------------------------------------------------
// Stage 4a: over-threshold mask, box-downsampled by `factor`
// ---------------------------------------------------------------------------

kernel void highlightMaskKernel(texture2d<float, access::read> exposure [[texture(0)]],
                                texture2d<float, access::write> mask [[texture(1)]],
                                constant HalationUniforms &u [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= mask.get_width() || gid.y >= mask.get_height()) return;
    uint w = exposure.get_width(), h = exposure.get_height();
    float3 acc = 0.0;
    float n = 0.0;
    for (uint y = 0; y < u.factor; y++) {
        for (uint x = 0; x < u.factor; x++) {
            uint2 p = uint2(gid.x * u.factor + x, gid.y * u.factor + y);
            if (p.x >= w || p.y >= h) continue;
            float3 e = exposure.read(p).rgb;
            acc += max(e - u.threshold, 0.0);
            n += 1.0;
        }
    }
    mask.write(float4(acc / max(n, 1.0), 1.0), gid);
}

// Stage 4b: weighted sum of the blurred masks, routed into receiving layers.
kernel void halationCombineKernel(texture2d<float, access::read> b0 [[texture(0)]],
                                  texture2d<float, access::read> b1 [[texture(1)]],
                                  texture2d<float, access::read> b2 [[texture(2)]],
                                  texture2d<float, access::write> dst [[texture(3)]],
                                  constant HalationUniforms &u [[buffer(0)]],
                                  uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float3 psf = b0.read(gid).rgb * u.radiusWeights.x
               + b1.read(gid).rgb * u.radiusWeights.y
               + b2.read(gid).rgb * u.radiusWeights.z;
    float3 back = (u.layerWeights * psf) * u.strength;
    dst.write(float4(back, 1.0), gid);
}

// Stage 4c: total exposure = direct + back-reflected light (before development!)
kernel void addHalationKernel(texture2d<float, access::read> exposure [[texture(0)]],
                              texture2d<float, access::sample> halation [[texture(1)]],
                              texture2d<float, access::write> dst [[texture(2)]],
                              constant uint &mono [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5) / float2(dst.get_width(), dst.get_height());
    float3 e = exposure.read(gid).rgb + halation.sample(s, uv).rgb;
    if (mono != 0) e = float3(e.x);
    dst.write(float4(e, 1.0), gid);
}

// ---------------------------------------------------------------------------
// Stage 2: light scatter in the emulsion (separable gaussian, per layer)
// ---------------------------------------------------------------------------

struct ScatterUniforms {
    float3 sigmaPx;        // R, G, B record; deeper layers scatter more
    float decay;           // > 0: measured exponential kernel instead
    int2 step;             // (1,0) or (0,1)
    int radius;
};

kernel void scatterKernel(texture2d<float, access::read> src [[texture(0)]],
                          texture2d<float, access::write> dst [[texture(1)]],
                          constant ScatterUniforms &u [[buffer(0)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    int2 hi = int2(src.get_width(), src.get_height()) - 1;
    float3 k = -0.5 / max(u.sigmaPx * u.sigmaPx, 1e-6);
    float3 acc = 0.0, sum = 0.0;
    for (int i = -u.radius; i <= u.radius; i++) {
        float3 w = u.decay > 0 ? float3(pow(u.decay, float(abs(i)))) : exp(k * float(i * i));
        acc += w * src.read(uint2(clamp(int2(gid) + u.step * i, int2(0), hi))).rgb;
        sum += w;
    }
    dst.write(float4(acc / sum, 1.0), gid);
}

// ---------------------------------------------------------------------------
// Stage 2b: development inhibitors (adjacency + interlayer effects)
// Developing areas release an inhibitor that diffuses a few µm and slows
// development around them, in their own layer and in the others.
// ---------------------------------------------------------------------------

struct InhibitUniforms {
    float mu;              // shared activity curve, so a neutral grey stays exactly neutral
    float sigma;
    float own;             // strength within the layer
    float cross;           // strength from each other layer
};

// Development activity in log-exposure units (slope 1 at the curve's middle).
inline float3 activity(float3 e, constant InhibitUniforms &u) {
    return u.sigma * 2.5066283 * normcdf3((log10(max(e, 1e-6)) - u.mu) / u.sigma);
}

kernel void activityKernel(texture2d<float, access::sample> exposure [[texture(0)]],
                           texture2d<float, access::write> dst [[texture(1)]],
                           constant InhibitUniforms &u [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5) / float2(dst.get_width(), dst.get_height());
    dst.write(float4(activity(exposure.sample(s, uv).rgb, u), 1.0), gid);
}

kernel void inhibitKernel(texture2d<float, access::read> exposure [[texture(0)]],
                          texture2d<float, access::sample> inhibitor [[texture(1)]],
                          texture2d<float, access::write> dst [[texture(2)]],
                          constant InhibitUniforms &u [[buffer(0)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5) / float2(dst.get_width(), dst.get_height());
    float3 e = exposure.read(gid).rgb;
    float3 a = activity(e, u);
    float3 b = inhibitor.sample(s, uv).rgb;
    float3 others = (b.x + b.y + b.z) - b;
    float3 shift = u.own * (a - b) + u.cross * (2.0 * a - others);
    shift = 0.25 * tanh(shift / 0.25);   // the inhibitor runs out: no hard halos
    dst.write(float4(e * pow(10.0, shift), 1.0), gid);
}

// ---------------------------------------------------------------------------
// Stage 3: stochastic development – crystals -> dye clouds -> density
// ---------------------------------------------------------------------------

inline float layerDensity(float2 p, constant LayerGPU &L, float pixelSigma, float umPerPixel,
                          texture2d<float, access::sample> exposure, float2 texSize) {
    constexpr sampler s(coord::pixel, address::clamp_to_edge, filter::linear);
    float ps2 = pixelSigma * pixelSigma;
    float reach = 3.0 * sqrt(L.maxRadius * L.maxRadius + ps2);
    int x0 = int(floor((p.x - reach) / L.cell));
    int x1 = int(floor((p.x + reach) / L.cell));
    int y0 = int(floor((p.y - reach) / L.cell));
    int y1 = int(floor((p.y + reach) / L.cell));
    // Safety clamp for absurdly coarse pixels only. It must stay far above what previews
    // need (≈ 24 cells at 900 px): cutting crystals off darkens and tints the picture.
    x1 = min(x1, x0 + 127);
    y1 = min(y1, y0 + 127);
    float n = float(L.count);
    // No crystal reaches further than this (sizes are clamped at +2.5 σ).
    float rMax = L.radiusMean * exp(2.5 * L.spread);
    float cut2 = 9.0 * (rMax * rMax + ps2);
    float d = 0.0;
    for (int cy = y0; cy <= y1; cy++) {
        for (int cx = x0; cx <= x1; cx++) {
            uint base = pcg(as_type<uint>(cx) + pcg(as_type<uint>(cy) + L.layerSeed));
            for (uint k = 0; k < L.count; k++) {
                uint h = pcg(base + k * 0x68E31DA4u);
                float u1 = unitf(h); h = pcg(h);
                float u2 = unitf(h);
                float fx = (float(k) + u1) / n;
                float2 pos = float2((float(cx) + fx) * L.cell, (float(cy) + u2) * L.cell);
                float2 dp = p - pos;
                float dist2 = dot(dp, dp);
                // Position first: most candidates are out of reach and need no further work.
                if (dist2 > cut2) continue;
                h = pcg(h);
                float u3 = unitf(h); h = pcg(h);
                float u4 = unitf(h);
                float g1 = clamp(gaussf(u3, u4), -2.5, 2.5);
                float sizeFactor = exp(L.spread * g1);
                float r = L.radiusMean * sizeFactor;
                float s2 = r * r + ps2;
                if (dist2 > 9.0 * s2) continue;
                h = pcg(h);
                float u5 = unitf(h); h = pcg(h);
                float u6 = unitf(h);
                float mu = L.mu, sigma = L.sigma;
                if (L.fastShare > 0) {
                    h = pcg(h);
                    if (unitf(h) < L.fastShare) { mu = L.fastMu; sigma = L.fastSigma; }
                }
                float threshold = mu + sigma * gaussf(u5, u6) - L.sizeShift * log10(sizeFactor) * 2.0;
                float2 tp = pos / umPerPixel;
                float e = exposure.sample(s, tp)[L.channel];
                bool developed = log10(max(e, 1e-6)) >= threshold;
                if (developed == (L.reversal != 0)) continue;
                d += L.amplitude * (r * r / s2) * exp(-dist2 / (2.0 * s2));
            }
        }
    }
    // One rendered sheet stands for `sheets` independent ones: keep the exact
    // expected density and scale only the fluctuation by 1/sqrt(sheets).
    float logEp = log10(max(exposure.sample(s, p / umPerPixel)[L.channel], 1e-6));
    float pdev = normcdf((logEp - L.meanMu) / L.meanSigma);
    if (L.fastShare > 0) pdev = mix(pdev, normcdf((logEp - L.fastMeanMu) / L.fastMeanSigma), L.fastShare);
    float mean = L.range * (L.reversal != 0 ? 1.0 - pdev : pdev);
    return L.dMin + mean + L.fluctuation * (d - mean);
}

kernel void developKernel(texture2d<float, access::sample> exposure [[texture(0)]],
                          texture2d<float, access::write> density [[texture(1)]],
                          constant DevelopUniforms &u [[buffer(0)]],
                          uint2 tid [[thread_position_in_grid]]) {
    uint2 gid = tid + u.origin;
    if (gid.x >= u.imageSize.x || gid.y >= u.imageSize.y) return;
    float2 p = (float2(gid) + 0.5) * u.umPerPixel;
    float2 texSize = float2(u.imageSize);
    float3 D = 0.0;
    for (uint i = 0; i < u.layerCount; i++) {
        float v = layerDensity(p, u.layers[i], u.pixelSigma, u.umPerPixel, exposure, texSize);
        D[u.layers[i].channel] = v;
    }
    if (u.mono != 0) D = float3(D.x);
    density.write(float4(D, 1.0), gid);
}

// ---------------------------------------------------------------------------
// Stage 5 + 6: negative (orange mask) and scan (invert, remove mask, tone)
// ---------------------------------------------------------------------------

inline float shoulder(float t) { return t < 0.85 ? max(t, 0.0) : 0.85 + 0.15 * (1.0 - exp(-(t - 0.85) / 0.15)); }

kernel void scanKernel(texture2d<float, access::read> density [[texture(0)]],
                       texture2d<float, access::write> positive [[texture(1)]],
                       texture2d<float, access::write> negative [[texture(2)]],
                       texture2d<float, access::sample> smoothDensity [[texture(3)]],
                       constant ScanUniforms &u [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= positive.get_width() || gid.y >= positive.get_height()) return;
    float3 film = density.read(gid).rgb;

    // The film itself (negative view): dyes + retained silver + base/mask.
    float silverD = u.silver * dot(max(film - u.densityLow, 0.0), float3(1.0 / 3.0));
    negative.write(float4(pow(10.0, -(film + silverD + u.maskDensity)), 1.0), gid);

    // Lab scanner / enlarger + paper: colour is resolved much more coarsely than
    // brightness. Keep the full-resolution luminance density, take the colour
    // differences from the density smoothed over ~30 µm.
    float3 D = film;
    if (u.chroma != 0 && u.mono == 0) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 uv = (float2(gid) + 0.5) / float2(positive.get_width(), positive.get_height());
        float3 Db = smoothDensity.sample(s, uv).rgb;
        const float3 w = float3(0.30, 0.50, 0.20);
        D = dot(film, w) + (Db - dot(Db, w));
    }
    D += silverD;
    float3 Dm = D + u.densityShift;

    float3 lin;
    if (u.reversal != 0) {
        // A slide is projected: the transmitted light is the image.
        lin = pow(10.0, -(Dm - u.printOffset));
        lin = 0.16 * pow(max(lin / 0.16, 1e-6), u.contrast);
        lin = (lin + u.flare) / (1.0 + u.flare);
    } else {
        // A negative is printed: paper density follows the paper's own curve
        // of the light coming through the negative.
        float3 logEp = u.printOffset - Dm;
        float3 Dp = u.paperDMin + u.paperRange * normcdf3(logEp / u.paperSigma);
        lin = pow(10.0, -(Dp - u.paperDMin));
    }
    float b = u.blackPoint * 0.25;
    lin = (lin - b) / max(u.whitePoint - b, 1e-3);
    lin = float3(shoulder(lin.x), shoulder(lin.y), shoulder(lin.z));
    if (u.mono != 0) lin = float3(lin.x);
    float lum = dot(lin, float3(0.2126, 0.7152, 0.0722));
    lin = max(lum + (lin - lum) * u.saturation, 0.0);
    positive.write(float4(lin, 1.0), gid);
}
