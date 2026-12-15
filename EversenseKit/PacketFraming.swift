import Foundation

/// Pure framing / matching helpers that live outside `PeripheralManager` so they
/// can be unit-tested without a `CBPeripheral`.
enum PacketFraming {
    /// Reassembly state for one 365 notification stream.
    ///
    /// The first chunk of a 365 notification carries a 3-byte header, continuation
    /// chunks a 2-byte header. Which header applies cannot be derived from whether
    /// `payload` is empty: a chunk may carry only its header and no payload bytes,
    /// so the in-progress flag is tracked explicitly. Byte 0 of a chunk header is
    /// the chunk index (the completion check compares it against the final index in
    /// byte 1), so a chunk starting with 0 always begins a new notification and
    /// abandons any partial payload.
    struct State {
        var payload = Data()
        var isMidMessage = false

        mutating func reset() {
            payload = Data()
            isMidMessage = false
        }
    }

    static func appendReceivedChunk(_ data: Data, to state: inout State, isE3: Bool) -> Bool {
        guard !data.isEmpty else {
            return false
        }

        if isE3 {
            state.payload.append(data)
        } else {
            let isContinuation = state.isMidMessage && data[0] != 0
            let headerLength = isContinuation ? 2 : 3
            guard data.count >= headerLength else {
                state.reset()
                return false
            }

            if !isContinuation {
                state.payload = Data()
            }
            state.payload.append(data.subdata(in: headerLength ..< data.count))
            state.isMidMessage = true
        }

        guard !state.payload.isEmpty else {
            return false
        }
        return isE3 || data[0] == data[1]
    }

    static func matchesNotification(_ data: Data, pushId: Eversense365.PushIds) -> Bool {
        data.count >= 2 && data[0] == Eversense365.PacketIds.NotificationId.rawValue && data[1] == pushId.rawValue
    }
}