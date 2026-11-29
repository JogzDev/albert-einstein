import CoreGraphics
import Foundation
import SwiftData

/// A subject the user creates (RN03). Deleting it removes its photos from the app, never from the Galeria (RN01).
@Model
final class Tree {
    var name: String
    var createdAt: Date
    var species: String = "ipe"
    /// Formato e cor escolhidos na floresta. Vazios em árvores antigas: valem os da espécie.
    var shape: String?
    var colorHex: Int?
    /// Ordered UUIDs: naming and planting are separate, and appending preserves existing lanes.
    var plantedPersonIDs: [String] = []
    var didPrepareAlbums: Bool = false

    @Relationship(deleteRule: .cascade, inverse: \Album.tree)
    var albums: [Album] = []

    @Relationship(deleteRule: .cascade, inverse: \Photo.tree)
    var photos: [Photo] = []

    init(name: String, species: String = "ipe") {
        self.name = name
        self.species = species
        self.createdAt = .now
    }
}

extension ModelContext {
    /// Undo snapshots every object a cascade deletes, and SwiftData crashes on one that is still unloaded
    /// (iOS 26 "Unexpected backing data for snapshot creation", iOS 27 "A snapshot should exist").
    /// Loading the tree's photos and faces first keeps "Apagar" undoable (RN10). Check: `-cascadeRepro YES`.
    func deleteTree(_ tree: Tree) {
        for album in tree.albums { _ = album.photos.count }
        for photo in tree.photos {
            for face in photo.faces { _ = face.x }
        }
        delete(tree)
    }
}

/// A reference to a Galeria asset, never its pixels (RN01). Exists once in the whole app (RN02).
@Model
final class Photo {
    @Attribute(.unique) var localIdentifier: String
    var date: Date?
    var latitude: Double?
    var longitude: Double?
    // Optional because SwiftData can briefly see a to-one as nil during deletes and migrations.
    var tree: Tree?
    var albums: [Album] = []
    // New stores and lightweight migrations start pending, including previously analyzed photos.
    var analysisVersion: Int = 0
    var analysisDate: Date?
    /// Typed text and normalized ink strokes written on the print, independent of the original image.
    var polaroidNote: Data?

    @Relationship(deleteRule: .cascade, inverse: \Face.photo)
    var faces: [Face] = []

    init(localIdentifier: String, date: Date?, latitude: Double?, longitude: Double?, tree: Tree?) {
        self.localIdentifier = localIdentifier
        self.date = date
        self.latitude = latitude
        self.longitude = longitude
        self.tree = tree
    }
}

/// Exists only once the user gives a name (RN06). Lives across trees (RN05).
@Model
final class Person {
    var id = UUID()
    var name: String
    /// The owner is always planted and occupies the central root.
    var isOwner = false

    @Relationship(deleteRule: .nullify, inverse: \Face.person)
    var faces: [Face] = []

    init(name: String) {
        self.name = name
    }
}

/// A face found on device (RN08). Stores numbers, never pixels (RN01).
@Model
final class Face {
    var id = UUID()
    // Normalized box in the upright photo, lower-left origin (Vision's convention).
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    /// 512 Float32 from AdaFace, already L2-normalized. Data is 2 KB; [Float] would be encoded element by element.
    var embedding: Data
    var photo: Photo?
    var person: Person?

    init(box: CGRect, embedding: [Float], photo: Photo) {
        x = box.minX
        y = box.minY
        width = box.width
        height = box.height
        self.embedding = embedding.withUnsafeBufferPointer { Data(buffer: $0) }
        self.photo = photo
    }

    var box: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    var embeddingValues: [Float] {
        embedding.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}
