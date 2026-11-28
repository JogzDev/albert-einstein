import Foundation

/// The people in an album and the photos they share. The owner remains available to the photo filter.
public struct AlbumGraph: Equatable, Sendable {
    public struct Photo: Equatable, Sendable {
        public let id: String
        public let personIDs: Set<String>
        public let hasUnnamedFaces: Bool

        public init(id: String, personIDs: Set<String>, hasUnnamedFaces: Bool = false) {
            self.id = id
            self.personIDs = personIDs
            self.hasUnnamedFaces = hasUnnamedFaces
        }
    }

    public struct Pair: Hashable, Comparable, Sendable {
        public let first: String
        public let second: String

        public init(_ a: String, _ b: String) {
            first = min(a, b)
            second = max(a, b)
        }

        public static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.first, lhs.second) < (rhs.first, rhs.second)
        }
    }

    public let photoIDsByPerson: [String: [String]]
    public let nodeIDs: Set<String>
    public let connections: [Pair: Int]
    public let sharedPhotoCounts: [Pair: Int]
    public let photos: [Photo]

    /// No selection leaves the whole album visible, including photos without a confirmed face.
    public func photoIDs(containingAll people: [String]) -> Set<String>? {
        guard let first = people.first else { return nil }
        return people.dropFirst().reduce(into: Set(photoIDsByPerson[first, default: []])) { photos, person in
            photos.formIntersection(photoIDsByPerson[person, default: []])
        }
    }

    /// Every pair in a selection must share a photo. A new tap replaces only incompatible people.
    public func selection(_ people: [String], toggling person: String) -> [String] {
        let current = people.filter { photoIDsByPerson[$0] != nil }
        guard photoIDsByPerson[person] != nil else { return current }
        if current.contains(person) { return current.filter { $0 != person } }
        let compatible = current.filter { id in
            sharedPhotoCounts[Pair(id, person), default: 0] > 0
        }
        return compatible + [person]
    }

    /// One selected person sees every photo they appear in. For groups, keep solo and shared photos.
    public func focusedPhotos(for people: [String]) -> [Photo] {
        guard !people.isEmpty else { return [] }
        let selected = Set(people)
        return photos.compactMap { photo in
            let participants = photo.personIDs.intersection(selected)
            let solo = participants.count == 1 && photo.personIDs.count == 1 && !photo.hasUnnamedFaces
            let individual = selected.count == 1 && !participants.isEmpty
            guard individual || participants.count > 1 || solo else { return nil }
            return Photo(id: photo.id, personIDs: participants)
        }
    }

    public init(photos: [Photo], ownerIDs: Set<String>) {
        var peopleByPhoto: [String: Set<String>] = [:]
        var photosWithUnnamedFaces = Set<String>()
        for photo in photos {
            peopleByPhoto[photo.id, default: []].formUnion(photo.personIDs)
            if photo.hasUnnamedFaces { photosWithUnnamedFaces.insert(photo.id) }
        }

        var byPerson: [String: [String]] = [:]
        var pairs: [Pair: Int] = [:]
        for photoID in peopleByPhoto.keys.sorted() {
            let people = peopleByPhoto[photoID, default: []]
            for person in people { byPerson[person, default: []].append(photoID) }
            let visible = people.sorted()
            for (index, first) in visible.enumerated() {
                for second in visible.dropFirst(index + 1) {
                    pairs[Pair(first, second), default: 0] += 1
                }
            }
        }
        photoIDsByPerson = byPerson
        nodeIDs = Set(byPerson.keys).subtracting(ownerIDs)
        sharedPhotoCounts = pairs
        connections = pairs.filter { !ownerIDs.contains($0.key.first) && !ownerIDs.contains($0.key.second) }
        self.photos = peopleByPhoto.keys.sorted().map {
            Photo(id: $0, personIDs: peopleByPhoto[$0, default: []], hasUnnamedFaces: photosWithUnnamedFaces.contains($0))
        }
    }
}

public enum AlbumGraphLayout {
    /// Each saved slot keeps its position when other people enter or leave the album.
    public static func position(at slot: Int) -> SIMD2<Double> {
        precondition(slot >= 0)
        var ring = 1
        var index = slot
        while index >= 6 * ring {
            index -= 6 * ring
            ring += 1
        }
        let angle = Double(index) / Double(6 * ring) * 2 * .pi - .pi / 2
        let radius = Double(ring) * 106
        return SIMD2(radius * cos(angle), radius * sin(angle))
    }
}
