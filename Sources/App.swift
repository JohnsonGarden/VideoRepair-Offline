import SwiftUI
import AppKit
import UniformTypeIdentifiers

@main @MainActor struct Entry {
    static func main() {
        if CommandLine.arguments.contains("--self-test") {
            do { try SelfTest.run(); print("SELF TEST PASS"); exit(0) }
            catch { print("SELF TEST FAILED: \(error.localizedDescription)"); exit(1) }
        }
        VideoRepairApp.main()
    }
}
struct VideoRepairApp: App {
    var body: some Scene { WindowGroup { ContentView().frame(minWidth: 700, minHeight: 500) } }
}
struct ContentView: View {
    @State private var source: URL?
    @State private var reference: URL?
    @State private var output: URL?
    @State private var strategy: Strategy = .auto
    @State private var running = false
    @State private var log = "请选择需要修复的 MP4。"
    @State private var result: URL?
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "film").font(.system(size: 38))
                VStack(alignment: .leading) {
                    Text("VideoRepair Offline").font(.largeTitle.bold())
                    Text("v0.3.0 · 本地修复 · 原件保护 · 禁止覆盖").foregroundStyle(.secondary)
                }; Spacer()
            }
            GroupBox("修复设置") {
                VStack(alignment: .leading, spacing: 12) {
                    fileRow("损坏视频", source) { source = choose(false) ?? source }
                    fileRow("参考视频（可选）", reference) { reference = choose(false) ?? reference }
                    if reference != nil { Button("移除参考视频") { reference = nil } }
                    fileRow("输出目录", output) { output = choose(true) ?? output }
                    Picker("修复策略", selection: $strategy) {
                        ForEach(Strategy.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Text("仅 MP4，单文件最多 1 GiB。参考视频建议来自相同设备及编码设置；请选择非云同步的本地目录。")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(8).disabled(running)
            }
            HStack {
                Button("深度诊断", action: diagnose).disabled(running || source == nil)
                Button("开始修复", action: start).buttonStyle(.borderedProminent)
                    .disabled(running || source == nil || output == nil || (strategy == .reference && reference == nil))
                if running { ProgressView().controlSize(.small); Text("处理中，请勿退出") }
                Spacer()
                Button("复制报告") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(log, forType: .string) }.disabled(running)
                if let result = result { Button("在 Finder 中查看") { NSWorkspace.shared.activateFileViewerSelecting([result]) } }
            }
            GroupBox("本次任务（不持久化）") {
                ScrollView {
                    Text(log).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }.frame(maxHeight: .infinity)
            }
            Text("完整解码通过不代表内容全部恢复。请检查播放、时长、音画同步，并保留原件。").font(.caption).foregroundStyle(.secondary)
        }.padding(24)
    }
    func fileRow(_ label: String, _ url: URL?, action: @escaping () -> Void) -> some View {
        HStack { Text(label).frame(width: 140, alignment: .leading); Text(url?.lastPathComponent ?? "未选择").lineLimit(1).truncationMode(.middle); Spacer(); Button("选择…", action: action) }
    }
    func choose(_ directory: Bool) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !directory; panel.canChooseDirectories = directory
        panel.allowsMultipleSelection = false; panel.resolvesAliases = false
        if !directory { panel.allowedContentTypes = [.mpeg4Movie] }
        return panel.runModal() == .OK ? panel.url : nil
    }
    func diagnose() {
        guard let source = source else { return }
        running = true; result = nil; log = "开始只读深度诊断\n"
        DispatchQueue.global(qos:.userInitiated).async {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            do {
                let scan = try BinaryForensics.scan(source) { msg in
                    DispatchQueue.main.async { log += msg + "\n" }
                }
                DispatchQueue.main.async { log += "\n" + scan.summary + "\n" }
                if let tools = Tools.bundled {
                    let core = RepairCore(tools:tools)
                    let dir = core.fm.temporaryDirectory.appendingPathComponent("VideoRepair-diagnostic-\(UUID().uuidString)")
                    try core.fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                    defer {try? core.fm.removeItem(at:dir)}
                    let copy = dir.appendingPathComponent("input.mp4")
                    try core.snapshot(source,to:copy)
                    if !(scan.plausible["trak"] ?? []).isEmpty && (scan.plausible["moov"] ?? []).isEmpty {
                        do {
                            let analysis = try OrphanTrackRecovery.inspect(copy,scan)
                            DispatchQueue.main.async {log += "\n"+analysis.summary+"\n"}
                        } catch {DispatchQueue.main.async {log += "\n"+error.localizedDescription+"\n"}}
                    }
                    do {
                        let p = try core.probe(copy,in:dir)
                        let description = p.streams.map { "\($0.codec_type ?? "?"): \($0.codec_name ?? "?")" }.joined(separator:", ")
                        DispatchQueue.main.async { log += "\nFFprobe：\(description)，时长 \(p.duration.map {String($0)} ?? "未知") 秒\n" }
                    } catch { DispatchQueue.main.async { log += "\n\(error.localizedDescription)\n" } }
                }
            } catch { DispatchQueue.main.async { log += "\n诊断异常：\(error.localizedDescription)\n" } }
            DispatchQueue.main.async { running = false }
        }
    }
    func start() {
        guard let source = source, let output = output, let tools = Tools.bundled else { return }
        let ref = reference, mode = strategy
        running = true; result = nil; log = "任务启动\n"
        DispatchQueue.global(qos: .userInitiated).async {
            let urls = [source, output] + (ref.map { [$0] } ?? [])
            let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
            defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
            let core = RepairCore(tools: tools) { msg in
                DispatchQueue.main.async { log = String((log + msg + "\n").suffix(30000)) }
            }
            do {
                let r = try core.repair(source: source, reference: ref, outputDir: output, strategy: mode)
                DispatchQueue.main.async { result = r.output; log += "\n已导出：\(r.output.lastPathComponent)\n\(r.details)"; running = false }
            } catch { DispatchQueue.main.async { log += "\n未成功：\(error.localizedDescription)"; running = false } }
        }
    }
}
