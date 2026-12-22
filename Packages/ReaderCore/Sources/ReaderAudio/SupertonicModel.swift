import CoreML
import Foundation

/// Runs the Supertonic 3 speech model (four Core ML stages) on the device: 44.1 kHz mono, 31 languages, 10 voices.
/// The steps follow Supertone's reference code (MIT, see docs/LICENSES.md).
actor SupertonicModel {
    static let sampleRate = 44_100.0
    /// Fixed text length of the models, in Unicode scalars including the language tags.
    private static let textLength = 128
    /// Fixed audio length of the denoiser, about 17.8 s.
    private static let frames = 256
    private static let samplesPerFrame = 512 * 6
    private static let channels = 144
    private static let steps = 8

    private struct Style: Decodable {
        struct Tensor: Decodable { let data: [[[Float]]] }
        let style_ttl: Tensor
        let style_dp: Tensor
    }

    // Predictions block for a while, which must not happen on Swift's shared threads.
    private let queue = DispatchSerialQueue(label: "pink.reader.supertonic", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let directory: URL
    private var models: [String: MLModel] = [:]
    private var styles: [String: (ttl: MLMultiArray, dp: MLMultiArray)] = [:]
    private var tokens: [Int32] = []
    private var unloading: Task<Void, Never>?

    init(directory: URL) { self.directory = directory }

    /// Samples for one chunk of at most `SupertonicText.limit` scalars.
    func speak(_ text: String, language: String, voice: String, speed: Double) throws -> [Float] {
        unloading?.cancel()
        defer { unloadLater() }
        if tokens.isEmpty {
            let data = try Data(contentsOf: directory.appendingPathComponent("unicode_indexer.json"))
            tokens = try JSONDecoder().decode([Int32].self, from: data)
        }
        // Characters the model was not trained on are left out.
        let known = SupertonicText.prompt(text, language: language).unicodeScalars
            .compactMap { Int($0.value) < tokens.count ? tokens[Int($0.value)] : -1 }.filter { $0 >= 0 }
            .prefix(Self.textLength)
        let padding = Self.textLength - known.count
        let style = try style(voice)
        let textIds = try Self.array(known + [Int32](repeating: 0, count: padding), [1, Self.textLength])
        let textMask = try Self.array(
            [Float](repeating: 1, count: known.count) + [Float](repeating: 0, count: padding), [1, 1, Self.textLength])

        let duration = try run(
            "DurationPredictor_v2", ["text_ids": textIds, "text_mask": textMask, "style_dp": style.dp], "duration")
        let longest = Double(Self.frames * Self.samplesPerFrame) / Self.sampleRate
        let seconds = min(longest, max(0.05, Double(Self.floats(duration).first ?? 0) / speed))
        let sampleCount = Int(seconds * Self.sampleRate)
        let embedding = try run(
            "TextEncoder_v2", ["text_ids": textIds, "text_mask": textMask, "style_ttl": style.ttl], "text_emb")

        let length = (sampleCount + Self.samplesPerFrame - 1) / Self.samplesPerFrame
        var random = GaussianNoise(seed: 42)
        var noise = [Float](repeating: 0, count: Self.channels * Self.frames)
        for channel in 0..<Self.channels {
            for frame in 0..<length { noise[channel * Self.frames + frame] = random.next() }
        }
        var latent = try Self.array(noise, [1, Self.channels, Self.frames])
        let latentMask = try Self.array((0..<Self.frames).map { $0 < length ? 1 : 0 } as [Float], [1, 1, Self.frames])
        let total = try Self.array([Float(Self.steps)], [1])
        for step in 0..<Self.steps {
            latent = try run(
                "VectorEstimator_v2_L256_int6",
                [
                    "noisy_latent": latent, "text_emb": embedding, "style_ttl": style.ttl, "latent_mask": latentMask,
                    "text_mask": textMask, "current_step": Self.array([Float(step)], [1]), "total_step": total,
                ], "denoised_latent")
        }
        let values = Self.floats(latent)
        var used: [Float] = []
        used.reserveCapacity(Self.channels * length)
        for channel in 0..<Self.channels { used += values[channel * Self.frames..<channel * Self.frames + length] }
        let wave = try run("Vocoder", ["latent": Self.array(used, [1, Self.channels, length])], "wav")
        return Array(Self.floats(wave).prefix(sampleCount))
    }

    // MARK: Models

    private func run(_ name: String, _ inputs: [String: MLMultiArray], _ output: String) throws -> MLMultiArray {
        let provider = try MLDictionaryFeatureProvider(dictionary: inputs.mapValues { MLFeatureValue(multiArray: $0) })
        guard let result = try model(name).prediction(from: provider).featureValue(for: output)?.multiArrayValue
        else { throw SpeechError.synthesisFailed("\(name) has no output \(output)") }
        return result
    }

    private func model(_ name: String) throws -> MLModel {
        if let model = models[name] { return model }
        let configuration = MLModelConfiguration()
        // Not the GPU: iOS forbids it in the background.
        configuration.computeUnits = .cpuAndNeuralEngine
        let url = directory.appendingPathComponent("\(name).mlmodelc")
        let model = try MLModel(contentsOf: url, configuration: configuration)
        models[name] = model
        return model
    }

    private func style(_ voice: String) throws -> (ttl: MLMultiArray, dp: MLMultiArray) {
        if let style = styles[voice] { return style }
        let data = try Data(contentsOf: directory.appendingPathComponent("voice_styles/\(voice).json"))
        let json = try JSONDecoder().decode(Style.self, from: data)
        let style = (
            ttl: try Self.array(json.style_ttl.data.joined().flatMap { $0 }, [1, 50, 256]),
            dp: try Self.array(json.style_dp.data.joined().flatMap { $0 }, [1, 8, 16])
        )
        styles[voice] = style
        return style
    }

    /// The models take well over 100 MB of memory, so they go when nothing has been spoken for a while.
    private func unloadLater() {
        unloading = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled { await self?.unload() }
        }
    }
    private func unload() { models = [:] }

    // MARK: Arrays

    private static func array<T: MLShapedArrayScalar>(_ values: [T], _ shape: [Int]) throws -> MLMultiArray {
        guard values.count == shape.reduce(1, *) else { throw SpeechError.synthesisFailed("Unexpected model data") }
        return MLMultiArray(MLShapedArray(scalars: values, shape: shape))
    }
    private static func floats(_ array: MLMultiArray) -> [Float] { MLShapedArray<Float>(converting: array).scalars }
}

/// Repeatable noise, so that rendering the same text again gives the same audio.
struct GaussianNoise {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    /// SplitMix64.
    private mutating func uniform() -> Float {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Float((z ^ (z >> 31)) >> 40) / Float(1 << 24)
    }
    /// Box-Muller.
    mutating func next() -> Float { sqrt(-2 * log(max(uniform(), 1e-4))) * cos(2 * .pi * uniform()) }
}
