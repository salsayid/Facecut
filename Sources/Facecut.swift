import SwiftUI
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static let session = Session()
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if Self.session.rendering {
            NSSound.beep()
            return .terminateCancel
        }
        return .terminateNow
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main struct Facecut: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject var model = AppDelegate.session
    var body: some Scene {
        Window("Facecut", id: "main") {
            Workspace(model: model)
                .frame(minWidth: 660, minHeight: 516)
        }
        .defaultSize(width: 760, height: 570)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Video…") { model.choose() }.keyboardShortcut("o")
                    .disabled(model.rendering)
                Button("Export Movie…") { model.save(sample: false) }.keyboardShortcut("e")
                    .disabled(model.clip == nil || model.rendering)
            }
        }
    }
}

struct Checkerboard: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.78)))
            var path = Path()
            for y in stride(from: 0, to: Int(size.height), by: 14) {
                for x in stride(from: y % 28 == 0 ? 0 : 14, to: Int(size.width), by: 28) {
                    path.addRect(CGRect(x: x, y: y, width: 14, height: 14))
                }
            }
            ctx.fill(path, with: .color(Color(white: 0.88)))
        }
    }
}

private enum Backdrop: String, CaseIterable {
    case grid = "Transparent", black = "Black", white = "White", original = "Original"
}

struct Workspace: View {
    @ObservedObject var model: Session
    @State private var targeted = false
    @State private var backdrop = Backdrop.grid

    var body: some View {
        Group {
            if let clip = model.clip {
                editor(clip)
            } else {
                empty
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay {
            if targeted && !model.rendering {
                RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor, lineWidth: 3).padding(6)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.isFileURL, !model.rendering else { return false }
            model.open(url)
            return true
        } isTargeted: { targeted = $0 }
        .alert("Facecut", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }

    private var empty: some View {
        VStack(spacing: 0) {
            Spacer()
            if model.loading {
                ProgressView("Opening recording…")
                Button("Cancel") { model.reset() }.padding(.top, 12)
            } else {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 108, height: 108).padding(.bottom, 14)
                Text("Drop a facecam video here")
                    .font(.system(size: 25, weight: .semibold)).tracking(-0.55)
                Text("Keep the person and make the background transparent.")
                    .font(.system(size: 14)).foregroundStyle(.secondary).padding(.top, 7)
                Button("Choose Video…") { model.choose() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .keyboardShortcut(.defaultAction).padding(.top, 24)
            }
            Spacer()
            Label("MOV or MP4   ·   Processed on this Mac", systemImage: "lock")
                .font(.callout).foregroundStyle(.secondary).padding(.bottom, 22)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func editor(_ clip: Clip) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(clip.url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                    let rate = clip.fps.formatted(.number.precision(.fractionLength(0...2)))
                    let audio = clip.audioCount > 0 ? "Audio included" : "No audio"
                    Text("\(clip.dimensions)   ·   \(rate) fps   ·   \(bytesText(clip.fileSize))   ·   \(audio)")
                        .foregroundStyle(.secondary).font(.callout)
                }
                Spacer()
                Button("Change Video…") { model.choose() }.disabled(model.rendering)
                Button { model.reset() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove video").disabled(model.rendering)
            }.padding(.horizontal, 20).padding(.vertical, 13)
            ZStack {
                Color(white: 0.105)
                if let frame = model.frame {
                    let image = backdrop == .original ? frame.0 : frame.1
                    Image(decorative: image, scale: 1)
                        .resizable().scaledToFit()
                        .background {
                            switch backdrop {
                            case .grid: Checkerboard()
                            case .white: Color.white
                            default: Color.black
                            }
                        }
                }
                if model.previewing {
                    ProgressView().controlSize(.small).padding(10).background(.regularMaterial, in: Circle())
                }
            }
            HStack(spacing: 12) {
                Text(timestamp(model.position)).monospacedDigit()
                Slider(value: $model.position, in: 0...clip.seconds)
                    .accessibilityLabel("Preview time").controlSize(.small)
                    .onChange(of: model.position) { _, _ in model.preview() }
                Text(timestamp(clip.seconds)).monospacedDigit().foregroundStyle(.secondary)
                Picker("Preview", selection: $backdrop) {
                    ForEach(Backdrop.allCases, id: \.self) { Text($0.rawValue) }
                }.labelsHidden().fixedSize().help("Preview background only. Exports are always transparent.")
            }.padding(.horizontal, 20).padding(.vertical, 11).disabled(model.rendering)
            Divider()
            if model.rendering {
                VStack(spacing: 8) {
                    HStack {
                        Text(model.cancelling ? "Cancelling…" : (model.isSample ? "Exporting sample" : "Removing background"))
                        Spacer()
                        Text(model.remaining).foregroundStyle(.secondary)
                        Text("\(Int(model.fraction * 100))%").monospacedDigit()
                        Button("Cancel") { model.cancel() }.disabled(model.cancelling)
                    }
                    ProgressView(value: model.fraction)
                }.padding(20)
            } else if let file = model.completed {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
                    VStack(alignment: .leading) {
                        Text(model.isSample ? "Sample ready" : "Export complete").font(.headline)
                        Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(model.isSample ? "Back to Export" : "Done") { model.completed = nil }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                        .buttonStyle(.borderedProminent)
                }.padding(20)
            } else {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Picker("Quality", selection: $model.detail) {
                                ForEach(Detail.allCases, id: \.self) { Text($0.rawValue) }
                            }.labelsHidden().fixedSize().onChange(of: model.detail) { _, _ in model.preview() }
                            Picker("Format", selection: $model.format) {
                                ForEach(Format.allCases, id: \.self) { Text($0.rawValue) }
                            }.labelsHidden().fixedSize()
                        }
                        Text(model.format == .proRes ? "Transparent MOV  ·  ~\(bytesText(clip.estimate(seconds: clip.seconds))) before alpha" : "Transparent MOV  ·  Smaller file, check editor support")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("5s Sample…") { model.save(sample: true) }
                        .help("Export the first five seconds to test in your editor")
                    Button("Export…") { model.save(sample: false) }
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).controlSize(.large)
                }.padding(.horizontal, 20).padding(.vertical, 15)
            }
        }
    }
}
