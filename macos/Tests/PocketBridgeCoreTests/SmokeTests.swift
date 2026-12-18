import Testing
@testable import PocketBridgeCore

@Test func smokeProtocolVersion() {
    #expect(PocketBridgeCoreInfo.protocolVersion == 1)
}
