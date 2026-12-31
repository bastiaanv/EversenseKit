import Foundation

/// Pure framing / matching helpers that live outside `PeripheralManager` so they
/// can be unit-tested without a `CBPeripheral`.
enum PacketFraming {
    /// Reassembly state for one 365 notification stream: the first chunk carries a 3-byte
    /// header, continuations 2 bytes (not derivable from an empty payload, hence the explicit
    /// in-progress flag); a chunk starting with index 0 abandons any partial payload.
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