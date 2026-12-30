import Foundation
import Testing
@testable import JayCore

func tempFolder() -> URL { FileManager.default.temporaryDirectory.appending(path: "jay-test-\(UUID().uuidString)") }

func withStore(_ body: (MemoryStore, URL) async throws -> Void) async throws {
    let dir = tempFolder()
    defer { try? FileManager.default.removeItem(at: dir) }
    try await body(try MemoryStore(folder: dir), dir)
}

func date(_ s: String) -> Date {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f.date(from: s)!
}

let octopus = PageCapture(url: URL(string: "https://nature.example/octopus?utm_source=x#top")!, title: "How octopuses taste with their arms",
    headings: "Suckers\nChemotactile receptors",
    body: "The suckers of an octopus carry chemotactile receptors that let the animal taste whatever it touches.\nResearchers at a marine laboratory found that the arms decide on their own whether to hold on or let go.")
let bread = PageCapture(url: URL(string: "https://bakery.example/sourdough")!, title: "Sourdough for patient people",
    body: "A slow overnight fermentation in the refrigerator gives the loaf a darker crust and a gently sour flavour.\nFeed the starter with rye flour the evening before you bake.")
let sqlite = PageCapture(url: URL(string: "https://docs.github.com/wal")!, title: "Write-ahead logging",
    body: "In WAL mode readers do not block the writer and the writer does not block readers.\nA checkpoint moves pages from the log back into the database file.")
