import AVFoundation

/// PCM 缓冲区峰值电平检测
/// Recorder 实时静音检测使用
nonisolated enum AudioPeakDetector {
    /// 缓冲区峰值分贝（20·log10 振幅）；空缓冲区或未知格式返回 nil
    /// - Parameters:
    ///   - channelCount: 通道数；缺省时从 buffer.format 读取
    static func bufferPeakDecibels(_ buffer: AVAudioPCMBuffer, channelCount: Int? = nil) -> Double? {
        let frameLength = Int(buffer.frameLength)
        let channels = channelCount ?? Int(buffer.format.channelCount)
        guard frameLength > 0, channels > 0 else { return nil }

        // 采样步长：平衡精度和性能——每 16 个样本取一个，48kHz 下约 0.33ms
        let stride = 16
        var maxSample: Float = 0

        if let floatData: UnsafePointer<UnsafeMutablePointer<Float>> = buffer.floatChannelData {
            maxSample = findPeakInFloatChannels(floatData, channelCount: channels, frameLength: frameLength, stride: stride)
        } else if let int16Data: UnsafePointer<UnsafeMutablePointer<Int16>> = buffer.int16ChannelData {
            maxSample = findPeakInInt16Channels(int16Data, channelCount: channels, frameLength: frameLength, stride: stride)
        } else if let int32Data: UnsafePointer<UnsafeMutablePointer<Int32>> = buffer.int32ChannelData {
            maxSample = findPeakInInt32Channels(int32Data, channelCount: channels, frameLength: frameLength, stride: stride)
        } else {
            return nil
        }

        // 1e-9 下限防止 log10(0) 无定义
        return 20.0 * log10(max(Double(maxSample), 1e-9))
    }

    // MARK: - Peak Detection (by format)

    private static func findPeakInFloatChannels(
        _ data: UnsafePointer<UnsafeMutablePointer<Float>>,
        channelCount: Int,
        frameLength: Int,
        stride: Int
    ) -> Float {
        var peak: Float = 0
        for channelIndex in 0..<channelCount {
            let channel: UnsafeMutablePointer<Float> = data[channelIndex]
            var frameIndex: Int = 0
            while frameIndex < frameLength {
                let sample: Float = abs(channel[frameIndex])
                if sample > peak { peak = sample }
                frameIndex += stride
            }
        }
        return peak
    }

    private static func findPeakInInt16Channels(
        _ data: UnsafePointer<UnsafeMutablePointer<Int16>>,
        channelCount: Int,
        frameLength: Int,
        stride: Int
    ) -> Float {
        let normalizationFactor: Float = 1.0 / Float(Int16.max)
        var peak: Float = 0
        for channelIndex in 0..<channelCount {
            let channel: UnsafeMutablePointer<Int16> = data[channelIndex]
            var frameIndex: Int = 0
            while frameIndex < frameLength {
                let sample: Float = abs(Float(channel[frameIndex])) * normalizationFactor
                if sample > peak { peak = sample }
                frameIndex += stride
            }
        }
        return peak
    }

    private static func findPeakInInt32Channels(
        _ data: UnsafePointer<UnsafeMutablePointer<Int32>>,
        channelCount: Int,
        frameLength: Int,
        stride: Int
    ) -> Float {
        let normalizationFactor: Float = 1.0 / Float(Int32.max)
        var peak: Float = 0
        for channelIndex in 0..<channelCount {
            let channel: UnsafeMutablePointer<Int32> = data[channelIndex]
            var frameIndex: Int = 0
            while frameIndex < frameLength {
                let sample: Float = abs(Float(channel[frameIndex])) * normalizationFactor
                if sample > peak { peak = sample }
                frameIndex += stride
            }
        }
        return peak
    }
}
