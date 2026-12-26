/// Metal source, compiled once at runtime (`MTLDevice.makeLibrary(source:)`). Compiling at runtime keeps
/// `swift build` free of the Metal toolchain and works for a SwiftPM executable without resources.
///
/// Passes: `sceneFS` draws background, shadow and card (averaging the card's motion-blur sub-samples) straight
/// into the target; sprites (cursor exposures, click effects) are summed into a float overlay with additive
/// blending, each weighted by 1/exposures, and `overlayFS` composites that overlay over the target.
/// Background, shadow and card are mixed in linear light and encoded back to sRGB with a little dither.
enum ShaderSource {
    static let metal = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct SceneUniforms {
        float2 canvasSize;
        float2 halfCard;
        float cornerRadius;
        float shadowSigma;
        float shadowOpacity;
        float shadowOffsetY;
        float2 srcSize;
        float2 bgImageSize;
        int bgKind;      // 0 solid, 1 gradient, 2 image
        int bgCount;
        int hasSource;
        int sampleCount; // card motion-blur sub-samples (>= 1)
        float edgeWidth; // canvas px of the inner edge highlight
        float cardOpacity; // card, its shadow: 1 normally, 0 when the webcam is full
        int maskCount;     // active privacy masks (>= 0)
        float pad2;
    };

    struct MaskData {
        float4 rect;       // normalized screen (x, y, w, h)
        float4 params;     // x: style (0 mosaic, 1 blur), y: intensity (0.05..1), z: opacity (0..1)
    };

    struct InvMat { float4 r0; float4 r1; float4 r2; };   // canvas px -> card-local px (rows, xyz used)

    struct SpriteUniforms {
        float4 row0; float4 row1; float4 row2;   // card-local px -> canvas px
        float2 canvasSize;
        float2 center;
        float halfSize;
        float progress;
        int kind;        // 0 texture, 1 ripple, 2 pulse
        int pad;
        float4 color;    // a = weight (opacity / exposures)
        float2 pivot;
        float rotation;
        float pad2;
    };

    struct VOut { float4 position [[position]]; float2 uv; };

    vertex VOut sceneVS(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        VOut o;
        o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
        o.uv = p;
        return o;
    }

    float3 toLinear(float3 c) {
        return select(pow((c + 0.055) / 1.055, float3(2.4)), c / 12.92, c <= 0.04045);
    }
    float3 toSRGB(float3 c) {
        c = max(c, 0.0);
        return select(1.055 * pow(c, float3(1.0 / 2.4)) - 0.055, c * 12.92, c <= 0.0031308);
    }

    // OKLab (Björn Ottosson), on linear sRGB: gradients interpolated here stay vivid in the middle.
    float3 linearToOklab(float3 c) {
        float l = 0.4122214708 * c.r + 0.5363325363 * c.g + 0.0514459929 * c.b;
        float m = 0.2119034982 * c.r + 0.6806995451 * c.g + 0.1073969566 * c.b;
        float s = 0.0883024619 * c.r + 0.2817188376 * c.g + 0.6299787005 * c.b;
        l = pow(max(l, 0.0), 1.0 / 3.0); m = pow(max(m, 0.0), 1.0 / 3.0); s = pow(max(s, 0.0), 1.0 / 3.0);
        return float3(0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                      1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                      0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s);
    }
    float3 oklabToLinear(float3 c) {
        float l = c.x + 0.3963377774 * c.y + 0.2158037573 * c.z;
        float m = c.x - 0.1055613458 * c.y - 0.0638541728 * c.z;
        float s = c.x - 0.0894841775 * c.y - 1.2914855480 * c.z;
        l = l * l * l; m = m * m * m; s = s * s * s;
        return float3(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                      -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                      -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s);
    }

    float sdRoundRect(float2 p, float2 h, float r) {
        float rr = min(r, min(h.x, h.y));
        float2 q = abs(p) - h + rr;
        return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - rr;
    }

    float softShadow(float2 lp, float2 halfCard, float radius, float offsetY, float sigma) {
        float sd = sdRoundRect(lp - float2(0.0, offsetY), halfCard, radius);
        float s = max(sigma, 0.5);
        return 0.5 * (1.0 - tanh(clamp(1.2 * sd / (s * 1.41421356), -10.0, 10.0)));   // fast-math tanh overflows to NaN
    }

