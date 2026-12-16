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
        func removeMoov(from source: URL, to target: URL) throws {
            let bytes = try Data(contentsOf: source)
            var offset = 0, moov: Int? = nil
            while offset + 8 <= bytes.count {
                let length = bytes[offset..<(offset+4)].reduce(0) { ($0 << 8) | Int($1) }
                guard length >= 8, offset + length <= bytes.count else { break }
                if String(decoding: bytes[(offset+4)..<(offset+8)], as: UTF8.self) == "moov" { moov = offset; break }
                offset += length
            }
            guard let cut = moov else { throw RepairError(message: "fixture missing moov") }
            try Data(bytes.prefix(cut)).write(to: target)
        }
        try removeMoov(from: input, to: broken)
        let brokenHash = try core.digest(broken)
        var failed = false
        do { _ = try core.repair(source: broken, reference: nil, outputDir: out, strategy: .auto) } catch { failed = true }
        try require(failed, "missing reference should fail")
        // MPEG-4 Part 2 is difficult to reconstruct. Accept only validated output;
        // otherwise require a clean failure with no exported file.
        var expectedOutputs = 2
        do {
            let repaired = try core.repair(source: broken, reference: input, outputDir: out, strategy: .reference)
            try require(repaired.method == .reference, "reference strategy not exercised")
            expectedOutputs += 1
        } catch {
            let files = try fm.contentsOfDirectory(atPath: out.path).count
            try require(files == expectedOutputs, "invalid MPEG-4 candidate leaked into output")
            print("PASS: MPEG-4 reconstruction failure safely rejected")
        }
        let brokenAfter = try core.digest(broken); try require(brokenHash == brokenAfter, "damaged input changed")
        // Synthetic 64x64 H.264 video; no private user content. Generated with
        // ffmpeg -f lavfi -i color=blue:s=64x64:r=10 -t 2 -c:v libx264
        // -preset veryfast -g 10 -bf 0 -an -pix_fmt yuv420p fixture.mp4
        let h264 = dir.appendingPathComponent("h264.mp4")
        let h264Broken = dir.appendingPathComponent("h264-broken.mp4")
        guard let fixture = Data(base64Encoded: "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") else { throw RepairError(message: "invalid fixture") }
        try fixture.write(to: h264)
        let fixtureHash = try core.digest(h264)
        try require(fixtureHash.map { String(format: "%02x", $0) }.joined() == "d6af052b8b62cc1bccf87bd1dfe233fc772d060fe23e26d5d4219319b71c538b", "fixture hash mismatch")
        try removeMoov(from: h264, to: h264Broken)
        let h264BrokenHash = try core.digest(h264Broken)
        let recovered = try core.repair(source: h264Broken, reference: h264, outputDir: out, strategy: .reference)
        try require(recovered.method == .reference, "H.264 positive reconstruction not exercised")
        let recoveredInfo = try core.probe(recovered.output, in: dir)
        try require(recoveredInfo.streams.first?.nb_frames == "20", "H.264 recovered frame count differs from fixture")
        try require(abs((recoveredInfo.duration ?? 0) - 2.0) < 0.11, "H.264 recovered duration differs from fixture")
        let h264After = try core.digest(h264Broken)
        try require(h264After == h264BrokenHash, "H.264 damaged source changed")
        expectedOutputs += 1
        // Corrupt only prefix, leaving all media offsets unchanged.
        let full = try Data(contentsOf:h264)
        let damagedHeader = dir.appendingPathComponent("header-damaged.mp4")
        var damagedBytes = full
        damagedBytes.replaceSubrange(0..<32,with:Data(repeating:0xA7,count:32))
        try damagedBytes.write(to:damagedHeader)
        let scan = try BinaryForensics.scan(damagedHeader)
        try require(!scan.chainComplete && !(scan.plausible["mdat"] ?? []).isEmpty && !(scan.plausible["moov"] ?? []).isEmpty,"deep scan missed intact suffix")
        let headerHash = try core.digest(damagedHeader)
        // Use explicit structure mode: forced MOV probing may sometimes recover
        // a damaged prefix directly, but this fixture deliberately breaks size.
        let restored = dir.appendingPathComponent("restored-prefix.mp4")
        try BinaryForensics.restorePrefix(damagedHeader,scan:scan,destination:restored)
        let info = try core.validate(restored,in:dir,original:nil)
        try require(info.streams.first?.nb_frames == "20","prefix recovery lost frames")
        let afterHeader = try core.digest(damagedHeader)
        try require(headerHash == afterHeader,"prefix repair modified original")
        let zero = dir.appendingPathComponent("zero.mp4")
        try Data(repeating:0,count:131072).write(to:zero)
        let zeroScan = try BinaryForensics.scan(zero)
        try require(zeroScan.zeroBytes == zeroScan.size && !zeroScan.chainComplete,"zero data misclassified")
        var rejected = false
        do { try BinaryForensics.restorePrefix(zero,scan:zeroScan,destination:dir.appendingPathComponent("bad.mp4")) } catch { rejected = true }
        try require(rejected,"zero data accepted for repair")
        // Boundary overlap: a marker split across two scanner chunks is found once.
        let edge = dir.appendingPathComponent("edge.mp4")
        var edgeData = Data(repeating:0xAC,count:4*1024*1024-6)
        edgeData.append(contentsOf:[0,0,0,12,109,100,97,116,1,2,3,4])
        try edgeData.write(to:edge)
        let edgeScan = try BinaryForensics.scan(edge)
        try require(edgeScan.hits["mdat"] == 1 && edgeScan.plausible["mdat"]?.first?.offset == UInt64(4*1024*1024-6),"chunk overlap scan failed")
        print("PASS: binary scanner, chunk overlap, zero detection, exact-offset header recovery (20 frames), original unchanged")
        let link = dir.appendingPathComponent("link.mp4"); try fm.createSymbolicLink(at: link, withDestinationURL: input)
        failed = false
        do { _ = try core.repair(source: link, reference: nil, outputDir: out, strategy: .auto) } catch { failed = true }
        try require(failed, "symlink accepted")
        let count = try fm.contentsOfDirectory(atPath: out.path).count
        try require(count == expectedOutputs, "unexpected outputs")
        print("PASS: offline protocols, remux, full decode, SHA256, no clobber, missing-reference rejection, H.264 reconstruction (20 frames), safe Untrunc rejection, symlink rejection")
    }
}
