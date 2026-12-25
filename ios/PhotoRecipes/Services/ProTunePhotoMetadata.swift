import Foundation
import ImageIO

/// Embeds and reads `ProTuneCaptureMetadata` in PNG, JPEG, and HEIC bytes.
/// PNG uses lossless tEXt/iTXt chunks. JPEG/HEIC use ImageIO TIFF / EXIF / IPTC / XMP.
/// Encode failures return nil so capture can keep the original photo.
enum ProTunePhotoMetadata {
    static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    enum ImageFormat: Equatable {
        case png, jpeg, heic, unknown
    }

    static func detectFormat(_ data: Data) -> ImageFormat {
        if data.starts(with: pngSignature) { return .png }
        if data.count >= 3, data[0] == 0xFF, data[1] == 0xD8, data[2] == 0xFF { return .jpeg }
        if isHEIC(data) { return .heic }
        return .unknown
    }

    /// Writes metadata into `data`. When `preservingSource` is set, camera EXIF
    /// from the original capture is copied onto a baked still before ProTune fields.
    static func embed(
        into data: Data,
        metadata: ProTuneCaptureMetadata,
        preservingSource: Data? = nil
    ) -> Data? {
        guard let json = encodeJSON(metadata) else { return nil }
        switch detectFormat(data) {
        case .png:
            return embedPNG(data, metadata: metadata, json: json)
        case .jpeg, .heic:
            return embedImageIO(data, metadata: metadata, json: json, preservingSource: preservingSource)
        case .unknown:
            return nil
        }
    }

    /// Same as `embed`, but returns the original bytes if encoding fails.
    static func embedGracefully(
        into data: Data,
        metadata: ProTuneCaptureMetadata,
        preservingSource: Data? = nil
    ) -> Data {
        embed(into: data, metadata: metadata, preservingSource: preservingSource) ?? data
    }

    static func read(from data: Data) -> ProTuneCaptureMetadata? {
        if detectFormat(data) == .png, let json = readPNGJSON(data), let decoded = decodeJSON(json) {
            return decoded
        }
        return readImageIO(data)
    }

    static func read(from source: CGImageSource) -> ProTuneCaptureMetadata? {
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let json = jsonFromProperties(props),
           let decoded = decodeJSON(json) {
            return decoded
        }
        if let json = jsonFromXMP(source), let decoded = decodeJSON(json) {
            return decoded
        }
        return nil
    }

    static func encodeJSON(_ metadata: ProTuneCaptureMetadata) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(metadata) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decodeJSON(_ json: String) -> ProTuneCaptureMetadata? {
        guard let data = json.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(ProTuneCaptureMetadata.self, from: data),
              decoded.isProTuneCapture else { return nil }
        return decoded
    }

    // MARK: - PNG (lossless chunks)

    static func embedPNG(_ data: Data, metadata: ProTuneCaptureMetadata, json: String) -> Data? {
        guard data.starts(with: pngSignature) else { return nil }
        let chunks: [(type: String, payload: Data)] = [
            ("tEXt", tEXtPayload(keyword: "Software", text: metadata.software)),
            ("tEXt", tEXtPayload(keyword: "Description", text: metadata.descriptionText)),
            ("iTXt", iTXtPayload(keyword: ProTuneCaptureMetadata.pngKeyword, text: json)),
        ]
        return rewritePNG(data, inserting: chunks, droppingKeywords: ["Software", "Description", ProTuneCaptureMetadata.pngKeyword])
    }

    static func readPNGJSON(_ data: Data) -> String? {
        guard let chunks = parsePNGChunks(data) else { return nil }
        for chunk in chunks {
            if chunk.type == "iTXt", let parsed = parseITXt(chunk.payload),
               parsed.keyword == ProTuneCaptureMetadata.pngKeyword {
                return parsed.text
            }
            if chunk.type == "tEXt", let parsed = parseTEXt(chunk.payload),
               parsed.keyword == ProTuneCaptureMetadata.pngKeyword {
                return parsed.text
            }
        }
        return nil
    }

    static func readPNGText(_ data: Data, keyword: String) -> String? {
        guard let chunks = parsePNGChunks(data) else { return nil }
        for chunk in chunks {
            if chunk.type == "tEXt", let parsed = parseTEXt(chunk.payload), parsed.keyword == keyword {
                return parsed.text
            }
            if chunk.type == "iTXt", let parsed = parseITXt(chunk.payload), parsed.keyword == keyword {
                return parsed.text
            }
        }
        return nil
    }

