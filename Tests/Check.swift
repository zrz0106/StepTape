import Foundation

@main
struct Check {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("StepTape-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        func make(_ name: String) throws -> URL {
            let url = root.appendingPathComponent(name)
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
            return url
        }
        func reject(_ body: () throws -> Void) {
            do { try body(); fatalError("Unexpected success") } catch {}
        }
        let first = try make("first"), next = try make("next")
        for (dir, value) in [(first,"张三"),(next,"李四")] {
            try "内容".write(to: dir.appendingPathComponent(value + ".txt"), atomically: true, encoding: .utf8)
        }
        let before = try Snapshot(first)
        let sub = try make("first/张三")
        try fm.moveItem(at: first.appendingPathComponent("张三.txt"), to: sub.appendingPathComponent("资料.txt"))
        let tape = try before.capture().redacted("张三", as: "姓名")
        let url = root.appendingPathComponent("test.json")
        try tape.encoded().write(to: url, options: .atomic)
        let json = try String(contentsOf: url, encoding: .utf8)
        precondition(!json.contains("张三") && !json.contains(root.path))
        let loaded = try Tape.load(url)
        precondition(tape == loaded)
        let target = next.appendingPathComponent("李四/资料.txt")
        let values = ["姓名":"李四"]
        let preview = try Replay(loaded, values, snapshot: Snapshot(next))
        precondition(!fm.fileExists(atPath: target.path))
        var receipt = try preview.run()
        let copy = try String(contentsOf: target, encoding: .utf8)
        precondition(copy == "内容")
        try receipt.undo()
        precondition(!fm.fileExists(atPath: target.deletingLastPathComponent().path))
        print("PASS 录制、脱敏、重载、换参数、预览、回放、撤销")
        let conflict = try make("next/李四")
        reject { _ = try preview.run() }
        reject { _ = try Replay(loaded, values, snapshot: Snapshot(next)) }
        try fm.removeItem(at: conflict)
        reject { _ = try loaded.resolve(["姓名":"../外部"]) }
        for path in ["/tmp/a", ".hidden", "a/../b", "a//b", "{{bad"] {
            reject { try Tape([Step(to: path)]).validate() }
        }
        try fm.createSymbolicLink(at: conflict, withDestinationURL: first)
        reject { _ = try Snapshot(next) }
        try fm.removeItem(at: conflict)
        print("PASS 目标冲突、预览过期、路径越界、符号链接")
        let group = try make("group")
        func path(_ name: String) -> URL { group.appendingPathComponent(name) }
        func contents(_ name: String) -> String? { try? String(contentsOf: path(name), encoding: .utf8) }
        try Data("甲".utf8).write(to: path("A"))
        try Data("乙".utf8).write(to: path("B"))
        let batch = Tape([Step(to: "归档"), Step("A", to: "归档/A"), Step("B", to: "归档/B")])
        var history = try Replay(batch, [:], snapshot: Snapshot(group)).run()
        try Data("新文件".utf8).write(to: path("A"))
        reject { try history.undo() }
        precondition(contents("A") == "新文件" && contents("归档/A") == "甲")
        precondition(contents("B") == nil && contents("归档/B") == "乙")
        try fm.moveItem(at: path("A"), to: path("新文件"))
        try history.undo()
        precondition(contents("A") == "甲" && contents("B") == "乙" && contents("新文件") == "新文件")
        let chain = Tape([Step("B", to: "C"), Step("A", to: "B")])
        var chained = try Replay(chain, [:], snapshot: Snapshot(group)).run()
        try chained.undo()
        precondition(contents("A") == "甲" && contents("B") == "乙")
        print("PASS 整批撤销前发现重名，移开后重试成功，连续改名可逆")

        let nestedTape = Tape([Step(to: "归档"), Step(to: "归档/子目录"), Step("A", to: "归档/子目录/A")])
        var nestedUndo = try Replay(nestedTape, [:], snapshot: Snapshot(group)).run()
        try Data("元数据".utf8).write(to: path("归档/子目录/.DS_Store"))
        let kept = try nestedUndo.undo()
        precondition(kept == ["归档", "归档/子目录"] && contents("A") == "甲" && contents("归档/子目录/.DS_Store") == "元数据")
        print("PASS 保留访达元数据及上级目录，文件正常撤回")

        let extra = try make("next/extra")
        let undoTape = Tape([Step(to: "new")])
        var record = try Replay(undoTape, [:], snapshot: Snapshot(next)).run()
        let nested = try make("next/new/keep")
        reject { try record.undo() }
        precondition(fm.fileExists(atPath: nested.path))
        let newStart = try Snapshot(next)
        try fm.removeItem(at: extra)
        reject { _ = try newStart.capture() }
        let edited = try Snapshot(next)
        try "新内容".write(to: next.appendingPathComponent("李四.txt"), atomically: false, encoding: .utf8)
        reject { _ = try edited.capture() }
        print("PASS 撤销保留新内容，录制拒绝删除和改写")
    }
}
