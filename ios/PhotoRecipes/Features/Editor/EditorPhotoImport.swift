import Foundation
import UIKit

/// Turns a Photos picker payload (JPEG, HEIC, PNG) into JPEG bytes the editor can open.
enum EditorPhotoImport {
    static func jpegData(from raw: Data) -> Data? {
        guard !raw.isEmpty else { return nil }
        if raw.starts(with: [0xFF, 0xD8, 0xFF]) { return raw }
        guard let image = UIImage(data: raw),
              let jpeg = image.jpegData(compressionQuality: 0.92) else { return nil }
        if let metadata = ProTunePhotoMetadata.read(from: raw) {
            return ProTunePhotoMetadata.embedGracefully(into: jpeg, metadata: metadata)
        }
        return jpeg
    }
}
