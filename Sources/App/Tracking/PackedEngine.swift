import Foundation
import JavaScriptCore

@MainActor
final class PackedEngine {
    struct Layout: Decodable {
        struct Offsets: Decodable {
            let bones, blendshapes: [String: Int]
            let expressions, gaze, detectedHead, position, quaternion: Int
        }
        struct Target: Decodable { let type, name: String }
        struct Capabilities: Decodable {
            let perfectSync: Int
            let presetBlink, presetMouth, smilingBlink: Bool

            func summary(gaze: String?) -> String {
                var parts = ["Perfect Sync \(perfectSync)"]
                if presetBlink { parts.append("preset blink") }
                if presetMouth { parts.append("preset mouth") }
                if smilingBlink { parts.append("smiling blink") }
                parts.append(gaze.map { "\($0) gaze" } ?? "no gaze")
                return parts.joined(separator: " · ")
            }
        }
        let capabilities: Capabilities
        let size: Int
        let offsets: Offsets
        let targets: [Target]
    }

    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    let layout: Layout
    private let context: JSContext
    private let observeFunction, phoneFunction, drawFunction, recenterFunction: JSValue
    private(set) var slots: [Float]

    var filteredBlendshapes: [String: Float] {
        layout.offsets.blendshapes.compactMapValues { slots[$0].isFinite ? slots[$0] : nil }
    }

    init(script: URL, config: [String: Any]) throws {
        guard let js = JSContext() else { throw Failure("Cannot create JavaScript context") }
        js.evaluateScript(try String(contentsOf: script, encoding: .utf8))
        guard let entry = js.objectForKeyedSubscript("Animovi"),
            let json = entry.invokeMethod("create", withArguments: [try Self.json(config)])?.toString(),
            js.exception == nil,
            let observe = entry.objectForKeyedSubscript("observe"), let draw = entry.objectForKeyedSubscript("draw"),
            let phone = entry.objectForKeyedSubscript("observePhone"), !phone.isUndefined,
            let recenter = entry.objectForKeyedSubscript("recenter"), !recenter.isUndefined
        else { throw Failure(js.exception?.toString() ?? "Invalid engine bundle") }
        layout = try JSONDecoder().decode(Layout.self, from: Data(json.utf8))
        slots = Array(repeating: .nan, count: layout.size)
        context = js
        observeFunction = observe
        phoneFunction = phone
        drawFunction = draw
        recenterFunction = recenter
    }

    nonisolated static func json(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    func recenter() throws {
        recenterFunction.call(withArguments: [])
        if let error = context.exception { throw Failure(error.toString()) }
    }

    func observe(epoch: Int, seq: Int, frame: String, timestamp: Double) throws {
        observeFunction.call(withArguments: [epoch, seq, frame, timestamp])
        if let error = context.exception { throw Failure(error.toString()) }
    }

    func observePhone(_ text: String, timestamp: Double) throws -> Bool {
        let accepted = phoneFunction.call(withArguments: [text, timestamp])?.toBool() == true
        if let error = context.exception { throw Failure(error.toString()) }
        return accepted
    }

    func draw(now: Double, dt: Double, settings: String? = nil) throws {
        var args: [Any] = [now, dt]
        if let settings { args.append(settings) }
        guard let output = drawFunction.call(withArguments: args), context.exception == nil else {
            throw Failure(context.exception?.toString() ?? "Engine draw failed")
        }
        try withExtendedLifetime(output) {
            let ctx = context.jsGlobalContextRef
            var error: JSValueRef?
            guard let object = JSValueToObject(ctx, output.jsValueRef, &error), error == nil,
                JSObjectGetTypedArrayByteLength(ctx, object, &error) == slots.count * MemoryLayout<Float>.stride,
                error == nil
            else { throw Failure("Invalid engine output size") }
            try slots.withUnsafeMutableBytes { dest in
                // JSC can invalidate its backing pointer on the next API call.
                guard let source = JSObjectGetTypedArrayBytesPtr(ctx, object, &error), error == nil else {
                    throw Failure("Missing engine output buffer")
                }
                dest.copyMemory(from: UnsafeRawBufferPointer(start: source, count: dest.count))
            }
        }
    }
}
