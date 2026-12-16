import Foundation
import Darwin

/// Read-only, bounded, streaming ISO BMFF diagnostics. Signature hits alone
/// are not proof of a box or recoverable media.
enum BinaryForensics {
    static let markers = ["ftyp","mdat","moov","moof","avcC","hvcC","trak","mvhd","stbl","tkhd","mdhd","hdlr","stsd","stts","stsc","stsz","stco","co64","stss","ctts"]
    static let top = Set(["ftyp","mdat","moov","moof","free","skip","wide","sidx","styp","mfra","uuid","pdin"])
    static let limit: UInt64 = 1_073_741_824
    struct Box {
        let type: String
        let offset: UInt64
        let size: UInt64
        let header: UInt64
        var end: UInt64 { offset + size }
    }
    struct Sample {
        let percent: Int
        let entropy: Double
        let zeros: Double
    }
    struct Scan {
        let size: UInt64
        let chain: [Box]
        let chainComplete: Bool
        let hits: [String:Int]
        let plausible: [String:[Box]]
        let samples: [Sample]
        let zeroBytes: UInt64
        let sha256Note: String
        var summary: String {
            var lines = ["二进制深度诊断（仅本地、只读）", "大小：\(size) 字节", "从偏移 0 解析：\(chainComplete ? "完整顶层数据块链" : "结构中断或不识别")"]
            for b in chain.prefix(20) { lines.append("  \(b.type) @ \(b.offset), size=\(b.size)") }
            lines.append("全文件标识扫描（命中不代表有效结构）：")
            for m in BinaryForensics.markers {
                let boxes = plausible[m] ?? []
                lines.append("  \(m): 命中 \(hits[m] ?? 0)，已记录合理边界 \(boxes.count)")
                for b in boxes.prefix(5) { lines.append("    @ \(b.offset), size=\(b.size)") }
            }
            lines.append(String(format: "全文件零字节比例：%.2f%%", Double(zeroBytes) * 100 / Double(size)))
            for a in samples { lines.append(String(format: "  %3d%%: 熵 %.4f / 8，零字节 %.2f%%", a.percent,a.entropy,a.zeros*100)) }
            if zeroBytes == size { lines.append("全部字节为零：此文件没有可直接恢复的媒体数据。") }
            else if (plausible["mdat"] ?? []).isEmpty && !chain.contains(where: {$0.type == "mdat"}) {
                lines.append("未发现边界合理的 mdat；可能为头部/数据损坏、其他格式、加密或原始码流。不能据此认定已加密或不可恢复。")
            } else if (plausible["moov"] ?? []).isEmpty && !chain.contains(where: {$0.type == "moov"}) {
                lines.append("发现疑似媒体块，但未发现合理 moov。将优先验证残存 trak 原始索引；索引不全时再尝试同源参考视频。")
            } else {
                lines.append("存在可能的容器结构；仍需引擎解码验证。")
            }
            lines.append("熵接近 8 也可能是正常压缩数据；标识可能随机碰撞。不会依据熵猜测编码或密钥。")
            return lines.joined(separator: "\n")
        }
    }
    static func fail(_ text: String) -> RepairError { RepairError(message: "二进制诊断：\(text)") }
    static func number(_ d: Data) -> UInt64 { d.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } }
    static func read(_ h: FileHandle, at offset: UInt64, count: Int) throws -> Data {
        try h.seek(toOffset: offset)
        return try h.read(upToCount: count) ?? Data()
    }
    static func box(_ h: FileHandle, at offset: UInt64, end: UInt64, allowed: Set<String>) throws -> Box? {
        guard offset <= end, end-offset >= 8 else { return nil }
        let d = try read(h, at: offset, count: 8)
        guard d.count == 8 else { return nil }
        let type = String(decoding: d.dropFirst(4), as: UTF8.self)
        guard allowed.contains(type) else { return nil }
        var size = number(Data(d.prefix(4))), header: UInt64 = 8
        if size == 1 {
            guard end-offset >= 16 else { return nil }
            let ext = try read(h, at: offset+8, count: 8)
            guard ext.count == 8 else { return nil }
            size = number(ext); header = 16
        } else if size == 0 { size = end-offset }
        if type == "uuid" { header += 16 }
        guard size >= header, size <= end-offset else { return nil }
        if type == "mdat" && size <= header { return nil }
        if type == "ftyp" && (size < header+8 || (size-header)%4 != 0 || size > 4096) { return nil }
        return Box(type:type, offset:offset, size:size, header:header)
    }
    static func chain(_ h: FileHandle, from start: UInt64, end: UInt64, allowed: Set<String> = top) throws -> ([Box], Bool) {
        var pos = start, boxes: [Box] = []
        while pos < end && boxes.count < 10000 {
            guard let b = try box(h, at: pos, end: end, allowed: allowed) else { return (boxes,false) }
            boxes.append(b); pos = b.end
        }
        return (boxes,pos == end)
    }
    static func scan(_ url: URL, progress: (String)->Void = {_ in}) throws -> Scan {
        var before = stat()
        guard url.isFileURL, lstat(url.path,&before) == 0, (before.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              before.st_size > 0, UInt64(before.st_size) <= limit else { throw fail("仅支持非空、非符号链接、1 GiB 内的普通文件") }
        let fd = open(url.path,O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw fail("无法打开文件") }
        let h = FileHandle(fileDescriptor:fd,closeOnDealloc:true); defer {try? h.close()}
        var opened = stat()
        guard fstat(fd,&opened) == 0, opened.st_ino == before.st_ino, opened.st_dev == before.st_dev, opened.st_size == before.st_size, (opened.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else { throw fail("输入已变化") }
        let size = UInt64(before.st_size)
        let (boxes, complete) = try chain(h,from:0,end:size)
        var hits: [String:Int] = [:], plausible: [String:[Box]] = [:]
        var examined: [String:Int] = [:]
        var samples: [Sample] = [], zeros: UInt64 = 0
        for pct in [0,10,25,50,75,90,99] {
            let pos = size*UInt64(pct)/100
            let data = try read(h,at:pos,count:Int(min(65536,size-pos)))
            guard !data.isEmpty else { throw fail("读取样本失败") }
            var counts = [Int](repeating:0,count:256)
            for v in data { counts[Int(v)] += 1 }
            let entropy = counts.reduce(0.0) { h,n in
                guard n>0 else { return h }
                let p = Double(n)/Double(data.count)
                return h-p*log2(p)
            }
            samples.append(Sample(percent:pct,entropy:entropy,zeros:Double(counts[0])/Double(data.count)))
        }
        let needles = markers.map { ($0,Data($0.utf8)) }
        var pos: UInt64 = 0, tail = Data(), nextProgress: UInt64 = 0
        while pos < size {
            let chunk = try read(h,at:pos,count:Int(min(4*1024*1024,size-pos)))
            guard !chunk.isEmpty else { throw fail("文件读取提前结束") }
            zeros += chunk.withUnsafeBytes { (ptr: UnsafeRawBufferPointer) -> UInt64 in
                var n: UInt64 = 0
                for v in ptr { if v == 0 { n += 1 } }
                return n
            }
            var data = tail; data.append(chunk)
            let start = pos-UInt64(tail.count)
            for (name,needle) in needles {
                var cursor = 0
                while cursor+4 <= data.count, let r = data.range(of:needle,in:cursor..<data.count) {
                    let absolute = start+UInt64(r.lowerBound)
                    hits[name,default:0] += 1
                    // Bound random-access work and report storage even for adversarial inputs.
                    if absolute >= 4 && examined[name,default:0] < 512 && (plausible[name]?.count ?? 0) < 32 {
                        examined[name,default:0] += 1
                        if let b = try box(h,at:absolute-4,end:size,allowed:Set([name])) { plausible[name,default:[]].append(b) }
                    }
                    cursor = r.lowerBound+1
                }
            }
            pos += UInt64(chunk.count); tail = Data(data.suffix(3))
            if pos >= nextProgress { progress("二进制扫描 \(pos*100/size)%"); nextProgress = pos+64*1024*1024 }
        }
        var after = stat()
        guard fstat(fd,&after) == 0, after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec, after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec, after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec else { throw fail("扫描期间文件发生变化，结果无效") }
        return Scan(size:size,chain:boxes,chainComplete:complete,hits:hits,plausible:plausible,samples:samples,zeroBytes:zeros,sha256Note:"read-only")
    }
    /// Fix only a damaged prefix, preserving every subsequent byte's absolute
    /// offset. Require a complete, structurally credible suffix containing
    /// mdat and moov with mvhd and trak children. No guessed sample offsets.
    static func restorePrefix(_ source: URL, scan: Scan, destination: URL) throws {
        guard !scan.chainComplete, scan.zeroBytes != scan.size else { throw fail("不满足头部抢救条件") }
        let h = try FileHandle(forReadingFrom:source); defer {try? h.close()}
        let candidates = ["mdat","moov"].flatMap {scan.plausible[$0] ?? []}.sorted {$0.offset < $1.offset}
        var accepted: UInt64?
        for b in candidates where b.offset >= 8 && b.offset <= 1024*1024 {
            let (suffix,complete) = try chain(h,from:b.offset,end:scan.size)
            guard complete, suffix.filter({$0.type=="mdat"}).count == 1,
                  suffix.filter({$0.type=="moov"}).count == 1,
                  !suffix.contains(where:{$0.type=="moof" || $0.type=="sidx" || $0.type=="mfra"}),
                  let moov = suffix.first(where:{$0.type=="moov"}) else {continue}
            let allowed = Set(["mvhd","trak","udta","meta","iods","free","skip","uuid","mvex","pssh","clip","cmov"])
            let (children,good) = try chain(h,from:moov.offset+moov.header,end:moov.end,allowed:allowed)
            guard good, children.contains(where:{$0.type=="mvhd"}), children.contains(where:{$0.type=="trak"}),
                  !children.contains(where:{$0.type=="mvex" || $0.type=="cmov"}) else {continue}
            accepted = b.offset; break
        }
        guard let prefix = accepted, prefix <= UInt64(UInt32.max) else { throw fail("未找到可安全重建的完整 mdat/moov 后缀；不要盲目拼接参考文件头") }
        let fd = open(destination.path,O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw fail("无法创建私有抢救副本") }
        let out = FileHandle(fileDescriptor:fd,closeOnDealloc:true); defer {try? out.close()}
        let n = UInt32(prefix)
        var header = Data([UInt8(truncatingIfNeeded:n>>24),UInt8(truncatingIfNeeded:n>>16),UInt8(truncatingIfNeeded:n>>8),UInt8(truncatingIfNeeded:n)])
        header.append(Data("free".utf8)); try out.write(contentsOf:header)
        try out.write(contentsOf:Data(repeating:0,count:Int(prefix)-8))
        try h.seek(toOffset:prefix)
        var remaining = scan.size-prefix
        while remaining>0 {
            let d = try h.read(upToCount:Int(min(1024*1024,remaining))) ?? Data()
            guard !d.isEmpty else {throw fail("复制数据提前结束")}
            try out.write(contentsOf:d); remaining -= UInt64(d.count)
        }
        try out.synchronize()
    }
}
