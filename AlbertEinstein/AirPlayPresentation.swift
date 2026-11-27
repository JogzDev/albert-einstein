#if DEBUG
import RedeKit
import SwiftUI

@Observable
final class AirPlayPresentation {
    private var displays = Set<UUID>()
    private(set) var isOpen = false
    private(set) var isEnding = false
    private(set) var trees: [Tree] = []
    private(set) var tree: Tree?
    private(set) var photos: [Photo] = []
    private(set) var people: [Person] = []
    private(set) var graph = AlbumGraph(photos: [], ownerIDs: [])
    private(set) var person: Person?
    private(set) var companion: Person?
    private(set) var visiblePhotos: [Photo] = []
    private(set) var index = 0
    private(set) var photoOnTV: Photo?
    private(set) var fanIndex: Int?

    var isConnected: Bool { !displays.isEmpty }
    var isPlaying: Bool { isOpen && isConnected && !isEnding }
    var selection: [String] { [person, companion].compactMap { $0?.id.uuidString } }
    var currentPhoto: Photo? { visiblePhotos.indices.contains(index) ? visiblePhotos[index] : nil }
    var oldestSharedPhoto: Photo? {
        guard let person, let other = companion ?? people.first(where: \.isOwner),
              person.id != other.id,
              let shared = graph.photoIDs(containingAll: [person.id.uuidString, other.id.uuidString])
        else { return nil }
        return visiblePhotos.lazy
            .filter { $0.date != nil && shared.contains($0.localIdentifier) }
            .min { Album.isNewer($1, $0) }
    }
    var isPhotoOpen: Bool { photoOnTV != nil }
    var isCurrentPhotoOnTV: Bool {
        photoOnTV.map { $0.localIdentifier == currentPhoto?.localIdentifier } ?? false
    }

    func start(with trees: [Tree]) {
        guard !isOpen else { return }
        self.trees = trees
        isOpen = true
    }

    func attach(_ display: UUID) { displays.insert(display) }

    func detach(_ display: UUID) {
        guard displays.remove(display) != nil, !isConnected else { return }
        if isEnding {
            close()
        } else {
            select(nil)
        }
    }

    func end() {
        if isConnected {
            isEnding = true
            select(nil)
        } else {
            close()
        }
    }

    func resume() { isEnding = false }

    func select(_ tree: Tree?) {
        self.tree = tree
        photoOnTV = nil
        // Present each PhotoKit asset once, even when it belongs to multiple preview albums.
        var seenPhotos = Set<String>()
        photos = (tree?.albums ?? []).flatMap(\.photos)
            .filter { seenPhotos.insert($0.localIdentifier).inserted }
            .sorted(by: Album.isNewer)
        graph = FusionAlbumActions.graph(for: photos)
        var seenPeople = Set<UUID>()
        people = photos.flatMap(\.faces).compactMap(\.person)
            .filter { seenPeople.insert($0.id).inserted }
            .sorted {
                if $0.isOwner != $1.isOwner { return $0.isOwner }
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
            }
        focus(nil)
    }

    func focus(_ person: Person?) {
        self.person = person
        include(nil)
    }

    func include(_ companion: Person?) {
        self.companion = companion
        let matching = graph.photoIDs(containingAll: selection)
        visiblePhotos = matching.map { ids in photos.filter { ids.contains($0.localIdentifier) } } ?? photos
        index = 0
        fanIndex = nil
    }

    func presentCurrentPhoto() {
        guard let currentPhoto else { return }
        if isCurrentPhotoOnTV {
            photoOnTV = nil
            fanIndex = index
        } else {
            photoOnTV = currentPhoto
            fanIndex = nil
        }
    }

    func move(_ offset: Int) {
        let next = index + offset
        if visiblePhotos.indices.contains(next) { index = next }
    }

    func preview(_ photo: Photo) {
        if let position = visiblePhotos.firstIndex(where: { $0.localIdentifier == photo.localIdentifier }) {
            index = position
        }
    }

    private func close() {
        isOpen = false
        isEnding = false
        trees = []
        select(nil)
    }
}
#endif
