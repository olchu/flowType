#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The live words dissolving into smoke, the way the Aurora bubble bursts:
// they flare for a moment, fray and drift, take the palette's colours and
// are eaten by holes that grow out of the noise. Used by SmokeDissolve in
// LivePreviewView.swift.

static float smokeHash(float2 p) {
    return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453);
}

/// Smooth value noise in 0...1.
static float smokeNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(
        mix(smokeHash(i), smokeHash(i + float2(1, 0)), f.x),
        mix(smokeHash(i + float2(0, 1)), smokeHash(i + float2(1, 1)), f.x),
        f.y);
}

/// Three octaves of noise in 0...1.
static float smokeFbm(float2 p) {
    float value = 0.5 * smokeNoise(p);
    value += 0.25 * smokeNoise(p * 2.03 + 1.7);
    value += 0.125 * smokeNoise(p * 4.01 + 4.3);
    return value / 0.875;
}

/// `progress` 0 leaves the layer as it is, 1 has it gone. `bounds` is the
/// layer's rectangle, `seed` makes every dissolve its own, and the three
/// colours tint the smoke from left to right.
[[ stitchable ]] half4 smokeDissolve(
    float2 position, SwiftUI::Layer layer, float4 bounds, float progress, float seed,
    half4 left, half4 middle, half4 right
) {
    float t = saturate(progress);

    // The smoke drifts and curls as it goes: each point shows what was a
    // little away from it, further on as the dissolve runs.
    float2 q = position * 0.07 + seed;
    float2 drift = float2(smokeFbm(q + t * 1.8) - 0.5, smokeFbm(q + 7.3 - t * 1.3) - 0.5) * 22.0 * t;
    float2 point = position + drift;

    // It softens as it spreads.
    float spread = 3.5 * t;
    half4 color = layer.sample(point) * 0.4h;
    color += layer.sample(point + float2(spread, 0)) * 0.15h;
    color += layer.sample(point - float2(spread, 0)) * 0.15h;
    color += layer.sample(point + float2(0, spread)) * 0.15h;
    color += layer.sample(point - float2(0, spread)) * 0.15h;

    // The palette's colours take over, left to right.
    float across = saturate((position.x - bounds.x) / max(bounds.z, 1.0));
    half3 tint = across < 0.5
        ? mix(left.rgb, middle.rgb, half(across * 2.0))
        : mix(middle.rgb, right.rgb, half(across * 2.0 - 1.0));
    color.rgb = mix(color.rgb, tint * color.a, half(saturate(t * 1.8)));

    // A flare as it breaks loose, then holes eat it from the noise.
    float flare = 1.0 + 0.7 * exp(-t * 10.0) * smoothstep(0.0, 0.04, t);
    float holes = smokeFbm(position * 0.11 + seed * 3.1);
    float threshold = t * 1.15 - 0.05;
    float whole = smoothstep(threshold, threshold + 0.18, holes);
    return color * half(whole * flare * (1.0 - t * t * 0.4));
}
