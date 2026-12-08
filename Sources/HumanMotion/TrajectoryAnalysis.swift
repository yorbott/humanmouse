import Foundation

/// Kinematic summary of a trajectory, for comparing generated motion with real recordings.
public struct TrajectoryStats: Sendable, CustomStringConvertible {
    public var duration: Double
    public var distance: Double
    public var pathLength: Double
    /// distance / pathLength (1 = perfectly straight; humans are typically 0.85–0.98).
    public var straightness: Double
    public var peakSpeed: Double
    /// Time of peak speed as a fraction of the duration (humans: ~0.35–0.5).
    public var peakSpeedAt: Double
    /// Number of distinct speed peaks: 1 = single smooth stroke, >1 = corrective submovements.
    public var speedPeaks: Int
    public var sampleCount: Int

    public init(_ samples: [TrajectorySample]) {
        sampleCount = samples.count
        guard let first = samples.first, let last = samples.last, samples.count > 2 else {
            duration = 0; distance = 0; pathLength = 0; straightness = 1
            peakSpeed = 0; peakSpeedAt = 0; speedPeaks = 0
            return
        }
        duration = last.t - first.t
        distance = first.position.distance(to: last.position)
        var length = 0.0
        for i in 1..<samples.count {
            length += samples[i].position.distance(to: samples[i - 1].position)
        }
        pathLength = length
        straightness = length > 0 ? distance / length : 1

        let speeds = TrajectoryStats.smoothedSpeeds(samples)
        var peak = 0.0
        var peakIndex = 0
        for (i, v) in speeds.enumerated() where v > peak {
            peak = v
            peakIndex = i
        }
        peakSpeed = peak
        peakSpeedAt = duration > 0 ? (samples[peakIndex].t - first.t) / duration : 0

        // Count local maxima that rise clearly above the surrounding minima.
        var peaks = 0
        var lastMin = 0.0
        var rising = true
        var localMax = 0.0
        for v in speeds {
            if rising {
                if v > localMax { localMax = v }
                if localMax - v > 0.15 * peak && localMax - lastMin > 0.08 * peak {
                    peaks += 1
                    rising = false
                    lastMin = v
                }
            } else {
                if v < lastMin { lastMin = v }
                if v - lastMin > 0.08 * peak {
                    rising = true
                    localMax = v
                }
            }
        }
        if rising && localMax - lastMin > 0.08 * peak { peaks += 1 }
        speedPeaks = max(peaks, 1)
    }

    /// Speed per sample (points/s), smoothed with a short centred window.
    public static func smoothedSpeeds(_ samples: [TrajectorySample], window: Int = 2) -> [Double] {
        guard samples.count > 1 else { return [] }
        var raw = [Double](repeating: 0, count: samples.count)
        for i in 1..<samples.count {
            let dt = samples[i].t - samples[i - 1].t
            raw[i] = dt > 0 ? samples[i].position.distance(to: samples[i - 1].position) / dt : 0
        }
        raw[0] = raw[1]
        guard window > 0 else { return raw }
        var out = raw
        for i in 0..<raw.count {
            let lo = max(0, i - window)
            let hi = min(raw.count - 1, i + window)
            var sum = 0.0
            for j in lo...hi { sum += raw[j] }
            out[i] = sum / Double(hi - lo + 1)
        }
        return out
    }

    public var description: String {
        String(
            format: "duration %.3fs  distance %.0fpt  path %.0fpt  straightness %.3f  peak %.0fpt/s at %.0f%%  speed peaks %ld  samples %ld",
            duration, distance, pathLength, straightness, peakSpeed, peakSpeedAt * 100, speedPeaks, sampleCount)
    }
}

/// Plain `t,x,y` CSV, the same format `humanmouse record` writes.
public enum TrajectoryCSV {
    public static func encode(_ samples: [TrajectorySample]) -> String {
        var out = "t,x,y\n"
        for s in samples {
            out += String(format: "%.5f,%.3f,%.3f\n", s.t, s.position.x, s.position.y)
        }
        return out
    }

    public static func decode(_ text: String) -> [TrajectorySample] {
        var samples: [TrajectorySample] = []
        for line in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let parts = line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count >= 3,
                  let t = Double(parts[parts.count - 3]),
                  let x = Double(parts[parts.count - 2]),
                  let y = Double(parts[parts.count - 1]) else { continue }
            samples.append(TrajectorySample(t: t, position: Vec2(x, y)))
        }
        return samples
    }
}
