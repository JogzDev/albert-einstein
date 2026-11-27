import Foundation

public struct Moment: Hashable, Sendable, Identifiable {
    public let id: String
    public let photoIDs: [String]
    public let start: Date
    public let end: Date
}

public enum MomentGrouping {
    public static let maxGap: TimeInterval = 12 * 3600
    public static let maxSpan: TimeInterval = 72 * 3600
    public static let maxDistance: Double = 30_000
    public static let travelGap: TimeInterval = 3600

    public static func group(_ photos: [PhotoStamp]) -> [Moment] {
        var seenIDs = Set<String>()
        let sortedPhotos = photos.filter { seenIDs.insert($0.id).inserted }.sorted {
            if $0.date == $1.date {
                return $0.id < $1.id
            }
            return $0.date < $1.date
        }
        guard let first = sortedPhotos.first else { return [] }

        var moments: [Moment] = []
        var photoIDs = [first.id]
        var start = first.date
        var previous = first

        for photo in sortedPhotos.dropFirst() {
            let gap = photo.date.timeIntervalSince(previous.date)
            var startsNewMoment = gap > maxGap || photo.date.timeIntervalSince(start) > maxSpan
            if gap > travelGap,
               let previousCoordinate = previous.coordinate,
               let coordinate = photo.coordinate {
                startsNewMoment = startsNewMoment
                    || distance(from: previousCoordinate, to: coordinate) > maxDistance
            }

            if startsNewMoment {
                moments.append(Moment(
                    id: photoIDs[0], photoIDs: photoIDs, start: start, end: previous.date
                ))
                photoIDs = []
                start = photo.date
            }
            photoIDs.append(photo.id)
            previous = photo
        }

        moments.append(Moment(
            id: photoIDs[0], photoIDs: photoIDs, start: start, end: previous.date
        ))
        return moments
    }

    private static func distance(from origin: Coordinate, to destination: Coordinate) -> Double {
        let radians = Double.pi / 180
        let latitudeDifference = (destination.latitude - origin.latitude) * radians
        let longitudeDifference = (destination.longitude - origin.longitude) * radians
        let latitudeSine = sin(latitudeDifference / 2)
        let longitudeSine = sin(longitudeDifference / 2)
        let haversine = latitudeSine * latitudeSine
            + cos(origin.latitude * radians) * cos(destination.latitude * radians)
            * longitudeSine * longitudeSine
        let clampedHaversine = min(1, max(0, haversine))
        return 6_371_000 * 2 * atan2(sqrt(clampedHaversine), sqrt(1 - clampedHaversine))
    }
}
