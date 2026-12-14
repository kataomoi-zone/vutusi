import Foundation
import Testing

private let binChunk = Data([4, 0, 0, 0, 0x42, 0x49, 0x4e, 0, 1, 2, 3, 4])

private func glb(material: String) -> Data {
    func le(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).littleEndian) { Data($0) } }
    var json = Data(#"{"asset":{"version":"2.0"}, "materials":[\#(material)]}"#.utf8)
    while !json.count.isMultiple(of: 4) { json.append(0x20) }
    return Data("glTF".utf8) + le(2) + le(20 + json.count + binChunk.count)
        + le(json.count) + Data("JSON".utf8) + json + binChunk
}

@Test func bakesStrengthIntoPaddedJSONChunk() throws {
    let input = glb(material: #"{"emissiveFactor":[0.25,0.5,1],"extensions":{"KHR_materials_emissive_strength":{"emissiveStrength":2}}}"#)
    let output = try bakeEmissiveStrength(input)
    func length(at offset: Int) -> Int {
        output.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
    }
    try #require(output.count >= 20 + binChunk.count)
    #expect(output.prefix(8) == input.prefix(8))
    #expect(length(at: 8) == output.count)
    #expect(output[16..<20] == Data("JSON".utf8))
    let size = length(at: 12)
    try #require(20 + size + binChunk.count == output.count)
    #expect(size.isMultiple(of: 4))
    #expect(output.suffix(binChunk.count) == binChunk)
    let json = output[20..<20 + size]
    let end = try #require(json.lastIndex(of: 0x7d))
    let padding = json.suffix(from: end + 1)
    #expect(padding.count < 4 && padding.allSatisfy { $0 == 0x20 })
    let object = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
    let materials = try #require(object["materials"] as? [[String: Any]])
    #expect(materials.first?["emissiveFactor"] as? [Double] == [0.5, 1, 2])
}

@Test func preservesGLBWithoutStrength() throws {
    let input = glb(material: #"{"emissiveFactor":[1,1,1]}"#)
    #expect(try bakeEmissiveStrength(input) == input)
}

@Test func passesNonGLBThrough() throws {
    let input = Data("not a binary glTF document".utf8)
    #expect(try bakeEmissiveStrength(input) == input)
}
