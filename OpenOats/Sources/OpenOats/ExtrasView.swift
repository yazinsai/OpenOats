import AppKit
import SwiftUI

/// OpenOats Extras, a separate free menu bar app: what it adds, and a one-click install.
/// The menu row opens it here only while Extras isn't installed.
struct ExtrasView: View {
    static let windowID = "extras"
    static var installed: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.yazinsai.openoats-extras") }
    private static let zip = URL(string: "https://github.com/yazinsai/openoats-extras/releases/latest/download/OpenOats-Extras.zip")!
    private static let releases = URL(string: "https://github.com/yazinsai/openoats-extras/releases/latest")!

    private enum Phase: Equatable { case ready, downloading(Double), installing, installed(URL), failed(String) }

    private struct Item {
        let name, symbol, line, needs: String
        let tint: Color
    }

    private static let items = [
        Item(name: "Screenshots", symbol: "camera.viewfinder",
             line: "Saves each new slide and shared screen, with its text, for AI agents to read.",
             needs: "macOS 14 · Screen Recording permission", tint: Color(nsColor: .systemBlue)),
        Item(name: "Call Assistant", symbol: "text.bubble",
             line: "Paste a brief, and Claude keeps up to 3 live cue cards, a checklist and an agenda clock.",
             needs: "macOS 26 · a Claude API key", tint: Color(nsColor: .systemPurple)),
        Item(name: "Teleprompter", symbol: "text.viewfinder",
             line: "Your script scrolls under your camera and keeps your place. Hidden from screen share.",
             needs: "macOS 26 · a Claude API key is optional", tint: Color(nsColor: .systemTeal)),
    ]

