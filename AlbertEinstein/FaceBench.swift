#if DEBUG
import Foundation
import Photos
import RedeKit
import SwiftData
import UIKit

/// Read-only aggregate diagnostics. Never loads pixels, runs analysis or writes the store.
enum FaceStats {
    static var isRequested: Bool { UserDefaults.standard.bool(forKey: "faceStats") }

    static func runIfRequested(in context: ModelContext) async {
        guard isRequested else { return }
        guard !Undo.isSessionOnly else {
            print("FACE_STATS FAILED persistent store unavailable")
            exit(1)
        }
        do {
            let snapshot = try FaceStoredSnapshot(in: context)
            let people = try context.fetch(FetchDescriptor<Person>(sortBy: [SortDescriptor(\.name)]))
            let suggestions = await FaceIndex.suggestions(faces: snapshot.faces, trees: snapshot.trees)
            let faceByID = Dictionary(uniqueKeysWithValues: snapshot.faces.map { ($0.id.uuidString, $0) })
            let personByID = Dictionary(uniqueKeysWithValues: people.map { ($0.id.uuidString, $0) })
            print("FACE_STATS total faces=\(snapshot.faces.count) named=\(snapshot.faces.count { $0.person != nil }) people=\(people.count) analysisVersion=\(FaceAnalyzer.analysisVersion)")
            for person in people {
                let faces = snapshot.faces.filter { $0.person == person }
                let counts = snapshot.counts(for: faces)
                print("FACE_STATS person name=\(lineName(person.name)) faces=\(faces.count) photos=\(counts.photos) moments=\(counts.moments) junkProxy=\(junkProxy(faces))")
            }
            for suggestion in suggestions {
                let faces = suggestion.faceIDs.compactMap { faceByID[$0] }
                let counts = snapshot.counts(for: faces)
                let name = suggestion.personID.flatMap { personByID[$0]?.name } ?? "nova"
                print("FACE_STATS suggestion person=\(lineName(name)) faces=\(faces.count) photos=\(counts.photos) moments=\(counts.moments)")
            }
            exit(0)
        } catch {
            // A store error may include identifiers. Keep diagnostics aggregate-only.
            print("FACE_STATS FAILED could not read persistent store")
            exit(1)
        }
    }

    private static func lineName(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Normalize each sample, subtract it from the sum, then normalize the remaining centroid.
    /// Missing/invalid embeddings and a singleton have no measurable leave-one-out cosine.
    private static func junkProxy(_ faces: [Face]) -> Int {
        let vectors = faces.compactMap { face -> [Double]? in
            let values = face.embeddingValues.map(Double.init)
            let norm = values.reduce(0) { $0 + $1 * $1 }.squareRoot()
            guard norm.isFinite, norm > 0 else { return nil }
            return values.map { $0 / norm }
        }
        var count = 0
        for (dimension, samples) in Dictionary(grouping: vectors, by: \.count) {
            guard samples.count > 1 else { continue }
            var sum = [Double](repeating: 0, count: dimension)
            for sample in samples {
                for index in sum.indices { sum[index] += sample[index] }
            }
            for sample in samples {
                let remainder = zip(sum, sample).map { $0 - $1 }
                let norm = remainder.reduce(0) { $0 + $1 * $1 }.squareRoot()
                guard norm.isFinite, norm > 0 else { continue }
                let cosine = zip(sample, remainder).reduce(0) { $0 + $1.0 * $1.1 } / norm
                if cosine < 0.25 { count += 1 }
            }
        }
        return count
    }
}

/// Shared persisted snapshot for both diagnostics, including the production moment grouping.
private struct FaceStoredSnapshot {
    let faces: [Face]
    let trees: [Tree]
    let moments: [String: String]

    init(in context: ModelContext) throws {
        faces = try context.fetch(FetchDescriptor<Face>()).sorted { $0.id.uuidString < $1.id.uuidString }
        trees = try context.fetch(FetchDescriptor<Tree>())
        var moments: [String: String] = [:]
        for tree in trees {
            for moment in tree.moments.dated {
                for photoID in moment.photoIDs { moments[photoID] = moment.id }
            }
        }
        self.moments = moments
    }

    func counts(for faces: [Face]) -> (photos: Int, moments: Int) {
        let photos = Set(faces.compactMap { $0.photo?.localIdentifier })
        // Prefixes keep undated/missing photos distinct from calculated moment IDs.
        let keys = Set(photos.map { photo in moments[photo].map { "moment/" + $0 } ?? "photo/" + photo })
        return (photos.count, keys.count)
    }
}

/// Exports existing records only. No Vision/Core ML calls, store writes or gallery reconciliation.
enum FaceExport {
    static var isRequested: Bool {
        UserDefaults.standard.bool(forKey: "faceExport") || UserDefaults.standard.bool(forKey: "faceExportWipe")
    }

