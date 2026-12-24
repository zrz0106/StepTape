import Foundation
import Darwin

struct Issue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Step: Codable, Equatable {
    enum Action: String, Codable { case mkdir, move }
    let action: Action
    let from: String?
    let to: String
    init(_ from: String? = nil, to: String) {
        self.action = from == nil ? .mkdir : .move
        self.from = from
        self.to = to
    }
    var description: String { from.map { "\($0) → \(to)" } ?? "新建文件夹  \(to)" }
    func map(_ transform: (String) throws -> String) rethrows -> Step {
        try Step(from.map(transform), to: transform(to))
    }
}

struct Tape: Codable, Equatable {
    let version: Int
    var steps: [Step]
    init(_ steps: [Step]) { version = 1; self.steps = steps }

    static let demo = Tape([Step(to: "{{课程}}"), Step("{{课程}}-讲义.txt", to: "{{课程}}/讲义.txt"),
                            Step("{{课程}}-笔记.md", to: "{{课程}}/笔记.md")])
    static let token = try! NSRegularExpression(pattern: #"\{\{([\p{L}\p{N}_]{1,32})\}\}"#)
    var paths: [String] { steps.flatMap { [$0.from, $0.to].compactMap { $0 } } }
    var parameters: [String] {
        var keys = Set<String>()
        for path in paths {
            let s = path as NSString
            for m in Self.token.matches(in: path, range: NSRange(location: 0, length: s.length)) {
                keys.insert(s.substring(with: m.range(at: 1)))
            }
        }
        return keys.sorted()
    }

    static func check(_ text: String) throws {
        let parts = text.components(separatedBy: "/")
        guard text.utf8.count < 1024, parts.count <= 64,
              !text.contains("{"), !text.contains("}"), !text.contains(":"),
              text.rangeOfCharacter(from: .controlCharacters) == nil,
              parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && $0.utf8.count <= 255 }) else {
            throw Issue("路径无效。请使用普通相对路径，避开隐藏项、花括号和过长的文件名。")
        }
    }
    func resolve(_ values: [String: String]) throws -> [Step] {
        guard version == 1, (1...300).contains(steps.count) else { throw Issue("仅支持第 1 版脚本，每次 1 至 300 步。") }
        guard paths.allSatisfy({ $0.utf8.count < 4096 }) else { throw Issue("路径模板过长。") }
        let keys = parameters
        guard keys.count <= 20 else { throw Issue("最多支持 20 个参数。") }
        for key in keys {
            guard let value = values[key], !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !value.contains("/"), !value.contains("{"), !value.contains("}"),
                  value.utf8.count <= 255 else { throw Issue("请填写参数「\(key)」，值不能过长或包含 / 和花括号。") }
        }
        return try steps.map { step in
            guard (step.action == .move) == (step.from != nil) else { throw Issue("步骤缺少来源或动作错误。") }
            return try step.map { path in
                var result = path
                for key in keys { result = result.replacingOccurrences(of: "{{\(key)}}", with: values[key]!) }
                try Self.check(result)
                return result
            }
        }
    }
    func redacted(_ literal: String, as key: String) throws -> Tape {
        guard !literal.isEmpty, !literal.contains("/"), !literal.contains("{"), !literal.contains("}"),
              key.range(of: #"^[\p{L}\p{N}_]{1,32}\z"#, options: .regularExpression) != nil,
              !parameters.contains(key), !key.contains(literal) else { throw Issue("请用不同于原文的新参数名，仅限文字、数字或下划线。") }
        // Existing parameter identifiers are part of the template, not literal text.
        func replace(_ path: String) -> String {
            let s = path as NSString
            var cursor = 0, output = ""
            for token in Self.token.matches(in: path, range: NSRange(location: 0, length: s.length)) {
                let span = NSRange(location: cursor, length: token.range.location - cursor)
                output += s.substring(with: span).replacingOccurrences(of: literal, with: "{{\(key)}}")
                output += s.substring(with: token.range)
                cursor = NSMaxRange(token.range)
            }
            return output + s.substring(from: cursor).replacingOccurrences(of: literal, with: "{{\(key)}}")
        }
        let result = Tape(steps.map { $0.map(replace) })
        guard result != self, result.parameters == (parameters + [key]).sorted() else {
            throw Issue("未在文件名或文件夹名中匹配到原文。")
        }
        try result.validate()
        return result
    }
    func validate() throws {
        _ = try resolve(Dictionary(uniqueKeysWithValues: parameters.map { ($0, "X") }))
    }
    func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard data.count <= 1_048_576 else { throw Issue("脚本不能超过 1 MB。") }
        return data
    }
    static func load(_ url: URL) throws -> Tape {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: 1_048_577) ?? Data()
        guard data.count <= 1_048_576 else { throw Issue("脚本不能超过 1 MB。") }
        let tape = try JSONDecoder().decode(Tape.self, from: data)
        try tape.validate()
        return tape
    }
}

