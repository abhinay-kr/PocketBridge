import AppKit
import CoreImage.CIFilterBuiltins
import PocketBridgeCore
import SwiftUI

struct MenuBarPopoverView: View {
    let appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "arrow.left.arrow.right.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("PocketBridge")
                        .font(.headline)
                    Text(appState.statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if let errorMessage = appState.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Button {
                appState.beginPairing()
                openWindow(id: "pair")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Pair New Device…", systemImage: "qrcode")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(appState.listeningAddress == nil)

            VStack(alignment: .leading, spacing: 6) {
                Text("Paired Devices")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if appState.trustedDevices.isEmpty {
                    Text("No devices paired yet.")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .padding(.vertical, 4)
                } else {
                    ForEach(appState.trustedDevices) { device in
                        HStack {
                            Image(systemName: device.platform == .android ? "smartphone" : "laptopcomputer")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(device.name)
                                    .font(.callout)
                                Text(device.lastKnownHost ?? "Local network")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Remove") {
                                appState.removeTrustedDevice(device)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.red)
                            .font(.caption)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            Divider()

            HStack {
                Text(appState.deviceName)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Quit") {
                    Task {
                        await appState.shutdown()
                        NSApp.terminate(nil)
                    }
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}

struct PairingWindowView: View {
    let appState: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            switch appState.pairingState {
            case .idle:
                Text("Ready to pair a new Android device.")
                    .foregroundStyle(.secondary)
                Button("Start Pairing") {
                    appState.beginPairing()
                }
                .buttonStyle(.borderedProminent)

            case .showingQR(let payload, let uri, let secondsRemaining):
                Text("Scan with PocketBridge on Android")
                    .font(.headline)

                if let image = QRCodeImageBuilder.makeImage(from: uri) {
                    Image(nsImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 220, height: 220)
                        .padding(12)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }

                VStack(spacing: 4) {
                    Text(payload.n)
                        .font(.subheadline.weight(.medium))
                    Text("\(payload.addrs.first ?? "127.0.0.1"):\(payload.port) • Expires in \(secondsRemaining)s")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Button("Copy Pairing Link") {
                        appState.copyPairingLink(uri)
                    }
                    Button("Regenerate") {
                        appState.beginPairing()
                    }
                    Button("Cancel") {
                        appState.cancelPairing()
                        dismiss()
                    }
                }

            case .awaitingApproval(let requestId, let name, _, let formattedSAS):
                Image(systemName: "checkmark.shield")
                    .font(.largeTitle)
                    .foregroundStyle(.blue)
                Text("Allow \(name) to pair?")
                    .font(.headline)
                Text("Confirm this code matches your phone:")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(formattedSAS)
                    .font(.system(size: 36, weight: .bold, design: .monospaced))
                    .padding(.vertical, 4)

                HStack(spacing: 12) {
                    Button("Reject") {
                        appState.rejectPairing(requestId: requestId)
                    }
                    Button("Approve") {
                        appState.approvePairing(requestId: requestId)
                    }
                    .buttonStyle(.borderedProminent)
                }

            case .approved(let deviceName):
                Image(systemName: "checkmark.circle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.green)
                Text("Paired with \(deviceName)")
                    .font(.headline)
                Button("Done") {
                    appState.cancelPairing()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)

            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.orange)
                Text(message)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Try Again") {
                        appState.beginPairing()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Close") {
                        appState.cancelPairing()
                        dismiss()
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 360, height: 420)
        .onAppear {
            if case .idle = appState.pairingState {
                appState.beginPairing()
            }
        }
    }
}

enum QRCodeImageBuilder {
    static func makeImage(from text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let transformed = outputImage.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let rep = NSCIImageRep(ciImage: transformed)
        let nsImage = NSImage(size: rep.size)
        nsImage.addRepresentation(rep)
        return nsImage
    }
}
