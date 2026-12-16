import Foundation

// MARK: - LESLayoutProbe
//
// Detects a GGUF that declares the LES in-place expert layout (`les.moe.layout`
// KV). Such models keep their routed experts inside the file, repacked
// expert-major into per-layer I8 carriers; the runtime maps them in place and
// the OS pages expert bytes in on demand. The Metal LRU expert cache must be
// disabled for them — the cache would duplicate what the paged mapping already
// provides and crowd the budget the layout was sized for.
//
// GGUF splits repeat the full KV section in every shard, so scanning the first
// shard is sufficient. The parser walks only the KV section (a few MiB, the
// tokenizer dominates it); it never touches the tensor data.

enum LESLayoutProbe {

    /// True when the GGUF at `url` (a shard or a single-file model) declares
    /// an `les.moe.layout` KV. Malformed or truncated headers read as `false`
    /// — a plain file must never be misclassified as LES.
    static func declaresLESLayout(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }

        guard let magicData = read(handle, upTo: 24) else { return false }
        guard magicData.count == 24,
              magicData.prefix(4) == Data("GGUF".utf8) else { return false }
        let version = magicData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }
        guard version == 3 || version == 2 else { return false }

        // GGUF v2 and v3 share the header: 64-bit tensor and KV counts
        // (only v1 used 32-bit counts).
        let nKVs = magicData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt64.self) }

        // The KV section is dominated by the tokenizer vocab/merges arrays; a
        // single bounded window (32 MiB) covers realistic GGUFs without
        // touching the tensor data section. The buffer starts at file offset
        // 24 (right after the GGUF header), so the KV walk begins at buffer
        // offset 0.
        let windowSize = 1 << 25
        var offset = 0
        guard let buffer = read(handle, upTo: windowSize), buffer.count > offset else { return false }

        func u64(_ o: Int) -> UInt64? {
            guard o >= 0, o + 8 <= buffer.count else { return nil }
            return buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt64.self) }
        }
        func u32(_ o: Int) -> UInt32? {
            guard o >= 0, o + 4 <= buffer.count else { return nil }
            return buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt32.self) }
        }
        func skipString(_ o: Int) -> Int? {
            guard let n = u64(o), n < (1 << 22) else { return nil }
            let next = o + 8 + Int(n)
            guard next <= buffer.count else { return nil }
            return next
        }
        func readString(_ o: Int) -> (String, Int)? {
            guard let next = skipString(o) else { return nil }
            let bytes = buffer.subdata(in: (o + 8)..<next)
            return (String(decoding: bytes, as: UTF8.self), next)
        }

        let scalarSizes: [UInt32: Int] = [0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8]
        let truncatedWindow = buffer.count == windowSize
        for _ in 0..<nKVs {
            guard let (key, afterKey) = readString(offset), let kvType = u32(afterKey) else { return false }
            offset = afterKey + 4
            switch kvType {
            case 8:
                guard let after = skipString(offset) else { return false }
                offset = after
            case 9:
                guard let elementType = u32(offset), let count = u64(offset + 4) else { return false }
                offset += 12
                if elementType == 8 {
                    for _ in 0..<count {
                        guard let after = skipString(offset) else { return false }
                        offset = after
                    }
                } else if let size = scalarSizes[elementType] {
                    guard count < (1 << 30), offset + Int(count) * size <= buffer.count else { return false }
                    offset += Int(count) * size
                } else {
                    return false
                }
            default:
                guard let size = scalarSizes[kvType] else { return false }
                guard offset + size <= buffer.count else { return false }
                offset += size
            }
            if key == "les.moe.layout" {
                return kvType == 8
            }
            if truncatedWindow && offset > buffer.count - 4096 {
                // Grew past the 32 MiB window without finding the key — treat
                // as a plain file rather than guessing.
                return false
            }
        }
        return false
    }

    private static func read(_ handle: FileHandle, upTo size: Int) -> Data? {
        guard let data = try? handle.read(upToCount: size) else { return nil }
        return data
    }
}
