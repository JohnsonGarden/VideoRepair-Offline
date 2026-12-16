import Foundation

extension OrphanTrackRecovery {
    struct SplitIndex {
        let ranges: [Range<UInt64>]
        let frames: Int
        let needsParameters: Bool
    }

    // Require an exact partition. Every byte outside the validated sound chunks
    // must belong to a chunk starting at a surviving, independent stco offset.
    static func splitIndex(_ h: FileHandle,_ scan: Scan,_ media: Box,_ audioBox: Box,
                           _ audio: Track,_ notes: inout [String]) throws -> SplitIndex {
        let offsets = (scan.plausible["stco"] ?? []).filter { $0.end <= audioBox.offset }
        let keys = (scan.plausible["stss"] ?? []).filter { $0.end <= audioBox.offset }
        let co = try one(offsets,"stco"), ss = try one(keys,"stss")
        try must(co.end <= ss.offset || ss.end <= co.offset,"独立索引相互重叠")
        let (data,n) = try table(h,co,4), (sync,k) = try table(h,ss,4)
        try must(n <= 250_000 && k <= 250_000,"独立索引过大")
        notes.append("独立索引：stco 共 \(n) 块，stss 共 \(k) 项，音频共 \(audio.ranges.count) 块")
        var starts: [UInt64] = [], last = media.offset+media.header-1
        for i in 0..<n {
            let start = try u(data,8+i*4,4)
            try must(start > last && start < media.end,"独立 stco 第 \(i+1) 项越界或非递增")
            starts.append(start); last = start
        }
        var pos = media.offset+media.header, a = 0, v = 0
        var video: [Range<UInt64>] = []
        while pos < media.end {
            let sound = a < audio.ranges.count ? audio.ranges[a].lowerBound : media.end
            let picture = v < n ? starts[v] : media.end
            try must(sound != picture && min(sound,picture) == pos,"音视频分块存在空隙或重叠 @ \(pos)")
            if sound == pos {
                pos = audio.ranges[a].upperBound; a += 1
            } else {
                v += 1
                let end = min(sound,v < n ? starts[v] : media.end)
                try must(end-pos <= 32*1024*1024,"单个视频块超过 32 MiB")
                video.append(pos..<end); pos = end
            }
        }
        try must(v == n && a == audio.ranges.count,"分块未完整覆盖 mdat")
        notes.append("分块边界：音频与独立索引无重叠，共同覆盖 mdat 有效载荷")
        var frames = 0, idrs = 0, sps: Data?, pps: Data?, units = 0
        for (index,range) in video.enumerated() {
            let before = frames
            do {
                try visitNALs(h,range) { d,p,end,kind in
                    units += 1
                    try must(units <= 4_000_000,"NAL 数量超限")
                    if kind == 7 || kind == 8 {
                        try must(end-p <= 65535,"参数集过大")
                        let value = Data(d[p..<end])
                        let old = kind == 7 ? sps : pps
                        try must(old == value || (old == nil && frames == 0),"参数集发生变化或首帧缺少参数")
                        if kind == 7 { sps = value } else { pps = value }
                    }
                    if kind == 1 || kind == 5 {
                        // first_mb_in_slice == 0, followed by ue(v) slice_type.
                        // Single-slice progressive I/P only. Reject B/SP/SI.
                        try must(end-p >= 2 && d[p+1] & 0x80 != 0,"分片不完整或为多切片视频")
                        let bits = Int(d[p+1] & 127)
                        let zeros = bits.leadingZeroBitCount - (Int.bitWidth-7)
                        try must(zeros <= 3,"切片类型无效")
                        let slice = (bits >> (6-2*zeros))-1
                        try must([0,2,5,7].contains(slice) && (kind != 5 || slice % 5 == 2),"不支持 B 帧或特殊切片")
                        frames += 1
                        try must(frames <= 2_000_000 && (frames != 1 || kind == 5),"帧数超限或首帧不是 IDR")
                        if kind == 5 {
                            try must(idrs < k,"IDR 数量超过 stss")
                            let expected = try u(sync,8+idrs*4,4)
                            try must(expected == UInt64(frames),"IDR 帧号与 stss 不一致")
                            idrs += 1
                        }
                    }
                }
                try must(frames > before,"没有完整画面")
            } catch { throw fail("第 \(index+1)/\(n) 块 @ \(range.lowerBound)，已解析 \(frames) 帧。\(error.localizedDescription)") }
        }
        try must(idrs == k && frames > 0,"关键帧数量与 stss 不一致")
        try must((sps == nil) == (pps == nil),"仅存部分 SPS/PPS，无法确定参数")
        let fps = Double(frames)/audio.seconds
        try must(fps >= 1 && fps <= 240,"按音轨时长推算的帧率异常")
        notes.append(String(format:"分块重建：H.264 候选 %d 帧，%d 个 IDR 与 stss 一致，估算 %.4f fps",frames,idrs,fps))
        notes.append(sps == nil ? "缺少 SPS/PPS，请选择同设备、同设置的正常 H.264 参考视频后用自动模式。" : "码流内含 SPS/PPS，可尝试无参考重建。")
        return SplitIndex(ranges:video,frames:frames,needsParameters:sps == nil)
    }

