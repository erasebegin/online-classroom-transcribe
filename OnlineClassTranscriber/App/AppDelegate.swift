import AppKit
import SwiftUI
import Combine
import os

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let log = Logger(subsystem: "com.onlineclasstranscriber.app", category: "ui")
    private var statusItem: NSStatusItem!
    private var statusMenu: NSMenu!
    private var toggleMenuItem: NSMenuItem?
    private var controller: RecordingController!
    private var floatingPanel: NSPanel?
    private var settingsWindow: NSWindow?
    private var clipWindow: NSWindow?
    private let clipModel = ClipPopupModel()
    private var clipCleanupTimer: Timer?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = RecordingController()
        setupStatusItem()
        setupFloatingPanel()
        controller.pruneClips()
        clipCleanupTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            self?.controller.pruneClips()
        }

        controller.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusItem()
                self?.resizeFloatingPanel()
                let panel = self?.floatingPanel
                panel?.orderFrontRegardless()
                if let self {
                    self.log.info("state=\(String(describing: self.controller.state)) panelVisible=\(panel?.isVisible ?? false)")
                }
            }
            .store(in: &cancellables)

        controller.$latestClip
            .receive(on: RunLoop.main)
            .compactMap { $0 }
            .sink { [weak self] clip in
                self?.showClip(clip)
            }
            .store(in: &cancellables)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if controller.isRecording {
            controller.stop()
        }
    }

    // MARK: - Status item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = Self.icon(isRecording: false)
            button.image?.isTemplate = true
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusMenu = buildStatusMenu()
    }

    private func buildStatusMenu() -> NSMenu {
        let menu = NSMenu()

        let toggle = NSMenuItem(title: "Start Recording", action: #selector(toggleRecording), keyEquivalent: "")
        toggle.target = self
        menu.addItem(toggle)
        toggleMenuItem = toggle

        menu.addItem(NSMenuItem.separator())

        let widget = NSMenuItem(title: "Show/Hide Widget", action: #selector(toggleWidget), keyEquivalent: "")
        widget.target = self
        menu.addItem(widget)

        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        menu.addItem(NSMenuItem.separator())

        let quit = NSMenuItem(title: "Quit Online Class Transcriber", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)

        return menu
    }

    @objc private func statusItemClicked() {
        guard let event = NSApp.currentEvent else {
            toggleRecording()
            return
        }
        if event.type == .rightMouseUp {
            statusItem.popUpMenu(statusMenu)
        } else {
            toggleRecording()
        }
    }

    private func updateStatusItem() {
        let recording = controller.state == .recording
        statusItem.button?.image = Self.icon(isRecording: recording)
        statusItem.button?.image?.isTemplate = true
        statusItem.button?.contentTintColor = recording ? .systemRed : .labelColor
        toggleMenuItem?.title = recording ? "Stop Recording" : "Start Recording"
    }

    private static func icon(isRecording: Bool) -> NSImage? {
        let name = isRecording ? "record.circle.fill" : "record.circle"
        return NSImage(systemSymbolName: name, accessibilityDescription: "Online Class Transcriber")
    }

    // MARK: - Floating widget

    private func setupFloatingPanel() {
        let view = FloatingWidgetView(
            controller: controller,
            onStart: { [weak self] in self?.startRecording() },
            onSettings: { [weak self] in self?.openSettings() }
        )
        let hosting = NSHostingView(rootView: view)
        let size = NSSize(width: 260, height: FloatingWidgetView.collapsedHeight)
        hosting.frame = NSRect(origin: .zero, size: size)

        let panel = DropPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.onFileDropped = { [weak self] url in
            self?.controller.transcribeDroppedFile(url)
        }
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.contentView = hosting

        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            let x = visible.maxX - size.width - 24
            let y = visible.maxY - size.height - 24
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
        panel.orderFrontRegardless()
        floatingPanel = panel
    }

    private func resizeFloatingPanel() {
        guard let panel = floatingPanel else { return }
        let expanded = controller.state == .processing
        let height = expanded ? FloatingWidgetView.expandedHeight : FloatingWidgetView.collapsedHeight
        let size = NSSize(width: 260, height: height)
        guard abs(panel.frame.height - height) > 0.5 else { return }
        // Keep the top edge fixed so the panel grows downward.
        let topY = panel.frame.maxY
        let newFrame = NSRect(x: panel.frame.minX, y: topY - height, width: size.width, height: size.height)
        panel.setFrame(newFrame, display: true, animate: true)
        (panel.contentView as? NSHostingView<FloatingWidgetView>)?.setFrameSize(size)
    }

    // MARK: - Settings window

    @objc func openSettings() {
        if settingsWindow == nil {
            let view = SettingsView(settings: controller.settings)
            let hosting = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: hosting)
            window.title = "Online Class Transcriber Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 480, height: 680))
            window.center()
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Student clip popup

    private func showClip(_ clip: StudentClip) {
        clipModel.clip = clip
        if clipWindow == nil {
            let view = ClipPopupView(model: clipModel, onClose: { [weak self] in
                self?.clipWindow?.orderOut(nil)
            })
            let hosting = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: hosting)
            window.title = "Student clip"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.level = .floating
            window.setContentSize(NSSize(width: 440, height: 320))
            clipWindow = window
        }
        clipWindow?.center()
        clipWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Actions

    @objc func toggleRecording() {
        if controller.isRecording {
            controller.stop()
        } else {
            startRecording()
        }
    }

    private func startRecording() {
        Permissions.requestMicrophone { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                guard granted else {
                    self.controller.fail(message: "Microphone access denied. Enable it in System Settings → Privacy & Security → Microphone.")
                    return
                }
                if self.controller.settings.captureSystemAudio && !Permissions.screenCaptureAccess() {
                    Permissions.requestScreenCaptureAccess()
                    self.controller.fail(message: "Screen & System Audio Recording permission needed. Allow it in the prompt, then click record again.")
                    return
                }
                self.controller.start()
            }
        }
    }

    @objc func toggleWidget() {
        guard let panel = floatingPanel else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }
}