    // Linear-light background.
    float3 backgroundColor(constant SceneUniforms& u, constant float4* colors, texture2d<float> img, sampler bgSmp, float2 px) {
        if (u.bgKind == 0) { return toLinear(colors[0].rgb); }
        float2 uv = px / u.canvasSize;
        if (u.bgKind == 1) {
            float t = clamp((uv.x + uv.y) * 0.5, 0.0, 1.0) * float(u.bgCount - 1);
            int i = min(int(floor(t)), u.bgCount - 2);
            float f = t - float(i);
            float3 a = linearToOklab(toLinear(colors[i].rgb));
            float3 b = linearToOklab(toLinear(colors[i + 1].rgb));
            return max(oklabToLinear(mix(a, b, f)), 0.0);
        }
        float ca = u.canvasSize.x / u.canvasSize.y;
        float ia = u.bgImageSize.x / max(u.bgImageSize.y, 1.0);
        if (ca > ia) { uv.y = 0.5 + (uv.y - 0.5) * (ia / ca); } else { uv.x = 0.5 + (uv.x - 0.5) * (ca / ia); }
        return toLinear(img.sample(bgSmp, uv).rgb);
    }

    // Samples the screen texture in normalized UV space with privacy masks applied BEFORE zoom/tilt transforms.
    // Supports rounded corners, soft SDF feathering, smooth fade-in/out opacity, and overlapping masks.
    float3 sampleMaskedScreen(texture2d<float> screen, sampler smp, float2 uc, float2 srcSize,
                              constant MaskData* masks, int maskCount, bool taps4, float2 ddx, float2 ddy) {
        float3 baseColor;
        if (taps4) {
            baseColor  = toLinear(screen.sample(smp, uc + ddx * -0.375 + ddy * -0.125).rgb);
            baseColor += toLinear(screen.sample(smp, uc + ddx *  0.125 + ddy * -0.375).rgb);
            baseColor += toLinear(screen.sample(smp, uc + ddx *  0.375 + ddy *  0.125).rgb);
            baseColor += toLinear(screen.sample(smp, uc + ddx * -0.125 + ddy *  0.375).rgb);
            baseColor *= 0.25;
        } else {
            baseColor = toLinear(screen.sample(smp, uc).rgb);
        }

        if (maskCount <= 0) { return baseColor; }

        float2 safeSize = max(srcSize, float2(1.0));
        float2 halfTexel = 0.5 / safeSize;
        float3 result = baseColor;

        for (int m = 0; m < maskCount; m++) {
            float4 r = masks[m].rect;
            float opacity = clamp(masks[m].params.z, 0.0, 1.0);
            if (opacity <= 1.0e-4) { continue; }
            if (uc.x < r.x || uc.x > r.x + r.z || uc.y < r.y || uc.y > r.y + r.w) { continue; }

            float2 rectPx = r.zw * safeSize;
            float2 halfPx = 0.5 * rectPx;
            float minHalf = max(min(halfPx.x, halfPx.y), 1.0);
            float2 centerUV = r.xy + 0.5 * r.zw;
            float2 localPx = (uc - centerUV) * safeSize;
            int style = int(masks[m].params.x + 0.5);
            float intensity = clamp(masks[m].params.y, 0.0, 1.0);

            float cornerPx = clamp(minHalf * 0.28, 3.0, 14.0);
            float sd = sdRoundRect(localPx, halfPx, cornerPx);
            float featherPx = (style == 0) ? 1.5 : clamp(minHalf * 0.14, 3.0, 6.0);
            // Reach zero at the rect boundary so clipping never creates a hard fringe.
            float maskAlpha = (1.0 - smoothstep(-featherPx, 0.0, sd)) * opacity;
            if (maskAlpha <= 1.0e-4) { continue; }

            float2 rMin = r.xy;
            float2 rMax = r.xy + r.zw;
            float2 mid = centerUV;
            float2 lo = min(rMin + halfTexel, mid);
            float2 hi = max(rMax - halfTexel, mid);

            float3 redacted;
            if (style == 0) {
                // Mosaic: crisp square pixel blocks clipped strictly inside the mask rect.
                float blockPx = mix(6.0, 64.0, intensity);
                float2 cell = blockPx / safeSize;
                float2 blockIdx = floor((uc - rMin) / max(cell, float2(1.0e-5)));
                float2 blockUV = clamp(rMin + (blockIdx + 0.5) * cell, lo, hi);
                redacted = toLinear(screen.sample(smp, blockUV).rgb);
            } else {
                // Smooth isotropic frosted blur (37-tap golden-angle Gaussian disk) clipped strictly inside the rect.
                // At default intensity 0.5, radius is ~32 px for clean text/secret redaction with zero grid aliasing.
                float radiusPx = mix(12.0, 52.0, intensity);
                float2 radiusUV = radiusPx / safeSize;
                float3 sum = toLinear(screen.sample(smp, clamp(uc, lo, hi)).rgb);
                float wSum = 1.0;
                const float goldenAngle = 2.39996323;
                const int taps = 36;
                for (int i = 1; i <= taps; i++) {
                    float t = float(i) / float(taps);
                    float rNorm = sqrt(t);
                    float angle = float(i) * goldenAngle;
                    float2 offset = float2(cos(angle), sin(angle)) * (rNorm * radiusUV);
                    float w = exp(-2.4 * rNorm * rNorm);
                    float2 suv = clamp(uc + offset, lo, hi);
                    sum += toLinear(screen.sample(smp, suv).rgb) * w;
                    wSum += w;
                }
                redacted = sum / max(wSum, 1.0e-5);
            }
            result = mix(result, redacted, maskAlpha);
        }
        return result;
    }