    @State private var phase = Phase.ready
    @State private var appeared = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.s2) {
                ForEach([false, true], id: \.self) { plus in
                    OatMark(size: 44, plus: plus)
                        // An edge, so the black tiles hold their shape on the dark canvas.
                        .overlay(RoundedRectangle(cornerRadius: 44 * 0.225, style: .continuous).strokeBorder(.white.opacity(0.15)))
                        .offset(x: plus && !appeared && !Theme.reduceMotion ? -52 : 0)
                }
            }
            .padding(.bottom, Theme.s4)
            Text("OpenOats Extras").font(Theme.title).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            Text("Optional add-ons that run beside OpenOats and start and stop with your recordings. Everything stays off until you turn it on.")
                .font(Theme.ui).foregroundStyle(Theme.ink2).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .padding(.top, Theme.s2).padding(.bottom, Theme.s5)
            VStack(spacing: Theme.s2) {
                ForEach(Array(Self.items.enumerated()), id: \.offset) { n, item in card(item, n) }
            }
            footer.padding(.top, Theme.s5)
        }
        .padding([.horizontal, .bottom], Theme.s6).padding(.top, Theme.s3)
        .frame(width: 520)
        .background(Theme.canvas.ignoresSafeArea())
        .animation(Theme.gentle, value: phase)
        .onAppear {
            if let app = Self.installed { phase = .installed(app) }
            withAnimation(Theme.gentle) { appeared = true }
        }
    }

    private func card(_ item: Item, _ n: Int) -> some View {
        HStack(spacing: Theme.s3) {
            Image(systemName: item.symbol)
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(item.tint.gradient, in: RoundedRectangle(cornerRadius: Theme.r2, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(Theme.uiStrong).foregroundStyle(Theme.ink)
                Text(item.line).font(Theme.meta).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                Text(item.needs).font(Theme.caption).foregroundStyle(Theme.ink3).padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.s3)
        .background(RoundedRectangle(cornerRadius: Theme.r3, style: .continuous).fill(Theme.sidebar))
        .overlay(RoundedRectangle(cornerRadius: Theme.r3, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .accessibilityElement(children: .combine)
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared || Theme.reduceMotion ? 0 : 8)
        .animation(Theme.gentle.delay(0.08 + 0.06 * Double(n)), value: appeared)
    }

    private var footer: some View {
        HStack(spacing: Theme.s3) {
            switch phase {
            case .ready:
                Text("Free. Installs to your Applications folder.").font(Theme.meta).foregroundStyle(Theme.ink3)
            case .downloading(let done):
                ProgressView(value: done).progressViewStyle(.linear).tint(Theme.accent).frame(maxWidth: 180)
                Text("Downloading…").font(Theme.meta).foregroundStyle(Theme.ink2)
            case .installing:
                ProgressView().progressViewStyle(.linear).tint(Theme.accent).frame(maxWidth: 180)
                Text("Installing…").font(Theme.meta).foregroundStyle(Theme.ink2)
            case .installed:
                Label("Installed", systemImage: "checkmark.circle.fill").font(Theme.meta.weight(.medium)).foregroundStyle(Theme.accent)
            case .failed(let why):
                VStack(alignment: .leading, spacing: 2) {
                    Text(why).font(Theme.meta).foregroundStyle(Theme.attention).fixedSize(horizontal: false, vertical: true)
                    Link("Download from GitHub", destination: Self.releases).font(Theme.meta.weight(.medium)).foregroundStyle(Theme.accent)
                }
            }
            Spacer(minLength: Theme.s2)
            Button {
                if case .installed(let app) = phase { open(app) } else { Task { await install() } }
            } label: {
                if case .installed = phase { Text("Open OpenOats Extras") } else { Text("Install OpenOats Extras") }
            }
            .buttonStyle(PillButtonStyle())
            .fixedSize()
            .keyboardShortcut(.defaultAction)
            .disabled(busy)
        }
        .frame(minHeight: 36)
        .transition(.opacity)
    }

    private var busy: Bool {
        switch phase {
        case .downloading, .installing: true
        default: false
        }
    }

    private func open(_ app: URL) {
        NSWorkspace.shared.openApplication(at: app, configuration: .init())
    }

    /// Downloads the release zip, unpacks it into /Applications (~/Applications when that isn't writable), then launches it.
    private func install() async {
        phase = .downloading(0)
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appending(path: "OpenOats-Extras-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: work) }
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            let zip = try await download(to: work.appending(path: "OpenOats-Extras.zip"))
            phase = .installing
            try await ditto(["-x", "-k", zip.path, work.path])
            let app = work.appending(path: "OpenOats Extras.app")
            guard fm.fileExists(atPath: app.path) else { throw Failure("The download didn't contain OpenOats Extras.") }
            var folder = URL(filePath: "/Applications")
            if !fm.isWritableFile(atPath: folder.path) {
                folder = fm.homeDirectoryForCurrentUser.appending(path: "Applications")
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            let target = folder.appending(path: app.lastPathComponent)
            // Replace, not merge: files left from an older copy break its code signature.
            if fm.fileExists(atPath: target.path) { try fm.trashItem(at: target, resultingItemURL: nil) }
            try fm.moveItem(at: app, to: target)
            phase = .installed(target)
            open(target)
        } catch {
            phase = .failed("Couldn't install. \(error.localizedDescription)")
        }
    }

    private func download(to file: URL) async throws -> URL {
        var observation: NSKeyValueObservation?
        defer { observation?.invalidate() }
        return try await withCheckedThrowingContinuation { done in
            let task = URLSession.shared.downloadTask(with: Self.zip) { url, response, error in
                guard let url else { return done.resume(throwing: error ?? Failure("The download didn't finish.")) }
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    return done.resume(throwing: Failure("The download isn't available right now."))
                }
                // The system deletes `url` when this handler returns.
                do { try FileManager.default.moveItem(at: url, to: file); done.resume(returning: file) } catch { done.resume(throwing: error) }
            }
            observation = task.progress.observe(\.fractionCompleted) { progress, _ in
                let fraction = progress.fractionCompleted
                Task { @MainActor in if case .downloading = phase { phase = .downloading(fraction) } }
            }
            task.resume()
        }
    }

    private func ditto(_ arguments: [String]) async throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/ditto")
        process.arguments = arguments
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            process.terminationHandler = { process in
                process.terminationStatus == 0 ? done.resume() : done.resume(throwing: Failure("The download couldn't be unpacked."))
            }
            do { try process.run() } catch { done.resume(throwing: error) }
        }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
