import Foundation
import Darwin

/// Rebuild a non-fragmented MP4 from original, independently validated tracks.
/// No guessed offsets or borrowed sample tables. Work on private snapshots only.
enum OrphanTrackRecovery {
    typealias Box = BinaryForensics.Box
    typealias Scan = BinaryForensics.Scan
    struct Track {
        let id: UInt64
        let handler: String
        let codec: String
        let sampleCount: Int
        let seconds: Double
        let durationMS: UInt64
        let bytes: Data
        let ranges: [Range<UInt64>]
    }
    struct Analysis {
        let media: Box
        let tracks: [Track]
        let rejected: [String]
        let split: SplitIndex?
        let diagnostics: [String]
        var summary: String {
            var lines = ["残存轨道解析：mdat @ \(media.offset)，长度 \(media.size)"]
            for t in tracks {
                lines.append(String(format:"  轨道 %llu：%@ / %@，%d 个样本，%.3f 秒，索引范围校验通过",t.id,t.handler,t.codec,t.sampleCount,t.seconds))
            }
            lines += rejected + diagnostics
            if split == nil && tracks.allSatisfy({$0.handler != "vide"}) { lines.append("没有通过校验的视频轨道；仅音频轨道暂不单独导出。") }
            lines.append("索引校验不等于解码成功；原电影级编辑列表和轨道同步偏移无法保证恢复。")
            return lines.joined(separator:"\n")
        }
    }
    static func fail(_ msg: String) -> RepairError { RepairError(message:"残存索引：\(msg)") }
    static func must(_ ok: Bool,_ msg: String) throws { if !ok { throw fail(msg) } }
    static func u(_ d: Data,_ p: Int,_ n: Int) throws -> UInt64 {
        guard p >= 0,n >= 1,n <= 8,p <= d.count,n <= d.count-p else {throw fail("表字段越界")}
        return d[p..<p+n].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }
    static func be(_ value: UInt64,_ n: Int = 4) -> Data {
        Data((0..<n).reversed().map { UInt8(truncatingIfNeeded:value >> ($0*8)) })
    }
    static func atom(_ name: String,_ data: Data) -> Data {
        var out = be(UInt64(data.count)+8); out.append(Data(name.utf8)); out.append(data); return out
    }
    static func read(_ h: FileHandle,_ b: Box, payload: Bool = true, cap: UInt64 = 32*1024*1024) throws -> Data {
        let skip = payload ? b.header : 0, count = b.size-skip
        try must(count <= cap,"\(b.type) 超出索引内存限制")
        let d = try BinaryForensics.read(h,at:b.offset+skip,count:Int(count))
        try must(d.count == Int(count),"\(b.type) 读取不完整")
        return d
    }
    static func children(_ h: FileHandle,_ b: Box,_ allowed: Set<String>,skip: UInt64 = 0) throws -> [Box] {
        try must(b.size >= b.header+skip,"\(b.type) 子结构头不完整")
        let (items,good) = try BinaryForensics.chain(h,from:b.offset+b.header+skip,end:b.end,allowed:allowed)
        if !good {
            let pos = items.last?.end ?? (b.offset+b.header+skip)
            let bytes = try BinaryForensics.read(h,at:pos,count:Int(min(8,b.end-pos)))
            let tag = bytes.dropFirst(4)
            let name = tag.count == 4 && tag.allSatisfy({$0 >= 32 && $0 <= 126}) ? String(decoding:tag,as:UTF8.self) : "未知"
            throw fail("\(b.type) @ \(pos) 子结构 \(name) 类型或长度异常")
        }
        return items
    }
    static func one(_ boxes: [Box],_ name: String) throws -> Box {
        let found = boxes.filter{$0.type == name}
        guard found.count == 1,let b = found.first else {throw fail("缺少或重复 \(name)")}
        return b
    }
    static func table(_ h: FileHandle,_ b: Box,_ width: Int) throws -> (Data,Int) {
        let d = try read(h,b)
        try must(d.count >= 8 && d[0] == 0,"\(b.type) 版本或头部异常")
        let count = try Int(u(d,4,4))
        try must(count > 0 && count <= 2_000_000 && d.count == 8+count*width,"\(b.type) 条目数或长度异常")
        return (d,count)
    }
    static func parse(_ h: FileHandle,_ b: Box,_ media: Box) throws -> Track {
        let tr = try children(h,b,["tkhd","edts","mdia","udta","tref","free","meta","clip","matt","load","tapt"])
        // Track references and edit lists are not carried to a synthesized movie.
        let tk = try one(tr,"tkhd"), md = try one(tr,"mdia")
        var tkData = try read(h,tk)
        try must(tkData.count >= 84 && (tkData[0] == 0 || tkData[0] == 1),"tkhd 无效")
        let tv = tkData[0], id = try u(tkData,tv == 0 ? 12:20,4)
        try must(id > 0 && id < UInt64(UInt32.max),"轨道 ID 异常")
        let m = try children(h,md,["mdhd","hdlr","minf","elng","free"])
        let mh = try read(h,one(m,"mdhd")), hd = try read(h,one(m,"hdlr"))
        try must(mh.count >= 24 && (mh[0] == 0 || mh[0] == 1) && hd.count >= 24,"媒体头不完整")
        let timescale = try u(mh,mh[0] == 0 ? 12:20,4)
        let mdDuration = try u(mh,mh[0] == 0 ? 16:24,mh[0] == 0 ? 4:8)
        try must(timescale > 0 && timescale <= 1_000_000_000,"mdhd 时间基准异常")
        let handler = String(decoding:hd[8..<12],as:UTF8.self)
        try must(handler == "vide" || handler == "soun","不支持轨道类型 \(handler)")
        let mi = try children(h,one(m,"minf"),["hdlr","vmhd","smhd","hmhd","nmhd","gmhd","dinf","stbl","free"])
        // QuickTime may put an additional data handler next to smhd/vmhd.
        // Never use its name or a file alias to open another resource.
        if mi.contains(where:{$0.type == "hdlr"}) {
            let dataHandler = try read(h,one(mi,"hdlr"),cap:4096)
            try must(dataHandler.count >= 24 && dataHandler[0] == 0,"minf.hdlr 头无效")
            let kind = try u(dataHandler,4,4)
            try must(kind == 0x64686c72 || kind == 0,"minf.hdlr 不是数据处理器")
        }
        let mediaHeader = try one(mi,handler == "vide" ? "vmhd":"smhd")
        let di = try children(h,one(mi,"dinf"),["dref","free"])
        let dr = try one(di,"dref"), drData = try read(h,dr)
        try must(drData.count >= 8 && drData[0] == 0,"dref 无效")
        let refCount = try u(drData,4,4)
        try must(refCount == 1,"仅支持单一本地数据引用")
        let refs = try children(h,dr,["url ","alis"],skip:8)
        try must(refs.count == 1,"数据引用数量不符")
        let url = try read(h,refs[0])
        let flags = try u(url,0,4)
        try must(url.count == 4 && flags == 1,"拒绝外部媒体引用")
        let sampleTable = try one(mi,"stbl")
        let st = try children(h,sampleTable,["stsd","stts","ctts","stsc","stsz","stco","co64","stss","sdtp","sgpd","sbgp","subs","stdp","padb","free","stps"])
        let desc = try one(st,"stsd"), sd = try read(h,desc)
        let sdCount = try u(sd,4,4)
        try must(sd.count >= 24 && sd[0] == 0 && sdCount == 1,"仅支持一个样本描述")
        let codec = String(decoding:sd[12..<16],as:UTF8.self)
        let allowed = handler == "vide" ? Set(["avc1","avc3","hvc1","hev1","mp4v","jpeg","mjpg","apch","apcn","apcs","apco","ap4h","ap4x","av01","vp09"]):Set(["mp4a","alac","ac-3","ec-3","Opus","sowt","twos","lpcm"])
        try must(allowed.contains(codec),"不支持或加密的编码描述 \(codec)")
        let entrySize = try u(sd,8,4), refIndex = try u(sd,22,2)
        try must(entrySize == UInt64(sd.count-8) && refIndex == 1,"stsd 样本描述边界或数据引用异常")
        let sz = try read(h,one(st,"stsz"))
        try must(sz.count >= 12 && sz[0] == 0,"stsz 头部异常")
        let fixed = try u(sz,4,4), sampleCount = try Int(u(sz,8,4))
        try must(sampleCount > 0 && sampleCount <= 2_000_000,"样本数量超限")
        try must(sz.count == (fixed == 0 ? 12+sampleCount*4:12),"stsz 长度异常")
        let (tt,tn) = try table(h,one(st,"stts"),8)
        var count: UInt64 = 0, ticks: UInt64 = 0
        for i in 0..<tn {
            let n = try u(tt,8+i*8,4), delta = try u(tt,12+i*8,4)
            try must(n > 0 && n <= UInt64(sampleCount)-count && delta > 0,"stts 样本数或时间增量异常")
            let (duration,overflow) = n.multipliedReportingOverflow(by:delta)
            let (total,overflow2) = ticks.addingReportingOverflow(duration)
            try must(!overflow && !overflow2,"stts 时长溢出")
            count += n; ticks = total
        }
        try must(count == UInt64(sampleCount) && ticks > 0,"stts 与 stsz 样本数不一致")
        // mdhd may use an unknown duration sentinel or round slightly in some muxers.
        if mdDuration != 0 && mdDuration != UInt64.max && mdDuration != UInt64(UInt32.max) {
            try must(mdDuration == ticks,"mdhd 与 stts 时长不一致")
        }
        let composition = st.filter{$0.type == "ctts"}
        if !composition.isEmpty {
            let ct = try read(h,one(st,"ctts"))
            try must(ct.count >= 8 && (ct[0] == 0 || ct[0] == 1),"ctts 无效")
            let n = try Int(u(ct,4,4))
            try must(n > 0 && n <= 2_000_000 && ct.count == 8+n*8,"ctts 长度异常")
            var total: UInt64 = 0
            for i in 0..<n {
                let c = try u(ct,8+i*8,4)
                try must(c > 0 && c <= UInt64(sampleCount)-total,"ctts 样本数异常")
                total += c
            }
            try must(total == UInt64(sampleCount),"ctts 与 stsz 不一致")
        }
        if st.contains(where:{$0.type == "stss"}) {
            let (ss,n) = try table(h,one(st,"stss"),4)
            var last: UInt64 = 0
            for i in 0..<n {
                let v = try u(ss,8+i*4,4)
                try must(v > last && v <= UInt64(sampleCount),"stss 关键帧索引异常"); last = v
            }
        }
        let offsetBoxes = st.filter{$0.type == "stco" || $0.type == "co64"}
        try must(offsetBoxes.count == 1,"缺少或重复 stco/co64")
        let width = offsetBoxes[0].type == "co64" ? 8:4
        let (co,cn) = try table(h,offsetBoxes[0],width)
        try must(cn <= 250_000,"chunk 数量超限")
        let (sc,sn) = try table(h,one(st,"stsc"),12)
        var runs: [(first:Int,per:Int)] = [], prev = 0
        for i in 0..<sn {
            let first = try Int(u(sc,8+i*12,4)), per = try Int(u(sc,12+i*12,4)), descIndex = try u(sc,16+i*12,4)
            try must(first > prev && first <= cn && per > 0 && per <= sampleCount && descIndex == 1,"stsc 映射异常")
            runs.append((first,per)); prev = first
        }
        try must(runs.first?.first == 1,"stsc 未从第一个 chunk 开始")
        var ranges: [Range<UInt64>] = [], sample = 0, run = 0
        for i in 0..<cn {
            if run+1 < runs.count && runs[run+1].first == i+1 {run += 1}
            let per = runs[run].per
            try must(per <= sampleCount-sample,"stsc 样本总数越界")
            let offset = try u(co,8+i*width,width)
            try must(offset >= media.offset+media.header && offset < media.end,"chunk 偏移不在 mdat 内")
            var length: UInt64 = 0
            for _ in 0..<per {
                let n = fixed == 0 ? try u(sz,12+sample*4,4):fixed
                try must(n > 0 && n <= media.end-offset-length,"样本越出 mdat")
                length += n; sample += 1
            }
            ranges.append(offset..<offset+length)
        }
        try must(sample == sampleCount,"stsc 样本总数与 stsz 不符")
        ranges.sort{$0.lowerBound < $1.lowerBound}
        for i in 1..<ranges.count {try must(ranges[i-1].upperBound <= ranges[i].lowerBound,"轨道 chunk 重叠")}
        let seconds = Double(ticks)/Double(timescale)
        try must(seconds.isFinite && seconds > 0 && seconds*1000 <= Double(UInt32.max),"轨道时长超限")
        let ms = UInt64(ceil(seconds*1000))
        let dp = tv == 0 ? 20:28, dw = tv == 0 ? 4:8
        try must(tkData.count >= dp+dw,"tkhd 时长字段缺失")
        tkData.replaceSubrange(dp..<dp+dw,with:be(ms,dw))
        // Preserve original media timing and sample tables, discard movie-level edits.
        var contents = atom("tkhd",tkData)
        // Rebuild with exactly one canonical, self-contained data reference.
        let local = atom("url ",be(1))
        let dinf = atom("dinf",atom("dref",be(0)+be(1)+local))
        var minf = try read(h,mediaHeader,payload:false)
        minf.append(dinf)
        minf.append(try read(h,sampleTable,payload:false))
        let mdia = atom("mdhd",mh)+atom("hdlr",hd)+atom("minf",minf)
        contents.append(atom("mdia",mdia))
        return Track(id:id,handler:handler,codec:codec,sampleCount:sampleCount,seconds:seconds,durationMS:ms,bytes:atom("trak",contents),ranges:ranges)
    }
    static func inspect(_ source: URL,_ scan: Scan) throws -> Analysis {
        let h = try FileHandle(forReadingFrom:source); defer {try? h.close()}
        try must(try h.seekToEnd() == scan.size,"文件大小与扫描报告不一致")
        let media = (scan.plausible["mdat"] ?? []).filter{$0.end == scan.size && $0.offset <= 32*1024*1024}
        guard media.count == 1,let m = media.first,let verified = try BinaryForensics.box(h,at:m.offset,end:scan.size,allowed:["mdat"]),verified.size == m.size else {throw fail("需要唯一、边界到达 EOF 的 mdat（前缀不超过 32 MiB）")}
        var tracks: [Track] = [], rejected: [String] = [], ranges: [Range<UInt64>] = []
        let candidates = (scan.plausible["trak"] ?? []).filter{$0.end <= m.offset}.sorted{$0.offset < $1.offset}
        try must(candidates.count <= 8,"残存轨道候选过多，拒绝猜测")
        for b in candidates {
            do {
                guard let v = try BinaryForensics.box(h,at:b.offset,end:m.offset,allowed:["trak"]),v.size == b.size else {throw fail("轨道边界不一致")}
                let t: Track
                do { t = try parse(h,v,m) }
                catch {
                    var tags: [String] = []
                    for (tag,skip) in [("hdlr",8),("stsd",12)] {
                        for box in scan.plausible[tag] ?? [] where box.offset >= b.offset && box.end <= b.end {
                            guard box.size >= box.header+UInt64(skip)+4 else {continue}
                            let code = try BinaryForensics.read(h,at:box.offset+box.header+UInt64(skip),count:4)
                            if code.count == 4 && code.allSatisfy({$0 >= 32 && $0 <= 126}) {
                                tags.append(tag+"="+String(decoding:code,as:UTF8.self))
                            }
                        }
                    }
                    if !tags.isEmpty {rejected.append("  未验证的轨道标记："+tags.joined(separator:"，"))}
                    throw error
                }
                try must(!tracks.contains(where:{$0.id == t.id}),"重复轨道 ID")
                try must(ranges.count+t.ranges.count <= 500_000,"总 chunk 数超限")
                let merged = (ranges+t.ranges).sorted{$0.lowerBound < $1.lowerBound}
                for i in 1..<merged.count {try must(merged[i-1].upperBound <= merged[i].lowerBound,"跨轨道数据重叠")}
                tracks.append(t); ranges = merged
            } catch { rejected.append("  拒绝 trak @ \(b.offset)：\(error.localizedDescription)") }
        }
        if candidates.isEmpty {rejected.append("未找到 mdat 前方的完整 trak 候选。")}
        var split: SplitIndex?
        var notes: [String] = []
        if tracks.count == 1, tracks[0].handler == "soun", candidates.count == 1,
           let audioBox = candidates.first, (scan.plausible["moov"] ?? []).isEmpty,
           (scan.plausible["moof"] ?? []).isEmpty {
            do {
                split = try splitIndex(h,scan,m,audioBox,tracks[0],&notes)
            } catch { notes.append("分块重建停止：\(error.localizedDescription)") }
        }
        return Analysis(media:m,tracks:tracks,rejected:rejected,split:split,diagnostics:notes)
    }
    static func movie(_ tracks: [Track]) -> Data {
        var v = Data(repeating:0,count:12)
        v.append(be(1000)); v.append(be(tracks.map{$0.durationMS}.max() ?? 0))
        v.append(be(0x00010000)); v.append(be(0x0100,2)); v.append(Data(repeating:0,count:10))
        for x: UInt64 in [0x00010000,0,0,0,0x00010000,0,0,0,0x40000000] {v.append(be(x))}
        v.append(Data(repeating:0,count:24)); v.append(be((tracks.map{$0.id}.max() ?? 0)+1))
        var body = atom("mvhd",v)
        for t in tracks {body.append(t.bytes)}
        return atom("moov",body)
    }
    static func restore(_ source: URL,_ analysis: Analysis,destination: URL) throws {
        let tracks = analysis.tracks, media = analysis.media
        try must(tracks.contains(where:{$0.handler == "vide"}) || analysis.split != nil,
                 "没有可信视频轨道；不生成伪修复文件")
        let h = try FileHandle(forReadingFrom:source); defer {try? h.close()}
        try must(try h.seekToEnd() == media.end,"媒体范围已变化")
        let fd = open(destination.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0o600)
        guard fd >= 0 else {throw fail("不能创建私有输出")}
        let out = FileHandle(fileDescriptor:fd,closeOnDealloc:true); defer {try? out.close()}
        // Preserve EVERY absolute chunk offset by replacing only the prefix with free.
        if media.offset > 0 {
            try must(media.offset >= 8,"前缀过短")
            var free = be(media.offset); free.append(Data("free".utf8))
            try out.write(contentsOf:free)
            var n = media.offset-8
            while n>0 {let c = Int(min(n,1024*1024)); try out.write(contentsOf:Data(repeating:0,count:c)); n -= UInt64(c)}
        }
        var header = be(media.header == 16 ? 1:media.size); header.append(Data("mdat".utf8))
        if media.header == 16 {header.append(be(media.size,8))}
        try out.write(contentsOf:header)
        try h.seek(toOffset:media.offset+media.header)
        var n = media.size-media.header
        while n>0 {
            let d = try h.read(upToCount:Int(min(n,1024*1024))) ?? Data()
            try must(!d.isEmpty,"媒体复制提前结束"); try out.write(contentsOf:d); n -= UInt64(d.count)
        }
        try out.write(contentsOf:movie(tracks)); try out.synchronize()
    }
}