    static func runIfRequested(in context: ModelContext) async {
        guard isRequested else { return }
        let directory = URL.documentsDirectory.appending(path: "faces-export")
        do {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
            if UserDefaults.standard.bool(forKey: "faceExportWipe") {
                print("FACE_EXPORT wiped")
                exit(0)
            }
            guard !Undo.isSessionOnly else {
                print("FACE_EXPORT FAILED persistent store unavailable")
                exit(1)
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let snapshot = try FaceStoredSnapshot(in: context)
            let faces = snapshot.faces
            let trees = snapshot.trees
            let moments = snapshot.moments
            let suggestions = await FaceIndex.suggestions(faces: faces, trees: trees)
            let null = NSNull()
            let dateFormatter = ISO8601DateFormatter()
            var rows: [[String: Any]] = []
            var missingCrops = 0
            // Keep at most one upright photo in memory, reusing the production orientation/loading path.
            let byPhoto = Dictionary(grouping: faces) { $0.photo?.localIdentifier ?? "" }
            for photoID in byPhoto.keys.sorted() {
                let image = photoID.isEmpty ? nil : await PhotoLibrary.uprightImage(for: photoID, maxSide: 1600)
                for face in byPhoto[photoID] ?? [] {
                    let file = "\(face.id.uuidString).jpg"
                    let crop = image.flatMap { cropJPEG($0, box: face.box) }
                    if let crop { try crop.write(to: directory.appending(path: file), options: .atomic) }
                    else { missingCrops += 1 }
                    let photo = face.photo
                    let side = image.map { min(face.width * Double($0.width), face.height * Double($0.height)) }
                    rows.append([
                        "id": face.id.uuidString,
                        "photoID": photo?.localIdentifier as Any? ?? null,
                        "tree": photo?.tree?.name as Any? ?? null,
                        "date": photo?.date.map { dateFormatter.string(from: $0) } as Any? ?? null,
                        "momentID": moments[photoID] as Any? ?? null,
                        "analysisVersion": photo?.analysisVersion as Any? ?? null,
                        "box": [face.x, face.y, face.width, face.height],
                        "side": side as Any? ?? null,
                        "sideSource": "estimated_from_current_upright_image_1600",
                        "imageWidth": image?.width as Any? ?? null,
                        "imageHeight": image?.height as Any? ?? null,
                        "quality": null, "confidence": null, "pose": null, "alignmentMethod": null,
                        "person": face.person?.name as Any? ?? null,
                        "personID": face.person?.id.uuidString as Any? ?? null,
                        "embedding": face.embeddingValues,
                        "file": crop == nil ? null : file as Any,
                        "cropStatus": crop == nil ? "unavailable_or_invalid_box" : "ok"
                    ])
                }
            }
            let payload: [String: Any] = [
                "schemaVersion": 1,
                "analysisVersion": FaceAnalyzer.analysisVersion,
                "maxDistance": FaceClustering.maxDistance,
                "minPhotosForNewPerson": FaceClustering.minPhotosForNewPerson,
                "minSide": Double(FaceAnalyzer.minSide),
                "faces": rows,
                "suggestions": suggestions.map { suggestion -> [String: Any] in
                    ["personID": suggestion.personID as Any? ?? null, "faceIDs": suggestion.faceIDs]
                }
            ]
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: directory.appending(path: "faces.json"), options: .atomic)
            print("FACE_EXPORT done faces=\(rows.count) missingCrops=\(missingCrops)")
            exit(0)
        } catch {
            print("FACE_EXPORT FAILED \(error)")
            exit(1)
        }
    }

