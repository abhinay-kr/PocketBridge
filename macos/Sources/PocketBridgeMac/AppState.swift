import AppKit
import Foundation
import Observation
import PocketBridgeCore

enum PairingUIState: Equatable {
    case idle
    case showingQR(payload: QRPairingPayload, uri: String, secondsRemaining: Int)
    case awaitingApproval(requestId: String, name: String, platform: DevicePlatform, formattedSAS: String)
    case approved(deviceName: String)
    case failed(String)
}

@MainActor
@Observable
final class AppState {
    var statusText: String = "Starting…"
    var listeningAddress: String?
    var deviceName: String = PreferencesStore.defaultDisplayName()
    var trustedDevices: [TrustedDevice] = []
    var pairingState: PairingUIState = .idle
    var errorMessage: String?

    private var node: PocketBridgeNode?
    private var eventTask: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?
    private var wakeObserver: (any NSObjectProtocol)?

    func start() {
        guard node == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.handleWake()
            }
        }

        Task {
            do {
                let dataDir = AppPaths.dataDirectory()
                let createdNode = try await PocketBridgeNode.makePersistent(
                    identityStore: KeychainIdentityStore(),
                    directory: dataDir,
                    bindHost: "0.0.0.0",
                    enableBonjour: true
                )
                let port = try await createdNode.start()
                let prefs = await createdNode.preferencesStore.preferences()
                let addrs = await createdNode.advertisedAddresses()
                let devices = await createdNode.trustedStore.allDevices()

                self.node = createdNode
                self.deviceName = prefs.displayName
                self.trustedDevices = devices
                let primaryIP = addrs.first ?? "127.0.0.1"
                self.listeningAddress = "\(primaryIP):\(port)"
                self.statusText = "Listening on \(primaryIP):\(port)"
                self.errorMessage = nil

                let stream = await createdNode.pairingManager.events()
                self.eventTask = Task {
                    for await event in stream {
                        self.handle(event)
                    }
                }
            } catch {
                self.statusText = "Failed to start"
                self.errorMessage = String(describing: error)
            }
        }
    }

    func shutdown() async {
        countdownTask?.cancel()
        eventTask?.cancel()
        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            wakeObserver = nil
        }
        await node?.stop()
        node = nil
    }

    func beginPairing() {
        guard let node else { return }
        countdownTask?.cancel()
        Task {
            do {
                let payload = try await node.startPairingSession()
                let uri = try payload.pairingURI()
                self.pairingState = .showingQR(
                    payload: payload,
                    uri: uri,
                    secondsRemaining: Int(PocketBridgeConstants.pairingTTLSeconds)
                )
                self.startCountdown(expiresAt: Date(timeIntervalSince1970: TimeInterval(payload.exp)), payload: payload, uri: uri)
            } catch {
                self.pairingState = .failed("Could not start pairing session: \(error)")
            }
        }
    }

    func cancelPairing() {
        countdownTask?.cancel()
        let currentNode = node
        pairingState = .idle
        Task {
            await currentNode?.pairingManager.cancelActiveSession()
        }
    }

    func approvePairing(requestId: String) {
        guard let node else { return }
        Task {
            do {
                let device = try await node.pairingManager.approve(requestId: requestId)
                await refreshTrustedDevices()
                self.pairingState = .approved(deviceName: device.name)
            } catch {
                self.pairingState = .failed("Approval failed: \(error)")
            }
        }
    }

    func rejectPairing(requestId: String) {
        guard let node else { return }
        Task {
            try? await node.pairingManager.reject(requestId: requestId)
            self.pairingState = .idle
        }
    }

    func removeTrustedDevice(_ device: TrustedDevice) {
        guard let node else { return }
        Task {
            _ = try? await node.trustedStore.remove(deviceId: device.deviceId)
            await refreshTrustedDevices()
        }
    }

    func copyPairingLink(_ uri: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(uri, forType: .string)
    }

    func refreshTrustedDevices() async {
        guard let node else { return }
        trustedDevices = await node.trustedStore.allDevices()
    }

    private func handleWake() async {
        guard let node else { return }
        try? await node.reregisterBonjour()
        if let port = await node.currentPort() {
            let addrs = await node.advertisedAddresses()
            let primaryIP = addrs.first ?? "127.0.0.1"
            listeningAddress = "\(primaryIP):\(port)"
            statusText = "Listening on \(primaryIP):\(port)"
        }
    }

    private func handle(_ event: PairingEvent) {
        switch event {
        case .sessionStarted:
            break
        case .claimed(let requestId, let name, let platform, let sas):
            countdownTask?.cancel()
            pairingState = .awaitingApproval(
                requestId: requestId,
                name: name,
                platform: platform,
                formattedSAS: SASCalculator.format(sas)
            )
            NSApp.activate(ignoringOtherApps: true)
        case .approved(let device):
            countdownTask?.cancel()
            pairingState = .approved(deviceName: device.name)
            Task { await refreshTrustedDevices() }
        case .rejected:
            countdownTask?.cancel()
            pairingState = .idle
        case .expired:
            countdownTask?.cancel()
            if case .approved = pairingState { return }
            pairingState = .failed("Pairing session expired.")
        case .cancelled:
            countdownTask?.cancel()
            pairingState = .idle
        }
    }

    private func startCountdown(expiresAt: Date, payload: QRPairingPayload, uri: String) {
        countdownTask = Task { [weak self] in
            while !Task.isCancelled {
                let remaining = max(0, Int(ceil(expiresAt.timeIntervalSinceNow)))
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    if case .showingQR = self.pairingState {
                        if remaining == 0 {
                            self.pairingState = .failed("Pairing QR expired.")
                        } else {
                            self.pairingState = .showingQR(payload: payload, uri: uri, secondsRemaining: remaining)
                        }
                    }
                }
                if remaining == 0 { break }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
