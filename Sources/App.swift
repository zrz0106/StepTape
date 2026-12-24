import SwiftUI
import UniformTypeIdentifiers
private typealias LocalState<Value> = SwiftUI.State<Value>

@main
struct StepTapeApp: App {
    var body: some Scene {
        Window("拾步  ·  StepTape", id: "main") {
            Studio()
                .frame(minWidth: 920, minHeight: 620)
                .preferredColorScheme(.light)
                .onAppear { NSApp.activate(ignoringOtherApps: true) }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1000, height: 680)
        .windowResizability(.contentMinSize)
    }
}

private let ink = Color(red: 0.085, green: 0.125, blue: 0.21)
private let teal = Color(red: 0.015, green: 0.42, blue: 0.37)
private let mint = Color(red: 0.48, green: 0.93, blue: 0.81)
private let muted = Color(red: 0.32, green: 0.37, blue: 0.45)

private struct Tile: ButtonStyle {
    var bg: Color = teal
    var fg: Color = .white
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 14).frame(height: 36)
            .background(bg, in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(fg).contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.66 : 1) : 0.48)
    }
}

struct Studio: View {
    @LocalState private var tape = Tape.demo
    @LocalState private var values = ["课程":"数据结构"]
    @LocalState private var title = "课程资料归档"
    @LocalState private var source = "内置示例"
    @LocalState private var recording: Snapshot?
    @LocalState private var target: URL?
    @LocalState private var preview: Replay?
    @LocalState private var undo: Receipt?
    @LocalState private var editing = false
    @LocalState private var original = ""
    @LocalState private var key = ""
    @LocalState private var problem = ""
    @LocalState private var status = ""
    @LocalState private var dirty = false
    @LocalState private var activity: String?
    @LocalState private var operationError: String?

