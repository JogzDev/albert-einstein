#include <metal_stdlib>
using namespace metal;

// MARK: - Layouts compartilhados (espelham FlowTypes.swift)

struct Uniforms {
    float4 colHead;
    float4 colMid;
    float4 colTail;
    float2 viewSize;      // pontos
    float2 cam;           // centro da câmera, em coordenadas de mundo (pontos)
    float  zoom;
    float  time;
    float  dt;
    float  pixelScale;
    uint   particleCount;
    uint   edgeCount;
    uint   nodeCount;
    uint   frame;
    float  turbMag;
    float  turbFreq;
    float  turbSpring;
    float  intensity;
    uint   riderCount;    // partículas com índice < riderCount correm pela rede; as demais são aura
    float  bloomStrength;
    float2 wind;          // sopro: aceleração do vento em pontos/s² (já com a força)
};

struct Particle {
    float2 pos;
    float2 prev;
    float2 lateral;       // rider: desvio da curva · aura: não usado
    float2 vel;
    float  age;
    float  life;
    float  t;             // rider: parâmetro ao longo da aresta
    float  speed;
    uint   edge;
    uint   kind;          // 0 = rider (corre pela rede), 1 = aura (nuvem turbulenta)
    uint   seed;
    uint   pad;           // 0 = ainda não nasceu
    float  tone;          // rider: distância normalizada ao núcleo (0 perto, 1 nas pontas) -> cor
    float  pad2;          // rider: índice do fio (hifa) em que corre
};

struct Edge {
    float2 p0, p1, p2, p3;
    float  growth;
    float  length;
    uint   childStart;
    uint   childCount;
    float  cdf;
    float  pad;           // espessura do ramo (1 = tronco)
    float  tone0;         // distância normalizada ao núcleo no início / fim da aresta
    float  tone1;
    float  dist0;         // distância absoluta ao núcleo no início / fim da aresta
    float  dist1;
};

struct NodeGPU {
    float2 pos;
    float  radius;
    float  appear;
    float  selected;
    float  phase;
    float2 pad;
};

constant uint kSegments = 40;

// MARK: - Utilidades

inline uint hash32(uint x) {
    x ^= x >> 16; x *= 0x7feb352du;
    x ^= x >> 15; x *= 0x846ca68bu;
    x ^= x >> 16;
    return x;
}

inline float rnd(thread uint &s) {
    s = hash32(s + 0x9e3779b9u);
    return float(s >> 8) * (1.0 / 16777216.0);
}

inline float hash2(float2 p) {
    int2 i = int2(p);
    return float(hash32(uint(i.x) * 73856093u ^ uint(i.y) * 19349663u) >> 8) * (1.0 / 16777216.0);
}

