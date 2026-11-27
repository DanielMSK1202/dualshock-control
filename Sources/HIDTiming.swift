import Foundation
import Darwin

struct HIDTiming {
    struct Bucket: Identifiable {
        let id: Int
        let time: Double
        var count = 0
        var intervalCount = 0
        var total = 0.0
        var low = Double.infinity
        var high = 0.0
        var interval: Double { total / Double(intervalCount) }
    }

    struct Snapshot {
        let buckets: [Bucket]
        let rate: Double?
        let median: Double?
        let p95: Double?
        let jitter: Double?
        let peak: Double?
        let count: Int
        let ids: [UInt32]
        let active: Bool
    }

    static let window = 10.0
    static let bucketWidth = 0.25
    private static let secondsPerTick: Double = {
        var scale = mach_timebase_info_data_t()
        mach_timebase_info(&scale)
        return Double(scale.numer) / Double(scale.denom) / 1_000_000_000
    }()

    static func seconds(_ ticks: UInt64 = mach_absolute_time()) -> Double {
        Double(ticks) * secondsPerTick
    }

    private struct Sample {
        var time = 0.0
        var id: UInt32 = 0
    }

    private var reports = Array(repeating: Sample(), count: 16_384)
    private var next = 0
    private var count = 0

    mutating func record(at time: Double, id: UInt32) {
        reports[next] = Sample(time: time, id: id)
        next = (next + 1) % reports.count
        count = min(count + 1, reports.count)
    }

    mutating func reset() {
        next = 0
        count = 0
    }

    func snapshot(now: Double = Self.seconds()) -> Snapshot {
        let bucketCount = Int(Self.window / Self.bucketWidth)
        var buckets = (0..<bucketCount).map { i in
            Bucket(id: i, time: (Double(i) + 0.5) * Self.bucketWidth - Self.window)
        }
        var oldest = now
        var newest: Double?
        var later: Double?
        var intervals: [Double] = []
        var ids = Set<UInt32>()
        var included = 0
        for offset in 1..<(count + 1) {
            let sample = reports[(next + reports.count - offset) % reports.count]
            let age = now - sample.time
            if age > Self.window { break }
            guard age >= 0 else { continue }
            let bin = bucketCount - 1 - min(bucketCount - 1, Int(age / Self.bucketWidth))
            buckets[bin].count += 1
            oldest = sample.time
            newest = newest ?? sample.time
            included += 1
            ids.insert(sample.id)
            if let later, later >= sample.time {
                let gap = (later - sample.time) * 1_000
                let end = bucketCount - 1 - min(bucketCount - 1, Int((now - later) / Self.bucketWidth))
                buckets[end].intervalCount += 1
                buckets[end].total += gap
                buckets[end].low = min(buckets[end].low, gap)
                buckets[end].high = max(buckets[end].high, gap)
                intervals.append(gap)
            }
            later = sample.time
        }
        intervals.sort()
        func percentile(_ fraction: Double) -> Double? {
            guard !intervals.isEmpty else { return nil }
            let index = Double(intervals.count - 1) * fraction
            let low = Int(index)
            return intervals[low] + (intervals[Int(index.rounded(.up))] - intervals[low]) * (index - Double(low))
        }
        let mean = intervals.reduce(0, +) / Double(max(1, intervals.count))
        let variance = intervals.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
        let duration = (newest ?? now) - oldest
        return Snapshot(buckets: buckets, rate: duration > 0 ? Double(included - 1) / duration : nil,
                        median: percentile(0.5), p95: percentile(0.95),
                        jitter: intervals.count > 1 ? sqrt(variance / Double(intervals.count)) : nil,
                        peak: intervals.last, count: included, ids: ids.sorted(),
                        active: newest.map { now - $0 < 1.5 } ?? false)
    }
}