    // MARK: - JPEG / HEIC (ImageIO)

    private static func embedImageIO(
        _ data: Data,
        metadata: ProTuneCaptureMetadata,
        json: String,
        preservingSource: Data?
    ) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let uti = CGImageSourceGetType(source) else { return nil }

        var props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        if let preservingSource,
           let original = CGImageSourceCreateWithData(preservingSource as CFData, nil),
           let originalProps = CGImageSourceCopyPropertiesAtIndex(original, 0, nil) as? [CFString: Any] {
            props = mergePreservedProperties(base: props, original: originalProps)
        }

        var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        tiff[kCGImagePropertyTIFFSoftware] = metadata.software
        tiff[kCGImagePropertyTIFFImageDescription] = metadata.descriptionText
        props[kCGImagePropertyTIFFDictionary] = tiff

        var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        exif[kCGImagePropertyExifUserComment] = json
        props[kCGImagePropertyExifDictionary] = exif

        var iptc = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
        iptc[kCGImagePropertyIPTCByline] = ProTuneCaptureMetadata.appName
        iptc[kCGImagePropertyIPTCCaptionAbstract] = json
        iptc[kCGImagePropertyIPTCOriginatingProgram] = metadata.software
        props[kCGImagePropertyIPTCDictionary] = iptc

        if detectFormat(data) == .png {
            var png = props[kCGImagePropertyPNGDictionary] as? [CFString: Any] ?? [:]
            png[kCGImagePropertyPNGSoftware] = metadata.software
            png[kCGImagePropertyPNGDescription] = metadata.descriptionText
            props[kCGImagePropertyPNGDictionary] = png
        }

        let destData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(destData, uti, 1, nil) else { return nil }
        CGImageDestinationAddImageFromSource(dest, source, 0, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }

