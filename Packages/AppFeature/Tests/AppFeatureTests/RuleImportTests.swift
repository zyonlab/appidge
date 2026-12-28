import Foundation
import Testing
import Core
@testable import AppFeature

@Suite("Rule import") struct RuleImportTests {
    private func read(_ json: String, existing: [ProxyMatchRule] = []) throws -> RuleImport {
        try RuleImport(Data(json.utf8), existing: existing)
    }

    @Test("the example we show can be imported as is") func example() throws {
        let result = try read(RuleImport.example)
        #expect(result.skipped.isEmpty)
        #expect(result.rules.map(\.action) == [.block, .proxied, .proxied, .direct])
        #expect(result.rules.map(\.portRange) == [443...443, nil, nil, 9100...9103])
        #expect(result.catchAll == nil)
    }

    @Test("text that isn't JSON or has no rules is refused") func refused() {
        #expect(throws: RuleImport.Failure.notJSON) { try read("{ bad") }
        #expect(throws: RuleImport.Failure.noRules) { try read("{}") }
        #expect(throws: RuleImport.Failure.noRules) { try read("[]") }
    }

    @Test("each unreadable rule is listed with its position and reason", arguments: [
        (#"{"host":"a.com","action":"block"}"#, RuleImport.Reason.noApp),
        (#"{"app":"a","action":"block"}"#, .noHost),
        (#"{"app":"a","host":"https://a.com","action":"block"}"#, .hostHasScheme),
        (#"{"app":"a","host":"10.0.0.0/8","action":"block"}"#, .addressRange),
        (#"{"app":"a","host":"a.com, b.com","action":"block"}"#, .badHost),
        (#"{"app":"a","host":"a.com","port":"90-80","action":"block"}"#, .badPort),
        (#"{"app":"a","host":"a.com","port":"443,80","action":"block"}"#, .badPort),
        (#"{"app":"a","host":"a.com","port":70000,"action":"block"}"#, .badPort),
        (#"{"app":"a","host":"a.com","action":"allow"}"#, .badAction),
        ("null", .noApp)
    ]) func skipped(_ rule: String, _ reason: RuleImport.Reason) throws {
        let result = try read(#"[{"app":"ok","host":"ok.com","action":"proxy"}, \#(rule)]"#)
        #expect(result.rules.count == 1)
        #expect(result.skipped.map(\.id) == [2])
        #expect(result.skipped.first?.reason == reason)
    }

    @Test("rules already in the table, or twice in the file, are not imported again") func duplicates() throws {
        let mine = ProxyMatchRule(id: RuleID("m"), appPattern: "com.a", hostPattern: "a.com", portRange: 443...443, action: .direct)
        let text = #"[{"app":"com.a","host":"A.com","port":443,"action":"block"},{"app":"b","host":"*","action":"block"},"#
            + #"{"app":"b","host":"*","action":"proxy"}]"#
        let result = try read(text, existing: [mine])
        #expect(result.rules.map(\.appPattern) == ["b"])
        #expect(result.skipped.map(\.reason) == [.duplicate, .duplicate])
    }

    @Test("a rule for everything is pointed out") func catchAll() throws {
        #expect(try read(#"[{"app":"a","host":"a.com","action":"block"},{"app":"*","host":"*","action":"proxy"}]"#).catchAll == 2)
    }

    @Test("an import lands on top in file order with one push, and can be taken back") func reducer() throws {
        let mine = ProxyMatchRule(id: RuleID("mine"), appPattern: "*", hostPattern: "*", portRange: nil, action: .proxied)
        let state = AppState(rules: [mine]), rules = try read(RuleImport.example).rules
        let (imported, effects) = Reducer.reduce(state, .importMatchRules(rules))
        #expect(imported.rules == rules + [mine])
        #expect(effects.count == 1)
        let (undone, undo) = Reducer.reduce(imported, .removeMatchRules(rules.map(\.id)))
        #expect(undone.rules == [mine])
        #expect(undo.count == 1)
    }
}

@Suite("Importing rules that cover launched processes")
struct RuleImportLaunchedTests {
    private func read(_ flag: String, app: String = "com.a") throws -> RuleImport {
        try RuleImport(Data(#"[{"app":"\#(app)","host":"*","action":"proxy"\#(flag)}]"#.utf8), existing: [])
    }

    @Test("only true or false; anything else is reported instead of guessed") func flag() throws {
        #expect(try read(#","includeLaunched":true"#).rules.first?.includesLaunched == true)
        #expect(try read(#","includeLaunched":false"#).rules.first?.includesLaunched == false)
        #expect(try read("").rules.first?.includesLaunched == false)
        #expect(try read(#","includeLaunched":"yes""#).skipped.map(\.reason) == [.badLaunched])
        #expect(try read(#","includeLaunched":1"#).skipped.map(\.reason) == [.badLaunched])
        #expect(try read(#","includeLaunched":true"#, app: "*").rules.first?.includesLaunched == false)
    }
}
