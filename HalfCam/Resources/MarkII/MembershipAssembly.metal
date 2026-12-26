#include <metal_stdlib>
using namespace metal;
constant float PI = 3.14159265;
float2 rot(float2 p, float a) { return float2(p.x * cos(a) - p.y * sin(a), p.x * sin(a) + p.y * cos(a)); }
float sq(float x) { return x * x; }
float bell(float x, float w) { return exp(-sq(x / w)); }
float s(float a, float b, float t) { return smoothstep(a, b, t); }
float hash(float2 p) {
    float3 p3 = fract(p.xyx * float3(.1031, .103, .0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}
float box(float3 p, float3 b, float r) {
    float3 q = abs(p) - b + r;
    return length(max(q, 0.)) + min(max(max(q.x, q.y), q.z), 0.) - r;
}
float cyl(float3 p, float r, float h, float b) {
    float2 d = abs(float2(length(p.xy), p.z)) - float2(r, h) + b;
    return min(max(d.x, d.y), 0.) + length(max(d, 0.)) - b;
}
void merge(thread float2 &res, float d, float m) {
    if (d < res.x)
        res = float2(d, m);
}
struct Motion {
    float z, screw, angle;
};
// Signed distance and material ID. Positive Z faces the viewer.
// 1 top cap, 2 leather, 3 recess, 4 steel, 5 knurling,
// 6 trim, 7 engraved face, 8 screw or chrome, 9 lamp.
float2 scene(float3 p, Motion a) {
    float2 r = float2(box(p - float3(0, .20, -1.58), float3(6.85, 1.66, 1.58), .16), 1);
    merge(r, box(p - float3(0, -5.27, -1.67), float3(6.82, 3.79, 1.61), .17), 2);
    merge(r, box(p - float3(0, -1.51, -1.7), float3(6.83, .055, 1.68), .03), 3);
    merge(r, box(p - float3(0, 1.88, -1.73), float3(6.67, .055, 1.42), .045), 4);
    float3 dial = p - float3(4.77, 2.30, -1.47);
    merge(r, cyl(dial.xzy, 1.36, .35, .095), 5);
    merge(r, cyl(dial.xzy, 1.29, .38, .04), 4);
    merge(r, cyl((p - float3(-5.06, 2.07, -1.48)).xzy, .94, .175, .055), 4);
    merge(r, cyl((p - float3(-5.06, 2.26, -1.48)).xzy, .72, .065, .028), 1);
    merge(r, box(p - float3(0, 2.035, -1.6), float3(1.05, .115, .88), .065), 4);
    merge(r, box(p - float3(0, 2.14, -1.6), float3(.92, .078, .86), .045), 1);
    float3 q = p - float3(0, .19, 0);
    merge(r, box(q - float3(0, 0, .02), float3(3.935, 1.01, .095), .08), 3);
    float3 v = q - float3(0, 0, a.z);
    merge(r, box(v, float3(3.83, .93, .136), .112), 6);
    merge(r, box(v - float3(0, 0, .106), float3(3.752, .852, .055), .047), 7);
    float3 k = float3(abs(v.x) - 3.29, v.y, v.z);
    if (abs(k.x) < 1.5) {
        merge(r, cyl(k - float3(0, 0, .161), .309, .024, .012), 3);
        merge(r, cyl(k - float3(0, 0, .184), .279, .024, .012), 6);
        float3 sc = k - float3(0, 0, .218 + a.screw);
        sc.xy = rot(sc.xy, a.angle * sign(v.x) + .27);
        float d = cyl(sc, .245, .083, .039);
        d = max(d, -box(sc - float3(0, 0, .094), float3(.292, .033, .066), .01));
        merge(r, d, 8);
        merge(r, cyl(k - float3(0, 0, .17 + a.screw * .5), .13, .055 + a.screw * .5, .015), 4);
    }
    float3 b = float3(abs(q.x) - 5.20, q.y, q.z);
    merge(r, cyl(b - float3(0, 0, .07), .892, .146, .059), 3);
    merge(r, cyl(b - float3(0, 0, .21), .842, .139, .047), 8);
    merge(r, cyl(b - float3(0, 0, .286), .766, .134, .085), 4);
    if (q.x < 0) {
        merge(r, box(b - float3(0, .0, .496), float3(.171, .518, .105), .098), 8);
        merge(r, cyl(b - float3(0, -.395, .632), .194, .117, .054), 8);
        merge(r, cyl(b - float3(0, -.395, .748), .091, .011, .008), 4);
    } else {
        merge(r, cyl(b - float3(0, 0, .414), .579, .069, .042), 9);
    }
    return r;
}
float3 norm(float3 p, Motion a) {
    float2 e = float2(.002, 0);
    return normalize(float3(scene(p + e.xyy, a).x - scene(p - e.xyy, a).x,
                            scene(p + e.yxy, a).x - scene(p - e.yxy, a).x,
                            scene(p + e.yyx, a).x - scene(p - e.yyx, a).x));
}
float3 studioLight(float3 r, float sw, float rough) {
    float3 g = float3(1, .70, .39), c = float3(.73, .84, 1.);
    float3 l = .025 + .045 * saturate(r.y);
    l += g * (.19 * bell(r.x + .6, .48) + 1.86 * bell(r.x + .77, .048 + rough * .07)) * s(.0, .68, r.z + .45);
    l += c * (.55 * bell(r.x - .72, .12) + 1.35 * bell(r.x - .88, .021));
    l += g * (1.24 * bell(r.y - .72, .14) + 3.4 * bell(r.y - .55, .023 + rough * .025));
    l += c * .45 * bell(r.y + .43, .08);
    l += g * 1.45 * bell(r.x + .26 * r.y - sw, .06 + .18 * rough);
    return l;
}
kernel void membershipAssembly(texture2d<float, access::write> out [[texture(0)]],
                               texture2d<float> face [[texture(1)]], texture2d<float> leather [[texture(2)]],
                               texture2d<float> brush [[texture(3)]], constant float4 &params [[buffer(0)]],
                               uint2 id [[thread_position_in_grid]]) {
    const float t = params.x;
    const bool brass = params.y > 0.5;
    constexpr sampler repeatS(coord::normalized, address::repeat, filter::linear);
    constexpr sampler samp(coord::normalized, address::clamp_to_zero, filter::linear);
    float2 size = float2(out.get_width(), out.get_height()), uv = (float2(id) + .5) / size;
    float2 pix = (uv - .5) * float2(1, -size.y / size.x);
    // Seat the plate, turn the screws, then pull back to the full camera.
    float mount = 1. - pow(1. - s(.12, 1.04, t), 1.3);
    float turn = s(1.06, 1.83, t);
    Motion a = {.255 + 1.48 * (1. - mount), .45 * (1. - turn), .86 + PI * 1.35 * turn};
    float pull = s(1.55, 3.15, t), full = s(3.15, 4.98, t);
    float x = mix(-3.60, -3.18, s(0., 1.8, t)) + 3.18 * pull;
    float y = .19 - .35 * full;
    float3 at = float3(x, y, (a.z + .24 + a.screw) * (1. - full));
    float dist = 4.7 + .8 * s(0., 1.8, t) + 10.25 * pull + 10.4 * full;
    float yaw = mix(-.92, -.27, s(0., 1.85, t)) + .48 * pull - .21 * full;
    float tilt = .29 - .19 * pull + .008 * full;
    float roll = mix(-.53, -.18, s(0., 1.80, t)) + .27 * pull - .09 * full;
    float3 eye = at + dist * float3(sin(yaw) * cos(tilt), sin(tilt), cos(yaw) * cos(tilt));
    float3 forward = normalize(at - eye), right = normalize(cross(forward, float3(0, 1, 0))),
           up = cross(right, forward);
    float2 ray = rot(pix, roll);
    float3 rd = normalize(forward + (ray.x * right + ray.y * up) * .495);
    float3 amber = float3(1., .705, .419);
    float3 col =
        float3(.036, .029, .025) + amber * .08 * exp(-length((uv - float2(.61, .485)) * float2(2.5, 6.)));
    float d = max(0., (eye.z - 3.1) / max(-rd.z, .001));
    float2 h;
    float3 p;
    for (int i = 0; i < 94; i++) {
        p = eye + rd * d;
        h = scene(p, a);
        if (h.x < .00085 || p.z < -4. || d > 52.)
            break;
        d += h.x * .92;
    }
    float3 backdrop = col;
    if (h.x < .00085) {
        int m = int(h.y);
        float3 n = norm(p, a);
        float2 v = p.xy - float2(0, .19);
        float sw = mix(-1.45, 1.42, s(.0, 1.82, t)) - 2.65 * s(1.86, 2.41, t) + 2.63 * s(2.41, 3.83, t) -
                   1.1 * s(4., 5.6, t);
        float line = brush.sample(repeatS, p.xy * float2(.29, 2.81)).r - .5;
        float grain = hash(floor(p.xy * 573.)) - .5;
        float3 base = float3(.19, .18, .17);
        float spec = .16, rough = .72;
        float streak = bell(v.x + .62 * v.y - sw * 5.2, 1.3);
        float occ = 1.;
        if (m == 1) {
            float2 gap = abs(v + float2(.08, .09)) - float2(3.88, .98);
            occ *= .29 + .71 * s(.0, .245, length(max(gap, 0.)));
            occ *= .31 + .69 * s(.78, 1.19, length(float2(abs(v.x) - 5.22, v.y + .10)));
            base = float3(.17, .153, .139) + line * .22;
            spec = .158;
            base += amber * .085 * bell(p.y - 1.81, .28);
        }
        if (m == 2) {
            float2 tc = p.xy * .29;
            float f = leather.sample(repeatS, tc).r;
            float2 df = float2(leather.sample(repeatS, tc + float2(.002, 0)).r - f,
                               leather.sample(repeatS, tc + float2(0, .002)).r - f);
            n = normalize(n + float3(-df * 2., 0));
            base = float3(.038 + f * .64);
            spec = .032 + f * .18;
            occ = s(-6., -2., p.y) * (.4 + .6 * s(.0, .38, -1.48 - p.y));
        }
        if (m == 3) {
            base = float3(.028);
            spec = .041;
        }
        if (m == 4 || m == 5) {
            base = float3(.085);
            spec = .33;
            rough = .37;
        }
        if (m == 5) {
            float ang = atan2(p.x - 4.77, p.z + 1.47);
            float ridges = sin(ang * 124.);
            if (abs(n.y) < .4) {
                n = normalize(n + float3(n.z, 0, -n.x) * ridges * .63);
                base *= .52 + .45 * cos(ang * 124.);
                spec *= .55 + .42 * cos(ang * 124.);
            }
        }
        if (m == 6) {
            base = amber * .47;
            spec = .94;
            rough = .23;
        }
        if (m == 7) {
            if (brass) {
                base = float3(.79, .555, .275) * (1. + line * .49 + .19 * sin(1.4 * v.x + .94 * v.y));
                spec = .237;
            } else {
                base = float3(.093, .082, .075) + line * .185;
                spec = .139;
            }
            float len = length(float2(abs(v.x) - 3.29, v.y));
            occ *= .32 + .68 * s(.27, .44, len);
        }
        if (m == 8) {
            base = float3(.44, .424, .39);
            spec = .77;
            rough = .26;
            float2 local = float2(abs(v.x) - 3.29, v.y);
            if (length(local) < .29) {
                float a1 = atan2(local.y, local.x) * 2. + (a.angle * sign(v.x) + .27) * 2.;
                base *= .73 + .37 * cos(a1) + .10 * cos(a1 * 3.);
                if (p.z < a.z + .259 + a.screw)
                    occ = .12;
            }
        }
        if (m == 9) {
            float rad = length(float2(v.x - 5.20, v.y));
            base = float3(.068 + .031 * cos(rad * 113.));
            spec = .12;
            n = normalize(n + float3(normalize(float2(v.x - 5.20, v.y)) * .10 * cos(rad * 113.), 0));
        }
        float3 refl = reflect(rd, n);
        float3 light = studioLight(refl, sw, rough);
        if (m == 6 || (brass && m == 7))
            light *= amber;
        float ndl = saturate(dot(n, normalize(float3(-.45, .74, .69))));
        float fres = pow(1. - saturate(dot(n, -rd)), 3.);
        col = base * (.49 + .72 * ndl) + spec * light + fres * .13 + grain * .023;
        if (m == 1 || m == 7)
            col += amber * streak * (.11 + .11 * line) + line * .09;
        if (m == 1 || m == 4 || m == 5 || m == 6 || m == 8)
            col += amber * streak * .31;
        if (m == 6 || m == 8)
            col += amber * bell(t - 1.055, .12) * .32;
        col *= occ;
        // The live body serial occupies the lower half of the engraving mask.
        if (m == 7) {
            float2 tc = v / float2(7.5, -1.7) + .5;
            float mark = face.sample(samp, tc).r;
            float down = face.sample(samp, tc + float2(.0008, .004)).r;
            float edgeCut = down - mark;
            float etch = mix(-3.1, 3.1, s(2.36, 3.54, t));
            float reveal = 1. - s(etch - .08, etch + .01, v.x);
            float shine = bell(etch - v.x, .135);
            float ink = mark * (tc.y < .54 ? 1. : reveal);
            col = mix(col,
                      brass ? float3(.145, .084, .039) + .04 * streak
                            : amber * (.95 + .2 * line + .46 * streak) + .07,
                      ink);
            col += amber * edgeCut * (brass ? -.29 : .22) * (tc.y < .54 ? 1. : reveal);
            float live = s(2.43, 2.61, t) * (1. - s(3.27, 3.49, t));
            float2 l = v - float2(etch, -.316 + .057 * sin(t * 118.));
            float beam = shine * bell(l.y, .079) * 3. + .72 * bell(l.x, .48) * bell(l.y, .006) +
                         .41 * bell(l.x, .008) * bell(l.y, .3);
            col += float3(1., .79, .45) * beam * live;
            if (abs(l.x) < 1. && live > .01) {
                for (int j = 0; j < 10; j++) {
                    float seed = float(j) + .25;
                    float age = fract(t * 6.25 + seed * .61803);
                    float2 dxy = float2(-.53 - .44 * sin(seed * 34.), cos(seed * 26.) * .49);
                    float2 pos = l - age * dxy;
                    col += amber * live * bell(length(pos), .009) * (1. - age);
                }
            }
        }
        col = mix(backdrop, col, s(-6.4, -2.04, p.y));
        col *= .58 + .42 * s(.0, .32, t);
    }
    float2 edge = (uv - .5) * float2(1, 1.15);
    col *= 1. - .70 * dot(edge, edge);
    float star = bell(t - 4.87, .24);
    float2 pt;
    if (params.z > .5) {
        // Keep the glint on the dial as the unfolded display rotates.
        float2 screen = (uv - .5) * float2(1., size.y / size.x);
        col += amber * .165 * bell(screen.x - .23, .25) * bell(screen.y + .186, .089) * full;
        pt = screen - float2(.255, -.154);
    } else {
        col += amber * .165 * bell(uv.x - .73, .25) * bell(uv.y - .414, .041) * full;
        pt = (uv - float2(.755, .429)) * float2(1., 2.167);
    }
    col += star * amber * (.5 * exp(-length(pt) * 32.) + .75 * bell(pt.y, .0015) * bell(pt.x, .18));
    col = col / (1. + max(col - .70, 0.) * .87);
    col += float3((hash(float2(id) + t * .001) - .5) * .021);
    out.write(float4(col, 1.), id);
}
