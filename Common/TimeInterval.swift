import Foundation

extension TimeInterval {
    static func days(_ days: Double) -> TimeInterval {
        self.init(days: days)
    }

    static func hours(_ hours: Double) -> TimeInterval {
        self.init(hours: hours)
    }

    static func minutes(_ minutes: Int) -> TimeInterval {
        self.init(minutes: Double(minutes))
    }

    static func minutes(_ minutes: Double) -> TimeInterval {
        self.init(minutes: minutes)
    }

    static func seconds(_ seconds: Double) -> TimeInterval {
        self.init(seconds)
    }

    static func milliseconds(_ milliseconds: Double) -> TimeInterval {
        self.init(milliseconds / 1000)
    }

    init(days: Double) {
        self.init(hours: days * 24)
    }

    init(hours: Double) {
        self.init(minutes: hours * 60)
    }

    init(minutes: Double) {
        self.init(minutes * 60)
    }

    init(seconds: Double) {
        self.init(seconds)
    }

    init(milliseconds: Double) {
        self.init(milliseconds / 1000)
    }

    var milliseconds: Double {
        self * 1000
    }

    init(hundredthsOfMilliseconds: Double) {
        self.init(hundredthsOfMilliseconds / 100_000)
    }

    var hundredthsOfMilliseconds: Double {
        self * 100_000
    }

    var minutes: Double {
        self / 60.0
    }

    var hours: Double {
        minutes / 60.0
    }

    var days: Double {
        hours / 24.0
    }

    func toNanoseconds() -> Int64? {
        let nanoseconds = self * 1_000_000_000

        // Int64(nanoseconds) traps on non-finite or out-of-range values.
        // Double(Int64.max) rounds up to 2^63, so the exclusive upper bound
        // accepts exactly the Doubles that convert safely.
        guard nanoseconds.isFinite, nanoseconds >= Double(Int64.min), nanoseconds < Double(Int64.max) else {
            return nil
        }

        return Int64(nanoseconds)
    }
}
