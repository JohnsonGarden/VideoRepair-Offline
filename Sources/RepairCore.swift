import Foundation
import Darwin
import CryptoKit

struct RepairError: LocalizedError { let message: String; var errorDescription: String? { message } }
struct Tools {
    let ffmpeg: URL; let ffprobe: URL; let untrunc: URL
    static var bundled: Tools? {
        guard let dir = Bundle.main.executableURL?.deletingLastPathComponent() else { return nil }
        return Tools(ffmpeg: dir.appendingPathComponent("ffmpeg"), ffprobe: dir.appendingPathComponent("ffprobe"), untrunc: dir.appendingPathComponent("untrunc"))
    }
}
struct RunResult { let code: Int32; let text: String }
struct Probe: Decodable {
    struct Stream: Decodable { let codec_type: String?; let codec_name: String?; let width: Int?; let height: Int?; let has_b_frames: Int?; let avg_frame_rate: String?; let nb_frames: String?; let duration: String? }
    struct Format: Decodable { let duration: String? }
    let streams: [Stream]; let format: Format?
    var video: Bool { streams.contains { $0.codec_type == "video" && ($0.width ?? 0) > 0 && ($0.height ?? 0) > 0 } }
    var audio: Bool { streams.contains { $0.codec_type == "audio" } }
    var duration: Double? { format?.duration.flatMap(Double.init) }
}
enum Strategy: String, CaseIterable { case auto = "自动", remux = "无损重新封装", rescue = "跳过损坏包", structure = "深度容器抢救", reference = "参考视频重建" }
struct Outcome { let output: URL; let method: Strategy; let details: String }
final class RepairCore {
    let tools: Tools
    let fm = FileManager.default
    let maxBytes: Int64 = 1_073_741_824
    let report: (String) -> Void
    init(tools: Tools, report: @escaping (String) -> Void = { _ in }) { self.tools = tools; self.report = report }
    func run(_ executable: URL, _ arguments: [String], in dir: URL, timeout: TimeInterval = 1800) throws -> RunResult {
        guard fm.isExecutableFile(atPath: executable.path) else { throw RepairError(message: "缺少本地引擎：\(executable.lastPathComponent)") }
        let log = dir.appendingPathComponent("log-\(UUID().uuidString)")
        guard fm.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw RepairError(message: "无法创建临时日志") }
        defer { try? fm.removeItem(at: log) }
        let handle = try FileHandle(forWritingTo: log); defer { try? handle.close() }
        let p = Process(); p.executableURL = executable; p.arguments = arguments
        p.currentDirectoryURL = dir
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": dir.path, "TMPDIR": dir.path, "LC_ALL": "C"]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = handle; p.standardError = handle
        try p.run()
        let end = ProcessInfo.processInfo.systemUptime + timeout
        while p.isRunning && ProcessInfo.processInfo.systemUptime < end {
            let size = (try? log.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            if size > 32*1024*1024 { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        if p.isRunning {
            p.terminate(); Thread.sleep(forTimeInterval: 1)
            if p.isRunning { _ = kill(p.processIdentifier, SIGKILL) }
            p.waitUntilExit(); throw RepairError(message: "引擎超时或日志超限，已停止；原文件未修改")
        }
        p.waitUntilExit()
        let reader = try FileHandle(forReadingFrom: log); defer { try? reader.close() }
        let size = try reader.seekToEnd(); try reader.seek(toOffset: size > 262144 ? size - 262144 : 0)
        let data = try reader.readToEnd() ?? Data()
        let text = String(decoding: data, as: UTF8.self)
        if p.terminationReason == .uncaughtSignal {
            throw RepairError(message: "\(executable.lastPathComponent) 引擎异常终止（信号 \(p.terminationStatus)），不是普通容器解析失败。\n\(text.suffix(2000))")
        }
        return RunResult(code: p.terminationStatus, text: text)
    }
    func probe(_ url: URL, in dir: URL) throws -> Probe {
        let r = try run(tools.ffprobe, ["-v", "error", "-protocol_whitelist", "file,pipe", "-f", "mov", "-show_streams", "-show_format", "-of", "json", url.path], in: dir, timeout: 120)
        guard r.code == 0 else { throw RepairError(message: "FFprobe 退出码 \(r.code)：\(r.text.suffix(4000))") }
        guard let p = try? JSONDecoder().decode(Probe.self, from: Data(r.text.utf8)), p.video else { throw RepairError(message: "FFprobe 未识别有效视频轨道：\(r.text.suffix(3000))") }
        return p
    }
    func digest(_ url: URL) throws -> SHA256.Digest {
        let h = try FileHandle(forReadingFrom: url); defer { try? h.close() }
        var hash = SHA256()
        while let b = try h.read(upToCount: 1024*1024), !b.isEmpty { hash.update(data: b) }
        return hash.finalize()
    }
    func snapshot(_ src: URL, to dst: URL) throws {
        guard src.isFileURL, src.pathExtension.lowercased() == "mp4" else { throw RepairError(message: "仅支持本地 MP4") }
        var before = stat()
        guard lstat(src.path, &before) == 0, (before.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              before.st_size > 0, before.st_size <= maxBytes else { throw RepairError(message: "仅允许非空、非符号链接、1 GiB 以内的普通 MP4") }
        let fd = open(src.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw RepairError(message: "无法安全打开输入") }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true); defer { try? input.close() }
        var opened = stat()
        guard fstat(fd, &opened) == 0, (opened.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), opened.st_dev == before.st_dev, opened.st_ino == before.st_ino, opened.st_size == before.st_size else { throw RepairError(message: "输入已变化") }
        let outfd = open(dst.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard outfd >= 0 else { throw RepairError(message: "无法创建私有副本") }
        let out = FileHandle(fileDescriptor: outfd, closeOnDealloc: true); defer { try? out.close() }
        var count: Int64 = 0; var hash = SHA256()
        while let block = try input.read(upToCount: 1024*1024), !block.isEmpty {
            count += Int64(block.count)
            guard count <= maxBytes else { throw RepairError(message: "输入超过大小限制") }
            hash.update(data: block); try out.write(contentsOf: block)
        }
        try out.synchronize()
        var after = stat()
        guard fstat(fd, &after) == 0, count == before.st_size, after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec, after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec, after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec,
              hash.finalize() == (try digest(dst)) else { throw RepairError(message: "复制期间源文件发生变化或校验失败") }
    }
    func validate(_ candidate: URL, in dir: URL, original: Probe?) throws -> Probe {
        var s = stat()
        guard lstat(candidate.path, &s) == 0, (s.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), s.st_size > 0 else { throw RepairError(message: "修复引擎未生成有效普通文件") }
        let p = try probe(candidate, in: dir)
        guard let duration = p.duration, duration.isFinite, duration > 0 else { throw RepairError(message: "输出时长异常") }
        if let original = original, original.audio && !p.audio { throw RepairError(message: "输出缺少原有音轨") }
        let r = try run(tools.ffmpeg, ["-nostdin", "-hide_banner", "-v", "error", "-xerror", "-protocol_whitelist", "file,pipe", "-f", "mov", "-i", candidate.path, "-map", "0:v", "-map", "0:a?", "-f", "null", "-"], in: dir)
        guard r.code == 0, r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw RepairError(message: "完整解码验证失败：\(r.text.suffix(1800))") }
        return p
    }
    func export(_ src: URL, to directory: URL) throws -> URL {
        guard directory.isFileURL else { throw RepairError(message: "必须选择本地输出目录") }
        let dirfd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirfd >= 0 else { throw RepairError(message: "无法安全打开输出目录") }
        defer { _ = close(dirfd) }
        let name = "Repaired-\(UUID().uuidString).mp4", tempName = ".\(name).partial"
        let fd = openat(dirfd, tempName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw RepairError(message: "无法排他创建输出文件") }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close(); _ = unlinkat(dirfd, tempName, 0) }
        let input = try FileHandle(forReadingFrom: src); defer { try? input.close() }
        while let block = try input.read(upToCount: 1024*1024), !block.isEmpty { try output.write(contentsOf: block) }
        try output.synchronize(); try output.close()
        guard renameatx_np(dirfd, tempName, dirfd, name, UInt32(RENAME_EXCL)) == 0 else { throw RepairError(message: "导出失败：\(String(cString: strerror(errno)))") }
        return directory.appendingPathComponent(name)
    }
    func repair(source: URL, reference: URL?, outputDir: URL, strategy: Strategy) throws -> Outcome {
        let dir = fm.temporaryDirectory.appendingPathComponent("VideoRepair-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let broken = dir.appendingPathComponent("input.mp4"), ref = dir.appendingPathComponent("reference.mp4")
        report("复制源文件到私有工作区…"); try snapshot(source, to: broken)
        var original: Probe?
        var probeError = ""
        do { original = try probe(broken, in: dir); report("已识别视频轨道") }
        catch { probeError = error.localizedDescription; report("原始容器诊断：\(probeError)") }
        let methods: [Strategy] = strategy == .auto ? [.remux, .rescue, .structure, .reference] : [strategy]
        var failures: [String] = []
        if !probeError.isEmpty { failures.append(probeError) }
        for method in methods {
            if method == .reference && reference == nil { failures.append("缺少正常参考视频"); continue }
            if (method == .remux || method == .rescue) && original == nil { failures.append("\(method.rawValue)：无法读取原始容器"); continue }
            let candidate = dir.appendingPathComponent("candidate-\(UUID().uuidString).mp4")
            report("尝试：\(method.rawValue)")
            do {
                let r: RunResult
                if method == .structure {
                    guard original == nil else { throw RepairError(message: "容器可识别，无需头部抢救") }
                    let scan = try BinaryForensics.scan(broken, progress: report)
                    report(scan.summary)
                    let normalized = dir.appendingPathComponent("normalized.mp4")
                    var orphan: OrphanTrackRecovery.Analysis?
                    do {
                        try BinaryForensics.restorePrefix(broken, scan: scan, destination: normalized)
                    } catch {
                        report("完整 moov 头部抢救不可用：\(error.localizedDescription)")
                        if fm.fileExists(atPath: normalized.path) {try fm.removeItem(at: normalized)}
                        let analysis = try OrphanTrackRecovery.inspect(broken,scan)
                        report(analysis.summary)
                        if analysis.split?.needsParameters == true && reference == nil {
                            throw RepairError(message:"已分离音视频块，但缺少 SPS/PPS。请添加同源 H.264 参考视频。")
                        }
                        try OrphanTrackRecovery.restore(broken,analysis,destination:normalized)
                        orphan = analysis
                    }
                    if let analysis = orphan, let plan = analysis.split, let audio = analysis.tracks.first {
                        r = try OrphanTrackRecovery.muxSplit(plan,audio:audio,normalized:normalized,
                            reference:reference,core:self,dir:dir,candidate:candidate)
                    } else {
                        let normalizedInfo = try probe(normalized, in: dir)
                        if let orphan = orphan {
                            guard normalizedInfo.streams.count == orphan.tracks.count,
                                  normalizedInfo.streams.filter({$0.codec_type == "video"}).count == orphan.tracks.filter({$0.handler == "vide"}).count,
                                  normalizedInfo.streams.filter({$0.codec_type == "audio"}).count == orphan.tracks.filter({$0.handler == "soun"}).count else {
                                throw RepairError(message:"重建后的轨道数量与原始索引不符")
                            }
                            for (stream,track) in zip(normalizedInfo.streams,orphan.tracks) {
                                guard stream.nb_frames.flatMap(Int.init) == track.sampleCount else {throw RepairError(message:"重建后的样本计数与原始索引不符")}
                            }
                            report("原始采样表重建成功；电影级编辑列表未恢复，时长和音画同步需实机核对。")
                        }
                        r = try run(tools.ffmpeg, ["-nostdin","-hide_banner","-v","error","-n","-protocol_whitelist","file,pipe","-f","mov","-i",normalized.path,"-map","0:v","-map","0:a?","-c","copy","-movflags","+faststart",candidate.path], in: dir)
                        guard r.code == 0, r.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw RepairError(message:"抢救副本封装失败：\(r.text.suffix(2000))") }
                        if let orphan = orphan {
                            let outputInfo = try probe(candidate,in:dir)
                            let expected = orphan.tracks.map { "\($0.handler == "vide" ? "video":"audio"):\($0.sampleCount)" }.sorted()
                            let actual = outputInfo.streams.map { "\($0.codec_type ?? "?"):\($0.nb_frames ?? "?")" }.sorted()
                            guard expected == actual else {throw RepairError(message:"封装后的轨道或样本计数发生变化")}
                        }
                    }
                } else if method == .reference {
                    guard let reference = reference else { throw RepairError(message: "缺少参考视频") }
                    try snapshot(reference, to: ref)
                    let referenceInfo = try validate(ref, in: dir, original: nil)
                    var result: RunResult
                    do {
                        result = try run(tools.untrunc, ["-n", "-dst", candidate.path, ref.path, broken.path], in: dir)
                        guard result.code == 0 else { throw RepairError(message: "Untrunc 退出码 \(result.code)：\(result.text.suffix(1600))") }
                        _ = try validate(candidate, in: dir, original: original)
                    } catch {
                        report("Untrunc 未通过验证：\(error.localizedDescription)")
                        report("尝试受限的 H.264 单视频轨重建（不适用于交错音轨）")
                        if fm.fileExists(atPath: candidate.path) { try fm.removeItem(at: candidate) }
                        result = try H264Recovery.recover(core: self, broken: broken, reference: ref, referenceInfo: referenceInfo, original: original, candidate: candidate, dir: dir)
                    }
                    r = result
                } else {
                    var args = ["-nostdin", "-hide_banner", "-v", "error", "-n", "-protocol_whitelist", "file,pipe"]
                    if method == .rescue { args += ["-fflags", "+genpts+discardcorrupt"] }
                    args += ["-f", "mov", "-i", broken.path, "-map", "0:v", "-map", "0:a?", "-c", "copy", "-movflags", "+faststart", candidate.path]
                    r = try run(tools.ffmpeg, args, in: dir)
                }
                guard r.code == 0 else { throw RepairError(message: "引擎退出码 \(r.code)：\(r.text.suffix(1800))") }
                if method == .remux && !r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw RepairError(message: "封装存在错误：\(r.text.suffix(1800))") }
                let p = try validate(candidate, in: dir, original: original)
                let delta = original?.duration.flatMap { old in p.duration.map { $0 - old } }
                let details = "音视频完整解码通过。" + (delta.map { String(format: "与输入报告时长差：%+.2f 秒。", $0) } ?? "原时长未知。") + " 不代表原内容全部恢复；字幕、数据轨及元数据不保证保留。"
                report("验证通过，导出新文件…")
                do { return Outcome(output: try export(candidate, to: outputDir), method: method, details: details) }
                catch { throw ExportFailure(underlying: error) }
            } catch let e as ExportFailure { throw e.underlying }
            catch { failures.append("\(method.rawValue)：\(error.localizedDescription)"); report(failures.last!) }
        }
        throw RepairError(message: failures.joined(separator: "\n\n"))
    }
    private struct ExportFailure: Error { let underlying: Error }
}
