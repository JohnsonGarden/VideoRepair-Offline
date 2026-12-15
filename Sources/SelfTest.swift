import Foundation

enum SelfTest {
    static func require(_ value: Bool, _ message: String) throws {
        guard value else { throw RepairError(message: message) }
    }
    static func run() throws {
        guard let tools = Tools.bundled else { throw RepairError(message: "No bundled tools") }
        let fm = FileManager.default, core = RepairCore(tools: tools) { print($0) }
        let dir = fm.temporaryDirectory.appendingPathComponent("VideoRepair-test-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out"); try fm.createDirectory(at: out, withIntermediateDirectories: false)
        let input = dir.appendingPathComponent("input.mp4")
        let protocols = try core.run(tools.ffmpeg, ["-hide_banner", "-protocols"], in: dir)
        try require(protocols.code == 0, "protocol enumeration failed")
        let names = protocols.text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !["Supported file protocols:", "Input:", "Output:", ""].contains($0) }
        try require(Set(names) == Set(["file", "pipe"]), "Unexpected protocols: \(names)")
        let created = try core.run(tools.ffmpeg, ["-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=160x120:rate=10", "-f", "lavfi", "-i", "sine=frequency=440", "-t", "2", "-c:v", "mpeg4", "-c:a", "aac", input.path], in: dir)
        try require(created.code == 0, "fixture creation failed: \(created.text)")
        let before = try core.digest(input)
        let a = try core.repair(source: input, reference: nil, outputDir: out, strategy: .auto)
        let b = try core.repair(source: input, reference: nil, outputDir: out, strategy: .auto)
        try require(a.output != b.output, "output collision")
        let after = try core.digest(input); try require(before == after, "input changed")
        let broken = dir.appendingPathComponent("broken.mp4")
        let bytes = try Data(contentsOf: input)
        var offset = 0, moov: Int? = nil
        while offset + 8 <= bytes.count {
            let length = bytes[offset..<(offset+4)].reduce(0) { ($0 << 8) | Int($1) }
            guard length >= 8, offset + length <= bytes.count else { break }
            if String(decoding: bytes[(offset+4)..<(offset+8)], as: UTF8.self) == "moov" { moov = offset; break }
            offset += length
        }
        guard let cut = moov else { throw RepairError(message: "fixture missing moov") }
        try Data(bytes.prefix(cut)).write(to: broken)
        let brokenHash = try core.digest(broken)
        var failed = false
        do { _ = try core.repair(source: broken, reference: nil, outputDir: out, strategy: .auto) } catch { failed = true }
        try require(failed, "missing reference should fail")
        let repaired = try core.repair(source: broken, reference: input, outputDir: out, strategy: .reference)
        try require(repaired.method == .reference, "reference strategy not exercised")
        let brokenAfter = try core.digest(broken); try require(brokenHash == brokenAfter, "damaged input changed")
        let link = dir.appendingPathComponent("link.mp4"); try fm.createSymbolicLink(at: link, withDestinationURL: input)
        failed = false
        do { _ = try core.repair(source: link, reference: nil, outputDir: out, strategy: .auto) } catch { failed = true }
        try require(failed, "symlink accepted")
        let count = try fm.contentsOfDirectory(atPath: out.path).count
        try require(count == 3, "unexpected outputs")
        print("PASS: offline protocols, remux, full decode, SHA256, no clobber, missing-reference rejection, real untrunc, symlink rejection")
    }
}
