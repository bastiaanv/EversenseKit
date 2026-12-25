import Foundation

enum ECMSChunker {
    // App default is ~495KB per request (cloud-configurable); conservative fixed budget.
    static let byteBudget = 490 * 1024

    // Greedy by serialized size; oversized items are skipped.
    static func chunks(of items: [[ECMSCanonicalField]]) -> [[[ECMSCanonicalField]]] {
        var chunks: [[[ECMSCanonicalField]]] = []
        var chunk: [[ECMSCanonicalField]] = []
        var chunkBytes = 2 // "[" + "]"
        for item in items {
            let itemBytes = ECMSCanonicalJSON.objectString(item).utf8.count
            guard itemBytes + 2 <= byteBudget else {
                continue
            }
            if !chunk.isEmpty, chunkBytes + 1 + itemBytes > byteBudget {
                chunks.append(chunk)
                chunk = []
                chunkBytes = 2
            }
            chunk.append(item)
            chunkBytes += itemBytes + (chunk.count > 1 ? 1 : 0)
        }
        if !chunk.isEmpty {
            chunks.append(chunk)
        }
        return chunks
    }
}
