import Foundation

public enum ParseMethod: String, Codable, Hashable, Sendable {
    case directAPI
    case webViewJS
    case plainText

    public var localizationKey: String {
        switch self {
        case .directAPI: return "parseMethod.directAPI"
        case .webViewJS: return "parseMethod.webViewJS"
        case .plainText: return "parseMethod.plainText"
        }
    }
}

public enum PlainTextColumnOrder: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case titleThenArtist
    case artistThenTitle

    public var id: String { rawValue }

    public var localizationKey: String {
        switch self {
        case .titleThenArtist: return "import.plainText.order.titleThenArtist"
        case .artistThenTitle: return "import.plainText.order.artistThenTitle"
        }
    }
}

public struct PlainTextParseOptions: Codable, Hashable, Sendable {
    public var delimiter: String
    public var columnOrder: PlainTextColumnOrder
    public var stripLeadingTrackNumbers: Bool

    public static let `default` = PlainTextParseOptions()

    public init(
        delimiter: String = "-",
        columnOrder: PlainTextColumnOrder = .titleThenArtist,
        stripLeadingTrackNumbers: Bool = true
    ) {
        self.delimiter = delimiter
        self.columnOrder = columnOrder
        self.stripLeadingTrackNumbers = stripLeadingTrackNumbers
    }
}

public struct SourceTrack: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let index: Int
    public let title: String
    public let artist: String
    public let album: String?
    public let durationSeconds: Int?
    public let sourceTrackID: String?

    public init(
        id: UUID = UUID(),
        index: Int,
        title: String,
        artist: String,
        album: String? = nil,
        durationSeconds: Int? = nil,
        sourceTrackID: String? = nil
    ) {
        self.id = id
        self.index = index
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.sourceTrackID = sourceTrackID
    }

    public var formattedDuration: String? {
        guard let durationSeconds, durationSeconds >= 0 else { return nil }
        return String(format: "%d:%02d", durationSeconds / 60, durationSeconds % 60)
    }
}

public struct SourcePlaylist: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let sourceURL: URL?
    public let playlistID: String?
    public let title: String
    public let description: String?
    public let coverURL: URL?
    public let parseMethod: ParseMethod
    public let tracks: [SourceTrack]
    public let importedAt: Date

    public init(
        id: UUID = UUID(),
        sourceURL: URL? = nil,
        playlistID: String? = nil,
        title: String,
        description: String? = nil,
        coverURL: URL? = nil,
        parseMethod: ParseMethod,
        tracks: [SourceTrack],
        importedAt: Date = Date()
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.playlistID = playlistID
        self.title = title
        self.description = description
        self.coverURL = coverURL
        self.parseMethod = parseMethod
        self.tracks = tracks
        self.importedAt = importedAt
    }
}
