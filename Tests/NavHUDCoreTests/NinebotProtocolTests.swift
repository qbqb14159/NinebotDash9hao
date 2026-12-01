import Foundation
import XCTest
@testable import NavHUDCore

final class NinebotProtocolTests: XCTestCase {
    func testFiveInchH264PacketizerAndHeartbeatReply() {
        let packetizer = NinebotH264Packetizer(initialSequence: 10)
        let payload = Data(repeating: 0xAA, count: 3000)
        let packets = packetizer.packets(for: payload, timestampMilliseconds: 12345, isKeyframe: true)
        XCTAssertEqual(packets.count, 3) // 1380 + 1380 + 240
        XCTAssertEqual(packets[0][0], 0x90)
        XCTAssertEqual(packets[0][1], 0x20) // non-last
        XCTAssertEqual(packets[0][17], 0x11) // keyframe(1) | first(0x10)
        XCTAssertEqual(packets[2][1], 0xA0) // 0x20 | last(0x80)
        XCTAssertEqual(packets[2][17], 0x09) // keyframe(1) | last(0x08)

        let hb = NinebotH264Packetizer.heartbeat(counter: 42)
        XCTAssertEqual(hb.count, 20)
        XCTAssertEqual(hb[0], 0x85)
        XCTAssertEqual(hb[1], 0xCC)

        var reply = [UInt8](hb)
        reply[7] = 1
        XCTAssertEqual(NinebotH264Packetizer.heartbeatReplyCounter(Data(reply)), 42)
    }

    func testSevenInchHeartbeatNegotiatesKCPConversation() throws {
        var bytes = [UInt8](repeating: 0, count: 24)
        bytes[0] = 0x85; bytes[1] = 0xCC; bytes[3] = 5
        bytes[7] = 1
        // counter = 9 (LE)
        bytes[12] = 9
        bytes[16] = 2
        // conversation = 0x12345678 (LE)
        bytes[20] = 0x78; bytes[21] = 0x56; bytes[22] = 0x34; bytes[23] = 0x12

        let parsed = try XCTUnwrap(NinebotH264Packetizer.sevenInchHeartbeatReply(Data(bytes)))
        XCTAssertEqual(parsed.counter, 9)
        XCTAssertEqual(parsed.conversation, 0x1234_5678)
    }

    func testFourThreeInchJPEGPacketizerValidatesSOIAndEOI() throws {
        let packetizer = NinebotJPEGPacketizer(ssrc: 0x0102_0304)
        let validJPEG = Data([0xFF, 0xD8] + [UInt8](repeating: 0x11, count: 1600) + [0xFF, 0xD9])
        let packets = try packetizer.packets(for: validJPEG, timestamp: 999)
        XCTAssertEqual(packets.count, 2)
        XCTAssertEqual(packets[1][1], 0xA0)

        let badJPEG = Data([0x00, 0x01, 0x02, 0x03])
        XCTAssertThrowsError(try packetizer.packets(for: badJPEG, timestamp: 1))
    }

    func testAVCCConvertHandles256To511ByteNALCorrectly() throws {
        // 300 字节 NAL：4 字节大端长度为 00 00 01 2C，切勿误判为 Annex-B 起始码
        let nalBody = [UInt8](repeating: 0x65, count: 300)
        var avcc = Data([0x00, 0x00, 0x01, 0x2C])
        avcc.append(contentsOf: nalBody)

        let annexB = try H264AnnexB.convertFromAVCC(avcc)
        XCTAssertEqual(annexB.count, 304)
        XCTAssertEqual(Array(annexB.prefix(5)), [0, 0, 0, 1, 0x65])
        XCTAssertTrue(H264AnnexB.containsNAL(type: 5, in: annexB))
    }

    func testIdleRedLightLowFPSDrainAndInstantWake() {
        var cadence = StreamCadenceController(activeFPS: 15, idleFPS: 2, idleDrainEnabled: true)
        var state = HUDRenderState(speedKmh: 0, longitudinalG: 0, powerWatts: 10)

        // 静止超过 2 秒进入低帧排空
        _ = cadence.shouldEmitFrame(now: 0.0, state: state)
        _ = cadence.shouldEmitFrame(now: 2.2, state: state)
        XCTAssertTrue(cadence.isIdleDraining)
        // 低帧间隔为 0.5s，0.1s 后不应发帧
        XCTAssertFalse(cadence.shouldEmitFrame(now: 2.3, state: state))
        XCTAssertTrue(cadence.shouldEmitFrame(now: 2.75, state: state))

        // 拧电门（功率升至 320W）瞬间退出排空恢复 15 FPS
        state.powerWatts = 320
        _ = cadence.shouldEmitFrame(now: 2.85, state: state)
        XCTAssertFalse(cadence.isIdleDraining)
    }
}
