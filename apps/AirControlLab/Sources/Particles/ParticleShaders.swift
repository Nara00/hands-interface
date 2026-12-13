/// The particle field's Metal shaders, compiled at runtime (`MTLDevice.makeLibrary(source:)`): this machine's
/// Xcode has no offline Metal toolchain, and runtime compilation keeps the project free of that dependency.
enum ParticleShaders {
    static let source = #"""
#include <metal_stdlib>
using namespace metal;

// Layouts mirror ParticlesGPU.swift (all float4 / float2 fields, no implicit padding).
struct Particle {
    float2 pos;    // canvas points
    float2 vel;    // points / s
    float2 home;   // where the calm field wants it; drifts with the flow
    float seed;    // 0..1, fixed per particle
    float heat;    // 0..1, raised by knots and bursts, decays
};

struct Params {
    float4 a;      // size.x, size.y, dt, time
    float4 b;      // flowSpeed, homeOmega, count, boneCount
    float4 c;      // rescale.x, rescale.y, substeps, unused
    float4 d;      // pointSizePx, brightness, unused, speedNorm (1 / speed that reads as "fast")
    float4 knot[2];   // xy, strength 0..1, capture radius (0 = off)
    float4 burst[2];  // xy, speed (points/s), radius (0 = off)
    float4 blow[2];   // xy, acceleration (points/s^2), radius (0 = off)
};

// One capsule of the hand: segment a-b at the start (p0) and end (p1) of the frame, end velocities, shape.
struct Bone {
    float4 p0;     // a.xy, b.xy at frame start
    float4 p1;     // a.xy, b.xy at frame end
    float4 vel;    // va.xy, vb.xy (points / s)
    float4 shape;  // radius, soft margin, velocity coupling (1/s), push (points/s^2)
};

// Divergence-free flow: the curl of a sum of travelling sine waves (smooth, cheap; divergence-free in the continuum,
// so it does not by itself pile particles up; the integrated field's uniformity is only checked coarsely, 8x5 cells).
static float2 flow(float2 p, float t) {
    const float2 k[4] = { float2(0.0061, 0.0034), float2(-0.0042, 0.0089), float2(0.0137, -0.0071), float2(0.0102, 0.0213) };
    const float w[4] = { 0.11, -0.17, 0.23, -0.31 };
    const float ph[4] = { 0.3, 1.7, 4.1, 2.6 };
    const float amp[4] = { 1.0, 0.75, 0.45, 0.25 };
    float2 v = 0;
    for (int i = 0; i < 4; i++) {
        float c = cos(dot(k[i], p) + w[i] * t + ph[i]) * amp[i];
        v += c * float2(k[i].y, -k[i].x) / length(k[i]);
    }
    return v;
}

kernel void simulate(device Particle* ps [[buffer(0)]], constant Params& P [[buffer(1)]],
                     constant Bone* bones [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    uint count = uint(P.b.z);
    if (id >= count) return;
    Particle q = ps[id];
    float2 size = P.a.xy;
    float dt = P.a.z, t = P.a.w;
    q.pos *= P.c.xy; q.home *= P.c.xy;
    int sub = max(int(P.c.z), 1);
    float h = dt / float(sub);
    float omega = P.b.y;
    int nb = int(P.b.w);
    float captured = 0;
    float personal = 0.65 + 0.7 * fract(q.seed * 7.31);
    for (int s = 0; s < sub; s++) {
        float f = float(s + 1) / float(sub);
        // the calm field: homes drift with the flow, wrapping at the edges (particle teleports with its home)
        float2 hv = flow(q.home, t + h * float(s)) * P.b.x * personal;
        q.home += hv * h;
        float m = 24;
        float2 w = 0;
        if (q.home.x < -m) w.x = size.x + 2 * m; else if (q.home.x > size.x + m) w.x = -(size.x + 2 * m);
        if (q.home.y < -m) w.y = size.y + 2 * m; else if (q.home.y > size.y + m) w.y = -(size.y + 2 * m);
        q.home += w; q.pos += w;

        float2 acc = 0;
        captured = 0;
        // pinch knots: pull into a tight orbiting knot
        for (int k = 0; k < 2; k++) {
            float4 K = P.knot[k];
            if (K.w <= 0) continue;
            float2 d = K.xy - q.pos;
            float l = length(d) + 1e-3;
            float wgt = K.z * (1 - smoothstep(K.w * 0.55, K.w, l));
            if (wgt <= 0) continue;
            float2 n = d / l, tg = float2(-n.y, n.x);
            float rk = mix(46.0, 7.0, K.z) + 16 * fract(q.seed * 13.7) * (1.2 - K.z);
            acc += n * clamp(l - rk, -60.0, 400.0) * 34 * wgt;
            acc += tg * 1500 * wgt * clamp(60 / l, 0.0, 1.0) * (fract(q.seed * 3.3) > 0.12 ? 1.0 : -0.6);
            captured = max(captured, wgt);
        }
        // a palm pushing forwards or up: a radial gust
        for (int k = 0; k < 2; k++) {
            float4 B = P.blow[k];
            if (B.w <= 0) continue;
            float2 d = q.pos - B.xy;
            float l = length(d) + 1e-3;
            float fall = clamp(1 - l / B.w, 0.0, 1.0);
            acc += (d / l) * B.z * fall * smoothstep(0.0, 40.0, l) * (0.6 + 0.8 * fract(q.seed * 5.9));
        }
        // home spring (released while held in a knot) with damping relative to the drifting home
        float free = 1 - captured;
        acc += omega * omega * free * (q.home - q.pos) + (2 * 0.55 * omega * free + 5.5 * captured) * (hv - q.vel);
        q.vel += acc * h;

        // the hand: capsules that carry, push, and exclude
        for (int i = 0; i < nb; i++) {
            Bone b = bones[i];
            float2 a = mix(b.p0.xy, b.p1.xy, f), e = mix(b.p0.zw, b.p1.zw, f) - a;
            float u = clamp(dot(q.pos - a, e) / max(dot(e, e), 1e-3), 0.0, 1.0);
            float2 cpt = a + e * u;
            float2 d = q.pos - cpt;
            float l = length(d);
            float r = b.shape.x, soft = b.shape.y;
            if (l >= r + soft) continue;
            float2 n = l > 1e-3 ? d / l : float2(cos(q.seed * 40.0), sin(q.seed * 40.0));
            float2 bv = mix(b.vel.xy, b.vel.zw, u);
            float fall = 1 - clamp((l - r) / soft, 0.0, 1.0);
            q.vel += (bv - q.vel) * clamp(b.shape.z * fall * fall * h, 0.0, 1.0);
            q.vel += n * b.shape.w * fall * fall * h;
            if (l < r) {
                q.pos = cpt + n * r;
                float vn = dot(q.vel - bv, n);
                if (vn < 0) q.vel -= n * vn;
            }
        }
        // speed cap before the position moves (a fast hand cannot fling a particle further than this per substep)
        float sv = length(q.vel);
        if (sv > 5000) q.vel *= 5000 / sv;
        q.pos += q.vel * h;
    }
    // bursts: one frame of outward speed for everything near a released knot
    for (int k = 0; k < 2; k++) {
        float4 U = P.burst[k];
        if (U.w <= 0) continue;
        float2 d = q.pos - U.xy;
        float l = length(d);
        if (l >= U.w) continue;
        float2 n = l > 0.5 ? d / l : float2(cos(q.seed * 91.0), sin(q.seed * 91.0));
        // a little angular scatter so the burst is a bloom, not a ring
        float j = (fract(q.seed * 17.3) - 0.5) * 0.6;
        n = float2(n.x * cos(j) - n.y * sin(j), n.x * sin(j) + n.y * cos(j));
        q.vel += n * U.z * (0.35 + 0.65 * fract(q.seed * 31.7)) * (1 - 0.4 * l / U.w);
        q.heat = 1;
    }
    float sp = length(q.vel);
    if (sp > 5000) q.vel *= 5000 / sp;
    q.heat = max(q.heat * exp(-dt / 1.1), captured * 0.8);
    if (!all(isfinite(q.pos)) || !all(isfinite(q.vel))) { q.pos = q.home; q.vel = 0; }
    ps[id] = q;
}

// --- drawing

struct PointOut {
    float4 pos [[position]];
    float size [[point_size]];
    float3 color;
};

static float3 paletteAt(constant float4* pal, float x) {
    float s = clamp(x, 0.0, 1.0) * 4;
    int i = min(int(s), 3);
    return mix(pal[i].rgb, pal[i + 1].rgb, s - float(i));
}

vertex PointOut particleVertex(const device Particle* ps [[buffer(0)]], constant Params& P [[buffer(1)]],
                               constant float4* pal [[buffer(2)]], uint vid [[vertex_id]]) {
    Particle q = ps[vid];
    PointOut o;
    float2 ndc = q.pos / P.a.xy * 2 - 1;
    o.pos = float4(ndc.x, -ndc.y, 0, 1);
    float e = length(q.vel) * P.d.w;
    e = e / (e + 0.35) * 1.35;
    float x = clamp(0.06 + 0.7 * e + 0.55 * q.heat, 0.0, 1.0);
    float tw = fract(q.seed * 5.13);
    o.size = P.d.x * (0.75 + 0.55 * x + 0.5 * tw);
    o.color = paletteAt(pal, x) * P.d.y * (0.45 + 1.6 * x * x + 1.4 * q.heat) * (0.6 + 0.8 * tw);
    return o;
}

fragment float4 particleFragment(PointOut in [[stage_in]], float2 pc [[point_coord]]) {
    float2 d = pc * 2 - 1;
    float r2 = dot(d, d);
    if (r2 > 1) discard_fragment();
    float a = 1 - r2;
    return float4(in.color * a * a, 0);
}

// Big soft sprites: the glow of a knot, the flash of a burst. glows[i] = xy (points), radius (px), intensity.
struct GlowOut {
    float4 pos [[position]];
    float size [[point_size]];
    float3 color;
};

vertex GlowOut glowVertex(constant float4* glows [[buffer(0)]], constant Params& P [[buffer(1)]],
                          constant float4* pal [[buffer(2)]], uint vid [[vertex_id]]) {
    float4 g = glows[vid];
    GlowOut o;
    float2 ndc = g.xy / P.a.xy * 2 - 1;
    o.pos = float4(ndc.x, -ndc.y, 0, 1);
    o.size = min(g.z, 511.0);
    o.color = mix(pal[3].rgb, pal[4].rgb, 0.5) * g.w;
    return o;
}

fragment float4 glowFragment(GlowOut in [[stage_in]], float2 pc [[point_coord]]) {
    float2 d = pc * 2 - 1;
    float r2 = dot(d, d);
    if (r2 > 1) discard_fragment();
    float a = exp(-r2 * 5.0) - exp(-5.0);
    return float4(in.color * a, 0);
}

struct FullOut { float4 pos [[position]]; float2 uv; };

vertex FullOut fullscreenVertex(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    FullOut o;
    o.pos = float4(p * 2 - 1, 0, 1);
    o.uv = float2(p.x, 1 - p.y);
    return o;
}

// Trails: multiply what is there by `fade` (blend: dst * (1 - srcAlpha)).
fragment float4 fadeFragment(FullOut in [[stage_in]], constant float& fade [[buffer(0)]]) {
    return float4(0, 0, 0, 1 - fade);
}

// Accumulated light -> screen: soft tone curve over a deep, slightly lit background with a vignette.
fragment float4 compositeFragment(FullOut in [[stage_in]], texture2d<float> acc [[texture(0)]], constant float4* pal [[buffer(0)]]) {
    constexpr sampler s(filter::nearest);
    float3 c = acc.sample(s, in.uv).rgb;
    float3 mapped = 1 - exp(-c * 1.15);
    float2 d = in.uv - float2(0.5, 0.55);
    float vig = clamp(1 - dot(d, d) * 1.6, 0.0, 1.0);
    float3 bg = mix(float3(0.006, 0.007, 0.014), pal[0].rgb * 0.22 + float3(0.008, 0.01, 0.02), vig * vig);
    return float4(bg * (1 - mapped) + mapped, 1);
}
"""#
}
