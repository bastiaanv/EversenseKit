@testable import EversenseKit
import Foundation
import Testing

struct ReceivedChunkTests {
    private func midMessageState(_ payload: Data) -> PacketFraming.State {
        var state = PacketFraming.State()
        state.payload = payload
        state.isMidMessage = true
        return state
    }

    @Test(arguments: [true, false]) func ignoresEmptyUpdates(isE3: Bool) {
        var state = PacketFraming.State()
        #expect(!PacketFraming.appendReceivedChunk(Data(), to: &state, isE3: isE3))
        #expect(state.payload.isEmpty)
    }

    @Test(arguments: [1, 2]) func rejectsTruncatedInitial365Header(length: Int) {
        var state = PacketFraming.State()
        #expect(!PacketFraming.appendReceivedChunk(Data(repeating: 0, count: length), to: &state, isE3: false))
        #expect(state.payload.isEmpty)
    }

    @Test func rejectsTruncatedContinuationAndClearsBuffer() {
        var state = midMessageState(Data([0x0B]))
        #expect(!PacketFraming.appendReceivedChunk(Data([0]), to: &state, isE3: false))
        #expect(state.payload.isEmpty)
        #expect(!state.isMidMessage)
    }

    @Test func rejectsHeaderWithoutPayload() {
        var state = PacketFraming.State()
        #expect(!PacketFraming.appendReceivedChunk(Data([0, 0, 0]), to: &state, isE3: false))
        #expect(state.payload.isEmpty)
    }

    @Test(arguments: [true, false]) func emptyUpdatePreservesPendingBuffer(isE3: Bool) {
        var state = PacketFraming.State()
        state.payload = Data([0x0B])
        #expect(!PacketFraming.appendReceivedChunk(Data(), to: &state, isE3: isE3))
        #expect(state.payload == Data([0x0B]))
    }

    @Test func preservesE3Bytes() {
        var state = PacketFraming.State()
        let packet = Data([0x88, 1, 2, 3])
        #expect(PacketFraming.appendReceivedChunk(packet, to: &state, isE3: true))
        #expect(state.payload == packet)
    }

    @Test func preservesSingle365Chunk() {
        var state = PacketFraming.State()
        #expect(PacketFraming.appendReceivedChunk(Data([0, 0, 0, 0x0B, 0x12]), to: &state, isE3: false))
        #expect(state.payload == Data([0x0B, 0x12]))
    }

    @Test func preservesMultiple365Chunks() {
        var state = PacketFraming.State()
        #expect(!PacketFraming.appendReceivedChunk(Data([0, 1, 0, 0x0B, 0x12]), to: &state, isE3: false))
        #expect(state.payload == Data([0x0B, 0x12]))
        #expect(PacketFraming.appendReceivedChunk(Data([1, 1, 0x34]), to: &state, isE3: false))
        #expect(state.payload == Data([0x0B, 0x12, 0x34]))
    }

    @Test func headerOnlyFinalChunkPreservesPendingPayload() {
        var state = midMessageState(Data([0x0B, 0x12]))
        #expect(PacketFraming.appendReceivedChunk(Data([1, 1]), to: &state, isE3: false))
        #expect(state.payload == Data([0x0B, 0x12]))
    }

    // A header-only first chunk leaves the payload empty; the continuation must still use the 2-byte header.
    @Test func continuationAfterHeaderOnlyFirstChunk() {
        var state = PacketFraming.State()
        #expect(!PacketFraming.appendReceivedChunk(Data([0, 0, 0]), to: &state, isE3: false))
        #expect(state.payload.isEmpty)

        #expect(PacketFraming.appendReceivedChunk(Data([1, 1, 0x34]), to: &state, isE3: false))
        #expect(state.payload == Data([0x34]))
    }

    @Test func headerOnlyContinuationChunkAfterHeaderOnlyFirstChunk() {
        var state = PacketFraming.State()
        #expect(!PacketFraming.appendReceivedChunk(Data([0, 0, 0]), to: &state, isE3: false))
        #expect(state.payload.isEmpty)

        // The final chunk is header-only; the message stays incomplete but the framing state survives.
        #expect(!PacketFraming.appendReceivedChunk(Data([1, 1]), to: &state, isE3: false))
        #expect(state.isMidMessage)
    }

    @Test func newMessageDiscardsAbandonedPartialPayload() {
        var state = midMessageState(Data([0xFF]))
        #expect(PacketFraming.appendReceivedChunk(Data([0, 0, 0, 0x0B, 0x12]), to: &state, isE3: false))
        #expect(state.payload == Data([0x0B, 0x12]))
    }
}