    // Each pass samples the result of the preceding mask, never the original source.
    fragment float4 maskFS(VOut in [[stage_in]], constant MaskData& mask [[buffer(0)]],
                           texture2d<float> screen [[texture(0)]], sampler smp [[sampler(0)]]) {
        float2 size = float2(screen.get_width(), screen.get_height());
        float2 uv = in.position.xy / size;
        float3 color = sampleMaskedScreen(screen, smp, uv, size, &mask, 1, false, float2(0), float2(0));
        return float4(toSRGB(color), 1.0);
    }

    fragment float4 sceneFS(VOut in [[stage_in]],
                            constant SceneUniforms& u [[buffer(0)]],
                            constant float4* colors [[buffer(1)]],
                            constant InvMat* inv [[buffer(2)]],
                            constant MaskData* masks [[buffer(3)]],
                            texture2d<float> screen [[texture(0)]],
                            texture2d<float> bgImage [[texture(1)]],
                            sampler smp [[sampler(0)]],
                            sampler bgSmp [[sampler(1)]]) {
        float2 px = in.position.xy;
        float3 bg = backgroundColor(u, colors, bgImage, bgSmp, px);
        int n = max(u.sampleCount, 1);
        bool taps4 = n < 4;   // supersample the card when it is (nearly) still; blur hides aliasing otherwise
        float3 h = float3(px, 1.0);
        float3 acc = float3(0.0);

        for (int i = 0; i < n; i++) {
            float3 lp3 = float3(dot(inv[i].r0.xyz, h), dot(inv[i].r1.xyz, h), dot(inv[i].r2.xyz, h));
            bool valid = lp3.z > 1e-6;
            float2 lp = valid ? lp3.xy / lp3.z : float2(1.0e6);
            float2 uvTex = (lp + u.halfCard) / (2.0 * u.halfCard);
            float2 ddx = dfdx(uvTex);
            float2 ddy = dfdy(uvTex);
            float sd = sdRoundRect(lp, u.halfCard, u.cornerRadius);
            float aa = max(fwidth(sd), 1.0e-4);

            float3 col = bg;
            if (valid && u.shadowOpacity > 0.0) {
                // Two layers: a wide ambient shadow and a tight contact shadow close under the card.
                float ambient = softShadow(lp, u.halfCard, u.cornerRadius, u.shadowOffsetY, u.shadowSigma) * u.shadowOpacity * 0.75;
                float contact = softShadow(lp, u.halfCard, u.cornerRadius, u.shadowOffsetY * 0.2, u.shadowSigma * 0.18) * u.shadowOpacity * 0.55;
                float a = 1.0 - (1.0 - ambient) * (1.0 - contact);
                a = a * u.cardOpacity;
                col *= (1.0 - a);
            }

            float cover = valid ? clamp(0.5 - sd / aa, 0.0, 1.0) : 0.0;
            cover = cover * u.cardOpacity;
            if (cover > 0.0) {
                float3 s;
                if (u.hasSource != 0) {
                    float2 uc = clamp(uvTex, float2(0.0), float2(1.0));
                    s = sampleMaskedScreen(screen, smp, uc, u.srcSize, masks, u.maskCount, taps4, ddx, ddy);
                } else {
                    s = float3(0.013);
                }
                // A hairline of light just inside the edge, like glass catching the light.
                float edge = 1.0 - smoothstep(0.0, u.edgeWidth * aa, -sd);
                s = mix(s, float3(1.0), edge * 0.14);
                col = mix(col, s, cover);
            }
            acc += col;
        }
        float3 outc = toSRGB(acc / float(n));
        // Dither (deterministic, from the pixel position) so gradients and shadows do not band in 8 bits.
        float noise = fract(sin(dot(floor(px), float2(12.9898, 78.233))) * 43758.5453);
        outc += (noise - 0.5) / 255.0;
        return float4(outc, 1.0);
    }

