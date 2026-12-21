import SwiftUI
import UniformTypeIdentifiers

@MainActor final class Session: ObservableObject {
    @Published var clip: Clip?
    @Published var frame: (CGImage, CGImage)?
    @Published var position = 0.0
    @Published var detail = Detail.accurate
    @Published var format = Format.proRes
    @Published var loading = false
    @Published var previewing = false
    @Published var error: String?
    @Published var completed: URL?
    @Published var rendering = false
    @Published var cancelling = false
    @Published var fraction = 0.0
    @Published var remaining = ""
    @Published var isSample = false
    private var inspection: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var job: Task<Void, Never>?

    func choose() {
        guard !rendering else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        panel.prompt = "Open"
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func reset() {
        guard !rendering else { return }
        inspection?.cancel()
        previewTask?.cancel()
        clip = nil
        frame = nil
        completed = nil
        position = 0
        previewing = false
        loading = false
    }

    func open(_ url: URL) {
        guard url.isFileURL, !rendering else { return }
        reset()
        loading = true
        inspection = Task {
            do {
                let movie = try await Clip.inspect(url)
                try Task.checkCancellation()
                clip = movie
                position = min(1, movie.seconds * 0.1)
                preview()
            } catch {
                if Task.isCancelled { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }

    func preview() {
        previewTask?.cancel()
        guard let clip, !rendering else { return }
        previewing = true
        previewTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(130))
                let images = try await Matte.preview(clip, at: position, detail: detail)
                try Task.checkCancellation()
                frame = images
            } catch {
                if Task.isCancelled { return }
                self.error = "Preview failed. " + error.localizedDescription
            }
            previewing = false
        }
    }

    func save(sample: Bool) {
        guard let clip, !rendering else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.quickTimeMovie]
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        let base = clip.url.deletingPathExtension().lastPathComponent
        let suffix = sample ? "sample" : "cutout"
        panel.nameFieldStringValue = "\(base)-\(suffix).mov"
        panel.message = "Choose a new filename. Existing files are protected."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let export = Export(clip: clip, format: format, detail: detail, sample: sample, destination: url)
        if let free = availableSpace(in: url.deletingLastPathComponent()) {
            let estimate = clip.estimate(seconds: export.duration.seconds)
            if format == .proRes && estimate > free {
                let alert = NSAlert()
                alert.messageText = "This export may not fit"
                alert.informativeText = "ProRes could use about \(bytesText(estimate)) or more. This drive has \(bytesText(free)) free. Choose another drive or switch to HEVC for a smaller file."
                alert.addButton(withTitle: "Go Back")
                alert.addButton(withTitle: "Export Anyway")
                if alert.runModal() != .alertSecondButtonReturn { return }
            }
        }
        previewTask?.cancel()
        previewing = false
        completed = nil
        rendering = true
        fraction = 0
        remaining = ""
        isSample = sample
        let started = ProcessInfo.processInfo.systemUptime
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                             reason: "Rendering a transparent movie")
        let close = NSApp.mainWindow?.standardWindowButton(.closeButton)
        close?.isEnabled = false
        job = Task {
            defer {
                ProcessInfo.processInfo.endActivity(activity)
                close?.isEnabled = true
                rendering = false
                cancelling = false
                job = nil
                if frame == nil { preview() }
            }
            do {
                try await export.run { [weak self] value in
                    DispatchQueue.main.async {
                        guard let self, self.rendering else { return }
                        self.fraction = value
                        let elapsed = ProcessInfo.processInfo.systemUptime - started
                        if value > 0, elapsed > 2 {
                            self.remaining = timestamp(elapsed * (1 - value) / value) + " left"
                        }
                    }
                }
                completed = url
            } catch is CancellationError {
                // Keeping the selected clip makes it easy to change formats and retry.
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func cancel() {
        cancelling = true
        job?.cancel()
    }
}