    /// Bounding-box crop, not the historical model-aligned input (alignment was never stored).
    private static func cropJPEG(_ image: CGImage, box: CGRect) -> Data? {
        guard [box.minX, box.minY, box.width, box.height].allSatisfy(\.isFinite),
              box.width > 0, box.height > 0 else { return nil }
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let rect = CGRect(x: box.minX * width, y: (1 - box.maxY) * height,
                          width: box.width * width, height: box.height * height)
            .insetBy(dx: -box.width * width * 0.2, dy: -box.height * height * 0.2)
            .integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !rect.isNull, !rect.isEmpty, let crop = image.cropping(to: rect) else { return nil }
        let scale = min(1, 192 / CGFloat(max(crop.width, crop.height)))
        let size = CGSize(width: CGFloat(crop.width) * scale, height: CGFloat(crop.height) * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { _ in
            UIImage(cgImage: crop).draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

/// Dev-only calibration dump. Launch with `-faceBench <n>`: analyzes the newest n photos and writes
/// Documents/bench (aligned crops + faces.json, unaligned dropped crops + dropped.json), copied to the Mac
/// with devicectl. Quits when done.
// ponytail: keep only while the model or threshold may change; delete before V2. Crops are pixels, so wipe the app after a run.
enum FaceBench {
    private struct Row: Encodable {
        let file: String
        let photoID: String
        let date: Date?
        let latitude: Double?
        let longitude: Double?
        let box: [Double] // x, y, width, height, normalized, lower-left origin
        let side: Double  // pixels in the analyzed image; the app skips faces under FaceAnalyzer.minSide
        let alignmentMethod: String // pupils = original path; regions = at least one fallback
        let embedding: [Float]
    }

    private struct DroppedRow: Encodable {
        let file: String
        let photoID: String
        let side: Double
        let box: [Double] // x, y, width, height, normalized, lower-left origin (before padding)
        let reason: String
    }

    static func runIfRequested() async {
        // `-faceBenchWipe YES` deletes the last run's crops without reinstalling (which drops the profile trust).
        if UserDefaults.standard.bool(forKey: "faceBenchWipe") {
            try? FileManager.default.removeItem(at: URL.documentsDirectory.appending(path: "bench"))
            print("BENCH wiped")
            exit(0)
        }
        let count = UserDefaults.standard.integer(forKey: "faceBench")
        guard count > 0, await PhotoLibrary.requestAccess() else { return }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = count
        // Same photos the app can import: screenshots never enter a tree.
        options.predicate = NSPredicate(format: "(mediaSubtypes & %d) == 0", PHAssetMediaSubtype.photoScreenshot.rawValue)
        let result = PHAsset.fetchAssets(with: .image, options: options)
        var assets: [PHAsset] = []
        result.enumerateObjects { asset, _, _ in assets.append(asset) }

        let dir = URL.documentsDirectory.appending(path: "bench")
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let start = Date.now
        var rows: [Row] = []
        var dropped: [DroppedRow] = []
        var unreadable = 0
        var writeFailures = 0
        func write(_ data: Data?, file: String) {
            do {
                guard let data else {
                    writeFailures += 1
                    print("BENCH missing crop file=\(file)")
                    return
                }
                try data.write(to: dir.appending(path: file))
            } catch {
                writeFailures += 1
                print("BENCH write failed file=\(file) error=\(error)")
            }
        }
        for (i, asset) in assets.enumerated() {
            guard let analysis = try? await FaceAnalyzer.analyzeForBench(asset.localIdentifier) else {
                unreadable += 1
                continue
            }
            for (j, face) in analysis.faces.enumerated() {
                let file = "\(i)_\(j).png"
                write(face.cropPNG, file: file)
                let b = face.box
                rows.append(Row(
                    file: file, photoID: asset.localIdentifier, date: asset.creationDate,
                    latitude: asset.location?.coordinate.latitude, longitude: asset.location?.coordinate.longitude,
                    box: [b.minX, b.minY, b.width, b.height], side: face.side,
                    alignmentMethod: face.alignmentMethod.rawValue, embedding: face.embedding
                ))
            }
            for (j, face) in analysis.dropped.enumerated() {
                let file = "dropped_\(i)_\(j).png"
                write(face.cropPNG, file: file)
                let b = face.box
                dropped.append(DroppedRow(
                    file: file, photoID: asset.localIdentifier, side: face.side,
                    box: [b.minX, b.minY, b.width, b.height], reason: face.reason.rawValue
                ))
            }
            if i % 25 == 0 { print("BENCH \(i + 1)/\(assets.count) faces=\(rows.count)") }
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            write(try encoder.encode(rows), file: "faces.json")
            write(try encoder.encode(dropped), file: "dropped.json")
        } catch {
            writeFailures += 1
            print("BENCH encode failed error=\(error)")
        }
        let reasons = FaceAnalyzer.DropReason.allCases.map { reason in
            "\(reason.rawValue)=\(dropped.filter { $0.reason == reason.rawValue }.count)"
        }.joined(separator: " ")
        print("BENCH done photos=\(assets.count) unreadable=\(unreadable) faces=\(rows.count) dropped=\(dropped.count) \(reasons) writeFailures=\(writeFailures) seconds=\(Int(Date.now.timeIntervalSince(start)))")
        exit(0)
    }
}
#endif
