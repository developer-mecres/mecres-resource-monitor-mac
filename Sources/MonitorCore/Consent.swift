import Foundation
// Whether to ask for data-sharing consent on first launch. The owner's rule: ask
// once in the EU and UK; elsewhere sharing starts on. Uses only the Mac's
// region setting and time zone. No network call.

public enum ConsentRules {
    public static let regions: Set<String> = [
        "AT", "BE", "BG", "HR", "CY", "CZ", "DK", "EE", "FI", "FR", "DE", "GR", "HU", "IE", "IT", "LV",
        "LT", "LU", "MT", "NL", "PL", "PT", "RO", "SK", "SI", "ES", "SE", "GB",
    ]

    public static let timeZones: Set<String> = Set([
        "Europe/Vienna", "Europe/Brussels", "Europe/Sofia", "Europe/Zagreb", "Asia/Nicosia",
        "Asia/Famagusta", "Europe/Nicosia", "Europe/Prague", "Europe/Copenhagen", "Europe/Tallinn",
        "Europe/Helsinki", "Europe/Mariehamn", "Europe/Paris", "Europe/Berlin", "Europe/Busingen",
        "Europe/Athens", "Europe/Budapest", "Europe/Dublin", "Europe/Rome", "Europe/Riga",
        "Europe/Vilnius", "Europe/Luxembourg", "Europe/Malta", "Europe/Amsterdam", "Europe/Warsaw",
        "Europe/Lisbon", "Atlantic/Madeira", "Atlantic/Azores", "Europe/Bucharest", "Europe/Bratislava",
        "Europe/Ljubljana", "Europe/Madrid", "Africa/Ceuta", "Atlantic/Canary", "Europe/Stockholm",
        "Europe/London", "Europe/Belfast", "GB", "GB-Eire", "Eire",
    ].map { $0.lowercased() })

    public static func regionIsEUUK(_ r: String) -> Bool {
        let u = r.trimmingCharacters(in: .whitespaces).uppercased()
        return u == "UK" || regions.contains(u)
    }

    public static func timeZoneIsEUUK(_ tz: String) -> Bool {
        timeZones.contains(tz.trimmingCharacters(in: .whitespaces).lowercased())
    }

    public static func needsConsent(region: String?, timeZone: String?) -> Bool {
        (region.map(regionIsEUUK) ?? false) || (timeZone.map(timeZoneIsEUUK) ?? false)
    }
}