    struct SpriteOut { float4 position [[position]]; float2 uv; };

    vertex SpriteOut spriteVS(uint vid [[vertex_id]], constant SpriteUniforms& u [[buffer(0)]]) {
        float2 corner = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
        float2 local = u.center + corner * u.halfSize;
        float c = cos(u.rotation), s = sin(u.rotation);
        float2 d = local - u.pivot;
        local = u.pivot + float2(d.x * c - d.y * s, d.x * s + d.y * c);
        float3 h = float3(local, 1.0);
        float3 p = float3(dot(u.row0.xyz, h), dot(u.row1.xyz, h), dot(u.row2.xyz, h));
        float2 px = p.xy / p.z;
        SpriteOut o;
        o.position = float4(px.x / u.canvasSize.x * 2.0 - 1.0, 1.0 - px.y / u.canvasSize.y * 2.0, 0.0, 1.0);
        o.uv = corner * 0.5 + 0.5;
        return o;
    }

    // Returns premultiplied color times the sprite's weight (u.color.a); summed additively into the overlay.
    fragment float4 spriteFS(SpriteOut in [[stage_in]],
                             constant SpriteUniforms& u [[buffer(0)]],
                             texture2d<float> tex [[texture(0)]],
                             sampler smp [[sampler(0)]]) {
        if (u.kind == 0) {
            return tex.sample(smp, in.uv) * u.color.a;   // premultiplied artwork
        }
        float d = length(in.uv * 2.0 - 1.0);
        float t = u.progress;
        float e = 1.0 - pow(1.0 - t, 3.0);
        float aa = max(fwidth(d), 1.0e-3);
        if (u.kind == 1) {
            float ringR = mix(0.25, 0.9, e);
            float w = mix(0.13, 0.04, t);
            float ring = 1.0 - smoothstep(w - aa, w + aa, abs(d - ringR));
            float disc = (1.0 - smoothstep(ringR - aa, ringR + aa, d)) * 0.16;
            float a = clamp(ring * 0.95 + disc, 0.0, 1.0) * pow(1.0 - t, 1.2) * u.color.a;
            return float4(u.color.rgb * a, a);
        }
        float r = mix(0.3, 0.95, e);
        float a = (1.0 - smoothstep(r - 0.12 - aa, r + aa, d)) * 0.55 * (1.0 - t) * u.color.a;
        return float4(u.color.rgb * a, a);
    }


    struct WebcamUniforms {
        float2 canvasSize;
        int count;          // exposures (>= 1)
        int mirror;
        int hasPicture;
        int pad0; int pad1; int pad2;
        float shadowSigma;  // style shadow, canvas px (scaled per exposure)
        float shadowOpacity;
        float shadowOffsetY;
        float edgeWidth;
        float borderWidth;
        float pad3; float pad4; float pad5;
    };

    // One exposure of the webcam: rect (center xy, half size zw, canvas px), crop (xywh, 0..1 picture units),
    // params (corner radius px, opacity, shadow scale, border opacity).
    struct WebcamSample { float4 rect; float4 crop; float4 params; };

