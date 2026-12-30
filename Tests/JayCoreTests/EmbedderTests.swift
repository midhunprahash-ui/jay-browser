import Foundation
import Testing
@testable import JayCore

@Suite struct EmbedderTests {
    static let docs = [
        ("How octopuses taste with their arms", "The suckers of an octopus carry chemotactile receptors that let the animal taste whatever it touches. Researchers found that the arms decide on their own whether to hold on or let go."),
        ("Sourdough for patient people", "A slow overnight fermentation in the refrigerator gives the loaf a darker crust and a gently sour flavour. Feed the starter with rye flour the evening before you bake."),
        ("Write-ahead logging", "In WAL mode readers do not block the writer and the writer does not block readers. A checkpoint moves pages from the log back into the database file."),
        ("Electric cars are getting cheaper", "Battery prices fell again this year, which makes electric vehicles more affordable for many families."),
        ("Visiting Kyoto in autumn", "The temples are busiest in November when the maple leaves turn red. Book your hotel early and use the bus pass."),
        ("Why your knees hurt after running", "Pain below the kneecap often comes from doing too much too soon. Rest, strengthen your hips and replace worn shoes."),
        ("Landlord cannot keep the deposit", "Tenants are entitled to an itemised list of deductions within thirty days of moving out of the apartment."),
        ("The city council approved a bike lane", "After a long debate, members voted to remove parking on Main Street to make room for cyclists."),
        ("Growing tomatoes on a balcony", "Choose a deep pot, water every morning and pinch out the side shoots so the plant puts its energy into fruit."),
        ("Tips for sleeping better", "Keep the bedroom cool and dark, avoid screens late at night, and get up at the same time every day."),
        ("Central bank raises interest rates", "Policy makers said inflation remains too high and that borrowing costs will stay elevated through next year."),
        ("A beginner's guide to astrophotography", "Use a sturdy tripod and a wide lens, and keep the exposure short so the stars do not trail."),
    ]
    static let queries = [("affordable automobile prices for people", 3), ("sea creature senses", 0), ("making bread at home", 1), ("japan travel fall leaves", 4),
                          ("jogging injury leg", 5), ("getting my rent security money back", 6), ("cycling infrastructure vote", 7), ("vegetables in containers", 8),
                          ("insomnia advice", 9), ("mortgage getting more expensive economy", 10), ("taking pictures of the night sky", 11), ("database concurrency", 2)]

    @Test func paraphrasesFindTheRightPage() async throws {
        let e = Embedder()
        guard await e.isAvailable else { return }
        var index = VectorIndex()
        for (i, d) in Self.docs.enumerated() {
            for (n, v) in await e.vectors(title: d.0, body: d.1).enumerated() { index.add(page: Int64(i), n: n, v) }
        }
        var first = 0, offered = 0
        for (q, want) in Self.queries {
            let near = index.nearest(try #require(await e.vector(q)), limit: 5, minimum: 0.3)
            if near.first?.page == Int64(want) { first += 1 }
            if near.contains(where: { $0.page == Int64(want) }) { offered += 1 }
        }
        print("meaning: right page first \(first)/12, offered \(offered)/12")
        #expect(first >= 9)
        #expect(offered >= 10)
    }

    @Test func nonsenseMatchesNothing() async throws {
        let e = Embedder()
        #expect(await e.vector("zzqx vvkp") == nil)
        #expect(await e.vectors(title: "Bonjour", body: "Les oiseaux du jardin chantent tous les matins avant le lever du soleil.") == [])
    }
}
