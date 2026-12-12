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

        var nTensors: UInt64 = 0
        var nKVs: UInt64 = 0
        if version == 3 {
            magicData.withUnsafeBytes { raw in
                nTensors = raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self)
                nKVs = raw.loadUnaligned(fromByteOffset: 16, as: UInt64.self)
            }
        } else {
            magicData.withUnsafeBytes { raw in
                nTensors = UInt64(raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
                nKVs = UInt64(raw.loadUnaligned(fromByteOffset: 12, as: UInt32.self))
            }
        }

        // The KV section is dominated by the tokenizer vocab/merges arrays; a
        // single bounded window (32 MiB) covers realistic GGUFs without
        // touching the tensor data section. The buffer starts at file offset
        // 24 (right after the GGUF header), so the KV walk begins at buffer
        // offset 0.
        var offset = 0
        guard let buffer = read(handle, upTo: 1 << 25), buffer.count > offset else { return false }

        func u64(_ o: Int) -> UInt64? {
            guard o + 8 <= buffer.count else { return nil }
            return buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt64.self) }
        }
        func u32(_ o: Int) -> UInt32? {
            guard o + 4 <= buffer.count else { return nil }
            return buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt32.self) }
        }
        func string(_ o: Int) -> (String, Int)? {
            guard let n = u64(o), o + 8 + Int(n) <= buffer.count, n < (1 << 22) else { return nil }
            let bytes = buffer.subdata(in: (o + 8)..<(o + 8 + Int(n)))
            return (String(decoding: bytes, as: UTF8.self), o + 8 + Int(n))
        }

        let scalarSizes: [UInt32: Int] = [0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8]
        var found = false
        for _ in 0..<nKVs {
            guard let (key, afterKey) = string(offset), let kvType = u32(afterKey) else { return found }
            offset = afterKey + 4
            switch kvType {
            case 8:
                guard let (_, after) = string(offset) else { return found }
                offset = after
            case 9:
                guard let elementType = u32(offset), let count = u64(offset + 4) else { return found }
                offset += 12
                if elementType == 8 {
                    var ok = true
                    for _ in 0..<count {
                        guard let (_, after) = string(offset) else { ok = false; break }
                        offset = after
                    }
                    if !ok { return found }
                } else if let size = scalarSizes[elementType] {
                    guard count < (1 << 30), offset + Int(count) * size <= buffer.count else { return found }
                    offset += Int(count) * size
                } else {
                    return found
                }
            default:
                guard let size = scalarSizes[kvType] else { return found }
                offset += size
            }
            if key == "les.moe.layout" {
                found = true
                break
            }
            if offset > buffer.count - 4096 {
                // Grew past the window without finding the key — treat as a
                // plain file rather than guessing.
                return found
            }
        }
        _ = nTensors
        return found
    }

    private static func read(_ handle: FileHandle, upTo size: Int) -> Data? {
        guard let data = try? handle.read(upToCount: size) else { return nil }
        return data
    }
}
