#include <metal_stdlib>
using namespace metal;

struct RootLightUniforms {
    float2 viewSize;
    float2 origin;
    float time;
    float dt;
    uint particleCount;
    float intensity;
};

struct RootLightSample { float2 point; float distance; float padding; };
struct RootLightPath { float4 color; uint start; uint count; float length; float padding; };
struct RootLightParticle {
    float2 position;
    float2 velocity;
    float age;
    float life;
    float distance;
    float speed;
    uint path;
    uint kind;
    uint seed;
    uint born;
};

// Ordinary Metal functions. No SwiftUI stitchable functions or layout computation.
uint rootLightHash(uint value) {
    value ^= value >> 16; value *= 0x7feb352du;
    value ^= value >> 15; value *= 0x846ca68bu;
    return value ^ (value >> 16);
}

float rootLightRandom(thread uint &seed) {
    seed = rootLightHash(seed + 0x9e3779b9u);
    return float(seed >> 8) / 16777216.0;
}

float rootLightHash2(float2 point) {
    int2 cell = int2(point);
    return float(rootLightHash(uint(cell.x) * 73856093u ^ uint(cell.y) * 19349663u) >> 8) / 16777216.0;
}

float rootLightNoise(float2 point) {
    float2 cell = floor(point);
    float2 fraction = point - cell;
    float2 weight = fraction * fraction * fraction * (fraction * (fraction * 6.0 - 15.0) + 10.0);
    return mix(mix(rootLightHash2(cell), rootLightHash2(cell + float2(1, 0)), weight.x),
               mix(rootLightHash2(cell + float2(0, 1)), rootLightHash2(cell + float2(1, 1)), weight.x), weight.y);
}

float rootLightPsi(float2 point, float time) {
    return rootLightNoise(point + float2(time * 0.17, time * 0.11)) * 0.65
         + rootLightNoise(point * 2.13 + float2(17.3 - time * 0.23, 5.1 + time * 0.19)) * 0.35;
}

float2 rootLightCurl(float2 point, float time) {
    const float epsilon = 0.07;
    float dx = rootLightPsi(point + float2(epsilon, 0), time) - rootLightPsi(point - float2(epsilon, 0), time);
    float dy = rootLightPsi(point + float2(0, epsilon), time) - rootLightPsi(point - float2(0, epsilon), time);
    return float2(dy, -dx) / (2.0 * epsilon);
}

float2 rootLightPoint(float distance, RootLightPath path, device const RootLightSample *samples) {
    uint low = path.start;
    uint high = path.start + path.count - 1;
    while (high - low > 1) {
        uint middle = (low + high) / 2;
        if (samples[middle].distance < distance) low = middle;
        else high = middle;
    }
    float fraction = saturate((distance - samples[low].distance) /
                             max(0.0001, samples[high].distance - samples[low].distance));
    return mix(samples[low].point, samples[high].point, fraction);
}

kernel void rootLightUpdate(device RootLightParticle *particles [[buffer(0)]],
                            constant RootLightUniforms &uniforms [[buffer(1)]],
                            device const RootLightPath *paths [[buffer(2)]],
                            device const RootLightSample *samples [[buffer(3)]],
                            uint index [[thread_position_in_grid]]) {
    if (index >= uniforms.particleCount) return;
    RootLightParticle particle = particles[index];
    RootLightPath path = paths[particle.path];
    uint seed = particle.seed;
    if (particle.born == 0) {
        particle.distance = rootLightRandom(seed) * path.length;
        particle.speed = 55.0 + 65.0 * rootLightRandom(seed);
        particle.life = 2.2 + 2.6 * rootLightRandom(seed);
        particle.age = rootLightRandom(seed) * particle.life * 0.95;
        particle.position = rootLightPoint(particle.distance, path, samples);
        particle.velocity = float2(0);
        particle.born = 1;
    }
    particle.age += uniforms.dt;
    if (particle.age >= particle.life) {
        particle.age = 0;
        // Aura restarts at its own root. Riders continue forward on the same root.
        if (particle.kind == 1) particle.position = rootLightPoint(particle.distance, path, samples);
        particle.velocity = float2(0);
    }
    if (particle.kind == 0) {
        particle.distance = fmod(particle.distance + particle.speed * uniforms.dt, path.length);
        float2 next = rootLightPoint(particle.distance, path, samples);
        float2 tangent = next - rootLightPoint(max(0.0, particle.distance - 1.0), path, samples);
        particle.velocity = normalize(tangent + float2(0.0001)) * particle.speed;
        particle.position = next;
    } else {
        // The designers' divergence-free two-octave field, with a spring bounding the aura
        // to its original root. Scrolling never changes these drawing-space positions.
        float2 anchor = rootLightPoint(particle.distance, path, samples);
        float2 curl = rootLightCurl(particle.position * 0.011 * 0.8, uniforms.time);
        particle.velocity += (curl * 46.0 * 2.2 + (anchor - particle.position) * 1.25) * uniforms.dt;
        particle.velocity *= exp(-0.9 * uniforms.dt);
        particle.position += particle.velocity * uniforms.dt;
    }
    particles[index] = particle;
}

struct RootLightParticleOut {
    float4 position [[position]];
    float2 uv;
    float4 color;
    float3 head;
};

