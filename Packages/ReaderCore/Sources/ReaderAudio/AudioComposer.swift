import AVFoundation
import Foundation

public enum AudioComposer {
    /// Joins the parts without gaps. The result is `sending`: nothing here keeps a reference, so the caller may
    /// move it to any actor although `AVMutableComposition` is not Sendable.
    public static func asset(parts: [URL]) async throws -> sending AVMutableComposition {
        try await compose(parts).composition
    }

    /// Writes the parts as one .m4a with metadata, without re-encoding if they all have the same format.
    /// Like rendering, this never leaves an incomplete file at `url`.
    public static func export(
        parts: [URL], title: String, album: String, author: String, trackNumber: Int, trackCount: Int, to url: URL
    ) async throws {
        let (composition, isUniform) = try await compose(parts)
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).partial.m4a")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let presets = (isUniform ? [AVAssetExportPresetPassthrough] : []) + [AVAssetExportPresetAppleM4A]
        var lastError: (any Error)?
        for preset in presets {
            try Task.checkCancellation()
            guard let session = AVAssetExportSession(asset: composition, presetName: preset) else { continue }
            session.metadata = metadata(
                title: title, album: album, author: author, trackNumber: trackNumber, trackCount: trackCount
            )
            do {
                try await session.export(to: temporary, as: .m4a)
                try AtomicFile.move(temporary, to: url)
                return
            } catch {
                try Task.checkCancellation()
                try? FileManager.default.removeItem(at: temporary)
                lastError = error
            }
        }
        if let error = lastError as? SpeechError { throw error }
        throw SpeechError.writeFailed(lastError?.localizedDescription ?? "No export preset available")
    }

    private static func compose(
        _ parts: [URL]
    ) async throws -> sending (composition: AVMutableComposition, isUniform: Bool) {
        guard !parts.isEmpty else { throw AudiobookImportError.empty }
        let composition = AVMutableComposition()
        guard
            let target = composition.addMutableTrack(
                withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
            )
        else { throw SpeechError.writeFailed("Cannot create an audio track") }
        var cursor = CMTime.zero
        var formats: Set<[Double]> = []
        for url in parts {
            let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else {
                throw AudiobookImportError.unsupported(url.lastPathComponent)
            }
            let (range, descriptions) = try await source.load(.timeRange, .formatDescriptions)
            try target.insertTimeRange(range, of: source, at: cursor)
            cursor = cursor + range.duration
            for description in descriptions {
                guard let format = description.audioStreamBasicDescription else { continue }
                formats.insert([format.mSampleRate, Double(format.mChannelsPerFrame), Double(format.mFormatID)])
            }
        }
        return (composition, formats.count == 1)
    }

    private static func metadata(
        title: String, album: String, author: String, trackNumber: Int, trackCount: Int
    ) -> [AVMetadataItem] {
        func item(_ identifier: AVMetadataIdentifier, _ value: any NSCopying & NSObjectProtocol) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value
            item.extendedLanguageTag = "und"
            return item
        }
        let texts: [(AVMetadataIdentifier, String)] = [
            (.iTunesMetadataSongName, title), (.iTunesMetadataAlbum, album), (.iTunesMetadataArtist, author),
            (.iTunesMetadataAlbumArtist, author),
            // Required by the license of the neural voices.
            (.iTunesMetadataUserComment, "Machine-generated narration"),
        ]
        var items = texts.filter { !$0.1.isEmpty }.map { item($0.0, $0.1 as NSString) }
        if trackNumber > 0 {
            let number = UInt16(clamping: trackNumber), count = UInt16(clamping: trackCount)
            let bytes: [UInt8] = [
                0, 0, UInt8(number >> 8), UInt8(number & 255), UInt8(count >> 8), UInt8(count & 255), 0, 0,
            ]
            let track = item(.iTunesMetadataTrackNumber, Data(bytes) as NSData)
            (track as? AVMutableMetadataItem)?.dataType = kCMMetadataBaseDataType_RawData as String
            items.append(track)
        }
        return items
    }
}
