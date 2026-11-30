#if DEBUG
import SceneKit

/// Janela de visão: com uma árvore em foco, o que das outras árvores fica entre a câmera e ela é
/// recortado no shader (com a borda pontilhada, para não ter um corte seco). Funciona como um funil
/// da câmera até a árvore em foco e para pouco antes dela, então ela própria nunca é cortada.
enum SeeThrough {
    private static let arguments = """
    #pragma arguments
    float3 seeFocus;
    float seeRadius;
    float seeKeep;
    """

    private static let body = """
    if (seeRadius > 0.0) {
        float3 world = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
        float3 eye = scn_frame.inverseViewTransform[3].xyz;
        float3 toFocus = seeFocus - eye;
        float span = max(length(toFocus), 0.001);
        float3 dir = toFocus / span;
        float along = dot(world - eye, dir);
        float off = length(world - (eye + dir * clamp(along, 0.0, span)));
        // funil: estreito junto à câmera, largo na árvore em foco
        float r = seeRadius * mix(0.35, 1.0, clamp(along / span, 0.0, 1.0));
        if (along > 0.0 && along < span - seeKeep && off < r) {
            // borda: uma faixa estreita com pontilhado na escala do pixel da tela (matriz de Bayer 4x4),
            // fino demais para se ver grão; parece uma transição suave
            float edge = smoothstep(r * 0.82, r, off);
            float4 clip = scn_frame.projectionTransform * float4(_surface.position, 1.0);
            float2 pixel = floor((clip.xy / clip.w * 0.5 + 0.5) / scn_frame.inverseResolution);
            int2 cell = int2(fmod(pixel, 4.0));
            const float bayer[16] = { 0.0, 8.0, 2.0, 10.0, 12.0, 4.0, 14.0, 6.0,
                                      3.0, 11.0, 1.0, 9.0, 15.0, 7.0, 13.0, 5.0 };
            float threshold = (bayer[cell.y * 4 + cell.x] + 0.5) / 16.0;
            if (threshold > edge) { discard_fragment(); }
        }
    }
    """

    /// Junta a janela ao shader de fragmento que o material já tiver (o recorte das folhas, por exemplo)
    /// e devolve os materiais da árvore, já desligados.
    static func attach(to root: SCNNode) -> [SCNMaterial] {
        var materials: [SCNMaterial] = []
        var seen = Set<ObjectIdentifier>()
        root.enumerateHierarchy { node, _ in
            for material in node.geometry?.materials ?? [] where seen.insert(ObjectIdentifier(material)).inserted {
                var modifiers = material.shaderModifiers ?? [:]
                modifiers[.fragment] = merged(with: modifiers[.fragment])
                material.shaderModifiers = modifiers
                materials.append(material)
            }
        }
        set(materials, focus: .zero, radius: 0, keep: 0)
        return materials
    }

    static func set(_ materials: [SCNMaterial], focus: SIMD3<Float>, radius: Float, keep: Float) {
        let point = NSValue(scnVector3: SCNVector3(focus.x, focus.y, focus.z))
        for material in materials {
            material.setValue(point, forKey: "seeFocus")
            material.setValue(NSNumber(value: radius), forKey: "seeRadius")
            material.setValue(NSNumber(value: keep), forKey: "seeKeep")
        }
    }

    /// Um shader modifier só tem uma seção de argumentos e uma de corpo: junta as duas partes.
    private static func merged(with existing: String?) -> String {
        guard let existing, !existing.isEmpty else { return arguments + "\n#pragma body\n" + body }
        var extraArguments = ""
        var extraBody = existing
        if let range = existing.range(of: "#pragma body") {
            let head = existing[..<range.lowerBound]
            extraBody = String(existing[range.upperBound...])
            extraArguments = head.replacingOccurrences(of: "#pragma arguments", with: "")
        }
        return arguments + "\n" + extraArguments + "\n#pragma body\n" + body + "\n" + extraBody
    }
}
#endif
