import Foundation
import Testing
import EngineKit

@Suite("Process ancestry") struct ProcessAncestryTests {
    private struct Entry {
        let path: String, parent: Int32, responsible: Int32?
        init(_ path: String, _ parent: Int32, _ responsible: Int32?) { (self.path, self.parent, self.responsible) = (path, parent, responsible) }
    }

    private func ancestry(_ table: [Int32: Entry]) -> ProcessAncestry {
        let paths = table.mapValues(\.path), parents = table.mapValues(\.parent), responsible = table.compactMapValues(\.responsible)
        return ProcessAncestry(path: { paths[$0] }, parent: { parents[$0] }, responsible: { responsible[$0] })
    }

    @Test("walks from the process to the app that started it, without repeating the responsible one") func chain() {
        let table = ancestry([9: Entry("/python3", 8, 5), 8: Entry("/bin/zsh", 7, 5), 7: Entry("/login", 5, nil), 5: Entry("/iTerm2", 1, 5)])
        #expect(table.paths(ofPid: 9) == ["/python3", "/bin/zsh", "/login", "/iTerm2"])
    }

    @Test("a detached process still leads to the responsible app") func detached() {
        #expect(ancestry([9: Entry("/codex", 1, 5), 5: Entry("/iTerm2", 1, 5)]).paths(ofPid: 9) == ["/codex", "/iTerm2"])
    }

    @Test("apps, gone processes and loops end cleanly") func edges() {
        #expect(ancestry([5: Entry("/iTerm2", 1, 5)]).paths(ofPid: 5) == ["/iTerm2"])
        #expect(ancestry([:]).paths(ofPid: 5).isEmpty)
        #expect(ancestry([5: Entry("/a", 6, nil), 6: Entry("/b", 5, nil)]).paths(ofPid: 5) == ["/a", "/b"])
        let long = ancestry(Dictionary(uniqueKeysWithValues: (2...50).map { ($0, Entry("/p\($0)", $0 - 1, nil)) }))
        #expect(long.paths(ofPid: 50).count == ProcessAncestry.limit)
    }

    @Test("the real system: this test and its own child") func real() throws {
        let me = getpid(), mine = ProcessAncestry.system.paths(ofPid: me)
        #expect(mine.count > 1)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["5"]
        try child.run()
        defer { child.terminate() }
        let paths = ProcessAncestry.system.paths(ofPid: child.processIdentifier)
        #expect(paths.first == "/bin/sleep")
        #expect(paths.dropFirst().first == mine.first)
    }
}

@Suite("Identifiers of launching processes")
struct ProcessAncestryIdentifierTests {
    @Test("aligned with the paths, empty when unsigned") func aligned() {
        let ancestry = ProcessAncestry(
            path: { "/bin/\($0)" }, identifier: { $0 == 20 ? nil : "id.\($0)" },
            parent: { [30: 20, 20: 10, 10: 1][$0] }, responsible: { _ in nil }
        )
        let members = ancestry.members(ofPid: 30)
        #expect(members.paths == ["/bin/30", "/bin/20", "/bin/10"])
        #expect(members.launchers == ["", "id.10"])
    }

    @Test("the system knows the identifier of a signed process") func system() {
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sleep")
        shell.arguments = ["5"]
        guard (try? shell.run()) != nil else { return }
        defer { shell.terminate() }
        #expect(ProcessAncestry.system.members(ofPid: shell.processIdentifier).first?.identifier == "com.apple.sleep")
    }
}
