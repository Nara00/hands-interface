/// The water's Metal shaders, compiled at runtime (`MTLDevice.makeLibrary(source:)`) like the particle field's:
/// no offline Metal toolchain is needed.
///
/// Simulation: 2D MLS-MPM (moving least squares material point method) for a weakly compressible fluid, in grid
/// units (one cell = 1, y down the screen, gravity +y; in zero-g a pull towards the centre instead). Per substep: clear
/// the grid; scatter mass and APIC momentum (float atomic adds: a fixed-point int sum could overflow in a dense cell); scatter the pressure / viscosity stress impulse computed from the density each particle
/// gathers from that grid (pressure from the measured density, so the volume cannot drift); update the grid (gravity,
/// drag, walls, hand capsules); gather velocity and the affine matrix back to the particles and advect them (pinch
/// attractors, capsule projection, walls, NaN guard).
///
/// Tried and dropped, measured with the self-check: pressure from a volume ratio J integrated per particle (mpm88; one
/// scatter instead of two) lost a quarter of the pool's depth within seconds, and every way of relaxing J towards the
/// measured density pumped energy into the pool; pressure from the density one substep old was unstable.
///
/// Drawing: particles splatted into a half-resolution field (density, speed, ball), blurred twice, and shaded as a
/// surface over a procedural back wall: refraction from the field gradient, depth tint from the amount of water
/// above (one pass over the grid's columns), caustics, a lit meniscus at the edge, specular highlights and foam.
enum WaterShaders {
    static let source = #"""
#include <metal_stdlib>
using namespace metal;


// Layouts mirror WaterGPU.swift.
struct Particle {
    float2 pos;    // grid units
    float2 vel;    // grid units / s
    float4 C;      // APIC affine matrix, row-major (c00, c01, c10, c11)
    uint owner;    // 0 free; else 1 + (generation << 1 | slot): held by that pinch of that slot
    uint pad;
    float2 pad2;
};

struct SimParams {
    float4 grid;    // GW, GH, substep dt, count
    float4 phys;    // gravity x, gravity y, stiffness, rest density
    float4 phys2;   // viscosity, tension limit, max speed, capsule count
    float4 sub;     // t0, t1 (fraction of the frame at substep start / end), frame dt, gamma
    float4 att[2];  // x, y, active (0/1), capture radius (0 = not capturing)
    float4 attv[2]; // vx, vy, generation of the slot's latest pinch, resident generation x 2 + 1 if it was dropped
    float4 misc;    // spring k, damping, max captured, unused
    float4 extra;   // bulk viscosity, drag (1/s), relief density (x rest), pressure ratio cap
    float4 box;     // bounding box of every capsule over the frame, padded (grid units): x0, y0, x1, y1
    float4 pull;    // centre x, y, strength (1/s^2), largest acceleration (cells/s^2): zero-g's pull to the centre
};

static inline bool inBox(constant SimParams& P, float2 p) {
    return p.x > P.box.x && p.y > P.box.y && p.x < P.box.z && p.y < P.box.w;
}

// Within this many cells of a wall the tank wins over the hand: the arm enters from the canvas edge, and water held
// between a capsule and a wall had nowhere to go (piles of ~1000 particles per cell while a hand pressed into the floor).
#define WALL_BAND 3.0f
#define VOL_DENSITY_MAX 1.3f
static inline bool nearWall(constant SimParams& P, float2 p) {
    return p.x < 2.0f + WALL_BAND || p.y < 2.0f + WALL_BAND || p.x > P.grid.x - 3.0f - WALL_BAND || p.y > P.grid.y - 3.0f - WALL_BAND;
}

// One capsule of a hand: segment a-b at the start (p0) and end (p1) of the frame, end velocities, shape.
struct Capsule {
    float4 p0;     // a.xy, b.xy at frame start (grid units)
    float4 p1;     // a.xy, b.xy at frame end
    float4 vel;    // va.xy, vb.xy (grid units / s)
    float4 shape;  // radius, friction, unused, unused
};

static inline void bspline(float2 fx, thread float2* w) {
    w[0] = 0.5f * (1.5f - fx) * (1.5f - fx);
    w[1] = 0.75f - (fx - 1.0f) * (fx - 1.0f);
    w[2] = 0.5f * (fx - 0.5f) * (fx - 0.5f);
}

static inline float safe(float v) { return isfinite(v) ? v : 0.0f; }

// Signed distance from p to the capsule at frame fraction t; outward normal and the capsule's velocity there.
static inline float capsuleSDF(constant Capsule& c, float t, float2 p, thread float2& n, thread float2& vc) {
    float2 a = mix(c.p0.xy, c.p1.xy, t), b = mix(c.p0.zw, c.p1.zw, t);
    float2 e = b - a;
    float ee = dot(e, e);
    float u = ee > 1e-6f ? clamp(dot(p - a, e) / ee, 0.0f, 1.0f) : 0.0f;
    float2 d = p - (a + e * u);
    float l = length(d);
    n = l > 1e-5f ? d / l : float2(0, -1);
    vc = mix(c.vel.xy, c.vel.zw, u);
    return l - c.shape.x;
}

static inline float hash11(uint n) {
    n = (n << 13U) ^ n;
    n = n * (n * n * 15731U + 789221U) + 1376312589U;
    return float(n & 0x7fffffffU) / float(0x7fffffff);
}

// --- seeding ------------------------------------------------------------------------------------------------------

// Positions laid out on the CPU (a pool packed as the water above compresses it, or a floating disc). S: count,
// scramble stride. The buffer order is a scramble of the layout order, so particles that run in the same SIMD group are
// far apart and do not all add to the same grid nodes at once.
kernel void seedParticles(device Particle* ps [[buffer(0)]], constant float4& S [[buffer(1)]],
                          device atomic_uint* counters [[buffer(2)]], device const float2* layout [[buffer(3)]],
                          uint id [[thread_position_in_grid]]) {
    if (id < 4) atomic_store_explicit(&counters[id], 0u, memory_order_relaxed);
    if (id >= uint(S.x)) return;
    uint L = uint((ulong(id) * ulong(S.y)) % ulong(S.x));
    Particle q;
    q.pos = layout[L];
    q.vel = 0; q.C = 0; q.owner = 0; q.pad = 0; q.pad2 = 0;
    ps[id] = q;
}

// Pouring: particles [first, first + n) appear in a thin sheet at the spout, moving down. S: first, n, spout x, spout y.
// T: spout width, speed, unused x2.
kernel void spawnParticles(device Particle* ps [[buffer(0)]], constant float4& S [[buffer(1)]], constant float4& T [[buffer(2)]],
                           uint id [[thread_position_in_grid]]) {
    if (id >= uint(S.y)) return;
    uint i = uint(S.x) + id;
    float u = (float(id % 48u) + hash11(i)) / 48.0f;
    float row = float(id / 48u);
    Particle q;
    q.pos = float2(S.z + (u - 0.5f) * T.x, S.w + row * 0.5f + hash11(i * 7u) * 0.2f);
    q.vel = float2(0, T.y); q.C = 0; q.owner = 0; q.pad = 0; q.pad2 = 0;
    ps[i] = q;
}

// R: reset counter 0, reset counter 1 (0/1)
kernel void prepCounters(device atomic_uint* counters [[buffer(0)]], constant float4& R [[buffer(1)]], uint id [[thread_position_in_grid]]) {
    if (id < 2 && R[id] > 0.5f) atomic_store_explicit(&counters[id], 0u, memory_order_relaxed);
}

// --- one substep -------------------------------------------------------------------------------------------------

kernel void clearGrid(device atomic_float* g [[buffer(0)]], constant SimParams& P [[buffer(1)]], uint id [[thread_position_in_grid]]) {
    uint n = uint(P.grid.x) * uint(P.grid.y) * 4u;
    if (id >= n) return;
    atomic_store_explicit(&g[id], 0.0f, memory_order_relaxed);
}

// Mass first, then (p2gStress) the APIC momentum and the stress impulse from the density each particle gathers from
// that grid in the same substep.
kernel void p2gMass(device const Particle* ps [[buffer(0)]], device atomic_float* g [[buffer(1)]], constant SimParams& P [[buffer(2)]],
                    uint id [[thread_position_in_grid]]) {
    if (id >= uint(P.grid.w)) return;
    float2 pos = ps[id].pos;
    if (!all(isfinite(pos))) return;
    int GW = int(P.grid.x);
    int2 base = int2(floor(pos - 0.5f));
    float2 fx = pos - float2(base);
    float2 w[3]; bspline(fx, w);
    // mass only: the momentum goes in with the stress (one add per component instead of two; the scatter's atomics
    // are most of a substep's cost)
    for (int i = 0; i < 3; i++) {
        for (int j = 0; j < 3; j++) {
            int k = ((base.y + j) * GW + (base.x + i)) * 4;
            atomic_fetch_add_explicit(&g[k], w[i].x * w[j].y, memory_order_relaxed);
        }
    }
}

kernel void p2gStress(device const Particle* ps [[buffer(0)]], device atomic_float* g [[buffer(1)]], constant SimParams& P [[buffer(2)]],
                      uint id [[thread_position_in_grid]]) {
    if (id >= uint(P.grid.w)) return;
    Particle q = ps[id];
    if (!all(isfinite(q.pos))) return;
    int GW = int(P.grid.x);
    int2 base = int2(floor(q.pos - 0.5f));
    float2 fx = q.pos - float2(base);
    float2 w[3]; bspline(fx, w);
    float density = 0;
    for (int i = 0; i < 3; i++) {
        for (int j = 0; j < 3; j++) {
            int k = ((base.y + j) * GW + (base.x + i)) * 4;
            density += w[i].x * w[j].y * atomic_load_explicit(&g[k], memory_order_relaxed);
        }
    }
    float rho0 = P.phys.w;
    // a particle's volume never counts as more than a little over its rest volume: near the free surface the grid
    // density is low only because the kernel is half empty, and 1 / density there made the viscous and bulk impulses
    // several times too large (unstable in thick mode, jitter at the surface)
    // ... and never as less than a little under it: with 1 / density a pile's push per particle fell as the pile
    // grew (the pressure is capped), so a pile of hundreds in one cell took seconds to spread again
    float vol = 1.0f / clamp(density, 0.75f * rho0, VOL_DENSITY_MAX * rho0);
    float ratio = min(max(density, 0.05f * rho0) / rho0, P.extra.w);
    float pr = P.phys.z * (pow(ratio, P.sub.w) - 1.0f);
    pr = max(pr, -P.phys2.y);
    float mu = P.phys2.x;
    float bulk = P.extra.x * (q.C.x + q.C.w);
    float s00 = -pr + mu * 2.0f * q.C.x + bulk, s11 = -pr + mu * 2.0f * q.C.w + bulk, s01 = mu * (q.C.y + q.C.z);
    float k4 = -vol * 4.0f * P.grid.z;
    for (int i = 0; i < 3; i++) {
        for (int j = 0; j < 3; j++) {
            float wm = w[i].x * w[j].y;
            float wt = wm * k4;
            float2 d = float2(i, j) - fx;
            // APIC momentum and the stress impulse, one add
            float2 f = wm * (q.vel + float2(q.C.x * d.x + q.C.y * d.y, q.C.z * d.x + q.C.w * d.y))
                     + wt * float2(s00 * d.x + s01 * d.y, s01 * d.x + s11 * d.y);
            int k = ((base.y + j) * GW + (base.x + i)) * 4;
            atomic_fetch_add_explicit(&g[k + 1], safe(f.x), memory_order_relaxed);
            atomic_fetch_add_explicit(&g[k + 2], safe(f.y), memory_order_relaxed);
        }
    }
}

kernel void updateGrid(device atomic_float* g [[buffer(0)]], device float2* gv [[buffer(1)]], constant SimParams& P [[buffer(2)]],
                       constant Capsule* caps [[buffer(3)]], device atomic_uint* counters [[buffer(4)]], uint id [[thread_position_in_grid]]) {
    int GW = int(P.grid.x), GH = int(P.grid.y);
    if (id >= uint(GW * GH)) return;
    int i = int(id) % GW, j = int(id) / GW;
    float m = atomic_load_explicit(&g[id * 4], memory_order_relaxed);
    float2 v = 0;
    if (m > 1e-5f) {
        v = float2(atomic_load_explicit(&g[id * 4 + 1], memory_order_relaxed),
                   atomic_load_explicit(&g[id * 4 + 2], memory_order_relaxed)) / m;
        if (!all(isfinite(v))) {
            // never expected (counted by the self-check): a sum that is not a number is dropped, not spread
            atomic_fetch_add_explicit(&counters[3], 1u, memory_order_relaxed);
            v = 0;
        }
        v += P.phys.xy * P.grid.z;
        // zero-g: a pull towards the centre (linear, capped), like the body's own gravity: it keeps the water one
        // round body and brings torn-off pieces back to merge
        float2 toC = P.pull.xy - float2(i, j);
        float2 acc = toC * P.pull.z;
        float al = length(acc);
        if (al > P.pull.w) acc *= P.pull.w / al;
        v += acc * P.grid.z;
        // drag only where the cell is full of water (sloshing dies down; spray and thrown water fly freely)
        v *= 1.0f / (1.0f + P.extra.y * P.grid.z * smoothstep(0.5f, 0.9f, m / P.phys.w));
        // Squeezed past what the pressure can push back (two hands closing on a slot of water, faster than it can
        // run out of the ends: ~1800 particles in one cell before this), the water leaks through the hand instead of
        // being compressed further. Never reached by water at rest: hydrostatic density at the floor is ~1.2 x rest.
        bool relief = m > P.extra.z * P.phys.w;
        int nc = inBox(P, float2(i, j)) && !nearWall(P, float2(i, j)) && !relief ? int(P.phys2.w) : 0;
        float2 p = float2(i, j);
        for (int c = 0; c < nc; c++) {
            float2 n, vc;
            float sd = capsuleSDF(caps[c], P.sub.y, p, n, vc);
            if (sd < 0.75f) {
                float2 rel = v - vc;
                float vn = dot(rel, n);
                if (vn < 0) {
                    // separate, and Coulomb friction: tangential slip reduced in proportion to how hard the water
                    // presses on the hand (a per-substep damping made the hand sticky: sheets of water hung from it)
                    rel -= n * vn;
                    float vt = length(rel);
                    if (vt > 1e-5f) rel *= max(0.0f, 1.0f - caps[c].shape.y * (-vn) / vt);
                    v = vc + rel;
                }
            }
        }
        if (i < 2 && v.x < 0) v.x = 0;
        if (i > GW - 3 && v.x > 0) v.x = 0;
        if (j < 2 && v.y < 0) v.y = 0;
        if (j > GH - 3 && v.y > 0) { v.y = 0; v.x *= 0.9f; }
    }
    gv[id] = v;
}

kernel void g2p(device Particle* ps [[buffer(0)]], device const float2* gv [[buffer(1)]], constant SimParams& P [[buffer(2)]],
                constant Capsule* caps [[buffer(3)]], device atomic_uint* counters [[buffer(4)]],
                device const float* g [[buffer(5)]], uint id [[thread_position_in_grid]]) {
    if (id >= uint(P.grid.w)) return;
    Particle q = ps[id];
    int GW = int(P.grid.x), GH = int(P.grid.y);
    float dt = P.grid.z;
    if (!all(isfinite(q.pos)) || !all(isfinite(q.vel)) || !all(isfinite(q.C))) {
        // never expected; counted, and the particle is put back safely
        atomic_fetch_add_explicit(&counters[2], 1u, memory_order_relaxed);
        q.pos = float2(2.5f + hash11(id) * float(GW - 6), float(GH) * 0.5f);
        q.vel = 0; q.C = 0; q.owner = 0;
        ps[id] = q;
        return;
    }
    int2 base = int2(floor(q.pos - 0.5f));
    float2 fx = q.pos - float2(base);
    float2 w[3]; bspline(fx, w);
    float2 v = 0;
    float4 B = 0;
    for (int i = 0; i < 3; i++) {
        for (int j = 0; j < 3; j++) {
            float wt = w[i].x * w[j].y;
            float2 d = float2(i, j) - fx;
            float2 gvv = gv[(base.y + j) * GW + (base.x + i)];
            v += wt * gvv;
            B += wt * float4(gvv.x * d.x, gvv.x * d.y, gvv.y * d.x, gvv.y * d.y);
        }
    }
    q.C = B * 4.0f;

    // pinch: capture near the attractor, hold, release (thrown with what it carries) or drop. Ownership carries the
    // pinch's generation: water held by an earlier pinch of the same slot is let go even if the slot was given to another
    // pinch before any frame with the slot free reached the GPU (it would otherwise fly to the new hand).
    if (q.owner != 0) {
        uint s = (q.owner - 1u) & 1u, gen = (q.owner - 1u) >> 1;
        bool current = P.att[s].z > 0.5f && gen == uint(P.attv[s].z);
        if (!current) {
            q.owner = 0;
            // the water of the generation the GPU held ends as that generation's release said (attv.w: that generation
            // x 2 + 1 if dropped); there is no other generation whose water can be on the GPU
            uint resident = uint(P.attv[s].w);
            if (resident != 0u && (resident >> 1) == gen && (resident & 1u) != 0u) { v *= 0.12f; q.C = 0; }
        }
    }
    for (int s = 0; s < 2; s++) {
        uint me = 1u + ((uint(P.attv[s].z) << 1) | uint(s));
        if (q.owner == 0 && P.att[s].z > 0.5f && P.att[s].w > 0 && distance(q.pos, P.att[s].xy) < P.att[s].w) {
            if (atomic_load_explicit(&counters[s], memory_order_relaxed) < uint(P.misc.z)) {
                uint n = atomic_fetch_add_explicit(&counters[s], 1u, memory_order_relaxed);
                if (n < uint(P.misc.z)) q.owner = me;
            }
        }
        if (q.owner == me) {
            float2 dd = P.att[s].xy - q.pos;
            float k = P.misc.x, c = P.misc.y;
            // a spring to the pinch point, damped towards the pinch's own velocity (implicit in the damping)
            v = (v + dt * (k * dd + c * P.attv[s].xy)) / (1.0f + dt * c);
        }
    }

    float maxV = P.phys2.z;
    float sp = length(v);
    if (sp > maxV) v *= maxV / sp;
    q.pos += v * dt;

    // Particles put back by a capsule or a wall land a tiny, per-particle distance inside: otherwise several land on the
    // same point (a corner), get identical grid weights and velocities, and can never separate again (a pile that
    // pressure cannot undo; measured before: 103 particles in one cell long after the push).
    float jit = hash11(id * 3u + 11u);
    // hands: pushed out of the nearest capsule (end of this substep), but only to a point that is inside the tank and
    // outside every capsule. Pushing into a wall (the wrist sits at the floor) or from one capsule into the next (a
    // closing pocket) made particles ping-pong into piles of thousands per cell that later burst; such a particle
    // stays where it is and only stops moving inwards, and pressure does the rest.
    float lo = 2.0f, hx = float(GW) - 3.0f, hy = float(GH) - 3.0f;
    // Never put back INTO packed water: a target whose grid node is past the relief density (extra.z x rest) is
    // refused, and the next way out is tried. (Before review 09 a particle standing in packed water was not put back
    // at all: up to ~10,000 particles stayed inside two crossing hands for a frame or two. Putting every one back
    // regardless fed the pocket between the hands: 1,100 in one cell.)
    float packedMass = P.extra.z * P.phys.w;
    auto packedAt = [&](float2 t) {
        int ti = clamp(int(t.x + 0.5f), 0, int(P.grid.x) - 1), tj = clamp(int(t.y + 0.5f), 0, int(P.grid.y) - 1);
        return g[(tj * int(P.grid.x) + ti) * 4] > packedMass;
    };
    if (q.owner == 0 && inBox(P, q.pos) && !nearWall(P, q.pos)) {
        int nc = int(P.phys2.w);
        float best = 0; float2 bn = 0, bvc = 0;
        for (int c = 0; c < nc; c++) {
            float2 n, vc;
            float sd = capsuleSDF(caps[c], P.sub.y, q.pos, n, vc);
            if (sd < best) { best = sd; bn = n; bvc = vc; }
        }
        if (best < 0) {
            // out of the union, not just the nearest capsule: fingers that touch make pockets where the nearest
            // way out lands in the next finger (piles of ~1000 per cell when two such hands crossed). Up to four
            // pushes, each out of the deepest capsule at the current point; kept only if it ends free and in the tank.
            float2 target = q.pos + bn * (-best + 0.02f + 0.1f * jit);
            bool ok = false;
            for (int it = 0; it < 4; it++) {
                if (!(target.x >= lo && target.x <= hx && target.y >= lo && target.y <= hy)) break;
                float deep = 0; float2 dn = 0;
                for (int c = 0; c < nc; c++) {
                    float2 n, vc;
                    float sd = capsuleSDF(caps[c], P.sub.y, target, n, vc);
                    if (sd < deep) { deep = sd; dn = n; }
                }
                if (deep >= -0.01f) { ok = !packedAt(target); break; }
                target += dn * (-deep + 0.02f + 0.1f * jit);
            }
            // still stuck (overlapping hands, an arm that leaves the tank): the nearest free point in the tank on a
            // ring search, 16 directions at growing distances. Only stuck particles pay for it.
            if (!ok) {
                float base = 6.2831853f * jit;
                for (int ring = 1; !ok && ring <= 12; ring++) {
                    float d = -best + 1.5f * float(ring);
                    for (int k = 0; !ok && k < 16; k++) {
                        float a = base + 0.39269908f * float(k);
                        float2 c2 = q.pos + d * float2(cos(a), sin(a));
                        if (!(c2.x >= lo && c2.x <= hx && c2.y >= lo && c2.y <= hy)) continue;
                        bool freeHere = true;
                        for (int c = 0; freeHere && c < nc; c++) {
                            float2 n, vc;
                            if (capsuleSDF(caps[c], P.sub.y, c2, n, vc) < 0.02f) freeHere = false;
                        }
                        if (freeHere && !packedAt(c2)) { target = c2; ok = true; }
                    }
                }
            }
            if (ok) q.pos = target;
            float vn = dot(v - bvc, bn);
            if (vn < 0) v -= bn * vn;
            sp = length(v);
            if (sp > maxV) v *= maxV / sp;
        }
    }

    // the tank
    float jx = 0.1f * jit, jy = 0.1f * hash11(id * 5u + 3u);
    if (q.pos.x < lo) { q.pos.x = lo + jx; v.x = max(v.x, 0.0f); }
    if (q.pos.x > hx) { q.pos.x = hx - jx; v.x = min(v.x, 0.0f); }
    if (q.pos.y < lo) { q.pos.y = lo + jy; v.y = max(v.y, 0.0f); }
    if (q.pos.y > hy) { q.pos.y = hy - jy; v.y = min(v.y, 0.0f); }
    q.vel = v;
    ps[id] = q;
}

// For each grid column, top to bottom: how much water is above each cell (cells), and the cell's density / rest.
kernel void columns(device atomic_float* g [[buffer(0)]], constant SimParams& P [[buffer(1)]],
                    texture2d<float, access::write> out [[texture(0)]], uint i [[thread_position_in_grid]]) {
    int GW = int(P.grid.x), GH = int(P.grid.y);
    if (int(i) >= GW) return;
    float acc = 0;
    for (int j = 0; j < GH; j++) {
        float m = atomic_load_explicit(&g[(j * GW + int(i)) * 4], memory_order_relaxed) / P.phys.w;
        out.write(float4(acc, m, 0, 0), uint2(i, uint(j)));
        acc += smoothstep(0.25f, 0.65f, m);
    }
}

// --- drawing -----------------------------------------------------------------------------------------------------

struct SplatOut {
    float4 pos [[position]];
    float size [[point_size]];
    float speed;
    float owned;
};

// S[0]: GW, GH, point size (pixels of the field texture), speed scale. S[1]: margin (cells of grid outside the canvas)
vertex SplatOut splatVertex(device const Particle* ps [[buffer(0)]], constant float4* S [[buffer(1)]], uint vid [[vertex_id]]) {
    Particle q = ps[vid];
    SplatOut o;
    float m = S[1].x;
    float2 uv = (q.pos - m) / (S[0].xy - 2 * m);
    o.pos = float4(uv.x * 2 - 1, 1 - uv.y * 2, 0, 1);
    o.size = S[0].z;
    o.speed = length(q.vel) * S[0].w;
    o.owned = q.owner > 0 ? 1.0f : 0.0f;
    return o;
}

fragment float4 splatFragment(SplatOut in [[stage_in]], float2 pc [[point_coord]]) {
    float2 d = pc * 2 - 1;
    float r2 = dot(d, d);
    if (r2 >= 1) discard_fragment();
    float w = (exp(-3.0f * r2) - 0.0498f) * 1.0524f;
    return float4(w, w * in.speed, w * in.owned, 0);
}

struct FullOut { float4 pos [[position]]; float2 uv; };

vertex FullOut waterFullscreen(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    FullOut o;
    o.pos = float4(p * 2 - 1, 0, 1);
    o.uv = float2(p.x, 1 - p.y);
    return o;
}

fragment float4 blurFragment(FullOut in [[stage_in]], texture2d<float> src [[texture(0)]], constant float2& dir [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    const float w[5] = { 0.227027f, 0.1945946f, 0.1216216f, 0.054054f, 0.016216f };
    float4 c = src.sample(s, in.uv) * w[0];
    for (int i = 1; i < 5; i++) {
        c += src.sample(s, in.uv + dir * float(i)) * w[i];
        c += src.sample(s, in.uv - dir * float(i)) * w[i];
    }
    return c;
}

struct Look {
    float4 view;     // canvas width, height (points), GW, GH
    float4 field;    // texel u, texel v of the field, density normalisation, time
    float4 shallow;  // palette: lit water
    float4 deep;     // palette: deep water
    float4 light;    // palette: highlights, meniscus, caustics
    float4 shade;    // refraction strength, specular strength, foam speed lo, foam speed hi (cells/s)
    float4 misc;     // capsule count, ghost-hand strength, caustic strength, opacity
    float4 box;      // bounding box of the capsules (grid units): x0, y0, x1, y1
    float4 frame;    // margin (cells of grid outside the canvas on every side), unused x3
};

static float3 backWall(float2 uv, constant Look& L) {
    float2 pt = uv * L.view.xy;
    float3 c = mix(float3(0.030, 0.036, 0.050), float3(0.008, 0.009, 0.014), clamp(uv.y, 0.0f, 1.0f));
    float2 d = (uv - float2(0.5f, -0.2f)) * float2(0.9f, 1.3f);
    c += L.light.rgb * 0.06f * exp(-dot(d, d) * 2.5f);
    // a fine lattice on the back of the tank (what the water bends)
    float2 gl = abs(fract(pt / 36.0f + 0.5f) - 0.5f) * 36.0f;
    float line = 1.0f - smoothstep(0.2f, 1.1f, min(gl.x, gl.y));
    float2 gd = abs(fract(pt / 180.0f + 0.5f) - 0.5f) * 180.0f;
    float major = 1.0f - smoothstep(0.3f, 1.4f, min(gd.x, gd.y));
    c += float3(0.030, 0.036, 0.046) * line + float3(0.035, 0.042, 0.055) * major;
    float2 v = uv - 0.5f;
    c *= 1.0f - dot(v, v) * 0.7f;
    return c;
}

// Distance (points) from this pixel to the hand as the water sees it (the union of the uploaded capsules); 1e9 when
// there is no hand nearby. `L.misc.x` is the number of capsules actually uploaded.
static float handDistance(float2 uv, constant Look& L, constant Capsule* caps) {
    int nc = int(L.misc.x);
    float m = L.frame.x;
    float2 gp = m + uv * (L.view.zw - 2 * m);
    if (nc <= 0 || gp.x < L.box.x || gp.y < L.box.y || gp.x > L.box.z || gp.y > L.box.w) return 1e9f;
    float sd = 1e9f;
    float2 n, vc;
    for (int k = 0; k < nc; k++) sd = min(sd, capsuleSDF(caps[k], 1.0f, gp, n, vc));
    return sd * L.view.x / (L.view.z - 2 * m);
}

// The hand drawn into the scene behind the water: a dark silhouette with a faint lit edge.
static float3 withHand(float3 c, float sdPt, constant Look& L) {
    float fill = 1.0f - smoothstep(-1.0f, 1.0f, sdPt);
    float edge = exp(-abs(sdPt) * 0.5f);
    return mix(c, float3(0.075, 0.080, 0.092), fill * L.misc.y) + L.light.rgb * edge * 0.16f * L.misc.y;
}

static float caustic(float2 p, float t) {
    float v = 0;
    float2 q = p;
    for (int k = 0; k < 3; k++) {
        q += float2(sin(q.y * 1.7f + t * 0.9f + float(k)), cos(q.x * 1.3f - t * 0.7f + 2.0f * float(k))) * 0.55f;
        v += abs(sin(q.x + q.y * 0.6f + t * 0.4f));
    }
    v /= 3.0f;
    return pow(saturate(1.0f - v), 7.0f);
}

fragment float4 compositeFragment(FullOut in [[stage_in]], texture2d<float> field [[texture(0)]], texture2d<float> cols [[texture(1)]],
                                  constant Look& L [[buffer(0)]], constant Capsule* caps [[buffer(1)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;
    float norm = L.field.z;
    float4 f = field.sample(s, uv);
    float dn = f.r * norm;
    float2 tx = L.field.xy * 2.5f;
    float gx = (field.sample(s, uv + float2(tx.x, 0)).r - field.sample(s, uv - float2(tx.x, 0)).r) * norm;
    float gy = (field.sample(s, uv + float2(0, tx.y)).r - field.sample(s, uv - float2(0, tx.y)).r) * norm;
    float2 grad = float2(gx, gy);
    float a = smoothstep(0.20f, 0.42f, dn);
    float hand = handDistance(uv, L, caps);
    // where the hand touches water its edge is wet: a thin lit rim (the hand reads as present, not as a hole)
    float wet = exp(-abs(hand) * 0.35f) * smoothstep(0.12f, 0.5f, dn) * L.misc.y;
    if (a < 0.002f) return float4(withHand(backWall(uv, L), hand, L) + L.light.rgb * wet * 0.4f, 1);
    float3 bg = a < 0.998f ? withHand(backWall(uv, L), hand, L) : float3(0);
    // the surface is where the field falls off: shading from the gradient only there (the bulk's own density
    // ripples would otherwise glitter)
    float edgeW = 1.0f - smoothstep(0.55f, 1.15f, dn);
    float3 nrm = normalize(float3(-grad * 5.0f * edgeW, 1.0f));
    float2 off = -grad * L.shade.x * smoothstep(0.2f, 1.0f, dn) * (0.3f + 0.7f * edgeW);
    float3 seen = withHand(backWall(uv + off, L), hand, L);

    // water above (cells), averaged over a few neighbouring columns (each column on its own shows as vertical bands)
    float2 cuv = (L.frame.x + uv * (L.view.zw - 2 * L.frame.x)) / L.view.zw;
    float cdx = 1.0f / L.view.z;
    float above = cols.sample(s, cuv).r * 0.28f
                + (cols.sample(s, cuv + float2(1.5f * cdx, 0)).r + cols.sample(s, cuv - float2(1.5f * cdx, 0)).r) * 0.22f
                + (cols.sample(s, cuv + float2(3.5f * cdx, 0)).r + cols.sample(s, cuv - float2(3.5f * cdx, 0)).r) * 0.14f;
    float depth = above / (L.view.w - 2 * L.frame.x);      // as a fraction of the tank's height
    float dep = 1.0f - exp(-depth * 4.0f);
    float3 body = mix(L.shallow.rgb, L.deep.rgb, dep);
    // what is behind, tinted by the water, over the water's own colour (deeper: more colour, less background)
    float3 water = seen * mix(L.shallow.rgb * 1.6f, float3(0.5f), 0.4f) * (1.0f - dep * 0.8f) + body * L.misc.w;
    // caustics: bright near the surface, fading with depth
    float2 cp = uv * L.view.xy / 70.0f;
    float cs = caustic(cp, L.field.w * 0.9f) + 0.5f * caustic(cp * 1.9f + 3.1f, L.field.w * 1.3f);
    water += L.light.rgb * cs * L.misc.z * exp(-depth * 7.0f) * smoothstep(0.4f, 0.9f, dn);
    // a pinched ball glows a little
    float own = f.b / max(f.r, 1e-4f);
    water += L.light.rgb * own * 0.10f;

    // light from the top left, seen head-on
    float3 ldir = normalize(float3(-0.35f, -0.65f, 0.68f));
    float3 h = normalize(ldir + float3(0, 0, 1));
    float spec = pow(saturate(dot(nrm, h)), 60.0f) * L.shade.y;
    float fres = pow(1.0f - saturate(nrm.z), 2.0f);
    // the meniscus: a thin bright line where the surface crosses
    float rim = smoothstep(0.18f, 0.30f, dn) * (1.0f - smoothstep(0.30f, 0.55f, dn));
    // foam: fast water, more where it is thin (spray)
    float spd = f.g / max(f.r, 1e-4f);
    float foam = smoothstep(L.shade.z, L.shade.w, spd) * (0.35f + 0.65f * (1.0f - smoothstep(0.5f, 1.1f, dn)));

    float3 col = mix(bg, water, a);
    col += L.light.rgb * (spec + fres * 0.35f) * a;
    col += L.light.rgb * rim * 0.55f;
    col = mix(col, float3(0.92f, 0.96f, 1.0f), foam * 0.55f * a);
    col += L.light.rgb * wet * 0.4f;
    return float4(col, 1);
}
"""#
}