    // Capture input on the main actor. Only file operations run off the UI thread.
    private func perform<T: Sendable>(_ message: String, _ operation: @escaping @Sendable () throws -> T,
                                      then finish: @escaping (T) throws -> Void) {
        guard activity == nil else { return }
        activity = message
        status = ""
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated, operation: operation).result
            activity = nil
            do { try finish(result.get()) }
            catch { operationError = error.localizedDescription }
        }
    }
    private func confirm(_ message: String, _ detail: String, _ action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }
    private func replaceable() -> Bool {
        !dirty || confirm("舍弃未导出的流程？", "继续后，当前流程会被替换。", "继续")
    }
    private func choose(_ label: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = label
        return panel.runModal() == .OK ? panel.url : nil
    }
    private func load(_ next: Tape, _ name: String, _ origin: String, _ bindings: [String:String] = [:]) {
        tape = next
        values = bindings
        title = name
        source = origin
        target = nil
        status = ""
        dirty = false
    }
    private func start() {
        guard let url = choose("在此开始录制") else { return }
        perform("正在读取文件夹…", { try Snapshot(url) }) { snapshot in
            recording = snapshot
            NSWorkspace.shared.open(url)
        }
    }
    private func finish() {
        guard let recording else { return }
        perform("正在比较文件变化…", { try recording.capture() }) { next in
            guard replaceable() else { return }
            load(next, "文件整理流程", "刚刚录制")
            self.recording = nil
            dirty = true
        }
    }
    private func read() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform("正在读取脚本…", { try Tape.load(url) }) { next in
            guard replaceable() else { return }
            load(next, url.deletingPathExtension().lastPathComponent, "本地脚本")
        }
    }
    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "workflow.json"
        panel.message = "仅保存步骤模板。未替换的文件名会保留，请先检查隐私信息。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform("正在保存脚本…", { [tape] in
            try tape.encoded().write(to: url, options: .atomic)
        }) { _ in
            dirty = false
            status = "已导出 \(url.lastPathComponent)"
        }
    }
    private func demo() {
        perform("正在准备示例…", { [tape, values] in
            let steps = try tape.resolve(values)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("拾步示例-\(UUID().uuidString.prefix(6))")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            for path in steps.compactMap(\.from) {
                try Data("这是用于试跑的示例资料。\n".utf8).write(to: url.appendingPathComponent(path), options: .withoutOverwriting)
            }
            return try Replay(tape, values, snapshot: Snapshot(url))
        }) { plan in
            target = plan.snapshot.root
            preview = plan
        }
    }
    private func plan() {
        guard let target else { return }
        perform("正在检查回放目录…", { [tape, values] in
            try Replay(tape, values, snapshot: Snapshot(target))
        }) { preview = $0 }
    }
    private func run(_ pending: Replay) {
        preview = nil
        perform("正在回放，请勿修改目录…", { try pending.run() }) { receipt in
            undo = receipt
            status = "已完成 \(pending.steps.count) 步"
            NSWorkspace.shared.open(pending.snapshot.root)
        }
    }
    private func reverse() {
        guard let receipt = undo, confirm("撤销上次回放？", receipt.root.path + "\n撤销前会检查全部步骤。发现同名项目时保留当前状态。", "撤销") else { return }
        perform("正在撤销上次回放…", {
            var remaining = receipt
            let result = Result { try remaining.undo() }
            return (remaining, result)
        }) { remaining, result in
            undo = remaining
            let retained = try result.get()
            undo = nil
            status = retained.isEmpty ? "已撤销上次回放" : "已撤销，保留了含访达元数据的 \(retained.count) 个文件夹"
            NSWorkspace.shared.open(receipt.root)
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(alignment: .leading, spacing: 20) {
                if let recording { recorder(recording) }
                else {
                    HStack {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(source).font(.callout.weight(.medium)).foregroundStyle(teal)
                            Text(title).font(.system(size: 26, weight: .bold)).lineLimit(1)
                        }
                        Spacer()
                        Button(action: save) { Label("导出 JSON", systemImage: "square.and.arrow.up") }
                            .buttonStyle(Tile(bg: .white, fg: ink))
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            parameters
                            HStack {
                                Text("流程步骤").font(.headline)
                                Text("\(tape.steps.count)").foregroundStyle(muted)
                                Spacer()
                                Text("导出前请检查未替换的文件名").font(.callout).foregroundStyle(muted)
                            }
                            rows(tape.steps)
                        }.padding(.vertical, 3)
                    }
                    footer
                }
            }
            .padding(.horizontal, 32).padding(.top, 35).padding(.bottom, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(ink)
            .background(Color(red: 0.95, green: 0.96, blue: 0.975))
        }
        .ignoresSafeArea(.container, edges: .top)
        .disabled(activity != nil)
        .overlay {
            if let activity {
                ProgressView(activity).padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .shadow(color: .black.opacity(0.12), radius: 12)
            }
        }
        .alert("未能完成操作", isPresented: Binding(get: { operationError != nil }, set: { if !$0 { operationError = nil } })) {
            Button("好") { operationError = nil }
        } message: {
            Text(operationError ?? "")
        }
        .sheet(isPresented: $editing) { editor }
        .sheet(isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview = nil } })) {
            if let preview { confirmation(preview) }
        }
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 11) {
                Image(systemName: "play.square.stack.fill").font(.system(size: 30)).foregroundStyle(mint)
                VStack(alignment: .leading, spacing: 1) {
                    Text("拾步").font(.system(size: 21, weight: .bold))
                    Text("StepTape").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.72))
                }
            }.padding(.bottom, 10)
            Group {
                Button(action: start) {
                    Label("录制新流程", systemImage: "record.circle").frame(maxWidth: .infinity)
                }.buttonStyle(Tile(bg: mint, fg: ink))
                Button(action: read) { Label("导入脚本", systemImage: "square.and.arrow.down") }
                Button {
                    if replaceable() { load(.demo, "课程资料归档", "内置示例", ["课程":"数据结构"]) }
                } label: { Label("载入示例", systemImage: "books.vertical") }
                if undo != nil {
                    Divider().overlay(.white.opacity(0.15))
                    Button(action: reverse) { Label("撤销上次回放", systemImage: "arrow.uturn.backward") }
                }
            }.disabled(recording != nil)
            Spacer()
            Label("仅在本机运行", systemImage: "lock.shield").foregroundStyle(mint).font(.headline)
            Text("只比较所选目录的变化。\n不录屏，不读取文件正文。")
                .font(.callout).lineSpacing(5).foregroundStyle(.white.opacity(0.74))
        }
        .labelStyle(.titleAndIcon).buttonStyle(.plain)
        .font(.system(size: 14, weight: .medium)).foregroundStyle(.white)
        .padding(.horizontal, 22).padding(.top, 55).padding(.bottom, 30)
        .frame(width: 210).background(ink)
    }
    private var parameters: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("回放参数").font(.headline)
                Spacer()
                Button {
                    original = ""; key = ""; problem = ""; editing = true
                } label: { Label("替换原文并脱敏", systemImage: "plus.circle") }
                .buttonStyle(.plain).foregroundStyle(teal)
            }
            if tape.parameters.isEmpty { Text("把姓名、课程等原文替换成参数，便于下次复用。").foregroundStyle(muted) }
            ForEach(tape.parameters, id: \.self) { name in
                HStack(spacing: 14) {
                    Text("{{\(name)}}").foregroundStyle(teal).font(.body.monospaced())
                    Image(systemName: "arrow.right").foregroundStyle(muted)
                    TextField("输入\(name)", text: Binding(get: { values[name] ?? "" }, set: { values[name] = $0; status = "" }))
                        .textFieldStyle(.roundedBorder).controlSize(.large).accessibilityLabel(name)
                }
            }
            Text("参数值只用于本次回放，不写入脚本。").foregroundStyle(muted).font(.callout)
        }.padding(18).background(.white, in: RoundedRectangle(cornerRadius: 16))
    }
    private func rows(_ steps: [Step]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(steps.indices, id: \.self) { i in
                let step = steps[i]
                if i != 0 { Divider().padding(.leading, 52) }
                HStack(spacing: 14) {
                    Text(String(format: "%02d", i+1)).font(.callout.monospacedDigit()).foregroundStyle(muted)
                    Image(systemName: step.from == nil ? "folder.badge.plus" : "arrow.turn.down.right")
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 34, height: 34).background(teal.opacity(0.09), in: Circle()).foregroundStyle(teal)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(step.from == nil ? "新建文件夹" : "移动或重命名").font(.body.weight(.semibold))
                        Text(step.from == nil ? step.to : step.description).foregroundStyle(muted)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                }.padding(.vertical, 13).padding(.horizontal, 18)
            }
        }.background(.white, in: RoundedRectangle(cornerRadius: 16))
    }
    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            if !status.isEmpty { Text(status).foregroundStyle(teal) }
            HStack {
                Button {
                    if let url = choose("设为回放目录") { target = url; status = "" }
                } label: { Label(target?.lastPathComponent ?? "选择回放目录", systemImage: "folder").lineLimit(1) }
                .buttonStyle(Tile(bg: .white, fg: ink)).help(target?.path ?? "选择存有源文件的文件夹")
                Spacer()
                if tape == .demo {
                    Button("用临时文件试跑", action: demo)
                        .buttonStyle(Tile(bg: target == nil ? teal : .white, fg: target == nil ? .white : teal))
                }
                Button(action: plan) { Label("预览回放", systemImage: "play.fill") }
                    .buttonStyle(Tile()).disabled(target == nil)
            }
        }
    }
    private func recorder(_ snapshot: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            Label("正在录制", systemImage: "record.circle.fill").foregroundStyle(.red).font(.headline)
            Text(snapshot.root.lastPathComponent).font(.largeTitle.bold())
            Text(snapshot.root.path).foregroundStyle(muted).textSelection(.enabled)
            Divider()
            Text("在访达里操作，完成后回到这里。").font(.title2.bold())
            Text("可以新建文件夹，给已有文件改名，或在此目录内移动文件。拾步只记录前后差异。")
            Text("请勿新增、删除、编辑文件或移动已有文件夹。录制不会撤销你在访达里的操作。").foregroundStyle(muted)
            Button("在访达中打开") { NSWorkspace.shared.open(snapshot.root) }
            Spacer()
            HStack {
                Button("放弃录制") { recording = nil }
                Spacer()
                Button("结束并生成流程", action: finish).buttonStyle(Tile())
            }
        }.font(.body).lineSpacing(5)
    }
    private var editor: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("替换原文并脱敏").font(.title2.bold())
            Text("只替换路径中的原文，保留已有参数名。参数名会公开保存在脚本里。")
            TextField("待替换原文，例如 张三", text: $original)
            TextField("参数名，例如 姓名", text: $key)
            if !problem.isEmpty { Text(problem).foregroundStyle(.red) }
            HStack {
                Button("取消") { editing = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("替换") {
                    do {
                        tape = try tape.redacted(original, as: key)
                        values[key] = original
                        dirty = true; editing = false; status = "已替换，请检查下方模板。"
                    } catch { problem = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(26).frame(width: 440)
        .onDisappear { original = ""; key = "" }
    }
    private func confirmation(_ pending: Replay) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("确认回放 · \(pending.steps.count) 步").font(.title2.bold())
            Text(pending.snapshot.root.path).textSelection(.enabled).foregroundStyle(muted)
            ScrollView { rows(pending.steps) }
            Text(undo == nil ? "将在上方目录中执行。不会覆盖已有文件。" : "成功后只能撤销这一次回放。")
            HStack {
                Button("取消") { preview = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("执行回放") { run(pending) }.buttonStyle(Tile())
            }
        }.padding(26).frame(width: 640, height: 510)
    }
}