    // The webcam over the finished frame: shadow, then the picture in a rounded rect. Blended "over" (premultiplied)
    // into the target. The shadow darkens the encoded value by the factor that gives the same result in linear light.
    fragment float4 webcamFS(VOut in [[stage_in]],
                             constant WebcamUniforms& u [[buffer(0)]],
                             constant WebcamSample* samples [[buffer(1)]],
                             texture2d<float> picture [[texture(0)]],
                             sampler smp [[sampler(0)]]) {
        float2 px = in.position.xy;
        int n = max(u.count, 1);
        float3 colorSum = float3(0.0);   // linear, weighted by coverage
        float coverSum = 0.0;
        float shadowSum = 0.0;
        for (int i = 0; i < n; i++) {
            float2 center = samples[i].rect.xy;
            float2 hsize = samples[i].rect.zw;
            float radius = samples[i].params.x;
            float opacity = samples[i].params.y;
            float k = samples[i].params.z;
            float2 lp = px - center;
            float sd = sdRoundRect(lp, hsize, radius);
            float aa = max(fwidth(sd), 1.0e-4);
            float sigma = u.shadowSigma * k;
            float reach = (abs(u.shadowOffsetY) * k + 3.0 * max(sigma, 0.5)) + 2.0;
            if (sd > reach) { continue; }
            if (u.shadowOpacity > 0.0) {
                float ambient = softShadow(lp, hsize, radius, u.shadowOffsetY * k, sigma) * u.shadowOpacity * 0.75;
                float contact = softShadow(lp, hsize, radius, u.shadowOffsetY * k * 0.2, sigma * 0.18) * u.shadowOpacity * 0.55;
                shadowSum += (1.0 - (1.0 - ambient) * (1.0 - contact)) * opacity;
            }
            float cover = clamp(0.5 - sd / aa, 0.0, 1.0) * opacity;
            if (cover > 0.0) {
                float3 s;
                if (u.hasPicture != 0) {
                    float2 size = hsize * 2.0;
                    float2 t = (lp + hsize) / size;                    // 0..1 inside the rect
                    float4 crop = samples[i].crop;
                    // Picture units per canvas pixel: sets the mip level, so a 6x reduction is filtered, not aliased.
                    float2 g = crop.zw / size;
                    float2 gx = float2(g.x, 0.0), gy = float2(0.0, g.y);
                    float2 pxToT = 1.0 / size;
                    const float2 taps[4] = { float2(-0.375, -0.125), float2(0.125, -0.375), float2(0.375, 0.125), float2(-0.125, 0.375) };
                    float3 acc = float3(0.0);
                    for (int j = 0; j < 4; j++) {
                        float2 tt = clamp(t + taps[j] * pxToT, float2(0.0), float2(1.0));
                        if (u.mirror != 0) { tt.x = 1.0 - tt.x; }
                        float2 uv = crop.xy + tt * crop.zw;
                        acc += toLinear(picture.sample(smp, uv, gradient2d(gx, gy)).rgb);
                    }
                    s = acc * 0.25;
                } else {
                    s = float3(0.013);
                }
                float borderAlpha = samples[i].params.w;
                if (u.borderWidth > 0.0 && borderAlpha > 0.0) {
                    float distIn = -sd;
                    float bw = u.borderWidth;
                    float ring = 1.0 - smoothstep(bw - aa, bw + aa, distIn);
                    float outerLine = 1.0 - smoothstep(0.0, max(aa * 1.4, bw * 0.45), distIn);
                    float strength = clamp(ring * 0.52 + outerLine * 0.34, 0.0, 1.0) * borderAlpha;
                    s = mix(s, float3(1.0), strength);
                }
                colorSum += s * cover;
                coverSum += cover;
            }
        }
        float cover = coverSum / float(n);
        float shadow = clamp(shadowSum / float(n), 0.0, 1.0);
        float shadowEnc = 1.0 - pow(1.0 - shadow, 1.0 / 2.2);
        float noise = fract(sin(dot(floor(px), float2(12.9898, 78.233))) * 43758.5453);
        if (shadowEnc > 0.0 && shadowEnc < 0.99) { shadowEnc = clamp(shadowEnc + (noise - 0.5) / 255.0, 0.0, 1.0); }
        float3 pic = coverSum > 0.0 ? toSRGB(colorSum / coverSum) : float3(0.0);
        float alpha = cover + (1.0 - cover) * shadowEnc;
        return float4(pic * cover, alpha);
    }

    fragment float4 overlayFS(VOut in [[stage_in]], texture2d<float> overlay [[texture(0)]]) {
        float4 c = overlay.read(uint2(in.position.xy));
        return float4(min(c.rgb, c.a), min(c.a, 1.0));
    }
    """#
}
