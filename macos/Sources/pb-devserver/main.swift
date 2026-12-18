import Dispatch
import Foundation
import PocketBridgeCore

private struct Options {
    var host: String = "0.0.0.0"
    var autoApprove: Bool = false
    var enableBonjour: Bool = true
}

private func parseOptions() -> Options {
    var opts = Options()
    let args = Array(CommandLine.arguments.dropFirst())
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--host":
            if i + 1 < args.count {
                opts.host = args[i + 1]
                i += 1
            }
        case "--auto-approve":
            opts.autoApprove = true
        case "--no-bonjour":
            opts.enableBonjour = false
        default:
            break
        }
        i += 1
    }
    return opts
}

private func printFlushed(_ line: String) {
    print(line)
    fflush(stdout)
}

private func waitForTerminationSignal() async {
    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let queue = DispatchQueue(label: "com.pocketbridge.devserver.signals")
        let sigInt = DispatchSource.makeSignalSource(signal: SIGINT, queue: queue)
        let sigTerm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
        let once = SignalOnce()
        sigInt.setEventHandler {
            if once.fire() {
                sigInt.cancel()
                sigTerm.cancel()
                continuation.resume()
            }
        }
        sigTerm.setEventHandler {
            if once.fire() {
                sigInt.cancel()
                sigTerm.cancel()
                continuation.resume()
            }
        }
        sigInt.resume()
        sigTerm.resume()
    }
}

private final class SignalOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func fire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if fired { return false }
        fired = true
        return true
    }
}

@main
struct PBDevServerMain {
    static func main() async {
        do {
            let options = parseOptions()
            let dataDir = AppPaths.dataDirectory()
            let node = try await PocketBridgeNode.makePersistent(
                identityStore: FileIdentityStore(directory: dataDir),
                directory: dataDir,
                bindHost: options.host,
                enableBonjour: options.enableBonjour
            )

            let port = try await node.start()
            let events = await node.pairingManager.events()

            let eventTask = Task {
                for await event in events {
                    switch event {
                    case .claimed(let requestId, let name, let platform, let sas):
                        printFlushed("CLAIMED=\(requestId) NAME=\(name) PLATFORM=\(platform.rawValue)")
                        printFlushed("SAS=\(sas)")
                        if options.autoApprove {
                            do {
                                let trusted = try await node.pairingManager.approve(requestId: requestId)
                                printFlushed("APPROVED=\(trusted.deviceId)")
                            } catch {
                                printFlushed("APPROVE_ERROR=\(error)")
                            }
                        }
                    case .approved(let device):
                        if !options.autoApprove {
                            printFlushed("APPROVED=\(device.deviceId)")
                        }
                    case .rejected(let requestId):
                        printFlushed("REJECTED=\(requestId)")
                    case .expired:
                        printFlushed("EXPIRED")
                    case .cancelled(let requestId):
                        printFlushed("CANCELLED=\(requestId)")
                    case .sessionStarted:
                        break
                    }
                }
            }

            let payload = try await node.startPairingSession()
            let uri = try payload.pairingURI()
            let identity = await node.identity
            let shortId = String(identity.deviceIdString.prefix(8))
            printFlushed("INSTANCE=PB-\(shortId)")
            printFlushed("PORT=\(port)")
            printFlushed("SERVER_FP=\(identity.fingerprint)")
            printFlushed("PAIRING_URI=\(uri)")

            await waitForTerminationSignal()
            eventTask.cancel()
            await node.stop()
        } catch {
            fputs("pb-devserver fatal error: \(error)\n", stderr)
            exit(1)
        }
    }
}