    static func visitNALs(_ h: FileHandle,_ range: Range<UInt64>,
                          _ visit: (Data,Int,Int,UInt8) throws -> Void) throws {
        let size = Int(range.upperBound-range.lowerBound)
        let d = try BinaryForensics.read(h,at:range.lowerBound,count:size)
        try must(d.count == size,"读取视频块不完整")
        var p = 0
        while p < size {
            try must(size-p >= 5,"NAL 头部不完整")
            let length = try Int(u(d,p,4)); p += 4
            try must(length > 0 && length <= size-p && length <= 16*1024*1024,"不符合四字节长度前缀，可能为其他编码或数据损坏")
            let kind = d[p] & 31
            try must(d[p] & 128 == 0 && [1,5,6,7,8,9,12].contains(kind),"无法确认 H.264 NAL 类型")
            try visit(d,p,p+length,kind)
            p += length
        }
    }

    static func muxSplit(_ plan: SplitIndex,audio: Track,normalized: URL,
                         reference: URL?,core: RepairCore,dir: URL,candidate: URL) throws -> RunResult {
        let raw = dir.appendingPathComponent("split.h264")
        guard core.fm.createFile(atPath:raw.path,contents:nil,attributes:[.posixPermissions:0o600]) else {throw fail("不能建立私有视频流")}
        let out = try FileHandle(forWritingTo:raw); defer {try? out.close()}
        let marker = Data([0,0,0,1])
        var refStream: Probe.Stream?
        if plan.needsParameters {
            guard let reference = reference else {throw fail("需要匹配的 H.264 参考视频提供 SPS/PPS")}
            let copy = dir.appendingPathComponent("split-reference.mp4")
            try core.snapshot(reference,to:copy)
            let info = try core.validate(copy,in:dir,original:nil)
            let videos = info.streams.filter { $0.codec_type == "video" }
            guard videos.count == 1, let video = videos.first, video.codec_name == "h264", video.has_b_frames == 0 else {
                throw fail("需要单路、无 B 帧的 H.264 参考视频，可含音轨")
            }
            refStream = video
            let params = try H264Recovery.parameters(core:core,reference:copy,dir:dir)
            for value in params {try out.write(contentsOf:marker); try out.write(contentsOf:value)}
            core.report("只使用参考视频的 SPS/PPS，画面和音频读取自损坏文件副本。")
        }
        let input = try FileHandle(forReadingFrom:normalized); defer {try? input.close()}
        for range in plan.ranges {
            try visitNALs(input,range) { d,p,end,_ in
                try out.write(contentsOf:marker)
                try out.write(contentsOf:d[p..<end])
            }
        }
        try out.synchronize(); try out.close()
        let rate = "\(Int((Double(plan.frames)*1000000/audio.seconds).rounded()))/1000000"
        core.report("按音轨时长估算恒定帧率，原始时间戳和音画同步需手动核对。")
        let r = try core.run(core.tools.ffmpeg,["-nostdin","-hide_banner","-v","error","-n",
            "-protocol_whitelist","file,pipe","-f","h264","-r",rate,"-i",raw.path,
            "-protocol_whitelist","file,pipe","-f","mov","-i",normalized.path,
            "-map","0:v:0","-map","1:a:0","-c","copy","-movflags","+faststart",candidate.path],in:dir)
        try must(r.code == 0 && r.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,"分块封装失败：\(r.text.suffix(1000))")
        let p = try core.probe(candidate,in:dir)
        guard p.streams.count == 2, let v = p.streams.first(where:{$0.codec_type == "video"}),
              let a = p.streams.first(where:{$0.codec_type == "audio"}),
              v.codec_name == "h264", v.has_b_frames == 0, v.nb_frames.flatMap(Int.init) == plan.frames,
              a.nb_frames.flatMap(Int.init) == audio.sampleCount,
              let duration = v.duration.flatMap(Double.init), abs(duration-audio.seconds) <= max(0.1,audio.seconds/Double(plan.frames)),
              let soundDuration = a.duration.flatMap(Double.init), abs(soundDuration-audio.seconds) <= 0.1 else {
            throw fail("重建后视频帧数、音频样本数或时长与索引不符")
        }
        if let ref = refStream {try must(ref.width == v.width && ref.height == v.height,"视频尺寸与参考不符")}
        return r
    }
}
