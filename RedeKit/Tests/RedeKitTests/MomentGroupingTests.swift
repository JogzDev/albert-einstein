import Foundation
import Testing
import RedeKit

struct MomentGroupingTests {
    private let buzios = Coordinate(latitude: -22.7469, longitude: -41.8817)
    private let rio = Coordinate(latitude: -22.9068, longitude: -43.1729)

    private func date(day: Int, hour: Int, second: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(
            year: 2026, month: 11, day: day, hour: hour, second: second
        ))!
    }

    @Test func weekendInBuzios() {
        let photos = [
            PhotoStamp(id: "a", date: date(day: 7, hour: 10), coordinate: buzios),
            PhotoStamp(id: "b", date: date(day: 7, hour: 22), coordinate: buzios),
            PhotoStamp(id: "c", date: date(day: 8, hour: 9), coordinate: buzios),
            PhotoStamp(id: "d", date: date(day: 8, hour: 18), coordinate: buzios),
        ]
        let moments = MomentGrouping.group(photos)
        #expect(moments.count == 1)
        #expect(moments.first?.id == "a")
        #expect(moments.first?.photoIDs == ["a", "b", "c", "d"])
        #expect(moments.first?.start == photos.first?.date)
        #expect(moments.first?.end == photos.last?.date)
    }

    @Test func travelFromRioToBuzios() {
        let moments = MomentGrouping.group([
            PhotoStamp(id: "rio", date: date(day: 7, hour: 10), coordinate: rio),
            PhotoStamp(id: "buzios", date: date(day: 7, hour: 12), coordinate: buzios),
        ])
        #expect(moments.map(\.photoIDs) == [["rio"], ["buzios"]])
        #expect(moments.allSatisfy { $0.start == $0.end })
    }

    @Test func twoNightsAtHome() {
        let moments = MomentGrouping.group([
            PhotoStamp(id: "monday", date: date(day: 9, hour: 20), coordinate: rio),
            PhotoStamp(id: "tuesday", date: date(day: 10, hour: 21), coordinate: rio),
        ])
        #expect(moments.map(\.photoIDs) == [["monday"], ["tuesday"]])
    }

    @Test func missingLocationsUseOnlyTime() {
        let moments = MomentGrouping.group([
            PhotoStamp(id: "a", date: date(day: 7, hour: 0), coordinate: rio),
            PhotoStamp(id: "b", date: date(day: 7, hour: 2)),
            PhotoStamp(id: "c", date: date(day: 7, hour: 4), coordinate: buzios),
            PhotoStamp(id: "d", date: date(day: 7, hour: 6)),
            PhotoStamp(id: "e", date: date(day: 7, hour: 19)),
        ])
        #expect(moments.map(\.photoIDs) == [["a", "b", "c", "d"], ["e"]])
    }

    @Test func sortsByDateThenIDAndKeepsFirstDuplicate() {
        let photos = [
            PhotoStamp(id: "last", date: date(day: 9, hour: 10)),
            PhotoStamp(id: "b", date: date(day: 7, hour: 10)),
            PhotoStamp(id: "a", date: date(day: 7, hour: 10)),
            PhotoStamp(id: "last", date: date(day: 7, hour: 9)),
            PhotoStamp(id: "b", date: date(day: 10, hour: 10)),
        ]
        let moments = MomentGrouping.group(photos)
        #expect(moments.map(\.id) == ["a", "last"])
        #expect(moments.map(\.photoIDs) == [["a", "b"], ["last"]])
        #expect(moments.last?.start == photos[0].date)
        #expect(moments.last?.end == photos[0].date)
    }

    @Test func twelveHourBoundary() {
        let moments = MomentGrouping.group([
            PhotoStamp(id: "a", date: date(day: 7, hour: 0)),
            PhotoStamp(id: "b", date: date(day: 7, hour: 12)),
            PhotoStamp(id: "c", date: date(day: 8, hour: 0, second: 1)),
        ])
        #expect(moments.map(\.photoIDs) == [["a", "b"], ["c"]])
    }

    @Test func travelRequiresMoreThanOneHour() {
        let moments = MomentGrouping.group([
            PhotoStamp(id: "a", date: date(day: 7, hour: 0), coordinate: rio),
            PhotoStamp(id: "b", date: date(day: 7, hour: 1), coordinate: buzios),
            PhotoStamp(id: "c", date: date(day: 7, hour: 2, second: 1), coordinate: rio),
        ])
        #expect(moments.map(\.photoIDs) == [["a", "b"], ["c"]])
    }

    @Test func comparesLocationWithImmediatelyPreviousPhoto() {
        let midpoint = Coordinate(latitude: 0, longitude: 0.2)
        let moments = MomentGrouping.group([
            PhotoStamp(id: "a", date: date(day: 7, hour: 0),
                       coordinate: Coordinate(latitude: 0, longitude: 0)),
            PhotoStamp(id: "b", date: date(day: 7, hour: 2), coordinate: midpoint),
            PhotoStamp(id: "c", date: date(day: 7, hour: 4),
                       coordinate: Coordinate(latitude: 0, longitude: 0.4)),
        ])
        #expect(moments.map(\.photoIDs) == [["a", "b", "c"]])
    }

    @Test func weekAtSameLocationHasBoundedMoments() {
        var photos: [PhotoStamp] = []
        for day in 1...7 {
            for hour in [8, 19] {
                photos.append(PhotoStamp(
                    id: "\(day)-\(hour)", date: date(day: day, hour: hour), coordinate: rio
                ))
            }
        }

        let moments = MomentGrouping.group(photos)
        #expect(moments.count > 1)
        #expect(moments.allSatisfy {
            $0.end.timeIntervalSince($0.start) <= MomentGrouping.maxSpan
        })
        #expect(moments.flatMap(\.photoIDs) == photos.map(\.id))
    }

    @Test func seventyTwoHourBoundary() {
        var photos: [PhotoStamp] = []
        for day in 1...3 {
            for hour in [0, 12] {
                photos.append(PhotoStamp(
                    id: "\(day)-\(hour)", date: date(day: day, hour: hour), coordinate: rio
                ))
            }
        }
        photos.append(PhotoStamp(id: "at-limit", date: date(day: 4, hour: 0), coordinate: rio))
        photos.append(PhotoStamp(
            id: "over-limit", date: date(day: 4, hour: 0, second: 1), coordinate: rio
        ))

        let moments = MomentGrouping.group(photos)
        #expect(moments.map(\.photoIDs) == [Array(photos.dropLast().map(\.id)), ["over-limit"]])
        #expect(moments.first?.end.timeIntervalSince(photos[0].date) == MomentGrouping.maxSpan)
        #expect(moments.allSatisfy {
            $0.end.timeIntervalSince($0.start) <= MomentGrouping.maxSpan
        })
    }

    @Test func emptyInput() {
        #expect(MomentGrouping.group([]).isEmpty)
    }

    @Test func singlePhoto() {
        let photo = PhotoStamp(id: "only", date: date(day: 7, hour: 10))
        let moments = MomentGrouping.group([photo])
        #expect(moments.count == 1)
        #expect(moments.first?.id == photo.id)
        #expect(moments.first?.photoIDs == [photo.id])
        #expect(moments.first?.start == photo.date)
        #expect(moments.first?.end == photo.date)
    }
}
