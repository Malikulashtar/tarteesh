import Foundation

/// File naming and packing for batch exports.
public enum BatchFiles {
    /// One output name per input, keeping the original name. Two inputs with the same name get "(2)", "(3)"…
    public static func outputNames(_ inputs: [String], ext: String = "svg") -> [String] {
        var used = Set<String>()
        return inputs.map { input in
            let base = (input as NSString).deletingPathExtension
            var name = base + "." + ext, k = 2
            while !used.insert(name.lowercased()).inserted { name = "\(base) (\(k)).\(ext)"; k += 1 }
            return name
        }
    }

    /// The first name that is not taken, so an existing file is never replaced.
    public static func freeName(_ name: String, exists: (String) -> Bool) -> String {
        guard exists(name) else { return name }
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var k = 2
        while exists("\(base) (\(k)).\(ext)") { k += 1 }
        return "\(base) (\(k)).\(ext)"
    }

    /// Builds a ZIP archive. `deflate` returns raw deflate data, or nil to store the file as it is.
    public static func zip(_ files: [(name: String, data: Data)], date: Date = Date(), deflate: (Data) -> Data?) -> Data {
        let c = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        let hour = c.hour ?? 0, minute = c.minute ?? 0, second = c.second ?? 0
        let year = max(0, (c.year ?? 1980) - 1980), month = c.month ?? 1, dayOfMonth = c.day ?? 1
        let time = UInt16((hour << 11) | (minute << 5) | (second >> 1))
        let day = UInt16((year << 9) | (month << 5) | dayOfMonth)
        var out = Data(), directory = Data()
        func put2(_ d: inout Data, _ v: UInt16) { d.append(UInt8(v & 255)); d.append(UInt8(v >> 8)) }
        func put4(_ d: inout Data, _ v: UInt32) { for k in 0..<4 { d.append(UInt8((v >> (8 * UInt32(k))) & 255)) } }
        for f in files {
            let packed = deflate(f.data).flatMap { $0.count < f.data.count ? $0 : nil }
            let body = packed ?? f.data, name = Data(f.name.utf8), at = UInt32(out.count), sum = crc32(f.data)
            func fields(_ d: inout Data) {
                put2(&d, 20); put2(&d, 0x0800); put2(&d, packed == nil ? 0 : 8); put2(&d, time); put2(&d, day)
                put4(&d, sum); put4(&d, UInt32(body.count)); put4(&d, UInt32(f.data.count)); put2(&d, UInt16(name.count)); put2(&d, 0)
            }
            put4(&out, 0x04034b50); fields(&out); out.append(name); out.append(body)
            put4(&directory, 0x02014b50); put2(&directory, 20); fields(&directory)
            put2(&directory, 0); put2(&directory, 0); put2(&directory, 0); put4(&directory, 0); put4(&directory, at); directory.append(name)
        }
        let start = UInt32(out.count)
        out.append(directory)
        put4(&out, 0x06054b50); put2(&out, 0); put2(&out, 0); put2(&out, UInt16(files.count)); put2(&out, UInt16(files.count))
        put4(&out, UInt32(directory.count)); put4(&out, start); put2(&out, 0)
        return out
    }

    static let table: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 == 1 ? 0xedb88320 ^ (c >> 1) : c >> 1 }
        return c
    }
    static func crc32(_ d: Data) -> UInt32 {
        var c = ~UInt32(0)
        for b in d { c = table[Int((c ^ UInt32(b)) & 255)] ^ (c >> 8) }
        return ~c
    }
}
