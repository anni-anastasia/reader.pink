import AVFoundation
import Foundation

public enum AudioComposer {
    /// Joins the parts without gaps. The result is `sending`: nothing here keeps a reference, so the caller may
    /// move it to any actor although `AVMutableComposition` is not Sendable.
    public static func asset(parts: [URL]) async throws -> sending AVMutableComposition {
        try await compose(parts).composition
    }

    /// Writes the parts as one .m4a with metadata, in the quality of the parts. They are encoded again: files with
    /// trimmed joints can't be passed through, and the export presets choose anything from 32 to 256 kbps.
    /// Like rendering, this never leaves an incomplete file at `url`.
    public static func export(
        parts: [URL], title: String, album: String, author: String, trackNumber: Int, trackCount: Int, to url: URL
    ) async throws {
        let (composition, sampleRate) = try await compose(parts)
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).partial.m4a")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let metadata = metadata(
            title: title, album: album, author: author, trackNumber: trackNumber, trackCount: trackCount)
        do {
            try await encode(composition, sampleRate: sampleRate, metadata: metadata, to: temporary)
        } catch let error as SpeechError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw SpeechError.writeFailed(error.localizedDescription)
        }
        try AtomicFile.move(temporary, to: url)
    }

    private static func encode(
        _ composition: AVMutableComposition, sampleRate: Double, metadata: [AVMetadataItem], to url: URL
    ) async throws {
        let reader = try AVAssetReader(asset: composition)
        let output = AVAssetReaderAudioMixOutput(
            audioTracks: composition.tracks(withMediaType: .audio),
            audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
        reader.add(output)
        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        writer.metadata = metadata
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: PartWriter.settings(sampleRate: sampleRate))
        writer.add(input)
        do {
            guard reader.startReading() else { throw failure(reader.error) }
            guard writer.startWriting() else { throw failure(writer.error) }
            writer.startSession(atSourceTime: .zero)
            while let buffer = output.copyNextSampleBuffer() {
                while !input.isReadyForMoreMediaData {
                    // A failed writer is never ready again.
                    guard writer.status == .writing else { throw failure(writer.error) }
                    try await Task.sleep(for: .milliseconds(2))
                }
                try Task.checkCancellation()
                guard input.append(buffer) else { throw failure(writer.error) }
            }
            guard reader.status == .completed else { throw failure(reader.error) }
        } catch {
            reader.cancelReading()
            writer.cancelWriting()
            throw error
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw failure(writer.error) }
    }

    private static func failure(_ error: (any Error)?) -> SpeechError {
        .writeFailed(error?.localizedDescription ?? "The export stopped")
    }

    private static func compose(
        _ parts: [URL]
    ) async throws -> sending (composition: AVMutableComposition, sampleRate: Double) {
        guard !parts.isEmpty else { throw AudiobookImportError.empty }
        let composition = AVMutableComposition()
        guard
            let target = composition.addMutableTrack(
                withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
            )
        else { throw SpeechError.writeFailed("Cannot create an audio track") }
        var cursor = CMTime.zero
        var sampleRate = 0.0
        for url in parts {
            let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else {
                throw AudiobookImportError.unsupported(url.lastPathComponent)
            }
            let (range, descriptions) = try await source.load(.timeRange, .formatDescriptions)
            try target.insertTimeRange(range, of: source, at: cursor)
            cursor = cursor + range.duration
            for description in descriptions {
                sampleRate = max(sampleRate, description.audioStreamBasicDescription?.mSampleRate ?? 0)
            }
        }
        return (composition, sampleRate > 0 ? sampleRate : 44_100)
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
