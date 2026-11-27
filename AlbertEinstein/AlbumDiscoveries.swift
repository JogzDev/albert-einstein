#if DEBUG
import Foundation
import RedeKit
import SwiftData

enum AlbumDiscoveries {
    struct Connection: Identifiable {
        var id: UUID { person.id }
        let person: Person
        let count: Int
    }

    struct Discovery: Identifiable {
        var id = UUID()
        let card: FaceAsk
        let connections: [Connection]
        let outsideAlbum: Bool

        var pendingFaces: [Face] { card.faces.filter { !$0.isDeleted && $0.person == nil } }

        init(card: FaceAsk, connections: [Connection], outsideAlbum: Bool) {
            self.card = card
            self.connections = connections
            self.outsideAlbum = outsideAlbum
        }

        func displaying(_ faces: [Face], id: UUID) -> Self {
            var discovery = Self(card: FaceAsk(id: card.id, person: card.person, faces: faces),
                                 connections: connections, outsideAlbum: outsideAlbum)
            discovery.id = id
            return discovery
        }
    }

    static func inAlbum(_ album: Album, people: [Person]) async -> [Discovery] {
        await FusionAlbumActions.asks(for: album, people: people, maxFaces: .max).map { card in
            Discovery(card: card, connections: [], outsideAlbum: false)
        }
    }

    /// The recent review window keeps clustering bounded as the photo index grows.
    static func find(for album: Album, in context: ModelContext, people: [Person]) async throws -> [Discovery] {
        let version = FaceAnalyzer.analysisVersion
        let inside = Set(album.photos.map(\.localIdentifier))
        var descriptor = FetchDescriptor<Photo>(
            predicate: #Predicate { $0.analysisVersion >= version },
            sortBy: [SortDescriptor(\.analysisDate, order: .reverse), SortDescriptor(\.date, order: .reverse)]
        )
        descriptor.fetchLimit = 1_600
        let recent = try context.fetch(descriptor)
        let localFaces = album.photos.flatMap(\.faces).filter { $0.person == nil }
        let otherFaces = recent.lazy
            .filter { !inside.contains($0.localIdentifier) }
            .flatMap(\.faces)
            .filter { $0.person == nil }
            .prefix(1_600)
        let faces = localFaces + otherFaces
        let matches = await FaceIndex.gallerySuggestions(faces: faces, people: people)
        try Task.checkCancellation()
        let faceByID = Dictionary(uniqueKeysWithValues: faces.map { ($0.id.uuidString, $0) })
        let known = Dictionary(uniqueKeysWithValues: people.map { ($0.id.uuidString, $0) })
        let inTree = nearbyPeople(album)
        let local = await FusionAlbumActions.asks(for: album, people: people, maxFaces: .max)
        try Task.checkCancellation()
        let groupedFaceIDs = Set(matches.flatMap(\.faceIDs))
        let localByPerson = Dictionary(uniqueKeysWithValues: local.compactMap { card in
            card.person.map { person in
                (person.id, card.faces.filter { !groupedFaceIDs.contains($0.id.uuidString) })
            }
        })
        let discoveries = matches.compactMap { match -> Discovery? in
            let group = match.faceIDs.compactMap { faceByID[$0] }.filter { !$0.isDeleted && $0.person == nil }
            let outside = group.filter { $0.photo.map { !inside.contains($0.localIdentifier) } ?? false }
            guard let first = outside.first else { return nil }
            let person = match.personID.flatMap { known[$0] }
            var ids = Set<UUID>()
            let visibleFaces = (outside + group + (person.flatMap { localByPerson[$0.id] } ?? []))
                .filter { ids.insert($0.id).inserted }
            let card = FaceAsk(id: first.id.uuidString, person: person, faces: visibleFaces)
            return Discovery(card: card, connections: connections(group, near: inTree, excluding: card.person),
                             outsideAlbum: true)
        }
        let outsideIDs = Set(discoveries.flatMap { $0.card.faces.map(\.id) })
        let localOnly = local.compactMap { card -> Discovery? in
            let remaining = card.faces.filter { !outsideIDs.contains($0.id) }
            guard remaining.count >= (card.person == nil ? 2 : 1) else { return nil }
            return Discovery(card: FaceAsk(id: remaining[0].id.uuidString, person: card.person, faces: remaining),
                             connections: [], outsideAlbum: false)
        }
        return localOnly + discoveries.sorted(by: precedes)
    }

