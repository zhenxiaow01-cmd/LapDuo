import Foundation

// MARK: - IMA ADPCM 4-bit Audio Codec (Matches Windows Host `host/audio_capture.py` Bit-for-Bit)

public enum IMAADPCMCodec {
    public static let indexTable: [Int] = [
        -1, -1, -1, -1, 2, 4, 6, 8,
        -1, -1, -1, -1, 2, 4, 6, 8
    ]

    public static let stepTable: [Int] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17,
        19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
        50, 55, 60, 66, 73, 80, 88, 97, 107, 118,
        130, 143, 157, 173, 190, 209, 230, 253, 279, 307,
        337, 371, 408, 449, 494, 544, 598, 658, 724, 796,
        876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066,
        2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358,
        5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899,
        15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767
    ]

    /// Encodes 16-bit signed mono PCM samples into 4-bit IMA ADPCM nibbles (low nibble first per byte).
    public static func encode(
        samples: [Int16],
        initialPredictor: Int16 = 0,
        initialStepIndex: UInt8 = 0
    ) -> (data: Data, finalPredictor: Int16, finalStepIndex: UInt8) {
        guard !samples.isEmpty else {
            return (Data(), initialPredictor, min(88, initialStepIndex))
        }
        var predictor = Int(initialPredictor)
        var stepIndex = min(88, max(0, Int(initialStepIndex)))
        var out = Data()
        out.reserveCapacity((samples.count + 1) / 2)

        var pendingLow: UInt8? = nil
        for sample in samples {
            let step = stepTable[stepIndex]
            var diff = Int(sample) - predictor
            var nibble = 0
            if diff < 0 {
                nibble = 8
                diff = -diff
            }

            var delta = step >> 3
            if diff >= step {
                nibble |= 4
                diff -= step
                delta += step
            }
            if diff >= (step >> 1) {
                nibble |= 2
                diff -= (step >> 1)
                delta += (step >> 1)
            }
            if diff >= (step >> 2) {
                nibble |= 1
                delta += (step >> 2)
            }

            if (nibble & 8) != 0 {
                predictor -= delta
            } else {
                predictor += delta
            }
            if predictor > 32767 { predictor = 32767 }
            if predictor < -32768 { predictor = -32768 }

            stepIndex += indexTable[nibble]
            if stepIndex < 0 { stepIndex = 0 }
            if stepIndex > 88 { stepIndex = 88 }

            let nibByte = UInt8(nibble & 0x0F)
            if let low = pendingLow {
                out.append(low | (nibByte << 4))
                pendingLow = nil
            } else {
                pendingLow = nibByte
            }
        }
        if let low = pendingLow {
            out.append(low)
        }
        return (out, Int16(predictor), UInt8(stepIndex))
    }

    /// Decodes 4-bit IMA ADPCM nibbles into normalized Float32 samples in `[-1.0, 1.0]` for `AVAudioPCMBuffer`.
    public static func decodeToFloat(
        adpcmData: Data,
        initialPredictor: Int16,
        initialStepIndex: UInt8
    ) -> [Float] {
        guard !adpcmData.isEmpty else { return [] }
        var predictor = Int(initialPredictor)
        var stepIndex = min(88, max(0, Int(initialStepIndex)))
        let bytes = [UInt8](adpcmData)
        var out = [Float]()
        out.reserveCapacity(bytes.count * 2)

        for byte in bytes {
            for shift in [0, 4] {
                let nibble = Int((byte >> shift) & 0x0F)
                let step = stepTable[stepIndex]
                var delta = step >> 3
                if (nibble & 4) != 0 { delta += step }
                if (nibble & 2) != 0 { delta += step >> 1 }
                if (nibble & 1) != 0 { delta += step >> 2 }

                if (nibble & 8) != 0 {
                    predictor -= delta
                } else {
                    predictor += delta
                }
                if predictor > 32767 { predictor = 32767 }
                if predictor < -32768 { predictor = -32768 }

                stepIndex += indexTable[nibble]
                if stepIndex < 0 { stepIndex = 0 }
                if stepIndex > 88 { stepIndex = 88 }

                out.append(Float(predictor) / 32768.0)
            }
        }
        return out
    }
}

