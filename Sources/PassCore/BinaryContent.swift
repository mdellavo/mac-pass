import Foundation

/// A decrypted entry that is not text, with its format recognised from the first bytes.
public struct BinaryContent: Sendable, Equatable {
    public enum Format: Sendable, Equatable {
        case image(String)
        case pdf
        case archive(String)
        case unknown

        public var description: String {
            switch self {
            case .image(let name): "\(name) image"
            case .pdf: "PDF document"
            case .archive(let name): "\(name) archive"
            case .unknown: "Binary data"
            }
        }
    }

    public let data: Data
    public let format: Format

    public init(data: Data) {
        self.data = data
        self.format = Self.detect(data)
    }

    static func detect(_ data: Data) -> Format {
        let b = [UInt8](data.prefix(16))
        func starts(_ prefix: [UInt8], at offset: Int = 0) -> Bool {
            b.count >= offset + prefix.count && Array(b[offset..<offset + prefix.count]) == prefix
        }
        if starts([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .image("PNG") }
        if starts([0xFF, 0xD8, 0xFF]) { return .image("JPEG") }
        if starts(Array("GIF8".utf8)) { return .image("GIF") }
        if starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A]) { return .image("TIFF") }
        if starts(Array("BM".utf8)) && b.count >= 14 { return .image("BMP") }
        if starts(Array("RIFF".utf8)) && starts(Array("WEBP".utf8), at: 8) { return .image("WebP") }
        if starts(Array("ftyp".utf8), at: 4) {
            let brand = b.count >= 12 ? String(decoding: b[8..<12], as: UTF8.self) : ""
            if ["heic", "heix", "mif1", "msf1", "heim", "heis"].contains(brand) { return .image("HEIC") }
            if brand == "avif" { return .image("AVIF") }
        }
        if starts(Array("%PDF".utf8)) { return .pdf }
        if starts([0x50, 0x4B, 0x03, 0x04]) { return .archive("ZIP") }
        if starts([0x1F, 0x8B]) { return .archive("gzip") }
        if starts([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { return .archive("7-Zip") }
        return .unknown
    }
}