    /// Preserve row and sample order while the scan publishes new matches.
    /// A face that moved to a stronger suggestion appears only in that suggestion.
    static func updating(_ previous: [Discovery], with found: [Discovery]) -> [Discovery] {
        let foundIDs = found.map { Set($0.pendingFaces.map(\.id)) }
        let allFoundIDs = foundIDs.reduce(into: Set<UUID>()) { $0.formUnion($1) }
        var used = Set<Int>()
        let updated = previous.compactMap { item -> Discovery? in
            let faces = item.pendingFaces
            let existingIDs = Set(faces.map(\.id))
            let index = found.indices.first {
                !used.contains($0) && (item.card.person?.id == found[$0].card.person?.id)
                    && (item.card.person != nil || !existingIDs.isDisjoint(with: foundIDs[$0]))
            }
            guard let index else {
                let retained = faces.filter { !allFoundIDs.contains($0.id) }
                return retained.isEmpty ? nil : item.displaying(retained, id: item.id)
            }
            used.insert(index)
            let retained = faces.filter { foundIDs[index].contains($0.id) || !allFoundIDs.contains($0.id) }
            let added = found[index].pendingFaces.filter { !existingIDs.contains($0.id) }
            let pending = retained + added
            return pending.isEmpty ? nil : found[index].displaying(pending, id: item.id)
        }
        return updated + found.indices.filter { !used.contains($0) && !foundIDs[$0].isEmpty }.map { found[$0] }
    }

    static func photos(of person: Person, outside album: Album) -> [Photo] {
        let existing = Set(album.photos.map(\.localIdentifier))
        let candidates = person.faces.compactMap(\.photo).filter {
            !$0.isDeleted && !existing.contains($0.localIdentifier)
        }
        return Dictionary(candidates.map { ($0.localIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
            .values.sorted {
                if $0.date != $1.date { return ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
                return $0.localIdentifier < $1.localIdentifier
            }
    }

    static func nearbyPeople(_ album: Album) -> Set<UUID> {
        Set((album.tree?.albums ?? [album]).flatMap(\.photos).flatMap(\.faces).compactMap { $0.person?.id })
    }

    private static func connections(_ faces: [Face], near ids: Set<UUID>, excluding person: Person?) -> [Connection] {
        let photos = Dictionary(faces.compactMap(\.photo).map { ($0.localIdentifier, $0) },
                                uniquingKeysWith: { first, _ in first })
        var people: [UUID: Person] = [:]
        var counts: [UUID: Int] = [:]
        for photo in photos.values {
            var seen = Set<UUID>()
            for known in photo.faces.compactMap(\.person) {
                guard known != person, known.isOwner || ids.contains(known.id), seen.insert(known.id).inserted else { continue }
                people[known.id] = known
                counts[known.id, default: 0] += 1
            }
        }
        return counts.compactMap { id, count in people[id].map { Connection(person: $0, count: count) } }
            .sorted { $0.count == $1.count ? $0.person.name < $1.person.name : $0.count > $1.count }
    }

    private static func precedes(_ a: Discovery, _ b: Discovery) -> Bool {
        if (a.card.person != nil) != (b.card.person != nil) { return a.card.person != nil }
        let aShared = a.connections.first?.count ?? 0
        let bShared = b.connections.first?.count ?? 0
        if aShared != bShared { return aShared > bShared }
        if a.card.faces.count != b.card.faces.count { return a.card.faces.count > b.card.faces.count }
        return a.card.id < b.card.id
    }
}
#endif