// MARK: - Low-Latency Binary Audio Frame (`LDA1` 16-Byte Header + IMA ADPCM / PCM16 Payload)

public struct LapDuoAudioFrame: Equatable, Sendable {
    public static let magic: [UInt8] = [0x4C, 0x44, 0x41, 0x31] // "LDA1"
    public static let headerSize = 16

    public static let codecPCM16: UInt8 = 0
    public static let codecIMAADPCM: UInt8 = 1

    public let sampleRate: Int
    public let channels: Int
    public let codec: UInt8
    public let sequence: UInt32
    public let predictor: Int16
    public let stepIndex: UInt8
    public let payload: Data

    public init(
        sampleRate: Int,
        channels: Int = 1,
        codec: UInt8 = LapDuoAudioFrame.codecIMAADPCM,
        sequence: UInt32,
        predictor: Int16 = 0,
        stepIndex: UInt8 = 0,
        payload: Data
    ) {
        self.sampleRate = sampleRate
        self.channels = max(1, min(2, channels))
        self.codec = codec
        self.sequence = sequence
        self.predictor = predictor
        self.stepIndex = min(88, stepIndex)
        self.payload = payload
    }

    public func encode() -> Data {
        var out = Data(capacity: Self.headerSize + payload.count)
        out.append(contentsOf: Self.magic)
        let sr = UInt16(clamping: sampleRate)
        out.append(UInt8((sr >> 8) & 0xFF))
        out.append(UInt8(sr & 0xFF))
        out.append(UInt8(clamping: channels))
        out.append(codec)
        out.append(UInt8((sequence >> 24) & 0xFF))
        out.append(UInt8((sequence >> 16) & 0xFF))
        out.append(UInt8((sequence >> 8) & 0xFF))
        out.append(UInt8(sequence & 0xFF))
        let predU = UInt16(bitPattern: predictor)
        out.append(UInt8((predU >> 8) & 0xFF))
        out.append(UInt8(predU & 0xFF))
        out.append(stepIndex)
        out.append(0x00)
        out.append(payload)
        return out
    }

    public static func decode(from data: Data) -> LapDuoAudioFrame? {
        guard data.count > Self.headerSize else { return nil }
        let hdr = [UInt8](data.prefix(Self.headerSize))
        guard Array(hdr[0..<4]) == Self.magic else { return nil }

        let sr = Int((UInt16(hdr[4]) << 8) | UInt16(hdr[5]))
        let ch = max(1, Int(hdr[6]))
        let codec = hdr[7]
        let seq = (UInt32(hdr[8]) << 24) | (UInt32(hdr[9]) << 16) | (UInt32(hdr[10]) << 8) | UInt32(hdr[11])
        let predU = (UInt16(hdr[12]) << 8) | UInt16(hdr[13])
        let pred = Int16(bitPattern: predU)
        let stepIdx = min(88, hdr[14])
        let body = data.subdata(in: Self.headerSize..<data.count)

        return LapDuoAudioFrame(
            sampleRate: sr,
            channels: ch,
            codec: codec,
            sequence: seq,
            predictor: pred,
            stepIndex: stepIdx,
            payload: body
        )
    }

    /// Decodes frame payload directly to Float32 PCM samples ready for `AVAudioPlayerNode`.
    public func decodeFloatSamples() -> [Float] {
        if codec == Self.codecIMAADPCM {
            return IMAADPCMCodec.decodeToFloat(
                adpcmData: payload,
                initialPredictor: predictor,
                initialStepIndex: stepIndex
            )
        }
        // Raw little-endian Int16 PCM fallback
        let count = payload.count / 2
        guard count > 0 else { return [] }
        var out = [Float](repeating: 0, count: count)
        payload.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: Int16.self)
            for i in 0..<count {
                out[i] = Float(Int16(littleEndian: ptr[i])) / 32768.0
            }
        }
        return out
    }
}
