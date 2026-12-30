/// Lines that end only at a line feed. `lines` of Foundation also cuts at U+2028, U+2029 and U+0085, which JSON
/// allows inside a text, so an answer with one of them was broken. Empty lines are skipped, as there.
struct TextLines<Bytes: AsyncSequence>: AsyncSequence where Bytes.Element == UInt8 {
    typealias Element = String
    let bytes: Bytes

    struct AsyncIterator: AsyncIteratorProtocol {
        var bytes: Bytes.AsyncIterator
        mutating func next() async throws -> String? {
            var line: [UInt8] = []
            while let byte = try await bytes.next() {
                guard byte == 0x0A else { line.append(byte); continue }
                if line.last == 0x0D { line.removeLast() }
                if !line.isEmpty { return String(decoding: line, as: UTF8.self) }
            }
            return line.isEmpty ? nil : String(decoding: line, as: UTF8.self)
        }
    }
    func makeAsyncIterator() -> AsyncIterator { AsyncIterator(bytes: bytes.makeAsyncIterator()) }
}

extension AsyncSequence where Element == UInt8 {
    var textLines: TextLines<Self> { TextLines(bytes: self) }
}
