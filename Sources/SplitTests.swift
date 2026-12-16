import Foundation

extension SelfTest {
    static func testSplit(_ core: RepairCore,_ dir: URL,_ out: URL,_ h264: URL) throws {
        typealias O = OrphanTrackRecovery
        let av = dir.appendingPathComponent("split-av.mp4")
        let fixture = try core.run(core.tools.ffmpeg,["-v","error","-i",h264.path,
            "-f","lavfi","-i","sine=frequency=440:sample_rate=48000","-t","2",
            "-map","0:v","-map","1:a","-c:v","copy","-c:a","aac","-movflags","+faststart",av.path],in:dir)
        try require(fixture.code == 0,"interleaved fixture failed")
        let scan = try BinaryForensics.scan(av)
        let media = try O.one(scan.chain,"mdat")
        guard let sound = scan.plausible["trak"]?.last,
              let co = scan.plausible["stco"]?.first,
              let ss = scan.plausible["stss"]?.first, co.end <= sound.offset else {throw O.fail("fixture indexes")}
        let h = try FileHandle(forReadingFrom:av); defer {try? h.close()}
        let tr = try O.children(h,sound,["tkhd","mdia","edts","udta"])
        let md = try O.children(h,O.one(tr,"mdia"),["mdhd","hdlr","minf","elng"])
        let mi = try O.children(h,O.one(md,"minf"),["smhd","dinf","stbl"])
        func full(_ boxes: [BinaryForensics.Box],_ name: String) throws -> Data {
            try O.read(h,O.one(boxes,name),payload:false)
        }
        let handler = O.atom("hdlr",O.be(0)+Data("dhlralis".utf8)+Data(repeating:0,count:31))
        let local = O.atom("alis",O.be(1))
        let dinf = O.atom("dinf",O.atom("dref",O.be(0)+O.be(1)+local))
        var minf = try full(mi,"smhd")
        minf.append(handler); minf.append(dinf); minf.append(try full(mi,"stbl"))
        var mdia = try full(md,"mdhd")
        mdia.append(try full(md,"hdlr")); mdia.append(O.atom("minf",minf))
        let track = try O.atom("trak",full(tr,"tkhd")+O.atom("mdia",mdia))
        // Preserve offsets while deleting the video description, timing and size tables.
        var bytes = Data(repeating:0xA7,count:64)
        let offsetField = bytes.count+16
        bytes.append(try O.read(h,co,payload:false))
        let syncField = bytes.count+16
        bytes.append(try O.read(h,ss,payload:false))
        bytes.append(track)
        try require(bytes.count <= Int(media.offset),"fixture prefix too long")
        bytes.append(Data(repeating:0xA7,count:Int(media.offset)-bytes.count))
        bytes.append(try O.read(h,media,payload:false))
        let broken = dir.appendingPathComponent("split-broken.mp4")
        func inspect(_ data: Data) throws -> O.Analysis {
            try data.write(to:broken)
            return try O.inspect(broken,BinaryForensics.scan(broken))
        }
        let analysis = try inspect(bytes)
        guard let plan = analysis.split, let first = plan.ranges.first else {throw O.fail(analysis.summary)}
        try require(plan.needsParameters && plan.frames == 20,"split metadata mismatch")
        var refused = false
        do { _ = try core.repair(source:broken,reference:nil,outputDir:out,strategy:.structure) }
        catch { refused = error.localizedDescription.contains("SPS/PPS") }
        try require(refused,"missing parameter sets must prevent export")
        let before = try core.digest(broken)
        let result = try core.repair(source:broken,reference:av,outputDir:out,strategy:.structure)
        let info = try core.probe(result.output,in:dir)
        let after = try core.digest(broken)
        try require(info.video && info.audio && before == after,"split output or source integrity failed")
        // Replace only the initial encoder SEI with inline SPS/PPS and filler.
        let start = Int(first.lowerBound)
        let size = try Int(O.u(bytes,start,4))
        try require(bytes[start+4] & 31 == 6,"fixture needs initial SEI")
        let params = try H264Recovery.parameters(core:core,reference:h264,dir:dir)
        var prefix = Data()
        for value in params {prefix.append(O.be(UInt64(value.count))); prefix.append(value)}
        let pad = size-prefix.count
        try require(pad >= 2,"fixture SEI too small")
        prefix.append(O.be(UInt64(pad))); prefix.append(12)
        prefix.append(Data(repeating:255,count:pad-2)); prefix.append(128)
        var inline = bytes
        inline.replaceSubrange(start..<start+4+size,with:prefix)
        let embedded = try inspect(inline)
        try require(embedded.split?.needsParameters == false,"inline sets missed")
        let direct = try core.repair(source:broken,reference:nil,outputDir:out,strategy:.auto)
        try require(direct.method == .structure,"no-reference split path missed")
        var bad = bytes
        bad.replaceSubrange(start..<start+4,with:O.be(0xffffffff))
        try require(try inspect(bad).split == nil,"invalid NAL length accepted")
        bad = bytes
        bad.replaceSubrange(syncField..<syncField+4,with:O.be(2))
        try require(try inspect(bad).split == nil,"wrong sync index accepted")
        bad = bytes
        let overlap = analysis.tracks[0].ranges[0].lowerBound
        bad.replaceSubrange(offsetField..<offsetField+4,with:O.be(overlap))
        try require(try inspect(bad).split == nil,"overlapping audio accepted")
        bad = bytes
        guard let alias = bad.range(of:local) else {throw O.fail("fixture alias missing")}
        bad[alias.upperBound-1] = 0
        try require(try inspect(bad).tracks.isEmpty,"external alias accepted")
        print("PASS: QuickTime data handler, local alias, interleaved AVC/AAC with reference and inline sets, rejected external alias, overlaps and incorrect sync")
    }
}
