import CoreLocation
import Foundation
import LociConnectProto

@testable import loci

/// Trips for the live day tests: Lisbon, with stops a few hundred metres apart.
nonisolated enum LiveDayFixtures {
  static let baixa = CLLocationCoordinate2D(latitude: 38.7100, longitude: -9.1400)

  /// A stop `north` hundredths of a degree (about 1.1 km each) north of Baixa.
  static func stop(
    _ id: String,
    north: Double? = 0,
    status: Loci_Trip_TripStopStatus = .unspecified,
    check: Loci_Trip_StopCheckStatus? = nil
  ) -> Loci_Trip_TripStop {
    var stop = Loci_Trip_TripStop()
    stop.id = id
    stop.name = id.uppercased()
    stop.status = status
    if let north {
      stop.latitude = baixa.latitude + north / 100
      stop.longitude = baixa.longitude
    }
    if let check { stop.check.status = check }
    return stop
  }

  static func day(_ id: String, _ stops: [Loci_Trip_TripStop], city: String = "", number: Int32 = 1) -> Loci_Trip_TripDay {
    var day = Loci_Trip_TripDay()
    day.id = id
    day.dayNumber = number
    day.cityName = city
    day.stops = stops.enumerated().map { index, stop in
      var stop = stop
      stop.orderIndex = Int32(index)
      return stop
    }
    return day
  }

  static func trip(_ days: [Loci_Trip_TripDay], version: Int64 = 1, city: String = "Lisbon") -> Loci_Trip_TripDraft {
    var trip = Loci_Trip_TripDraft()
    trip.id = "t1"
    trip.cityName = city
    trip.days = days
    trip.version = version
    trip.viewerRole = .owner
    return trip
  }

  /// One day, `d1`, with the given stop ids, each 1.1 km north of the last.
  static func trip(stops ids: [String], version: Int64 = 1) -> Loci_Trip_TripDraft {
    trip([day("d1", ids.enumerated().map { stop($1, north: Double($0)) })], version: version)
  }

  static func stay(city: String, north: Double?) -> Loci_Trip_TripStay {
    var stay = Loci_Trip_TripStay()
    stay.cityName = city
    stay.name = "Hotel \(city)"
    if let north {
      stay.latitude = baixa.latitude + north / 100
      stay.longitude = baixa.longitude
    }
    return stay
  }

  static func order(_ trip: Loci_Trip_TripDraft, day: String = "d1") -> [String] {
    TripOrder.stopIDs(dayID: day, in: trip) ?? []
  }
}
