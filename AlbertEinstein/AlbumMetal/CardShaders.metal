#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Brushed steel with an iridescent reflection that moves as the card tilts.
// size is in points. Each tilt component ranges from -1 to 1.
[[ stitchable ]] half4 metalFoil(float2 position, half4 color, float2 size, float2 tilt) {
    if (color.a < 0.001h) { return color; }
    float2 uv = position / max(size, float2(1.0));

    // Fine horizontal grain.
    float row = floor(position.y * 2.0);
    float n = fract(sin(row * 12.9898 + 78.233) * 43758.5453);
    float brushed = (n - 0.5) * 0.07 + sin(position.x * 0.9 + n * 6.0) * 0.012;

    // Brighter silver along the top.
    float3 base = mix(float3(0.80, 0.82, 0.86), float3(0.55, 0.58, 0.64), uv.y);

    // Band of reflected light.
    float band = dot(uv - 0.5, float2(0.75, 0.66)) + tilt.x * 0.65 - tilt.y * 0.45;
    float d = fract(band * 1.15 + 0.5) - 0.5;
    float sheen = exp(-d * d * 42.0);
    float soft = exp(-d * d * 6.0);

    // Iridescence around the reflection.
    float h = band * 2.4 + uv.x * 0.35;
    float3 irid = 0.5 + 0.5 * cos(6.28318 * (h + float3(0.0, 0.33, 0.67)));

    float3 c = base + brushed;
    c = mix(c, c * (0.75 + 0.55 * irid), 0.35 * soft);
    c += sheen * 0.45;

    // Darkened edges give the frame depth.
    float2 e = min(uv, 1.0 - uv);
    float edge = smoothstep(0.0, 0.035, min(e.x, e.y));
    c *= 0.82 + 0.18 * edge;

    return half4(half3(c) * color.a, color.a);
}
