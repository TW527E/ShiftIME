import Foundation

public struct InputSourceDescriptor: Equatable, Sendable {
    public let id: String
    public let name: String
    public let languages: [String]
    public let iconURL: URL?

    public init(id: String, name: String, languages: [String], iconURL: URL? = nil) {
        self.id = id
        self.name = name
        self.languages = languages
        self.iconURL = iconURL
    }

    public var shortLabel: String {
        if languages.contains(where: { $0.lowercased().hasPrefix("zh") }) {
            return "中"
        }
        if languages.contains(where: { $0.lowercased().hasPrefix("en") }) {
            return "英"
        }
        return String(name.prefix(1)).uppercased()
    }
}
