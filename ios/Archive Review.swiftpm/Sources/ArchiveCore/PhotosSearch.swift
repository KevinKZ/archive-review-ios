import Foundation

/// An outbound search never accepts a URL, filename or query from the PC.
public struct PhotosSearch {
    public let url: URL
    public let capture: String

    public init?(date: Date?, hidden: Bool, calendar: Calendar = .current, locale: Locale = .current) {
        guard !hidden, let date else { return nil }
        let videoTerms = [
            "en": "Video", "fr": "Vidéo", "de": "Video", "es": "Vídeo", "it": "Video",
            "pt": "Vídeo", "nl": "Video", "ja": "ビデオ", "ko": "비디오", "ru": "Видео",
            "zh": locale.identifier.contains("Hant") ? "影片" : "视频"
        ]
        let language = locale.languageCode ?? "en"
        let formatter = DateFormatter()
        formatter.locale = videoTerms[language] == nil ? Locale(identifier: "en_US") : locale
        formatter.calendar = calendar
        // Use the offset at capture, including historical daylight saving transitions.
        formatter.timeZone = calendar.timeZone
        if language == "en" || videoTerms[language] == nil {
            formatter.dateFormat = "MMMM d yyyy"
        } else {
            formatter.setLocalizedDateFormatFromTemplate("yMMMMd")
        }
        let query = formatter.string(from: date) + " " + (videoTerms[language] ?? "Video")
        var parts = URLComponents()
        parts.scheme = "photos-navigation"
        parts.host = "search"
        parts.queryItems = [URLQueryItem(name: "searchTerm", value: query)]
        guard let url = parts.url else { return nil }
        self.url = url
        // Time helps the person distinguish results, but breaks the Photos query.
        formatter.setLocalizedDateFormatFromTemplate("yMMMdjm")
        capture = formatter.string(from: date)
    }
}
