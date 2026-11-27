import Foundation

public struct Coordinate: Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// The minimum the network logic needs to know about a photo.
/// `id` is the PHAsset localIdentifier: a photo exists only once in the whole app.
public struct PhotoStamp: Hashable, Sendable, Identifiable {
    public var id: String
    public var date: Date
    public var coordinate: Coordinate?

    public init(id: String, date: Date, coordinate: Coordinate? = nil) {
        self.id = id
        self.date = date
        self.coordinate = coordinate
    }
}
