// Código Metal compilado em tempo de execução (dispensa o "Metal Toolchain" no build).
let shaderSource = #"""
#include <metal_stdlib>
using namespace metal;

// Mesma organização de GPUColorTarget / GPUParams / GPUROI em FrameProcessor.swift.
struct ColorTarget { float h, s, v, hueTol, satTol, valTol, enabled, pad; };
struct Params { ColorTarget c[3]; };   // 0 = verde, 1 = azul, 2 = amarelo
struct ROI { float ax, ay, bx, by, halfWidth; uint useROI; float cx, cy, cr, crIn; uint useCircle; };

static float3 rgb2hsv(float3 c) {
    float mx = max(c.r, max(c.g, c.b));
    float mn = min(c.r, min(c.g, c.b));
    float d = mx - mn;
    float h = 0.0;
    if (d > 1e-5) {
        if (mx == c.r)      h = fmod((c.g - c.b) / d + 6.0, 6.0);
        else if (mx == c.g) h = (c.b - c.r) / d + 2.0;
        else                h = (c.r - c.g) / d + 4.0;
        h *= 60.0;
    }
    float s = mx > 1e-5 ? d / mx : 0.0;
    return float3(h, s, mx);
}

static float matchColor(float3 hsv, ColorTarget t) {
    if (t.enabled < 0.5) return 0.0;
    float dh = abs(hsv.x - t.h);
    dh = min(dh, 360.0 - dh);
    // Cores pouco saturadas (prateado, branco, preto) não têm matiz definida: só compara S e V.
    bool hueOk = t.s < 0.25 || dh <= t.hueTol;
    bool ok = hueOk && abs(hsv.y - t.s) <= t.satTol && abs(hsv.z - t.v) <= t.valTol;
    return ok ? 1.0 : 0.0;
}

// Gera as três máscaras: R = verde, G = azul, B = amarelo.
kernel void classify(texture2d<float, access::read> src [[texture(0)]],
                     texture2d<float, access::write> mask [[texture(1)]],
                     constant Params& p [[buffer(0)]],
                     uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= src.get_width() || gid.y >= src.get_height()) return;
    float3 hsv = rgb2hsv(src.read(gid).rgb);
    mask.write(float4(matchColor(hsv, p.c[0]), matchColor(hsv, p.c[1]), matchColor(hsv, p.c[2]), 1.0), gid);
}

// Soma momentos (x, y, contagem) das máscaras verde e azul dentro da faixa da pista.
// acc: [gx, gy, gn, bx, by, bn]
kernel void moments(texture2d<float, access::read> mask [[texture(0)]],
                    device atomic_uint* acc [[buffer(0)]],
                    constant ROI& roi [[buffer(1)]],
                    uint2 gid [[thread_position_in_grid]]) {
    uint gx = 0, gy = 0, gn = 0, bx = 0, by = 0, bn = 0;
    if (gid.x < mask.get_width() && gid.y < mask.get_height()) {
        bool inside = true;
        if (roi.useROI != 0) {
            float2 a = float2(roi.ax, roi.ay), b = float2(roi.bx, roi.by), q = float2(gid);
            float2 ab = b - a;
            float t = clamp(dot(q - a, ab) / max(dot(ab, ab), 1e-6), 0.0, 1.0);
            inside = distance(q, a + t * ab) <= roi.halfWidth;
        }
        if (inside) {
            float4 m = mask.read(gid);
            if (m.r > 0.5) { gx = gid.x; gy = gid.y; gn = 1; }
            float dc = distance(float2(gid), float2(roi.cx, roi.cy));
            bool inCircle = roi.useCircle == 0 || (dc <= roi.cr && dc >= roi.crIn);
            if (m.g > 0.5 && inCircle) { bx = gid.x; by = gid.y; bn = 1; }
        }
    }
    gx = simd_sum(gx); gy = simd_sum(gy); gn = simd_sum(gn);
    bx = simd_sum(bx); by = simd_sum(by); bn = simd_sum(bn);
    if (simd_is_first()) {
        if (gn > 0) {
            atomic_fetch_add_explicit(&acc[0], gx, memory_order_relaxed);
            atomic_fetch_add_explicit(&acc[1], gy, memory_order_relaxed);
            atomic_fetch_add_explicit(&acc[2], gn, memory_order_relaxed);
        }
        if (bn > 0) {
            atomic_fetch_add_explicit(&acc[3], bx, memory_order_relaxed);
            atomic_fetch_add_explicit(&acc[4], by, memory_order_relaxed);
            atomic_fetch_add_explicit(&acc[5], bn, memory_order_relaxed);
        }
    }
}
"""#
