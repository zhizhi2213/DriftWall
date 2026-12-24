import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Renders a sharp, high-contrast QR code image for Steam Guard mobile scanning.
struct SteamQRCodeView: View {
    let url: String

    private static let context = CIContext()

    var body: some View {
        if let image = Self.renderQRCode(from: url) {
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .padding(12)
                .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            ProgressView()
        }
    }

    private static func renderQRCode(from text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}

/// Modal sheet for signing in to Steam via QR code (no password, no Steam client, no Wine).
struct SteamSignInSheet: View {
    @Environment(WorkshopDownloadService.self) private var downloader
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text("Sign in to Steam")
                .font(.headline)

            Text("Scan with the Steam mobile app (Steam Guard → Scan a QR code) to download Workshop wallpapers directly. Your Steam account must own Wallpaper Engine.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            qrContent
                .frame(width: 210, height: 210)

            statusText
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack {
                if case .failed = downloader.session.qr {
                    Button("Show New Code") {
                        downloader.session.beginQRSignIn()
                    }
                    .buttonStyle(.borderedProminent)
                }
                Spacer()
                Button("Cancel", role: .cancel) {
                    downloader.dismissSignIn()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 360)
        .onAppear {
            if !downloader.isSignedIn, downloader.session.qr == .idle {
                downloader.session.beginQRSignIn()
            }
        }
        .onDisappear {
            if !downloader.isSignedIn {
                downloader.session.cancelQRSignIn()
            }
        }
    }

    @ViewBuilder
    private var qrContent: some View {
        switch downloader.session.qr {
        case .idle, .starting:
            VStack(spacing: 10) {
                ProgressView()
                Text("Requesting QR code…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.quinary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        case let .waiting(url, _):
            SteamQRCodeView(url: url)
        case .failed:
            VStack(spacing: 8) {
                Image(systemName: "qrcode")
                    .font(.system(size: 36))
                    .foregroundStyle(.tertiary)
                Text("QR code unavailable")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.quinary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    @ViewBuilder
    private var statusText: some View {
        switch downloader.session.qr {
        case .idle, .starting:
            Text("Connecting to Steam…")
        case let .waiting(_, scanned):
            if scanned {
                Label("Scanned — approve sign-in on your phone", systemImage: "checkmark.circle")
                    .foregroundStyle(.tint)
            } else {
                Text("Waiting for scan…")
            }
        case let .failed(reason):
            switch reason {
            case .expired:
                Text("The QR code expired or was cancelled.")
                    .foregroundStyle(.orange)
            case .unreachable:
                Text("Could not reach Steam. Check your connection or proxy.")
                    .foregroundStyle(.red)
            case .failed:
                Text("Steam sign-in failed. Try requesting a new code.")
                    .foregroundStyle(.red)
            }
        }
    }
}

/// Settings section for managing Steam QR sign-in and optional shared Scene assets.
struct SteamAccountSettingsSection: View {
    @Bindable var downloader: WorkshopDownloadService

    var body: some View {
        Section("Steam Workshop") {
            if downloader.isSignedIn {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Signed in to Steam")
                        if let name = downloader.accountName, !name.isEmpty {
                            Text(verbatim: name)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Sign Out", role: .destructive) {
                        downloader.signOut()
                    }
                }
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Steam Account")
                        Text("Scan a QR code with Steam Guard to download Workshop wallpapers directly.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Sign in with QR…") {
                        downloader.presentSignIn()
                    }
                }
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Shared Scene Assets")
                    if downloader.isDownloadingAssets {
                        ProgressView(value: downloader.assetsProgress)
                            .progressViewStyle(.linear)
                    } else if let error = downloader.assetsError {
                        Text(verbatim: error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else if downloader.hasSceneAssets {
                        Text("Installed — Scene wallpapers can be converted into native videos.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Optional. Required only for converting Scene wallpapers (Video wallpapers work without this).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if downloader.isDownloadingAssets {
                    Button("Cancel") {
                        downloader.cancelAssetsDownload()
                    }
                } else {
                    Button(downloader.hasSceneAssets ? "Redownload" : "Download") {
                        downloader.downloadSceneAssets()
                    }
                }
            }
        }
        .sheet(isPresented: $downloader.isSignInSheetPresented) {
            SteamSignInSheet()
                .environment(downloader)
        }
    }
}