vertex RootLightParticleOut rootLightParticleVertex(uint vertexID [[vertex_id]], uint instance [[instance_id]],
                                                   constant RootLightUniforms &uniforms [[buffer(0)]],
                                                   device const RootLightParticle *particles [[buffer(1)]],
                                                   device const RootLightPath *paths [[buffer(2)]]) {
    RootLightParticle particle = particles[instance];
    RootLightPath path = paths[particle.path];
    float age = saturate(particle.age / particle.life);
    float fade = smoothstep(0.0, 0.10, age) * (1.0 - smoothstep(0.76, 1.0, age));
    if (particle.kind == 0) {
        fade *= smoothstep(0.0, 12.0, particle.distance) * smoothstep(0.0, 12.0, path.length - particle.distance);
    }
    float speed = length(particle.velocity);
    float2 direction = speed > 0.5 ? particle.velocity / speed : float2(0, 1);
    float tailLength = particle.kind == 0 ? clamp(speed * 0.07, 2.0, 14.0) : clamp(speed * 0.05, 1.5, 9.0);
    float variation = float(rootLightHash(particle.seed) & 255u) / 255.0;
    float width = mix(0.7, 1.5, variation) * mix(1.0, 0.7, age);
    float x = (vertexID & 1u) ? 1.0 : 0.0;
    float y = (vertexID & 2u) ? 1.0 : -1.0;
    float2 head = particle.position - uniforms.origin;
    float2 point = mix(head - direction * tailLength, head + direction * width, x)
                 + float2(-direction.y, direction.x) * y * width;
    float3 whiteHead = mix(path.color.rgb, float3(0.92, 1.0, 0.94), 0.88);
    float3 middle = path.color.rgb;
    float3 tail = path.color.rgb * float3(0.85, 0.95, 0.8);
    float3 color = age < 0.3 ? mix(whiteHead, middle, age / 0.3)
                 : age < 0.62 ? middle : mix(middle, tail, (age - 0.62) / 0.38);
    RootLightParticleOut output;
    output.position = float4(point.x / uniforms.viewSize.x * 2 - 1, 1 - point.y / uniforms.viewSize.y * 2, 0, 1);
    output.uv = float2(x, y);
    output.head = whiteHead;
    output.color = float4(color * (1.0 + 0.9 * (1.0 - age)),
                         fade * uniforms.intensity * (particle.kind == 0 ? 0.6 : 0.55) * (0.55 + 0.9 * variation));
    return output;
}

fragment float4 rootLightParticleFragment(RootLightParticleOut input [[stage_in]]) {
    float across = exp(-input.uv.y * input.uv.y * 3.2);
    float along = pow(saturate(input.uv.x), 1.5) * (1.0 - smoothstep(0.82, 1.0, input.uv.x));
    float alpha = across * along * input.color.a;
    float3 color = mix(input.color.rgb, input.head * 1.9, smoothstep(0.5, 0.82, input.uv.x));
    return float4(color * alpha, alpha);
}

struct RootLightFullscreenOut { float4 position [[position]]; float2 uv; };

vertex RootLightFullscreenOut rootLightFullscreen(uint vertexID [[vertex_id]]) {
    float2 point = float2(float((vertexID << 1) & 2u), float(vertexID & 2u));
    RootLightFullscreenOut output;
    output.position = float4(point * 2 - 1, 0, 1);
    output.uv = float2(point.x, 1 - point.y);
    return output;
}

fragment float4 rootLightBlur(RootLightFullscreenOut input [[stage_in]],
                              texture2d<float> source [[texture(0)]], constant float2 &step [[buffer(0)]]) {
    constexpr sampler sample(filter::linear, address::clamp_to_edge);
    const float offsets[3] = {0.0, 1.3846153846, 3.2307692308};
    const float weights[3] = {0.2270270270, 0.3162162162, 0.0702702703};
    float3 color = source.sample(sample, input.uv).rgb * weights[0];
    for (int index = 1; index < 3; index++) {
        color += source.sample(sample, input.uv + step * offsets[index]).rgb * weights[index];
        color += source.sample(sample, input.uv - step * offsets[index]).rgb * weights[index];
    }
    return float4(color, 0);
}

fragment float4 rootLightComposite(RootLightFullscreenOut input [[stage_in]],
                                   texture2d<float> scene [[texture(0)]], texture2d<float> bloom1 [[texture(1)]],
                                   texture2d<float> bloom2 [[texture(2)]], texture2d<float> bloom3 [[texture(3)]]) {
    constexpr sampler sample(filter::linear, address::clamp_to_edge);
    float3 bloom = bloom1.sample(sample, input.uv).rgb * 0.55
                 + bloom2.sample(sample, input.uv).rgb * 0.70
                 + bloom3.sample(sample, input.uv).rgb * 0.85;
    float3 hdr = scene.sample(sample, input.uv).rgb + bloom * 0.7;
    float3 color = 1.0 - exp(-hdr * 1.35);
    // Premultiplied output for a transparent CAMetalLayer. RGB <= alpha and untouched pixels
    // remain exactly (0,0,0,0), allowing the SwiftUI drawing to show through between particles.
    float alpha = max(color.r, max(color.g, color.b));
    return float4(color, alpha);
}