struct Identity: Hashable {
    let device: dev_t, inode: ino_t, birth: Int, nanos: Int
    init(_ s: stat) {
        device = s.st_dev; inode = s.st_ino
        birth = s.st_birthtimespec.tv_sec; nanos = s.st_birthtimespec.tv_nsec
    }
}
struct Entry: Equatable {
    let id: Identity
    let directory: Bool
    let locked: Bool
    let size: off_t, seconds: Int, nanos: Int
    init(_ s: stat) throws {
        id = Identity(s)
        directory = (s.st_mode & S_IFMT) == S_IFDIR
        locked = s.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND) != 0
        guard directory || ((s.st_mode & S_IFMT) == S_IFREG && s.st_nlink == 1) else {
            throw Issue("目录包含链接或特殊文件，请选择只含普通文件的文件夹。")
        }
        size = directory ? 0 : s.st_size
        seconds = directory ? 0 : s.st_mtimespec.tv_sec
        nanos = directory ? 0 : s.st_mtimespec.tv_nsec
    }
}

struct Snapshot {
    let root: URL
    let id: Identity
    private let caseSensitive: Bool
    var items: [String: Entry] = [:]
    func nameKey(_ path: String) -> String { caseSensitive ? path : path.lowercased() }
    func changesCaseOnly(_ step: Step) -> Bool {
        guard !caseSensitive, let from = step.from, from != step.to else { return false }
        return nameKey(from) == nameKey(step.to)
    }
    init(_ folder: URL) throws {
        root = folder.standardizedFileURL.resolvingSymlinksInPath()
        var s = stat()
        guard lstat(root.path, &s) == 0, (s.st_mode & S_IFMT) == S_IFDIR, root.path != "/" else {
            throw Issue("请选择一个可访问的工作文件夹。")
        }
        id = Identity(s)
        caseSensitive = try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames == true
        var failure: Error?
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isPackageKey],
              options: [.skipsHiddenFiles], errorHandler: { _, error in failure = error; return false }) else {
            throw Issue("无法读取工作文件夹。")
        }
        for case let file as URL in files {
            guard items.count < 5000 else { throw Issue("超过 5000 项，请缩小工作目录。") }
            let relative = file.pathComponents.suffix(files.level).joined(separator: "/")
            try Tape.check(relative)
            guard lstat(file.path, &s) == 0, s.st_dev == id.device else { throw Issue("无法读取项目或目录跨越磁盘。") }
            let e = try Entry(s)
            if e.directory, try file.resourceValues(forKeys: [.isPackageKey]).isPackage == true {
                throw Issue("请选择不含应用或文稿包的目录。")
            }
            guard items.updateValue(e, forKey: relative) == nil else { throw Issue("存在无法区分的文件名。") }
        }
        if let failure { throw failure }
    }
    func capture() throws -> Tape {
        let end = try Snapshot(root)
        guard id == end.id else { throw Issue("工作目录已变化。") }
        let old = Dictionary(grouping: items.keys, by: { items[$0]!.id })
        var steps = [Step](), moves = [Step]()
        var remaining = Set(items.keys)
        for name in end.items.keys.sorted() {
            let entry = end.items[name]!
            if let path = old[entry.id]?.first {
                guard items[path] == entry else { throw Issue("检测到文件修改，无法完整录制。") }
                remaining.remove(path)
                if path != name {
                    guard !entry.directory else { throw Issue("当前仅支持改名或移动文件，暂不支持移动已有文件夹。") }
                    moves.append(Step(path, to: name))
                }
            } else {
                guard entry.directory else { throw Issue("检测到新文件或文件替换，无法完整录制。") }
                steps.append(Step(to: name))
            }
        }
        guard remaining.isEmpty else { throw Issue("检测到删除或移出，无法完整录制。") }
        guard !steps.isEmpty || !moves.isEmpty else { throw Issue("没有检测到文件改名、移动或新建文件夹。") }
        guard steps.count + moves.count <= 300 else { throw Issue("请将操作拆成每组不超过 300 步。") }
        var occupied = Set(items.keys.map(nameKey))
        var directories = Set(items.compactMap { $0.value.directory ? $0.key : nil })
        var pending = steps + moves
        steps.removeAll()
        while !pending.isEmpty {
            guard let i = pending.firstIndex(where: { step in
                let parent = (step.to as NSString).deletingLastPathComponent
                return (changesCaseOnly(step) || !occupied.contains(nameKey(step.to))) && (parent.isEmpty || directories.contains(parent))
            }) else { throw Issue("无法按顺序回放。请避开循环换名或需要临时中转的移动。") }
            let next = pending.remove(at: i)
            if let from = next.from { occupied.remove(nameKey(from)) }
            else { directories.insert(next.to) }
            occupied.insert(nameKey(next.to))
            steps.append(next)
        }
        return Tape(steps)
    }
}
