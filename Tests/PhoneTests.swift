import Foundation
import Network
import Testing

@Test func phonePreferencesRoundTrip() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(PhoneSettings.load(defaults) == PhoneSettings())
    let settings = PhoneSettings(enabled: true, address: "192.168.1.25")
    #expect(settings.host != nil)
    settings.save(defaults)
    #expect(PhoneSettings.load(defaults) == settings)
    for address in ["", "phone.local", "999.1.1.1", "192.168.1.25:49983"] {
        #expect(PhoneSettings(address: address).host == nil)
    }
}

private func loopback(_ port: UInt16 = 0) -> sockaddr_in {
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    return addr
}

@MainActor @Test func loopbackPhoneDrivesOnlyWhileFresh() async throws {
    let fd = socket(AF_INET, SOCK_DGRAM, 0)
    try #require(fd >= 0)
    defer { close(fd) }
    var addr = loopback(), size = socklen_t(addr.sin_len)
    let bound = withUnsafeMutablePointer(to: &addr) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0
        }
    }
    try #require(bound)
    let fakePhone = try #require(NWEndpoint.Port(rawValue: UInt16(bigEndian: addr.sin_port)))
    let receiver = PhoneReceiver()
    defer { receiver.stop() }
    let engine = try PackedEngine(script: engineScript, config: [
        "bones": ["head"], "bindings": ["presets": [], "customs": ["JawOpen"], "lookAt": "bone"] as [String: Any],
        "metrics": ["anchor": [0, 1, 0], "unit": 1] as [String: Any],
    ])
    var accepted: [Bool] = []
    var phoneTime = -Double.infinity
    receiver.configure(PhoneSettings(enabled: true, address: "127.0.0.1"), port: .any, triggerPort: fakePhone) { text, time in
        let result = try? engine.observePhone(text, timestamp: time)
        if result == true { phoneTime = time }
        accepted.append(result == true)
        return result == true
    }
    func nextTrigger() async throws -> String {
        var bytes = [UInt8](repeating: 0, count: 128)
        for _ in 0..<100 {
            let n = recv(fd, &bytes, bytes.count, MSG_DONTWAIT)
            if n > 0 { return String(decoding: bytes.prefix(n), as: UTF8.self) }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw PackedEngine.Failure("No UDP trigger (\(receiver.status))")
    }
    let token = "iFacialMocap_sahuasouryya9218sauhuiayeta91555dy3719|sendDataVersion=v2"
    #expect(try await nextTrigger() == token)
    #expect(try await nextTrigger() == token)
    var destination = loopback(try #require(receiver.listeningPort).rawValue)
    let packet = Data("jawOpen&100|=head#0,0,0,0,0,0|rightEye#0,0,0|leftEye#0,0,0|".utf8)
    for data in [Data([0xff]), Data(repeating: 65, count: 8193), Data("jawOpen".utf8), packet] {
        let n = withUnsafePointer(to: &destination) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { dest in
                data.withUnsafeBytes { sendto(fd, $0.baseAddress, $0.count, 0, dest, size) }
            }
        }
        try #require(n == data.count)
    }
    for _ in 0..<100 where accepted.last != true { try await Task.sleep(for: .milliseconds(20)) }
    try #require(accepted == [false, true])
    let webcam = #"{"face":{"rotation":[0,0,0,1],"gaze":{"x":0,"y":0},"blendshapes":{"eyeBlinkLeft":1}}}"#
    try engine.observe(epoch: 1, seq: 1, frame: webcam, timestamp: phoneTime)
    try engine.draw(now: phoneTime, dt: 1 / 30)
    #expect((engine.filteredBlendshapes["jawOpen"] ?? 0) > 0)
    #expect(engine.filteredBlendshapes["eyeBlinkLeft"] == nil)
    try engine.draw(now: phoneTime + 501, dt: 1 / 30)
    #expect((engine.filteredBlendshapes["eyeBlinkLeft"] ?? 0) > 0)
    #expect(engine.filteredBlendshapes["jawOpen"] == nil)
    for _ in 0..<100 where receiver.rate == 0 { try await Task.sleep(for: .milliseconds(20)) }
    #expect(receiver.rate > 0 && receiver.status.hasPrefix("Receiving "))
    #expect(try await nextTrigger() == token)
    #expect(receiver.status == "Waiting for the phone")
    receiver.stop()
    #expect(receiver.status == "Off" && receiver.rate == 0)
}

@MainActor @Test func invalidPhoneAddressNeverStartsListener() {
    let receiver = PhoneReceiver()
    receiver.configure(PhoneSettings(enabled: true, address: "not-a-phone")) { _, _ in false }
    #expect(receiver.status == "Enter a valid IP address")
    #expect(receiver.listeningPort == nil)
    receiver.configure(PhoneSettings()) { _, _ in false }
    #expect(receiver.status == "Off")
}
