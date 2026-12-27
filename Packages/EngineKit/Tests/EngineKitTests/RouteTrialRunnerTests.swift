import Foundation
import IPCContract
import Testing
@testable import EngineKit

@Suite("RouteTrialRunner — 真的等到对方回话才算通")
struct RouteTrialRunnerTests {
    private func run(_ stream: ScriptedUpstream, port: UInt16 = 443) async -> RouteTrialDTO {
        await RouteTrialRunner.run(host: "a.com", port: port, serverName: nil, replyLimit: .milliseconds(50)) {
            try await stream.open()
            return stream
        }
    }

    @Test("443 收到任何回话都算通;用完关闭")
    func tlsReply() async {
        let stream = ScriptedUpstream(replies: [0x15])
        let trial = await run(stream)
        #expect(trial.replied && trial.failure == nil && stream.isClosed)
    }

    @Test("代理说连上了、目标却不回话 → 不通")
    func silent() async {
        let trial = await run(ScriptedUpstream())
        #expect(!trial.replied && trial.failure?.step == .transfer && trial.failure?.cause == .timeout)
    }

    @Test("80 带回状态码")
    func http() async {
        #expect(await run(ScriptedUpstream(replies: Array("HTTP/1.1 403 F".utf8)), port: 80).httpStatus == 403)
    }

    @Test("开场白带域名;直接连 IP 时不带")
    func clientHello() {
        #expect(TLSServerName.parse(Data(TLSClientHello.bytes(serverName: "a.com"))) == "a.com")
        #expect(TLSServerName.parse(Data(TLSClientHello.bytes(serverName: "1.2.3.4"))) == nil)
    }

    @Test("别的端口连上就算,但标明没有回话;拨号失败说出原因")
    func others() async {
        let ssh = await run(ScriptedUpstream(), port: 22)
        #expect(!ssh.replied && ssh.failure == nil)
        #expect(await run(ScriptedUpstream(.refused)).failure?.cause == .refused)
    }
}
