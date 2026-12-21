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
    float4 colour1;    // (Foraxx mode: one-hot selectors, so the sum is the stretched hydrogen-alpha, oxygen, sulfur)
    float4 colour2;
    float4 mode;       // x: 1 for Foraxx; y: 1 when sulfur is on (three-line form). Zero: matrix mode.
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
    if (u.mode.x > 0.5) {
        // Foraxx (published PixelMath formula; CPU twin EmissionMixing.foraxx): rgb holds H, O, S here.
        float h = min(rgb.x, 1.0), o = min(rgb.y, 1.0), sII = min(rgb.z, 1.0);
        float p = pow(max(o, 1e-6), 1.0 - o);
        float oh = o * h;
        float q = pow(max(oh, 1e-6), 1.0 - oh);
        float red = u.mode.y > 0.5 ? p * sII + (1.0 - p) * h : h;
        rgb = float3(red, q * h + (1.0 - q) * o, o);
    }
    return float4(min(rgb, float3(1.0)), 1.0);
}

// Photo and dust (Phase E): CDS colour tiles (rgba8, display-encoded) on the same tile meshes. The CPU twin of
// the dust arithmetic is ImageDisplay in PlannerCore.
struct ImageUniforms {
    float4 params;     // x: opacity; dust: y black, z white, w gamma (on the tile's brightness)
    float4 tint;       // dust colour (rgb)
    float4 weights;    // brightness weights for the dust tile's rgb
};

// The photo goes down first, at its opacity, over the black sky.
fragment float4 photoFragment(TileOut in [[stage_in]],
                              texture2d<float> tex [[texture(0)]],
                              sampler s [[sampler(0)]],
                              constant ImageUniforms& u [[buffer(0)]]) {
    float3 rgb = tex.sample(s, in.uv).rgb;
    return float4(rgb * u.params.x, 1.0);
}

