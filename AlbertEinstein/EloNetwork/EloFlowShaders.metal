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
    float  boost;         // rider: 0…1, rampa do aumento de velocidade nas linhas acesas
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

/// Linha acesa pelo foco: o renderer codifica o tipo em tone0 (10 = linha das fotos de quem foi tocado).
inline bool elo_isLit(Edge E) {
    return floor((E.tone0 + 0.05) * 0.1) == 10.0;
}

// MARK: - Utilidades

inline uint elo_hash32(uint x) {
    x ^= x >> 16; x *= 0x7feb352du;
    x ^= x >> 15; x *= 0x846ca68bu;
    x ^= x >> 16;
    return x;
}

inline float elo_rnd(thread uint &s) {
    s = elo_hash32(s + 0x9e3779b9u);
    return float(s >> 8) * (1.0 / 16777216.0);
}

inline float elo_hash2(float2 p) {
    int2 i = int2(p);
    return float(elo_hash32(uint(i.x) * 73856093u ^ uint(i.y) * 19349663u) >> 8) * (1.0 / 16777216.0);
}

inline float elo_vnoise(float2 p) {
    float2 i = floor(p);
    float2 f = p - i;
    float2 w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float a = elo_hash2(i);
    float b = elo_hash2(i + float2(1.0, 0.0));
    float c = elo_hash2(i + float2(0.0, 1.0));
    float d = elo_hash2(i + float2(1.0, 1.0));
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

inline float elo_psi(float2 q, float t) {
    float n1 = elo_vnoise(q + float2(t * 0.17, t * 0.11));
    float n2 = elo_vnoise(q * 2.13 + float2(17.3 - t * 0.23, 5.1 + t * 0.19));
    return n1 * 0.65 + n2 * 0.35;
}

// Ruído de curl 2D: campo sem divergência, dá o movimento "fluido" do TouchDesigner.
inline float2 elo_curlNoise(float2 q, float t) {
    const float e = 0.07;
    float dx = elo_psi(q + float2(e, 0.0), t) - elo_psi(q - float2(e, 0.0), t);
    float dy = elo_psi(q + float2(0.0, e), t) - elo_psi(q - float2(0.0, e), t);
    return float2(dy, -dx) / (2.0 * e);
}

inline float2 elo_bezier(float2 a, float2 b, float2 c, float2 d, float t) {
    float u = 1.0 - t;
    return u * u * u * a + 3.0 * u * u * t * b + 3.0 * u * t * t * c + t * t * t * d;
}

inline float2 elo_bezierTangent(float2 a, float2 b, float2 c, float2 d, float t) {
    float u = 1.0 - t;
    return 3.0 * u * u * (b - a) + 6.0 * u * t * (c - b) + 3.0 * t * t * (d - c);
}

inline float2 elo_toScreen(float2 w, constant Uniforms &u) {
    return (w - u.cam) * u.zoom + u.viewSize * 0.5;
}

inline float4 elo_toClip(float2 pt, constant Uniforms &u) {
    return float4(pt.x / u.viewSize.x * 2.0 - 1.0, 1.0 - pt.y / u.viewSize.y * 2.0, 0.0, 1.0);
}

inline float3 elo_ageColor(constant Uniforms &u, float a) {
    if (a < 0.30) return mix(u.colHead.rgb, u.colMid.rgb, a / 0.30);
    if (a < 0.62) return u.colMid.rgb;
    return mix(u.colMid.rgb, u.colTail.rgb, (a - 0.62) / 0.38);
}

// MARK: - Simulação

kernel void elo_updateParticles(device Particle *particles [[buffer(0)]],
                            constant Uniforms &u [[buffer(1)]],
                            device const Edge *edges [[buffer(2)]],
                            device const uint *childIdx [[buffer(3)]],
                            device const NodeGPU *nodes [[buffer(4)]],
                            uint gid [[thread_position_in_grid]])
{
    if (gid >= u.particleCount) return;

    Particle p = particles[gid];
    uint s = elo_hash32(gid * 747796405u + u.frame * 2891336453u + p.seed);
    float dt = u.dt;

    bool unborn = (p.pad == 0u);
    p.age += dt;

    // Rider cuja aresta deixou de existir (rede reiniciada): morre.
    if (!unborn && p.kind == 0u && p.edge >= u.edgeCount) p.age = p.life;

    if (unborn || p.age >= p.life) {
        // ---- Nascimento ----
        bool rider = u.edgeCount > 0u && gid < u.riderCount;
        if (rider) {
            float r = elo_rnd(s);
            uint low = 0;
            uint high = u.edgeCount - 1;
            while (low < high) {
                uint middle = low + (high - low) / 2;
                if (edges[middle].cdf < r) low = middle + 1;
                else high = middle;
            }
            uint e = low;
            Edge E = edges[e];
            p.kind = 0u;
            p.edge = e;
            p.t = elo_rnd(s) * E.growth;
            p.speed = 16.0 + 20.0 * elo_rnd(s);   // pontos por segundo
            p.life = 4.4 + 5.2 * elo_rnd(s);
            // lateral.x = desvio normal ao longo do fio; lateral.y = desvio do vento
            p.lateral = float2((elo_rnd(s) - 0.5) * 2.0 * (0.8 + 2.0 * E.pad), 0.0);
            p.pad2 = floor(elo_rnd(s) * 8.0);   // índice do fio (hifa)
            p.boost = elo_isLit(E) ? 1.0 : 0.0;
            float2 b0 = elo_bezier(E.p0, E.p1, E.p2, E.p3, p.t);
            float2 t0 = normalize(elo_bezierTangent(E.p0, E.p1, E.p2, E.p3, p.t) + 1e-4);
            p.pos = b0 + float2(-t0.y, t0.x) * p.lateral.x;
            p.tone = mix(E.tone0, E.tone1, p.t);
            float2 tg = elo_bezierTangent(E.p0, E.p1, E.p2, E.p3, p.t);
            p.vel = normalize(tg + 1e-4) * p.speed;
        } else if (u.nodeCount > 0u) {
            // o núcleo emite mais: forma o miolo denso e claro da referência
            // (sem núcleo, todos os nós emitem por igual)
            bool hasCore = nodes[0].pad.y > 0.5;
            uint n = (hasCore && elo_rnd(s) < 0.22) ? 0u : min(uint(elo_rnd(s) * float(u.nodeCount)), u.nodeCount - 1u);
            NodeGPU N = nodes[n];
            float ang = elo_rnd(s) * 6.2831853;
            float2 d = float2(cos(ang), sin(ang));
            p.kind = 1u;
            p.edge = n;                 // aura: lembra de que nó nasceu (some junto com ele)
            p.tone = N.pad.x;
            p.t = 0.0;
            p.speed = 0.0;
            // vida curta: a nuvem fica junto dos nós (vivendo muito, ela se espalhava pela grama toda)
            p.life = 2.0 + 2.6 * elo_rnd(s);
            p.lateral = float2(0.0);
            // nasce dentro do núcleo e sai devagar: forma a bola densa e clara
            p.pos = N.pos + d * N.radius * (0.15 + 0.85 * elo_rnd(s));
            p.vel = d * (5.0 + 20.0 * elo_rnd(s));
            // nó que ainda não apareceu, ou fora da seleção, não emite
            if (N.appear < 0.05 || N.pad.x < 0.01) p.life = 0.0;
        } else {
            p.kind = 1u;
            p.life = 0.0;
            p.pos = float2(0.0);
            p.vel = float2(0.0);
        }
        p.prev = p.pos;
        p.age = unborn ? elo_rnd(s) * p.life * 0.95 : 0.0;
        p.pad = 1u;
        if (p.life <= 0.0) { p.life = 1.0; p.age = 1.0; }
        particles[gid] = p;
        return;
    }

    // ---- Movimento ----
    if (p.kind == 0u) {
        Edge E = edges[p.edge];
        // nas linhas acesas (pessoa em foco e suas fotos) corre 30% mais rápido; a rampa
        // linear de ~0,8 s passa por smoothstep, então acelera e desacelera suave
        p.boost = clamp(p.boost + (elo_isLit(E) ? dt : -dt) * 1.25, 0.0, 1.0);
        float ease = p.boost * p.boost * (3.0 - 2.0 * p.boost);
        p.t += p.speed * (1.0 + 0.3 * ease) * dt / max(E.length, 20.0);

        if (p.t >= E.growth) {
            if (E.growth >= 0.999) {
                if (E.childCount > 0u) {
                    // chegou a um nó interno: segue para uma das arestas filhas
                    uint k = min(uint(elo_rnd(s) * float(E.childCount)), E.childCount - 1u);
                    p.edge = childIdx[E.childStart + k];
                    p.t = 0.0;
                    E = edges[p.edge];
                    if (elo_rnd(s) < 0.5) p.pad2 = floor(elo_rnd(s) * 8.0);   // troca de fio no nó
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

        float2 base = elo_bezier(E.p0, E.p1, E.p2, E.p3, p.t);
        float2 tg = normalize(elo_bezierTangent(E.p0, E.p1, E.p2, E.p3, p.t) + 1e-4);
        float2 nrm = float2(-tg.y, tg.x);

        // Caminho de micélio: cada partícula corre num "fio" (hifa) que serpenteia em volta da
        // linha e a cruza várias vezes. Fios são curvas senoidais compartilhadas por muitas
        // partículas (por isso aparecem como traçados nítidos). Ao passar por um nó, a
        // partícula pode trocar de fio: o fio diverge, como a ramificação.
        // em redes grandes (zoom baixo) alarga a faixa para os fios continuarem visíveis na tela
        float zoomBand = clamp(0.75 / max(u.zoom, 0.01), 1.0, 1.6);
        // faixa estreita: os fios desenham a linha em vez de uma nuvem larga em volta dela
        float band = (1.0 + 3.0 * E.pad) * mix(1.2, 0.7, p.t) * zoomBand;
        float agit = clamp(u.turbMag * (1.0 / 46.0), 1.0, 2.5);
        uint hs = elo_hash32(uint(p.pad2) * 2654435761u + 12345u);
        float h1 = float(hs & 255u) / 255.0;
        float h2 = float((hs >> 8) & 255u) / 255.0;
        float h3 = float((hs >> 16) & 255u) / 255.0;
        float dist = mix(E.dist0, E.dist1, p.t);
        float ph = h2 * 6.2831853 + u.time * (0.2 + 0.25 * h1);
        float om = 0.022 + 0.035 * h1;
        float amp = band * (0.45 + 0.85 * h3) * (1.0 + 0.35 * (agit - 1.0));
        float target = amp * (sin(dist * om + ph) + 0.35 * sin(dist * om * 2.3 + ph * 1.7));
        float jit = (float(elo_hash32(p.seed) & 255u) / 255.0 - 0.5) * 2.0 * band * 0.07;
        float off = p.lateral.x;
        off += (target + jit - off) * min(1.0, 8.0 * dt);   // suaviza trocas de fio
        // vento: deslocamento que volta sozinho (mola) e varia por partícula, sem acumular em bordas
        float gust = 0.2 + 1.6 * float(elo_hash32(p.seed ^ 0x51ed270bu) & 255u) / 255.0;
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
        // aura: acompanha o nó de onde nasceu. Nó que sumiu (foco) apaga a nuvem dele junto;
        // nó que deixou de existir mata a partícula na hora — nada fica voando no lugar.
        if (p.edge >= u.nodeCount) {
            p.age = p.life;
            p.tone = 0.0;
            particles[gid] = p;
            return;
        }
        p.tone = nodes[p.edge].pad.x;
        float2 c = elo_curlNoise(p.pos * u.turbFreq * 0.8, u.time);
        float gust = 0.6 + 0.8 * float(elo_hash32(p.seed) & 255u) / 255.0;   // cada partícula pega o vento diferente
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

vertex PVOut elo_particleVertex(uint vid [[vertex_id]],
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

    float2 head = elo_toScreen(p.pos, u);
    float spd = length(p.vel);
    float2 dir = spd > 0.5 ? p.vel / spd : float2(1.0, 0.0);
    float tailLen = (p.kind == 0u) ? clamp(spd * 0.07 * u.zoom, 2.0, 14.0)   // riders: fio de hifa mais longo
                                   : clamp(spd * 0.05 * u.zoom, 1.5, 9.0);
    float h = float(elo_hash32(p.seed) & 255u) / 255.0;
    float width = mix(0.7, 1.5, h) * mix(1.0, 0.7, a) * clamp(u.zoom, 0.6, 1.4);

    float2 nrm = float2(-dir.y, dir.x);
    float x = (vid & 1u) ? 1.0 : 0.0;
    float y = (vid & 2u) ? 1.0 : -1.0;
    float2 tailPt = head - dir * tailLen;
    float2 headPt = head + dir * width;
    float2 pt = mix(tailPt, headPt, x) + nrm * y * width;

    o.position = elo_toClip(pt, u);
    o.uv = float2(x, y);
    float kindGain = (p.kind == 1u) ? 0.55 : 0.6;
    // riders: a cor segue a distância ao núcleo; aura: segue a idade
    float ca = a;
    float3 col = elo_ageColor(u, ca);
    float boost = 1.0;   // (riders recalculam ca/col abaixo)
    if (p.kind == 0u) {
        // tom codificado: 10*tipo + distância normalizada à raiz (0 = ramo, 1...5 = relação
        // real (força), 9 = ligação fraca). Todos seguem o mesmo degradê de micélio
        // (menta -> verde); relações mais fortes brilham mais.
        float kf = floor((p.tone + 0.05) * 0.1);
        float frac = clamp(p.tone - kf * 10.0, 0.0, 1.0);
        ca = clamp(frac * 0.85 + a * 0.15, 0.0, 1.0);
        col = elo_ageColor(u, ca);
        if (kf > 10.5) {
            boost = 0.18;  // pessoa tocada: linha que não é dela, apagada
            col *= 0.75;
        } else if (kf > 9.5) {
            col = mix(col, float3(0.92, 1.0, 0.86), 0.65);   // linha das fotos dela, acesa
            boost = 1.7;
        } else if (kf > 8.5) {
            boost = 0.8;   // ligação fraca: só mantém a rede conectada
        } else if (kf > 6.5) {
            boost = 0.09;  // foco: ramo de pessoa não escolhida, escuro
            col *= 0.6;
        } else if (kf > 5.5) {
            // foco: ramo sumindo no lugar; a fração é quanto ainda se vê
            col = elo_ageColor(u, clamp(0.4 + a * 0.3, 0.0, 1.0));
            boost = frac * 0.6;
        } else if (kf > 0.5) {
            // relação real: só verde, e quanto mais forte a conexão, mais brilhante
            col = mix(col, float3(0.78, 1.0, 0.72), 0.25 + 0.1 * (kf - 1.0));
            boost = 1.0 + 0.45 * (kf - 1.0);
        }
        // redes grandes ficam pequenas na tela: sem isso as mesmas partículas se acumulam e estouram em branco
        boost *= clamp(u.zoom / 0.9, 0.22, 1.0);
    }
    if (p.kind == 1u) boost *= clamp(p.tone, 0.0, 1.0);   // aura apaga com o nó dela
    o.color = float4(col * (1.0 + 0.9 * (1.0 - a)), fade * u.intensity * kindGain * boost * (0.55 + 0.9 * h));
    return o;
}

fragment float4 elo_particleFragment(PVOut in [[stage_in]])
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

vertex SkelOut elo_skeletonVertex(uint vid [[vertex_id]],
                              uint iid [[instance_id]],
                              constant Uniforms &u [[buffer(0)]],
                              device const Edge *edges [[buffer(1)]])
{
    Edge e = edges[iid];
    uint seg = vid >> 1;
    float side = (vid & 1u) ? 1.0 : -1.0;
    float f = float(seg) / float(kSegments);
    float t = f * e.growth;
    float2 w = elo_bezier(e.p0, e.p1, e.p2, e.p3, t);
    float2 tg = elo_bezierTangent(e.p0, e.p1, e.p2, e.p3, t);
    float2 dir = normalize(tg + 1e-4);
    float2 nrm = float2(-dir.y, dir.x);

    float tip = (e.growth < 0.999) ? smoothstep(0.85, 1.0, f) : 0.0;
    float width = (0.8 + 0.9 * e.pad + 2.0 * tip) * clamp(u.zoom, 0.6, 1.4);
    float2 pt = elo_toScreen(w, u) + nrm * side * width;

    // Linha viva: pulsos de luz correm do núcleo para as pontas, contínuos entre ramos
    // (a fase usa a distância absoluta ao núcleo), como o fluxo das partículas.
    float dist = mix(e.dist0, e.dist1, t);
    float wave = 0.5 + 0.5 * sin(dist * 0.045 - u.time * 2.4 + float(iid & 3u) * 0.7);
    float pulse = wave * wave * wave * wave;

    SkelOut o;
    o.position = elo_toClip(pt, u);
    o.uv = float2(side, f);
    o.alpha = (0.55 + 1.8 * pulse) * (1.0 - 0.35 * f) * (0.6 + 0.6 * e.pad) + 0.6 * tip;
    o.tone = mix(e.tone0, e.tone1, t);
    return o;
}

fragment float4 elo_skeletonFragment(SkelOut in [[stage_in]],
                                 constant Uniforms &u [[buffer(0)]])
{
    float across = exp(-in.uv.x * in.uv.x * 2.4);
    float a = across * in.alpha * u.intensity * 1.6;
    // mesma cor do fluxo: claro perto do núcleo, verde, laranja nas pontas
    float3 c = elo_ageColor(u, clamp(in.tone * 0.85, 0.0, 1.0));
    return float4(c * a, a);
}

// MARK: - Luz dos ramos na grama

// Faixa larga e suave ao longo de cada ramo: é a luz que a rede joga na grama à volta dela.
// Desenhada numa textura à parte (não aparece direto): o chão e a grama a usam como luz.
vertex SkelOut elo_branchLightVertex(uint vid [[vertex_id]],
                                 uint iid [[instance_id]],
                                 constant Uniforms &u [[buffer(0)]],
                                 device const Edge *edges [[buffer(1)]])
{
    Edge e = edges[iid];
    uint seg = vid >> 1;
    float side = (vid & 1u) ? 1.0 : -1.0;
    float f = float(seg) / float(kSegments);
    float t = f * e.growth;
    float2 w = elo_bezier(e.p0, e.p1, e.p2, e.p3, t);
    float2 tg = elo_bezierTangent(e.p0, e.p1, e.p2, e.p3, t);
    float2 dir = normalize(tg + 1e-4);
    float2 nrm = float2(-dir.y, dir.x);

    // largura em pontos da rede, acompanha o zoom (a luz fica presa ao chão)
    float width = (15.0 + 12.0 * e.pad) * u.zoom;   // faixa fina, colada no ramo
    float2 pt = elo_toScreen(w, u) + nrm * side * width;

    // pulsos de luz correndo da árvore para as pontas
    float dist = mix(e.dist0, e.dist1, t);
    float wave = 0.5 + 0.5 * sin(dist * 0.03 - u.time * 2.0 + float(iid & 3u) * 0.7);

    SkelOut o;
    o.position = elo_toClip(pt, u);
    o.uv = float2(side, f);
    // a luz quase não pisca (só respira um pouco) e some suave na ponta, onde a foto já ilumina
    o.alpha = (0.8 + 0.2 * wave) * (0.55 + 0.6 * e.pad) * (1.0 - smoothstep(0.7, 1.0, f));
    o.tone = mix(e.tone0, e.tone1, t);
    // foco: ramo escurecido (7) quase não ilumina a grama; ramo sumindo (6) apaga junto
    float lkf = floor((e.tone0 + 0.05) * 0.1);
    if (lkf > 10.5) o.alpha *= 0.2;
    else if (lkf > 9.5) o.alpha = min(o.alpha * 2.2, 1.0);
    else if (lkf > 6.5 && lkf < 7.5) o.alpha *= 0.12;
    else if (lkf > 5.5 && lkf < 6.5) o.alpha *= clamp(e.tone0 - 60.0, 0.0, 1.0) * 0.6;
    return o;
}

fragment float4 elo_branchLightFragment(SkelOut in [[stage_in]],
                                    constant Uniforms &u [[buffer(0)]])
{
    // queda suave para os lados, como luz de verdade espalhando no chão
    float x = abs(in.uv.x);
    // chega a zero na borda da faixa: nada de corte visível
    float across = exp(-x * x * 4.5) * (1.0 - x * x);
    float a = across * in.alpha;
    float3 c = elo_ageColor(u, clamp(in.tone * 0.85, 0.0, 1.0));
    return float4(c * a, a);
}

// MARK: - Halo dos nós

struct GlowOut {
    float4 position [[position]];
    float2 uv;
    float  gain;
};

vertex GlowOut elo_glowVertex(uint vid [[vertex_id]],
                          uint iid [[instance_id]],
                          constant Uniforms &u [[buffer(0)]],
                          device const NodeGPU *nodes [[buffer(1)]])
{
    NodeGPU n = nodes[iid];
    float2 corner = float2((vid & 1u) ? 1.0 : -1.0, (vid & 2u) ? 1.0 : -1.0);
    float R = n.radius * u.zoom * 4.2;
    float2 pt = elo_toScreen(n.pos, u) + corner * R;

    float pulse = 0.82 + 0.18 * sin(u.time * 1.4 + n.phase);
    GlowOut o;
    o.position = elo_toClip(pt, u);
    o.uv = corner;
    o.gain = n.appear * pulse * (1.0 + 1.1 * n.selected) * 0.75 * n.pad.x;
    return o;
}

fragment float4 elo_glowFragment(GlowOut in [[stage_in]],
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

vertex FSOut elo_fsVertex(uint vid [[vertex_id]])
{
    float2 p = float2(float((vid << 1) & 2u), float(vid & 2u));
    FSOut o;
    o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

fragment float4 elo_blurFragment(FSOut in [[stage_in]],
                             texture2d<float> src [[texture(0)]],
                             constant float2 &stepv [[buffer(0)]])
{
    constexpr sampler smp(filter::linear, address::clamp_to_edge);
    if (stepv.x != 0.0 && stepv.y != 0.0) {
        // Nos halos distantes, aproxima o desfoque nas duas direções durante a redução de tamanho.
        const float2 offset = stepv * float2(2.3, 4.6);
        float3 sum = float3(0.0);
        for (int y = -1; y <= 1; ++y) {
            for (int x = -1; x <= 1; ++x) {
                const float weight = (x == 0 ? 0.5 : 0.25) * (y == 0 ? 0.5 : 0.25);
                sum += src.sample(smp, in.uv + float2(x, y) * offset).rgb * weight;
            }
        }
        return float4(sum, 1.0);
    }
    const float off[3] = {0.0, 1.3846153846, 3.2307692308};
    const float wgt[3] = {0.2270270270, 0.3162162162, 0.0702702703};
    float3 c = src.sample(smp, in.uv).rgb * wgt[0];
    for (int i = 1; i < 3; ++i) {
        c += src.sample(smp, in.uv + stepv * off[i]).rgb * wgt[i];
        c += src.sample(smp, in.uv - stepv * off[i]).rgb * wgt[i];
    }
    return float4(c, 1.0);
}

fragment float4 elo_compositeFragment(FSOut in [[stage_in]],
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
    float n = float(elo_hash32(uint(in.position.x) * 1973u + uint(in.position.y) * 9277u + u.frame * 26699u) >> 8) * (1.0 / 16777216.0);
    float3 outc = max(col + (n - 0.5) / 255.0 * step(0.004, col), 0.0);   // dither só onde há luz
    float a = clamp(max(outc.r, max(outc.g, outc.b)), 0.0, 1.0);
    return float4(min(outc, float3(a)), a);
}
