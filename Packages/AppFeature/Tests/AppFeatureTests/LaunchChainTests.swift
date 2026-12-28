import Foundation
import Testing
import Core
@testable import AppFeature

@Suite("Launch chain") struct LaunchChainTests {
    private let iTerm = "/Applications/iTerm.app/Contents/MacOS/iTerm2"
    private let xcodePython = "/Applications/Xcode.app/Contents/Developer/Library/Frameworks/Python3.framework/Versions/3.9"
        + "/Resources/Python.app/Contents/MacOS/Python"

    @Test("a script in a terminal: the app, and the steps without shells") func terminal() {
        let chain = LaunchChain([xcodePython, "/bin/zsh", "/Users/me/.local/share/claude/versions/2.1.3", "/bin/zsh", "/usr/bin/login",
                                 "/Users/me/Library/Application Support/iTerm2/iTermServer-3.7", iTerm])
        #expect(chain.app == "iTerm")
        #expect(chain.appPath == "/Applications/iTerm.app")
        #expect(chain.steps == ["iTerm", "claude", "Python"])
    }

    @Test("an app's own helpers aren't started by another app") func ownHelper() {
        let chrome = "/Applications/Google Chrome.app/Contents/"
        let chain = LaunchChain([chrome + "Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper",
                                 chrome + "MacOS/Google Chrome"])
        #expect(chain.app == nil)
        #expect(chain.steps == ["Google Chrome"])
    }

    @Test("tools inside Xcode aren't Xcode") func developerTools() {
        let git = "/Applications/Xcode.app/Contents/Developer/usr/libexec/git-core/git-remote-http"
        #expect(LaunchChain([git, "/Applications/Xcode.app/Contents/Developer/usr/bin/git", "/bin/zsh", iTerm]).app == "iTerm")
        #expect(LaunchChain([git, "/Applications/Xcode.app/Contents/MacOS/Xcode"]).app == "Xcode")
    }

    @Test("a shared system service names the app it works for") func service() {
        let webKit = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.Networking.xpc"
            + "/Contents/MacOS/com.apple.WebKit.Networking"
        #expect(LaunchChain([webKit, "/Applications/Safari.app/Contents/MacOS/Safari"]).app == "Safari")
    }

    @Test("no app involved, or an older extension that doesn't say") func none() {
        #expect(LaunchChain(["/usr/bin/curl", "/bin/sh", "/usr/sbin/cron"]).app == nil)
        #expect(LaunchChain([]) == LaunchChain([]))
        #expect(LaunchChain([]).steps.isEmpty)
    }

    @Test("searching for the app finds what it started") func search() {
        let entry = ConnectionLogEntry(
            id: "1", processID: ProcessID("com.apple.python3"), host: "x.com", port: 443, rule: .proxied, proxyKind: nil, phase: .opened,
            bytesUp: 0, bytesDown: 0, processPaths: [xcodePython, iTerm]
        )
        #expect(ConnectionListQuery(filter: "iterm").rows(from: [entry], catalog: [:]).count == 1)
        #expect(ConnectionListQuery(filter: "applications").rows(from: [entry], catalog: [:]).isEmpty)
    }
}

@Suite("Identifier of the launching app")
struct LaunchChainIdentifierTests {
    private let paths = ["/usr/bin/curl", "/bin/zsh", "/Applications/A.app/Contents/Helpers/h", "/Applications/A.app/Contents/MacOS/A"]

    @Test("comes from the app itself, not from its helper; unknown stays unknown") func identifier() {
        #expect(LaunchChain(paths, launchers: ["com.apple.zsh", "com.a.helper", "com.a"]).appIdentifier == "com.a")
        #expect(LaunchChain(paths, launchers: ["com.apple.zsh", "com.a.helper", ""]).appIdentifier == nil)
        #expect(LaunchChain(paths).appIdentifier == nil)
        #expect(LaunchChain(["/usr/bin/curl"], launchers: []).appIdentifier == nil)
    }
}
