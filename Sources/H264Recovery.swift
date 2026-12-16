import Foundation

/// Strict fallback for a complete, length-prefixed AVC mdat with no interleaved
/// audio/data. It borrows only decoder parameter sets, never reference pictures.
/// No scanning through arbitrary bytes or guessed sample lengths.
enum H264Recovery {
    static func fail(_ message: String) -> RepairError { RepairError(message: "H.264 备用重建：\(message)") }
    static func read(_ file: FileHandle, _ count: Int) throws -> Data {
        guard count >= 0, let data = try file.read(upToCount: count), data.count == count else { throw fail("媒体数据不完整") }
        return data
    }
    static func uint(_ d: Data) -> UInt64 { d.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } }

    static func recover(core: RepairCore, broken: URL, reference: URL, referenceInfo: Probe, original: Probe?, candidate: URL, dir: URL) throws -> RunResult {
        guard referenceInfo.streams.count == 1,
              let track = referenceInfo.streams.first, track.codec_type == "video",
              track.codec_name == "h264", track.has_b_frames == 0,
              let rate = track.avg_frame_rate else { throw fail("需要仅含一条 H.264 视频轨、无 B 帧的匹配参考视频") }
        if let original = original, original.streams.count != 1 || original.audio { throw fail("不能安全恢复交错音轨或多轨文件") }
        let fps = rate.split(separator: "/")
        guard fps.count == 2, let n = Int(fps[0]), let d = Int(fps[1]),
              n > 0, d > 0, n <= 1_000_000, d <= 1_000_000,
              Double(n)/Double(d) >= 1, Double(n)/Double(d) <= 240 else { throw fail("参考帧率不受支持") }

        let sets = try parameters(core:core,reference:reference,dir:dir)
        let marker = Data([0,0,0,1])
        let input = try FileHandle(forReadingFrom: broken); defer { try? input.close() }
        let fileSize = try input.seekToEnd()
        var offset: UInt64 = 0
        var media: (start: UInt64, length: UInt64)?
        while offset + 8 <= fileSize {
            try input.seek(toOffset: offset)
            let header = try read(input, 8)
            let atom = String(decoding: header.dropFirst(4), as: UTF8.self)
            var length = uint(Data(header.prefix(4))), head: UInt64 = 8
            if length == 1 { length = uint(try read(input, 8)); head = 16 }
            if length == 0 { length = fileSize-offset }
            if length < head || length > fileSize-offset {
                // A trailing truncated moov is allowed, not a truncated mdat.
                if atom == "moov" && media != nil { break }
                throw fail("MP4 数据块长度异常")
            }
            if atom == "mdat" {
                guard media == nil, length > head else { throw fail("仅支持单个完整 mdat") }
                media = (offset+head,length-head)
            } else if atom == "moov" && original != nil { throw fail("完整索引存在，不猜测数据布局") }
            else if !["ftyp","free","skip","wide","moov"].contains(atom) { throw fail("不支持的 MP4 数据块：\(atom)") }
            offset += length
        }
        guard let media = media else { throw fail("未找到完整 mdat") }
        let raw = dir.appendingPathComponent("recovered.h264")
        guard core.fm.createFile(atPath: raw.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw fail("无法建立私有工作文件") }
        let output = try FileHandle(forWritingTo: raw); defer { try? output.close() }
        for parameter in sets { try output.write(contentsOf: marker); try output.write(contentsOf: parameter) }
        try input.seek(toOffset: media.start)
        var remaining = media.length, idr = false, pictures = 0, units = 0
        while remaining > 0 {
            guard remaining >= 5 else { throw fail("NAL 长度字段不完整") }
            let length = uint(try read(input,4)); remaining -= 4
            guard length > 0, length <= remaining, length <= 16*1024*1024 else { throw fail("数据不是完整的四字节 AVCC NAL 序列；可能含音轨或损坏") }
            let nal = try read(input, Int(length)); remaining -= length
            let firstByte = nal[nal.startIndex], kind = firstByte & 31
            guard firstByte & 0x80 == 0, [1,5,6,7,8,9,12].contains(kind) else { throw fail("发现不支持的 NAL 或交错数据") }
            if kind == 7 || kind == 8 { guard sets.contains(nal) else { throw fail("视频编码参数与参考不匹配") } }
            if kind == 5 { idr = true }
            if kind == 1 || kind == 5 { pictures += 1 }
            units += 1; guard units <= 10_000_000 else { throw fail("NAL 数量超过限制") }
            try output.write(contentsOf: marker); try output.write(contentsOf: nal)
        }
        guard idr, pictures > 0 else { throw fail("未发现有效关键帧") }
        try output.synchronize(); try output.close()
        // The reference rate is an estimate. The original timestamps cannot be
        // recovered by this path; the user is told this explicitly.
        let result = try core.run(core.tools.ffmpeg, ["-nostdin", "-v", "error", "-n", "-protocol_whitelist", "file,pipe", "-fflags", "+genpts", "-f", "h264", "-framerate", rate, "-i", raw.path, "-map", "0:v:0", "-c", "copy", "-movflags", "+faststart", candidate.path], in: dir)
        guard result.code == 0 else { throw fail("重新封装失败：\(result.text.suffix(1600))") }
        let recovered = try core.validate(candidate, in: dir, original: original)
        guard recovered.streams.count == 1, let v = recovered.streams.first,
              v.codec_name == "h264", v.has_b_frames == 0, v.width == track.width, v.height == track.height,
              let frames = v.nb_frames.flatMap(Int.init), frames > 0, frames <= pictures else { throw fail("输出轨道、尺寸或帧数验证失败") }
        core.report("H.264 备用重建通过：\(frames) 帧；按参考帧率重建时间轴，原始时间戳无法保证")
        return result
    }
    static func parameters(core: RepairCore,reference: URL,dir: URL) throws -> [Data] {
        let first = dir.appendingPathComponent("parameter-\(UUID().uuidString).h264")
        let extracted = try core.run(core.tools.ffmpeg, ["-nostdin", "-v", "error", "-n", "-protocol_whitelist", "file,pipe", "-f", "mov", "-i", reference.path, "-map", "0:v:0", "-frames:v", "1", "-c", "copy", "-bsf:v", "h264_mp4toannexb", "-f", "h264", first.path], in: dir)
        guard extracted.code == 0, let size = (try? first.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0, size <= 16*1024*1024 else { throw fail("无法读取参考编码参数") }
        let packet = [UInt8](try Data(contentsOf: first))
        var starts: [(offset: Int, payload: Int)] = []
        var i = 0
        while i + 3 <= packet.count {
            if i + 4 <= packet.count && packet[i] == 0 && packet[i+1] == 0 && packet[i+2] == 0 && packet[i+3] == 1 { starts.append((i,i+4)); i += 4 }
            else if packet[i] == 0 && packet[i+1] == 0 && packet[i+2] == 1 { starts.append((i,i+3)); i += 3 }
            else { i += 1 }
        }
        var sets: [Data] = [], kinds = Set<UInt8>()
        for j in starts.indices {
            let start = starts[j].payload, end = j+1 < starts.count ? starts[j+1].offset : packet.count
            guard start < end else { continue }
            let kind = packet[start] & 31
            if kind == 7 || kind == 8 {
                guard end-start <= 65536 else { throw fail("参考参数过大") }
                sets.append(Data(packet[start..<end])); kinds.insert(kind)
            }
        }
        guard kinds == Set([7,8]), sets.count <= 32 else { throw fail("缺少有效 SPS/PPS") }

        return sets
    }
}
