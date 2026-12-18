// Sky map shaders (Phase B). The CPU twin of every step here is in PlannerCore Sky/ and is unit-tested:
// view matrix and stereographic in SkyProjection.swift, the 8-bit curve in EmissionCurve.swift.
#include <metal_stdlib>
using namespace metal;

// Uniform layouts use float4 only, so Swift and MSL agree without padding rules.
struct FrameUniforms {
    float4 right;      // view matrix rows: screen right, screen up, toward the centre (J2000 → view)
    float4 up;
    float4 forward;
    float4 scale;      // xy: NDC per stereographic radian (2·k/width, 2·k/height); z: device pixels per point
};

struct TileVertex {
    float4 position;   // J2000 unit vector (w unused)
    float2 uv;         // tile texture coordinate (u across columns, v down rows)
    float2 pad;
};

struct TileUniforms {
    float4 rect;       // xy: offset, z: scale — uv in the drawn texture = (offset + uv) × scale (ancestor fallback)
};

struct EmissionUniforms {
    float4 knee;       // per line (hydrogen-alpha, oxygen, sulfur): the curve's knee in rayleighs
    float4 asinhTop;   // asinh(top / knee) per line
    float4 baseSpan;   // x: base code, y: span
    float4 black;      // display stretch per line, rayleighs
    float4 white;
    float4 soft;
    float4 colour0;    // palette columns: the colour each line adds (rgb), w = 1 when the line is on
    float4 colour1;
    float4 colour2;
};

struct TileOut {
    float4 position [[position]];
    float2 uv;
};

static float3 toView(constant FrameUniforms& f, float3 v) {
    return float3(dot(f.right.xyz, v), dot(f.up.xyz, v), dot(f.forward.xyz, v));
}

static float2 stereographic(float3 w) {
    float d = max(1.0 + w.z, 1e-4);
    return w.xy * (2.0 / d);
}

vertex TileOut tileVertex(uint vid [[vertex_id]],
                          const device TileVertex* verts [[buffer(0)]],
                          constant FrameUniforms& frame [[buffer(1)]],
                          constant TileUniforms& tile [[buffer(2)]]) {
    TileOut out;
    float3 w = toView(frame, verts[vid].position.xyz);
    out.position = float4(stereographic(w) * frame.scale.xy, 0.0, 1.0);
    out.uv = (tile.rect.xy + verts[vid].uv) * tile.rect.z;
    return out;
}

static float rayleighs(float code, float knee, float asinhTop, float base, float span) {
    return knee * sinh((code - base) * asinhTop / span);
}

fragment float4 emissionFragment(TileOut in [[stage_in]],
                                 texture2d_array<float> tex [[texture(0)]],
                                 sampler s [[sampler(0)]],
                                 constant EmissionUniforms& u [[buffer(0)]]) {
    float3 v = float3(0.0);
    for (uint i = 0; i < 3; i++) {
        float code = tex.sample(s, in.uv, i).r * 255.0;
        // Code 0 is "no data"; linear filtering blends it with neighbours, so fade below the curve's floor.
        float r = rayleighs(code, u.knee[i], u.asinhTop[i], u.baseSpan.x, u.baseSpan.y);
        float present = smoothstep(0.5, 4.0, code);
        float x = max(r - u.black[i], 0.0) / u.soft[i];
        float top = (u.white[i] - u.black[i]) / u.soft[i];
        v[i] = clamp(asinh(x) / asinh(top), 0.0, 1.0) * present;
    }
    float3 rgb = u.colour0.rgb * v.x * u.colour0.w + u.colour1.rgb * v.y * u.colour1.w + u.colour2.rgb * v.z * u.colour2.w;
    return float4(min(rgb, float3(1.0)), 1.0);
}

// Stars: one point per star, brightest first; the CPU draws the first N for the zoom.
struct StarVertex {
    float4 position;   // J2000 unit vector, w = magnitude
    float4 colour;     // rgb from B−V, w unused
};

struct StarUniforms {
    float4 params;     // x: limiting magnitude, y: point size scale (device pixels per point), z: brightness
};

struct StarOut {
    float4 position [[position]];
    float size [[point_size]];
    float4 colour;
};

vertex StarOut starVertex(uint vid [[vertex_id]],
                          const device StarVertex* stars [[buffer(0)]],
                          constant FrameUniforms& frame [[buffer(1)]],
                          constant StarUniforms& u [[buffer(2)]]) {
    StarOut out;
    float3 w = toView(frame, stars[vid].position.xyz);
    float mag = stars[vid].position.w;
    float limit = u.params.x;
    // Radius in points: StarCatalog.radius (0.6 + 0.55 per magnitude above the limit, at most 6).
    float radius = min(6.0, 0.6 + 0.55 * max(0.0, limit - mag));
    float fade = clamp((limit - mag) / 1.5 + 0.35, 0.0, 1.0);
    out.position = w.z < -0.5 ? float4(2.0, 2.0, 0.0, 1.0) : float4(stereographic(w) * frame.scale.xy, 0.0, 1.0);
    out.size = max(1.0, 2.0 * radius * u.params.y);
    out.colour = float4(stars[vid].colour.rgb * fade * u.params.z, 1.0);
    return out;
}

fragment float4 starFragment(StarOut in [[stage_in]], float2 pc [[point_coord]]) {
    float2 d = pc * 2.0 - 1.0;
    float r2 = dot(d, d);
    float a = exp(-3.0 * r2) * step(r2, 1.0);
    return float4(in.colour.rgb * a, a);
}