        // kCGImageDestinationMetadata is a CopyImageSource / AddImageAndMetadata option.
        // AddImageFromSource ignores those keys, so XMP is attached after the property write.
        let stamped = destData as Data
        guard let xmp = makeXMP(json: json, software: metadata.software) else { return stamped }
        return attachXMP(xmp, to: stamped) ?? stamped
    }

    /// Writes `protune:Capture` XMP. JPEG uses lossless CopyImageSource; HEIC falls
    /// back to AddImageAndMetadata when CopyImageSource rejects the container.
    private static func attachXMP(_ xmp: CGImageMetadata, to data: Data) -> Data? {
        if let copied = copyImageSourceAttaching(xmp, to: data), jsonFromXMPData(copied) != nil {
            return copied
        }
        if let rewritten = addImageAndMetadata(xmp, to: data), jsonFromXMPData(rewritten) != nil {
            return rewritten
        }
        return nil
    }

    private static func copyImageSourceAttaching(_ xmp: CGImageMetadata, to data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let uti = CGImageSourceGetType(source) else { return nil }
        let destData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(destData, uti, 1, nil) else { return nil }
        let options = NSMutableDictionary()
        options[kCGImageDestinationMetadata] = mergedMetadata(xmp, into: source)
        options[kCGImageDestinationMergeMetadata] = kCFBooleanTrue
        var error: Unmanaged<CFError>?
        guard CGImageDestinationCopyImageSource(dest, source, options, &error) else {
            return nil
        }
        return destData as Data
    }

    private static func addImageAndMetadata(_ xmp: CGImageMetadata, to data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let uti = CGImageSourceGetType(source),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let destData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(destData, uti, 1, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
        CGImageDestinationAddImageAndMetadata(dest, image, mergedMetadata(xmp, into: source), props)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return destData as Data
    }

    /// Copy existing image metadata, then add the ProTune XMP tags so a merge
    /// write keeps camera EXIF and still records `protune:Capture`.
    private static func mergedMetadata(_ xmp: CGImageMetadata, into source: CGImageSource) -> CGImageMetadata {
        guard let existing = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
              let merged = CGImageMetadataCreateMutableCopy(existing) else {
            return xmp
        }
        CGImageMetadataRegisterNamespaceForPrefix(
            merged,
            xmpNamespace as CFString,
            xmpPrefix as CFString,
            nil
        )
        CGImageMetadataEnumerateTagsUsingBlock(xmp, nil, nil) { path, tag in
            CGImageMetadataSetTagWithPath(merged, nil, path, tag)
            return true
        }
        return merged
    }

    private static func jsonFromXMPData(_ data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return jsonFromXMP(source)
    }

    private static func readImageIO(_ data: Data) -> ProTuneCaptureMetadata? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return read(from: source)
    }

    private static func jsonFromProperties(_ props: [CFString: Any]) -> String? {
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let comment = exif[kCGImagePropertyExifUserComment] as? String,
           looksLikeProTuneJSON(comment) {
            return comment
        }
        if let iptc = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any],
           let caption = iptc[kCGImagePropertyIPTCCaptionAbstract] as? String,
           looksLikeProTuneJSON(caption) {
            return caption
        }
        if let png = props[kCGImagePropertyPNGDictionary] as? [CFString: Any] {
            if let comment = png[kCGImagePropertyPNGComment] as? String, looksLikeProTuneJSON(comment) {
                return comment
            }
            if let description = png[kCGImagePropertyPNGDescription] as? String, looksLikeProTuneJSON(description) {
                return description
            }
        }
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let description = tiff[kCGImagePropertyTIFFImageDescription] as? String,
           looksLikeProTuneJSON(description) {
            return description
        }
        return nil
    }

    static func readXMPJSON(from data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return jsonFromXMP(source)
    }

    private static func jsonFromXMP(_ source: CGImageSource) -> String? {
        guard let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) else { return nil }
        if let value = CGImageMetadataCopyStringValueWithPath(metadata, nil, xmpCapturePath as CFString) as String?,
           looksLikeProTuneJSON(value) {
            return value
        }
        var found: String?
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { _, tag in
            if let json = jsonString(from: CGImageMetadataTagCopyValue(tag)) {
                found = json
                return false
            }
            return true
        }
        if let found { return found }
        return jsonFromXMPPacket(metadata)
    }

    private static func jsonString(from value: Any?) -> String? {
        if let text = value as? String, looksLikeProTuneJSON(text) { return text }
        if let text = value as? NSString {
            let decoded = text as String
            if looksLikeProTuneJSON(decoded) { return decoded }
        }
        return nil
    }

    private static func jsonFromXMPPacket(_ metadata: CGImageMetadata) -> String? {
        guard let data = CGImageMetadataCreateXMPData(metadata, nil) as Data?,
              var packet = String(data: data, encoding: .utf8) else { return nil }
        packet = packet
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
        guard let start = packet.firstIndex(of: "{"),
              let end = packet.lastIndex(of: "}"),
              start < end else { return nil }
        let json = String(packet[start...end])
        return looksLikeProTuneJSON(json) ? json : nil
    }

    private static func looksLikeProTuneJSON(_ text: String) -> Bool {
        text.contains("\"app\"") && text.contains("ProTune") && text.contains("schemaVersion")
    }

    private static func mergePreservedProperties(
        base: [CFString: Any],
        original: [CFString: Any]
    ) -> [CFString: Any] {
        var merged = base
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
            if merged[key] == nil, let value = original[key] {
                merged[key] = value
            }
        }
        // Copy camera TIFF tags, but never the original orientation. A selfie
        // look bake writes upright pixels; restoring the sensor orientation
        // would rotate that still a second time.
        if merged[kCGImagePropertyTIFFDictionary] == nil,
           var tiff = original[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff.removeValue(forKey: kCGImagePropertyTIFFOrientation)
            merged[kCGImagePropertyTIFFDictionary] = tiff
        }
        return merged
    }

    private static let xmpNamespace = "https://protune.app/ns/1.0/"
    private static let xmpPrefix = "protune"
    private static let xmpCapturePath = "protune:Capture"

    private static func makeXMP(json: String, software: String) -> CGMutableImageMetadata? {
        let metadata = CGImageMetadataCreateMutable()
        guard CGImageMetadataRegisterNamespaceForPrefix(
            metadata,
            xmpNamespace as CFString,
            xmpPrefix as CFString,
            nil
        ) else { return nil }
        guard CGImageMetadataSetValueWithPath(metadata, nil, xmpCapturePath as CFString, json as CFString) else {
            return nil
        }
        CGImageMetadataSetValueWithPath(metadata, nil, "xmp:CreatorTool" as CFString, software as CFString)
        CGImageMetadataSetValueWithPath(metadata, nil, "dc:description[x-default]" as CFString, json as CFString)
        return metadata
    }

    private static func isHEIC(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let brand = data.subdata(in: 4..<8)
        guard brand == Data("ftyp".utf8) else { return false }
        let major = String(data: data.subdata(in: 8..<12), encoding: .ascii) ?? ""
        return ["heic", "heif", "mif1", "msf1", "heix"].contains(major)
    }

    // MARK: - PNG chunk codec

    private struct PNGChunk {
        var type: String
        var payload: Data
    }

    private static func parsePNGChunks(_ data: Data) -> [PNGChunk]? {
        guard data.starts(with: pngSignature) else { return nil }
        var offset = pngSignature.count
        var chunks: [PNGChunk] = []
        while offset + 12 <= data.count {
            let length = Int(readUInt32(data, offset))
            offset += 4
            guard length >= 0, offset + 4 + length + 4 <= data.count else { return nil }
            let typeData = data.subdata(in: offset..<(offset + 4))
            guard let type = String(data: typeData, encoding: .ascii) else { return nil }
            offset += 4
            let payload = data.subdata(in: offset..<(offset + length))
            offset += length + 4
            chunks.append(PNGChunk(type: type, payload: payload))
            if type == "IEND" { break }
        }
        return chunks.isEmpty ? nil : chunks
    }

    private static func rewritePNG(
        _ data: Data,
        inserting: [(type: String, payload: Data)],
        droppingKeywords: Set<String>
    ) -> Data? {
        guard let chunks = parsePNGChunks(data) else { return nil }
        var out = pngSignature
        var inserted = false
        for chunk in chunks {
            if shouldDrop(chunk, keywords: droppingKeywords) { continue }
            appendChunk(&out, type: chunk.type, payload: chunk.payload)
            if chunk.type == "IHDR", !inserted {
                for extra in inserting {
                    appendChunk(&out, type: extra.type, payload: extra.payload)
                }
                inserted = true
            }
        }
        return inserted ? out : nil
    }

    private static func shouldDrop(_ chunk: PNGChunk, keywords: Set<String>) -> Bool {
        if chunk.type == "tEXt", let parsed = parseTEXt(chunk.payload) {
            return keywords.contains(parsed.keyword)
        }
        if chunk.type == "iTXt", let parsed = parseITXt(chunk.payload) {
            return keywords.contains(parsed.keyword)
        }
        return false
    }

    private static func tEXtPayload(keyword: String, text: String) -> Data {
        var payload = Data(keyword.utf8)
        payload.append(0)
        payload.append(Data(text.utf8))
        return payload
    }

    private static func iTXtPayload(keyword: String, text: String) -> Data {
        var payload = Data(keyword.utf8)
        payload.append(0)
        payload.append(0) // uncompressed
        payload.append(0) // compression method
        payload.append(0) // empty language tag
        payload.append(0) // empty translated keyword
        payload.append(Data(text.utf8))
        return payload
    }

    private static func parseTEXt(_ payload: Data) -> (keyword: String, text: String)? {
        guard let split = payload.firstIndex(of: 0) else { return nil }
        let keyword = String(data: payload.subdata(in: 0..<split), encoding: .isoLatin1) ?? ""
        let text = String(data: payload.subdata(in: (split + 1)..<payload.count), encoding: .isoLatin1) ?? ""
        return (keyword, text)
    }

    private static func parseITXt(_ payload: Data) -> (keyword: String, text: String)? {
        guard let keyEnd = payload.firstIndex(of: 0) else { return nil }
        let keyword = String(data: payload.subdata(in: 0..<keyEnd), encoding: .isoLatin1) ?? ""
        var i = keyEnd + 1
        guard i + 2 <= payload.count else { return nil }
        let compressed = payload[i] == 1
        i += 2
        guard let langEnd = payload[i...].firstIndex(of: 0) else { return nil }
        i = langEnd + 1
        guard i <= payload.count, let translatedEnd = payload[i...].firstIndex(of: 0) else { return nil }
        i = translatedEnd + 1
        guard i <= payload.count else { return nil }
        let textData = payload.subdata(in: i..<payload.count)
        if compressed { return nil }
        let text = String(data: textData, encoding: .utf8) ?? ""
        return (keyword, text)
    }

    private static func appendChunk(_ out: inout Data, type: String, payload: Data) {
        var length = UInt32(payload.count).bigEndian
        out.append(Data(bytes: &length, count: 4))
        let typeData = Data(type.utf8)
        out.append(typeData)
        out.append(payload)
        var crc = crc32(typeData + payload).bigEndian
        out.append(Data(bytes: &crc, count: 4))
    }

    private static func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
        data.subdata(in: offset..<(offset + 4)).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}
