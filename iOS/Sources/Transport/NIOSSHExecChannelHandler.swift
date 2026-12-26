import Foundation
import NIOCore
import NIOSSH

/// Events emitted from a single remote `sh -s` SSH exec child channel.
enum SSHExecStreamChunk: Sendable {
    case stdout(Data)
    case stderr(String)
    case exitStatus(Int32)
    case error(String)
    case closed
}

/// `ChannelInboundHandler` attached to an `NIOSSH` `.session` child channel.
/// Executes `sh -s`, pipes the POSIX collector script into stdin, half-closes stdin EOF,
/// and streams stdout/stderr chunks to the session consumer.
final class NIOSSHExecChannelHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    typealias OutboundOut = SSHChannelData

    private let scriptData: Data
    private let continuation: AsyncStream<SSHExecStreamChunk>.Continuation
    private var didFinish = false

    init(script: String, continuation: AsyncStream<SSHExecStreamChunk>.Continuation) {
        self.scriptData = Data(script.utf8)
        self.continuation = continuation
    }

    func handlerAdded(context: ChannelHandlerContext) {
        context.channel.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).whenFailure { [weak self] error in
            self?.emitError(error.localizedDescription)
        }
    }

    func channelActive(context: ChannelHandlerContext) {
        let execRequest = SSHChannelRequestEvent.ExecRequest(command: "sh -s", wantReply: true)
        let loopBoundContext = NIOLoopBound(context, eventLoop: context.eventLoop)
        let scriptBytes = self.scriptData

        context.triggerUserOutboundEvent(execRequest).whenComplete { [weak self] result in
            let ctx = loopBoundContext.value
            let handler = self
            switch result {
            case .success:
                var buffer = ctx.channel.allocator.buffer(capacity: scriptBytes.count)
                buffer.writeBytes(scriptBytes)
                let payload = SSHChannelData(type: .channel, data: .byteBuffer(buffer))
                ctx.writeAndFlush(NIOAny(payload)).whenComplete { writeResult in
                    let writeCtx = loopBoundContext.value
                    switch writeResult {
                    case .success:
                        // Half-close outbound stdin so `sh -s` receives EOF and runs continuously.
                        writeCtx.close(mode: .output, promise: nil)
                    case .failure(let error):
                        handler?.emitError("写入采集脚本失败：\(error.localizedDescription)")
                        writeCtx.close(promise: nil)
                    }
                }
            case .failure(let error):
                handler?.emitError("启动远端采集脚本失败：\(error.localizedDescription)")
                ctx.close(promise: nil)
            }
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let channelData = unwrapInboundIn(data)
        guard case .byteBuffer(let buffer) = channelData.data,
              buffer.readableBytes > 0 else {
            return
        }

        switch channelData.type {
        case .channel:
            let payload: Data = buffer.withUnsafeReadableBytes { raw in
                guard let base = raw.baseAddress else { return Data() }
                return Data(bytes: base, count: raw.count)
            }
            if !payload.isEmpty {
                continuation.yield(.stdout(payload))
            }
        case .stdErr:
            let text: String = buffer.withUnsafeReadableBytes { raw in
                String(decoding: raw.bindMemory(to: UInt8.self), as: UTF8.self)
            }
            if !text.isEmpty {
                continuation.yield(.stderr(text))
            }
        default:
            break
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let exitEvent = event as? SSHChannelRequestEvent.ExitStatus {
            continuation.yield(.exitStatus(Int32(exitEvent.exitStatus)))
        } else {
            context.fireUserInboundEventTriggered(event)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        emitError(error.localizedDescription)
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        finishIfNeeded()
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        finishIfNeeded()
    }

    private func emitError(_ message: String) {
        guard !didFinish else { return }
        continuation.yield(.error(message))
    }

    private func finishIfNeeded() {
        guard !didFinish else { return }
        didFinish = true
        continuation.yield(.closed)
        continuation.finish()
    }
}

/// Captures top-level parent channel errors on the SSH transport connection.
final class SSHParentChannelErrorHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = Any

    private let onError: @Sendable (Error) -> Void

    init(onError: @escaping @Sendable (Error) -> Void) {
        self.onError = onError
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        onError(error)
        context.close(promise: nil)
    }
}