// Dust: a tinted glow from the Planck colour's brightness, premultiplied, over the photo.
fragment float4 dustFragment(TileOut in [[stage_in]],
                             texture2d<float> tex [[texture(0)]],
                             sampler s [[sampler(0)]],
                             constant ImageUniforms& u [[buffer(0)]]) {
    float l = dot(tex.sample(s, in.uv).rgb, u.weights.rgb);
    float x = clamp((l - u.params.y) / (u.params.z - u.params.y), 0.0, 1.0);
    float a = pow(x, u.params.w) * u.params.x;
    return float4(u.tint.rgb * a, a);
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

// Orientation overlay (horizon mode work, build after 144): ground below the horizon, your horizon profile, the
// horizon line, the meridian and the two grids, all per pixel from one full-screen triangle. Every line is an
// angular distance on the sky turned into device pixels with the stereographic scale at that pixel.
struct OverlayUniforms {
    float4 viewToHorizon0;  // rows of (view → horizon frame: x north, y west, z zenith)
    float4 viewToHorizon1;
    float4 viewToHorizon2;
    float4 viewToJ20000;    // rows of (view → J2000)
    float4 viewToJ20001;
    float4 viewToJ20002;
    float4 screen;          // x, y: view size in points; z: points per stereographic radian; w: device pixels per point
    float4 steps;           // grid steps in radians: altitude, azimuth, declination, right ascension
    float4 flags;           // 1 = on: x ground and horizon, y meridian, z alt-az grid, w equatorial grid
};

struct OverlayOut {
    float4 position [[position]];
};

vertex OverlayOut overlayVertex(uint vid [[vertex_id]]) {
    // One triangle that covers the screen.
    float2 p = float2((vid << 1) & 2, vid & 2);
    OverlayOut out;
    out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

// Coverage of a line `width` device pixels wide at `d` device pixels from it (one-pixel soft edge).
static float lineCover(float d, float width) {
    return clamp(width * 0.5 + 0.5 - d, 0.0, 1.0);
}

// Distance (radians) to the nearest circle of constant latitude, and to the nearest great circle of constant
// longitude, for grid steps in radians. Fine longitude lines stop 10° from the pole, where they crowd.
static float2 gridDistance(float lat, float lon, float latStep, float lonStep) {
    float dLat = abs(lat - round(lat / latStep) * latStep);
    float dLon = lon - round(lon / lonStep) * lonStep;
    float across = asin(min(1.0, abs(sin(dLon)) * cos(lat)));
    float major = M_PI_F / 12.0;   // 15°: right ascension hours and the coarsest steps
    bool fine = abs(fmod(abs(round(lon / lonStep) * lonStep) + 1e-5, major)) > 2e-5;
    if (fine && abs(lat) > 1.396) { across = 10.0; }
    return float2(dLat, across);
}

static void over(thread float4& acc, float3 colour, float alpha) {
    acc.rgb = colour * alpha + acc.rgb * (1.0 - alpha);
    acc.a = alpha + acc.a * (1.0 - alpha);
}

fragment float4 overlayFragment(OverlayOut in [[stage_in]],
                                constant OverlayUniforms& u [[buffer(0)]],
                                constant float* horizon [[buffer(1)]]) {
    float dpp = u.screen.w;
    float k = u.screen.z;
    float2 pt = in.position.xy / dpp;
    float2 p = float2(pt.x - u.screen.x * 0.5, u.screen.y * 0.5 - pt.y) / k;
    float r2 = dot(p, p);
    float3 v = float3(4.0 * p.x, 4.0 * p.y, 4.0 - r2) / (4.0 + r2);
    // Radians across one device pixel here.
    float perPixel = (1.0 + v.z) / (2.0 * k * dpp);

    float3 h = float3(dot(u.viewToHorizon0.xyz, v), dot(u.viewToHorizon1.xyz, v), dot(u.viewToHorizon2.xyz, v));
    float alt = asin(clamp(h.z, -1.0, 1.0));
    float az = atan2(-h.y, h.x);
    if (az < 0.0) { az += 2.0 * M_PI_F; }

    float4 acc = float4(0.0);
    // Your horizon profile, interpolated per degree (altitudes in radians).
    float azDeg = az * 180.0 / M_PI_F;
    int i0 = int(floor(azDeg)) % 360;
    float profile = mix(horizon[i0], horizon[(i0 + 1) % 360], fract(azDeg));

    if (u.flags.x > 0.5) {
        if (alt < 0.0) {
            over(acc, float3(0.07, 0.09, 0.05), 0.86);
        } else if (alt < profile) {
            over(acc, float3(0.16, 0.12, 0.05), 0.42);
        }
    }
    if (u.flags.w > 0.5) {
        float3 j = float3(dot(u.viewToJ20000.xyz, v), dot(u.viewToJ20001.xyz, v), dot(u.viewToJ20002.xyz, v));
        float dec = asin(clamp(j.z, -1.0, 1.0));
        float ra = atan2(j.y, j.x);
        float2 d = gridDistance(dec, ra, u.steps.z, u.steps.w) / perPixel;
        float c = max(lineCover(d.x, 1.0), lineCover(d.y, 1.0));
        over(acc, float3(0.35, 0.6, 1.0), 0.45 * c);
    }
    if (u.flags.z > 0.5) {
        float2 d = gridDistance(alt, az, u.steps.x, u.steps.y) / perPixel;
        float c = max(lineCover(d.x, 1.0), lineCover(d.y, 1.0));
        over(acc, float3(0.55, 0.9, 0.55), 0.45 * c);
    }
    if (u.flags.y > 0.5) {
        // The meridian: the great circle through north, the zenith and south (horizon y = 0).
        float d = asin(clamp(abs(h.y), 0.0, 1.0)) / perPixel;
        over(acc, float3(1.0, 0.72, 0.25), 0.8 * lineCover(d, 1.5));
    }
    if (u.flags.x > 0.5) {
        // The profile line where it stands above the true horizon, then the horizon itself.
        // Vertical distance stands in for the true one (the profile is gentle between its 10° points).
        float dp = abs(alt - profile) / perPixel;
        if (profile > 0.001) { over(acc, float3(1.0, 0.55, 0.2), 0.75 * lineCover(dp, 1.5)); }
        float d0 = abs(alt) / perPixel;
        over(acc, float3(0.45, 0.95, 0.45), 0.95 * lineCover(d0, 2.0));
    }
    return acc;
}
