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
    private(set) var selectedPeople: [Person] = []
    private(set) var showsFocusedNetwork = false
    private(set) var visiblePhotos: [Photo] = []
    private(set) var index = 0
    private(set) var photoOnTV: Photo?
    private(set) var fanIndex: Int?

    var isConnected: Bool { !displays.isEmpty }
    var isPlaying: Bool { isOpen && isConnected && !isEnding }
    var selection: [String] { selectedPeople.map(\.id.uuidString) }
    var person: Person? { selectedPeople.first }
    var companion: Person? { selectedPeople.dropFirst().first }
    var focusedPhotos: [AlbumGraph.Photo] { showsFocusedNetwork ? graph.focusedPhotos(for: selection) : [] }
    var availableCompanions: [Person] {
        guard let anchor = selection.first else { return [] }
        let selected = Set(selection)
        let candidates = people.filter { person in
            let id = person.id.uuidString
            return id != anchor && (selected.contains(id) || selected.allSatisfy {
                graph.sharedPhotoCounts[.init($0, id), default: 0] > 0
            })
        }
        return candidates.sorted { a, b in
            let countA = graph.sharedPhotoCounts[.init(anchor, a.id.uuidString), default: 0]
            let countB = graph.sharedPhotoCounts[.init(anchor, b.id.uuidString), default: 0]
            if countA != countB { return countA > countB }
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id.uuidString < b.id.uuidString : order == .orderedAscending
        }
    }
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
        setSelection(person.map { [$0] } ?? [])
    }

    func include(_ companion: Person?) {
        guard let person else { return }
        guard let companion else { focus(person); return }
        guard companion.id != person.id,
              graph.sharedPhotoCounts[.init(person.id.uuidString, companion.id.uuidString), default: 0] > 0 else { return }
        setSelection([person, companion])
    }

    func toggle(_ id: String) {
        let next = graph.selection(selection, toggling: id)
        setSelection(next.compactMap { id in people.first { $0.id.uuidString == id } })
    }

    func showNetwork() {
        guard !selection.isEmpty else { return }
        showsFocusedNetwork = true
        displayNetwork()
        refreshPhotos(Set(focusedPhotos.map(\.id)))
    }

    func showOverview() {
        showsFocusedNetwork = false
        displayNetwork()
        refreshPhotos(graph.photoIDs(containingAll: selection))
    }

    func displayNetwork() {
        photoOnTV = nil
        fanIndex = nil
    }

    private func setSelection(_ people: [Person]) {
        selectedPeople = people
        showsFocusedNetwork = false
        refreshPhotos(graph.photoIDs(containingAll: selection))
    }

    private func refreshPhotos(_ ids: Set<String>?) {
        visiblePhotos = ids.map { ids in photos.filter { ids.contains($0.localIdentifier) } } ?? photos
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
