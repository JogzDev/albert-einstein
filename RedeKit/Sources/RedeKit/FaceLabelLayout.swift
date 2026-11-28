import Foundation

public enum FaceLabelLayout {
    /// Reserve the other faces and each accepted badge. Dense photos may leave a face without room for a badge.
    public static func place(faces: [CGRect], sizes: [CGSize?], in bounds: CGRect) -> [CGRect?] {
        let area = bounds.insetBy(dx: 3, dy: 3)
        guard area.width > 0, area.height > 0 else { return Array(repeating: nil, count: faces.count) }
        let gap: CGFloat = 4
        var reserved = faces.map { $0.insetBy(dx: -1, dy: -1) }
        var badges = Array<CGRect?>(repeating: nil, count: faces.count)
        let order = faces.indices.filter { $0 < sizes.count && sizes[$0] != nil }
            .sorted { (faces[$0].minY, faces[$0].minX, $0) < (faces[$1].minY, faces[$1].minX, $1) }

        for index in order {
            guard let size = sizes[index], size.height <= area.height else { continue }
            let face = faces[index]
            for width in [min(size.width, area.width), min(size.width, area.width, 58)] {
                guard width >= min(size.width, 26), width > 0 else { continue }
                func badge(_ x: CGFloat, _ y: CGFloat) -> CGRect {
                    CGRect(x: x, y: y, width: width, height: size.height)
                }
                func available(_ frame: CGRect) -> Bool {
                    area.contains(frame) && !reserved.contains { $0.intersects(frame) }
                }
                let alignedX = min(area.maxX - width, max(area.minX, face.midX - width / 2))
                let y = min(area.maxY - size.height, max(area.minY, face.midY - size.height / 2))
                let beside = [badge(face.maxX + gap, y), badge(face.minX - gap - width, y),
                              badge(alignedX, face.minY - gap - size.height), badge(alignedX, face.maxY + gap)]
                let displaced = beside.first(where: available) ?? stride(from: area.minY, through: area.maxY - size.height,
                                                                           by: max(8, size.height * 0.55)).flatMap { y in
                    stride(from: area.minX, through: area.maxX - width, by: max(9, width * 0.28)).map { badge($0, y) }
                    + [badge(area.maxX - width, y)]
                }.filter(available).min {
                    hypot($0.midX - face.midX, $0.midY - face.midY) < hypot($1.midX - face.midX, $1.midY - face.midY)
                }
                if let displaced {
                    badges[index] = displaced
                    reserved.append(displaced.insetBy(dx: -2, dy: -2))
                    break
                }
            }
        }
        return badges
    }
}
