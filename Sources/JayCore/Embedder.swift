import Foundation
import NaturalLanguage
import Accelerate

/// Meaning-based matching from Apple's on-device word vectors, averaged over a passage and centred.
///
/// Apple also ships sentence embeddings. On the labelled set in EmbedderTests they put the right page first
/// 4 times out of 12, against 10 for this method, and took fifteen times as long.
/// English only: vectors from different languages do not compare.
public actor Embedder {
    private var model: NLEmbedding?
    private var tried = false
    private var center: [Double] = []
    private var cache: [String: [Double]?] = [:]
    public init() {}

    private func load() -> NLEmbedding? {
        if !tried {
            tried = true
            model = NLEmbedding.wordEmbedding(for: .english)
            if let model {
                // Every average of words leans the same way. Taking that shared part out leaves what the text is about.
                var sum = [Double](repeating: 0, count: model.dimension)
                for s in Self.everyday { if let v = average(s) { vDSP.add(sum, v, result: &sum) } }
                center = vDSP.divide(sum, Double(Self.everyday.count))
            }
        }
        return model
    }

    public var isAvailable: Bool { load() != nil }

    public static func isEnglish(_ s: String) -> Bool {
        let r = NLLanguageRecognizer()
        r.processString(String(s.prefix(600)))
        return r.dominantLanguage == .english
    }

    private func word(_ w: String) -> [Double]? {
        if let hit = cache[w] { return hit }
        let v = model?.vector(for: w).flatMap(Self.unit)
        if cache.count > 4000 { cache.removeAll(keepingCapacity: true) }
        cache[w] = .some(v)
        return v
    }

    private func average(_ text: String) -> [Double]? {
        guard let model else { return nil }
        var sum = [Double](repeating: 0, count: model.dimension), n = 0
        for t in text.lowercased().split(whereSeparator: { !$0.isLetter }) where !Self.common.contains(t) {
            if let v = word(String(t)) { vDSP.add(sum, v, result: &sum); n += 1 }
        }
        return n == 0 ? nil : Self.unit(sum)
    }

    /// Unit length, stored as one signed byte per dimension.
    public func vector(_ text: String) -> [Int8]? {
        guard load() != nil, let v = average(text), let u = Self.unit(vDSP.subtract(v, center)) else { return nil }
        return u.map { Int8(max(-127, min(127, ($0 * 400).rounded()))) }
    }

    public func vectors(title: String, body: String) -> [[Int8]] {
        guard Self.isEnglish(title + ". " + body) else { return [] }
        return ([title] + Passages.chunks(body)).map { vector($0) ?? [] }
    }

    private static func unit(_ v: [Double]) -> [Double]? {
        let n = sqrt(vDSP.sumOfSquares(v))
        return n > 0 ? vDSP.divide(v, n) : nil
    }

    private static let common: Set<Substring> = Set("""
    the a an and or of to in is it that this for on with about was are i how what why when who where did do does from at by your you my me we us our \
    their they them he she his her its too so not no which whatever into before after many be been will would can could should has have had if then than \
    as but also just more most some any all there here up out over very one two may might page article
    """.split(separator: " "))

    /// Plain sentences on unrelated subjects. Their average is the direction all English text shares.
    private static let everyday = [
        "The train to the coast leaves early and arrives before lunch.", "Children played football in the park until it got dark.",
        "The company reported higher sales and hired new staff.", "Mix the flour and butter, then bake until golden.",
        "The software update fixes several bugs and improves security.", "Doctors recommend a balanced diet and regular exercise.",
        "The painting was sold at auction to a private collector.", "Heavy rain caused flooding in low areas near the river.",
        "The court ruled that the contract was not valid.", "Students must submit their essays before the end of term.",
        "The band released a new album and announced a tour.", "Scientists measured the temperature of the ocean surface.",
        "The house has three bedrooms, a garden and a garage.", "Voters will choose a new president in the election.",
        "The phone has a better camera and a longer battery life.", "She wrote a novel about her family and the war.",
        "The dog ran across the field and jumped into the lake.", "Engineers tested the bridge for strength and safety.",
        "The museum opens at ten and tickets are free on Sunday.", "The program reads a file and prints the number of lines.",
        "Farmers planted wheat and corn earlier this season.", "The film won three awards at the festival.",
        "Wash the shirt in cold water and hang it to dry.", "The spacecraft sent back pictures of the planet.",
        "Prices for food and fuel rose in the last quarter.", "The church was built in the twelfth century from local stone.",
        "He repaired the engine and replaced the brakes.", "The teacher explained the lesson with simple examples.",
        "Their website lets people compare insurance and loans.", "The birds fly south when the winter begins.",
    ]
}

/// All vectors in one block of memory, scanned in full. At 60,000 vectors that is about 18 MB.
struct VectorIndex {
    private(set) var dim = 0
    private var data: [Int8] = []
    private var owners: [(page: Int64, n: Int32)] = []

    mutating func add(page: Int64, n: Int, _ v: [Int8]) {
        guard !v.isEmpty else { return }
        if dim == 0 { dim = v.count }
        guard v.count == dim else { return }
        data.append(contentsOf: v)
        owners.append((page, Int32(n)))
    }

    mutating func remove(_ pages: Set<Int64>) {
        guard !pages.isEmpty, owners.contains(where: { pages.contains($0.page) }) else { return }
        var kept = VectorIndex()
        for (i, o) in owners.enumerated() where !pages.contains(o.page) {
            kept.add(page: o.page, n: Int(o.n), Array(data[(i * dim)..<((i + 1) * dim)]))
        }
        self = kept
    }

    var count: Int { owners.count }

    func nearest(_ q: [Int8], limit: Int, minimum: Float) -> [(page: Int64, n: Int, score: Float)] {
        guard q.count == dim, dim > 0 else { return [] }
        var best: [Int64: (Int, Float)] = [:]
        let qn = Self.norm(q)
        data.withUnsafeBufferPointer { d in
            q.withUnsafeBufferPointer { q in
                for i in owners.indices {
                    var dot: Int32 = 0, nn: Int32 = 0
                    let base = d.baseAddress! + i * dim
                    for k in 0..<dim {
                        let x = Int32(base[k])
                        dot &+= x &* Int32(q[k])
                        nn &+= x &* x
                    }
                    let s = Float(dot) / (qn * Float(nn).squareRoot() + 1)
                    if s >= minimum, s > (best[owners[i].page]?.1 ?? -1) { best[owners[i].page] = (Int(owners[i].n), s) }
                }
            }
        }
        return best.map { ($0.key, $0.value.0, $0.value.1) }.sorted { $0.2 > $1.2 }.prefix(limit).map { (page: $0.0, n: $0.1, score: $0.2) }
    }

    private static func norm(_ v: [Int8]) -> Float { Float(v.reduce(Int32(0)) { $0 + Int32($1) * Int32($1) }).squareRoot() }
}