inline float vnoise(float2 p) {
    float2 i = floor(p);
    float2 f = p - i;
    float2 w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float a = hash2(i);
    float b = hash2(i + float2(1.0, 0.0));
    float c = hash2(i + float2(0.0, 1.0));
    float d = hash2(i + float2(1.0, 1.0));
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

inline float psi(float2 q, float t) {
    float n1 = vnoise(q + float2(t * 0.17, t * 0.11));
    float n2 = vnoise(q * 2.13 + float2(17.3 - t * 0.23, 5.1 + t * 0.19));
    return n1 * 0.65 + n2 * 0.35;
}

// Ruído de curl 2D: campo sem divergência, dá o movimento "fluido" do TouchDesigner.
inline float2 curlNoise(float2 q, float t) {
    const float e = 0.07;
    float dx = psi(q + float2(e, 0.0), t) - psi(q - float2(e, 0.0), t);
    float dy = psi(q + float2(0.0, e), t) - psi(q - float2(0.0, e), t);
    return float2(dy, -dx) / (2.0 * e);
}

inline float2 bezier(float2 a, float2 b, float2 c, float2 d, float t) {
    float u = 1.0 - t;
    return u * u * u * a + 3.0 * u * u * t * b + 3.0 * u * t * t * c + t * t * t * d;
}

inline float2 bezierTangent(float2 a, float2 b, float2 c, float2 d, float t) {
    float u = 1.0 - t;
    return 3.0 * u * u * (b - a) + 6.0 * u * t * (c - b) + 3.0 * t * t * (d - c);
}

inline float2 toScreen(float2 w, constant Uniforms &u) {
    return (w - u.cam) * u.zoom + u.viewSize * 0.5;
}

inline float4 toClip(float2 pt, constant Uniforms &u) {
    return float4(pt.x / u.viewSize.x * 2.0 - 1.0, 1.0 - pt.y / u.viewSize.y * 2.0, 0.0, 1.0);
}

inline float3 ageColor(constant Uniforms &u, float a) {
    if (a < 0.30) return mix(u.colHead.rgb, u.colMid.rgb, a / 0.30);
    if (a < 0.62) return u.colMid.rgb;
    return mix(u.colMid.rgb, u.colTail.rgb, (a - 0.62) / 0.38);
}

// MARK: - Simulação

kernel void updateParticles(device Particle *particles [[buffer(0)]],
                            constant Uniforms &u [[buffer(1)]],
                            device const Edge *edges [[buffer(2)]],
                            device const uint *childIdx [[buffer(3)]],
                            device const NodeGPU *nodes [[buffer(4)]],
                            uint gid [[thread_position_in_grid]])
{
    if (gid >= u.particleCount) return;

    Particle p = particles[gid];
    uint s = hash32(gid * 747796405u + u.frame * 2891336453u + p.seed);
    float dt = u.dt;

    bool unborn = (p.pad == 0u || u.frame == 0u);
    p.age += dt;

    // Rider cuja aresta deixou de existir (rede reiniciada): morre.
    if (!unborn && p.kind == 0u && p.edge >= u.edgeCount) p.age = p.life;

    if (unborn || p.age >= p.life) {
        // ---- Nascimento ----
        bool rider = u.edgeCount > 0u && gid < u.riderCount;
        if (rider) {
            float r = rnd(s);
            uint e = 0u;
            uint end = u.edgeCount - 1u;
            while (e < end) {
                uint mid = (e + end) / 2u;
                if (edges[mid].cdf < r) e = mid + 1u;
                else end = mid;
            }
            Edge E = edges[e];
            p.kind = 0u;
            p.edge = e;
            p.t = rnd(s) * E.growth;
            p.speed = 55.0 + 65.0 * rnd(s);
            p.life = 2.2 + 2.6 * rnd(s);
            // lateral.x = desvio normal ao longo do fio; lateral.y = desvio do vento
            p.lateral = float2((rnd(s) - 0.5) * 2.0 * (1.6 + 4.0 * E.pad), 0.0);
            p.pad2 = floor(rnd(s) * 8.0);   // índice do fio (hifa)
            float2 b0 = bezier(E.p0, E.p1, E.p2, E.p3, p.t);
            float2 t0 = normalize(bezierTangent(E.p0, E.p1, E.p2, E.p3, p.t) + 1e-4);
            p.pos = b0 + float2(-t0.y, t0.x) * p.lateral.x;
            p.tone = mix(E.tone0, E.tone1, p.t);
            float2 tg = bezierTangent(E.p0, E.p1, E.p2, E.p3, p.t);
            p.vel = normalize(tg + 1e-4) * p.speed;
        } else if (u.nodeCount > 0u) {
            // o núcleo emite mais: forma o miolo denso e claro da referência
            // (sem núcleo, todos os nós emitem por igual)
            bool hasCore = nodes[0].pad.y > 0.5;
            uint n = (hasCore && rnd(s) < 0.22) ? 0u : min(uint(rnd(s) * float(u.nodeCount)), u.nodeCount - 1u);
            NodeGPU N = nodes[n];
            float ang = rnd(s) * 6.2831853;
            float2 d = float2(cos(ang), sin(ang));
            p.kind = 1u;
            p.edge = 0u;
            p.t = 0.0;
            p.speed = 0.0;
            // vida curta: a nuvem fica junto dos nós (vivendo muito, ela se espalhava pela grama toda)
            p.life = 1.0 + 1.3 * rnd(s);
            p.lateral = float2(0.0);
            // nasce dentro do núcleo e sai devagar: forma a bola densa e clara
            p.pos = N.pos + d * N.radius * (0.15 + 0.85 * rnd(s));
            p.vel = d * (10.0 + 40.0 * rnd(s));
            // nó que ainda não apareceu não emite
            if (N.appear < 0.05) p.life = 0.0;
        } else {
            p.kind = 1u;
            p.life = 0.0;
            p.pos = float2(0.0);
            p.vel = float2(0.0);
        }
        p.prev = p.pos;
        p.age = unborn ? rnd(s) * p.life * 0.95 : 0.0;
        p.pad = 1u;
        if (p.life <= 0.0) { p.life = 1.0; p.age = 1.0; }
        particles[gid] = p;
        return;
    }

    // ---- Movimento ----
    if (p.kind == 0u) {
        Edge E = edges[p.edge];
        p.t += p.speed * dt / max(E.length, 20.0);

        if (p.t >= E.growth) {
            if (E.growth >= 0.999) {
                if (E.childCount > 0u) {
                    // chegou a um nó interno: segue para uma das arestas filhas
                    uint k = min(uint(rnd(s) * float(E.childCount)), E.childCount - 1u);
                    p.edge = childIdx[E.childStart + k];
                    p.t = 0.0;
                    E = edges[p.edge];
                    if (rnd(s) < 0.5) p.pad2 = floor(rnd(s) * 8.0);   // troca de fio no nó
                } else {
                    // chegou a uma ponta (foto): começa a sumir (uma única vez)
                    p.t = 1.0;
                    if (p.speed > 0.0) {
                        p.speed = 0.0;
                        p.life = max(p.age / 0.9, p.age + 0.01);
                    }
                }
            } else {
                p.t = E.growth; // ponta em crescimento
            }
        }

        float2 base = bezier(E.p0, E.p1, E.p2, E.p3, p.t);
        float2 tg = normalize(bezierTangent(E.p0, E.p1, E.p2, E.p3, p.t) + 1e-4);
        float2 nrm = float2(-tg.y, tg.x);

        // Caminho de micélio: cada partícula corre num "fio" (hifa) que serpenteia em volta da
        // linha e a cruza várias vezes. Fios são curvas senoidais compartilhadas por muitas
        // partículas (por isso aparecem como traçados nítidos). Ao passar por um nó, a
        // partícula pode trocar de fio: o fio diverge, como a ramificação.
        // em redes grandes (zoom baixo) alarga a faixa para os fios continuarem visíveis na tela
        float zoomBand = clamp(0.75 / max(u.zoom, 0.01), 1.0, 2.2);
        float band = (2.0 + 6.0 * E.pad) * mix(1.2, 0.7, p.t) * zoomBand;
        float agit = clamp(u.turbMag * (1.0 / 46.0), 1.0, 2.5);
        uint hs = hash32(uint(p.pad2) * 2654435761u + 12345u);
        float h1 = float(hs & 255u) / 255.0;
        float h2 = float((hs >> 8) & 255u) / 255.0;
        float h3 = float((hs >> 16) & 255u) / 255.0;
        float dist = mix(E.dist0, E.dist1, p.t);
        float ph = h2 * 6.2831853 + u.time * (0.2 + 0.25 * h1);
        float om = 0.022 + 0.035 * h1;
        float amp = band * (0.45 + 0.85 * h3) * (1.0 + 0.35 * (agit - 1.0));
        float target = amp * (sin(dist * om + ph) + 0.35 * sin(dist * om * 2.3 + ph * 1.7));
        float jit = (float(hash32(p.seed) & 255u) / 255.0 - 0.5) * 2.0 * band * 0.07;
        float off = p.lateral.x;
        off += (target + jit - off) * min(1.0, 8.0 * dt);   // suaviza trocas de fio
        // vento: deslocamento que volta sozinho (mola) e varia por partícula, sem acumular em bordas
        float gust = 0.2 + 1.6 * float(hash32(p.seed ^ 0x51ed270bu) & 255u) / 255.0;
        float wo = p.lateral.y;
        wo += (dot(u.wind, nrm) * 0.02 * gust - wo) * min(1.0, 3.0 * dt);
        p.lateral = float2(off, wo);
        off += wo;
        float2 np = base + nrm * off;
        p.tone = mix(E.tone0, E.tone1, p.t);
        float2 v = (np - p.pos) / max(dt, 1e-4);
        p.vel = mix(p.vel, v, 0.35);
        p.prev = p.pos;
        p.pos = np;
    } else {
        float2 c = curlNoise(p.pos * u.turbFreq * 0.8, u.time);
        float gust = 0.6 + 0.8 * float(hash32(p.seed) & 255u) / 255.0;   // cada partícula pega o vento diferente
        p.vel += (c * u.turbMag * 2.2 + u.wind * gust) * dt;
        p.vel *= (1.0 - 0.9 * dt);
        p.prev = p.pos;
        p.pos += p.vel * dt;
    }

    particles[gid] = p;
}

// MARK: - Partículas (traços luminosos)

struct PVOut {
    float4 position [[position]];
    float2 uv;
    float4 color;
};

vertex PVOut particleVertex(uint vid [[vertex_id]],
                            uint iid [[instance_id]],
                            constant Uniforms &u [[buffer(0)]],
                            device const Particle *particles [[buffer(1)]])
{
    Particle p = particles[iid];
    PVOut o;
    o.uv = float2(0.0);
    o.color = float4(0.0);
    o.position = float4(2.0, 2.0, 2.0, 1.0);
    if (p.pad == 0u) return o;

    float a = clamp(p.age / p.life, 0.0, 1.0);
    float fade = smoothstep(0.0, 0.10, a) * (1.0 - smoothstep(0.76, 1.0, a));
    if (fade < 0.002) return o;

    float2 head = toScreen(p.pos, u);
    float spd = length(p.vel);
    float2 dir = spd > 0.5 ? p.vel / spd : float2(1.0, 0.0);
    float tailLen = (p.kind == 0u) ? clamp(spd * 0.07 * u.zoom, 2.0, 14.0)   // riders: fio de hifa mais longo
                                   : clamp(spd * 0.05 * u.zoom, 1.5, 9.0);
    float h = float(hash32(p.seed) & 255u) / 255.0;
    float width = mix(0.7, 1.5, h) * mix(1.0, 0.7, a) * clamp(u.zoom, 0.6, 1.4);

    float2 nrm = float2(-dir.y, dir.x);
    float x = (vid & 1u) ? 1.0 : 0.0;
    float y = (vid & 2u) ? 1.0 : -1.0;
    float2 tailPt = head - dir * tailLen;
    float2 headPt = head + dir * width;
    float2 pt = mix(tailPt, headPt, x) + nrm * y * width;

    o.position = toClip(pt, u);
    o.uv = float2(x, y);
    float kindGain = (p.kind == 1u) ? 0.55 : 0.6;
    // riders: a cor segue a distância ao núcleo; aura: segue a idade
    float ca = a;
    float3 col = ageColor(u, ca);
    float boost = 1.0;   // (riders recalculam ca/col abaixo)
    if (p.kind == 0u) {
        // tom codificado: 10*tipo + distância normalizada à raiz (0 = ramo, 1...5 = relação
        // real (força), 9 = ligação fraca). Todos seguem o mesmo degradê de micélio
        // (menta -> verde); relações mais fortes brilham mais.
        float kf = floor((p.tone + 0.05) * 0.1);
        float frac = clamp(p.tone - kf * 10.0, 0.0, 1.0);
        ca = clamp(frac * 0.85 + a * 0.15, 0.0, 1.0);
        col = ageColor(u, ca);
        if (kf > 8.5) {
            boost = 0.8;   // ligação fraca: só mantém a rede conectada
        } else if (kf > 0.5) {
            // relação real: só verde, e quanto mais forte a conexão, mais brilhante
            col = mix(col, float3(0.78, 1.0, 0.72), 0.25 + 0.1 * (kf - 1.0));
            boost = 1.0 + 0.45 * (kf - 1.0);
        }
        // redes grandes ficam pequenas na tela: sem isso as mesmas partículas se acumulam e estouram em branco
        boost *= clamp(u.zoom / 0.9, 0.22, 1.0);
    }
    o.color = float4(col * (1.0 + 0.9 * (1.0 - a)), fade * u.intensity * kindGain * boost * (0.55 + 0.9 * h));
    return o;
}

fragment float4 particleFragment(PVOut in [[stage_in]])
{
    float across = exp(-in.uv.y * in.uv.y * 3.2);
    float along = pow(saturate(in.uv.x), 1.5) * (1.0 - smoothstep(0.82, 1.0, in.uv.x));
    float a = across * along * in.color.a;
    return float4(in.color.rgb * a, a);
}

// MARK: - Esqueleto da rede (hifas)

struct SkelOut {
    float4 position [[position]];
    float2 uv;
    float  alpha;
    float  tone;
};

vertex SkelOut skeletonVertex(uint vid [[vertex_id]],
                              uint iid [[instance_id]],
                              constant Uniforms &u [[buffer(0)]],
                              device const Edge *edges [[buffer(1)]])
{
    Edge e = edges[iid];
    uint seg = vid >> 1;
    float side = (vid & 1u) ? 1.0 : -1.0;
    float f = float(seg) / float(kSegments);
    float t = f * e.growth;
    float2 w = bezier(e.p0, e.p1, e.p2, e.p3, t);
    float2 tg = bezierTangent(e.p0, e.p1, e.p2, e.p3, t);
    float2 dir = normalize(tg + 1e-4);
    float2 nrm = float2(-dir.y, dir.x);

    float tip = (e.growth < 0.999) ? smoothstep(0.85, 1.0, f) : 0.0;
    float width = (0.8 + 0.9 * e.pad + 2.0 * tip) * clamp(u.zoom, 0.6, 1.4);
    float2 pt = toScreen(w, u) + nrm * side * width;

    // Linha viva: pulsos de luz correm do núcleo para as pontas, contínuos entre ramos
    // (a fase usa a distância absoluta ao núcleo), como o fluxo das partículas.
    float dist = mix(e.dist0, e.dist1, t);
    float wave = 0.5 + 0.5 * sin(dist * 0.045 - u.time * 2.4);
    float pulse = wave * wave * wave * wave;

    SkelOut o;
    o.position = toClip(pt, u);
    o.uv = float2(side, f);
    o.alpha = (0.55 + 1.8 * pulse) * (1.0 - 0.35 * f) * (0.6 + 0.6 * e.pad) + 0.6 * tip;
    o.tone = mix(e.tone0, e.tone1, t);
    return o;
}

fragment float4 skeletonFragment(SkelOut in [[stage_in]],
                                 constant Uniforms &u [[buffer(0)]])
{
    float across = exp(-in.uv.x * in.uv.x * 2.4);
    float a = across * in.alpha * u.intensity * 1.6;
    // mesma cor do fluxo: claro perto do núcleo, verde, laranja nas pontas
    float3 c = ageColor(u, clamp(in.tone * 0.85, 0.0, 1.0));
    return float4(c * a, a);
}

// MARK: - Halo dos nós

struct GlowOut {
    float4 position [[position]];
    float2 uv;
    float  gain;
};

vertex GlowOut glowVertex(uint vid [[vertex_id]],
                          uint iid [[instance_id]],
                          constant Uniforms &u [[buffer(0)]],
                          device const NodeGPU *nodes [[buffer(1)]])
{
    NodeGPU n = nodes[iid];
    float2 corner = float2((vid & 1u) ? 1.0 : -1.0, (vid & 2u) ? 1.0 : -1.0);
    float R = n.radius * u.zoom * 4.2;
    float2 pt = toScreen(n.pos, u) + corner * R;

    float pulse = 0.82 + 0.18 * sin(u.time * 1.4 + n.phase);
    GlowOut o;
    o.position = toClip(pt, u);
    o.uv = corner;
    o.gain = n.appear * pulse * (1.0 + 1.1 * n.selected) * (0.75 + 0.55 * n.pad.x);
    return o;
}

fragment float4 glowFragment(GlowOut in [[stage_in]],
                             constant Uniforms &u [[buffer(0)]])
{
    float r = length(in.uv);
    // halo verde suave + miolo branco-menta brilhante
    float halo = exp(-r * r * 5.0) * 0.28;
    float core = exp(-r * r * 30.0) * 1.5;
    float3 c = mix(u.colMid.rgb, float3(1.0), 0.25) * halo + mix(u.colHead.rgb, float3(1.0), 0.45) * core;
    float a = (halo + core) * in.gain * u.intensity;
    return float4(c * in.gain * u.intensity, a);
}

// MARK: - Pós-processo

struct FSOut {
    float4 position [[position]];
    float2 uv;
};

vertex FSOut fsVertex(uint vid [[vertex_id]])
{
    float2 p = float2(float((vid << 1) & 2u), float(vid & 2u));
    FSOut o;
    o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

fragment float4 blurFragment(FSOut in [[stage_in]],
                             texture2d<float> src [[texture(0)]],
                             constant float2 &stepv [[buffer(0)]])
{
    constexpr sampler smp(filter::linear, address::clamp_to_edge);
    const float off[3] = {0.0, 1.3846153846, 3.2307692308};
    const float wgt[3] = {0.2270270270, 0.3162162162, 0.0702702703};
    float3 c = src.sample(smp, in.uv).rgb * wgt[0];
    for (int i = 1; i < 3; ++i) {
        c += src.sample(smp, in.uv + stepv * off[i]).rgb * wgt[i];
        c += src.sample(smp, in.uv - stepv * off[i]).rgb * wgt[i];
    }
    return float4(c, 1.0);
}

fragment float4 compositeFragment(FSOut in [[stage_in]],
                                  texture2d<float> scene [[texture(0)]],
                                  texture2d<float> bloom1 [[texture(1)]],
                                  texture2d<float> bloom2 [[texture(2)]],
                                  texture2d<float> bloom3 [[texture(3)]],
                                  constant Uniforms &u [[buffer(0)]])
{
    constexpr sampler smp(filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;
    float3 s = scene.sample(smp, uv).rgb;
    float3 b = bloom1.sample(smp, uv).rgb * 0.55
             + bloom2.sample(smp, uv).rgb * 0.70
             + bloom3.sample(smp, uv).rgb * 0.85;
    float3 hdr = s + b * u.bloomStrength;
    float3 col = 1.0 - exp(-hdr * 1.35);

    // A rede é desenhada POR CIMA da floresta (a árvore aparece embaixo): saída com alfa
    // pré-multiplicado — onde não há brilho, fica transparente.
    float n = float(hash32(uint(in.position.x) * 1973u + uint(in.position.y) * 9277u + u.frame * 26699u) >> 8) * (1.0 / 16777216.0);
    float3 outc = max(col + (n - 0.5) / 255.0 * step(0.004, col), 0.0);   // dither só onde há luz
    float a = clamp(max(outc.r, max(outc.g, outc.b)), 0.0, 1.0);
    return float4(min(outc, float3(a)), a);
}
