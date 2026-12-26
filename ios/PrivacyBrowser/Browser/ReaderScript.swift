import Foundation

/// Mozilla Readability with One Browser's page around it (Resources/reader.js,
/// made by tools/reader/update_reader.sh).
enum ReaderScript {
    static let source: String? = Bundle.main.url(forResource: "reader", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
}
