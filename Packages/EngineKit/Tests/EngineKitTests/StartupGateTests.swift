import Testing
@testable import EngineKit

@Suite("启动闸门:没收全用户配置之前不替任何连接做主") struct StartupGateTests {
    @Test("代理、规则、排除名单都到齐才打开,与到达顺序无关") func needsAll() {
        for order in [[StartupGate.Piece.rules, .proxies, .exclusions], [.exclusions, .rules, .proxies]] {
            var gate = StartupGate()
            #expect(!gate.isOpen)
            gate.receive(order[0]); gate.receive(order[0]); gate.receive(order[1])
            #expect(!gate.isOpen)
            gate.receive(order[2])
            #expect(gate.isOpen)
        }
    }

    @Test("会话重新开始要重新等:停着的时候规则可能改过") func restart() {
        var gate = StartupGate()
        StartupGate.Piece.allCases.forEach { gate.receive($0) }
        gate.reset()
        #expect(!gate.isOpen)
    }

    @Test("等到点:appidge 开着就断开,appidge 不在就放行,到齐就照规则") func timeout() {
        var gate = StartupGate()
        #expect(gate.onTimeout(appIsRunning: true) == .refuse)
        #expect(!gate.isOpen, "后来的连接继续等,配置来了仍能打开")
        #expect(gate.onTimeout(appIsRunning: false) == .proceed)
        #expect(gate.isOpen, "没人会再送配置,后面的连接不用各等一遍")
        gate.reset()
        StartupGate.Piece.allCases.forEach { gate.receive($0) }
        #expect(gate.onTimeout(appIsRunning: true) == .proceed)
    }
}
