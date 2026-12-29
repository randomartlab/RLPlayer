import Cocoa
import FlutterMacOS
import CFNetwork
import UniformTypeIdentifiers

class MainFlutterWindow: NSWindow {
  private var desktopChannel: FlutterMethodChannel?
  private var storageChannel: FlutterMethodChannel?
  private var lyricPanel: NSPanel?
  private var lyricText: NSTextField?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    title = "RLPlayer"
    setContentSize(NSSize(width: 1180, height: 780))
    minSize = NSSize(width: 760, height: 560)
    center()
    setFrameAutosaveName("RLPlayerMainWindow")

    RegisterGeneratedPlugins(registry: flutterViewController)

    let messenger = flutterViewController.engine.binaryMessenger
    storageChannel = FlutterMethodChannel(name: "dev.rlplayer/storage", binaryMessenger: messenger)
    storageChannel?.setMethodCallHandler { [weak self] call, result in
      self?.handleStorage(call, result: result)
    }
    desktopChannel = FlutterMethodChannel(name: "dev.rlplayer/desktop", binaryMessenger: messenger)
    desktopChannel?.setMethodCallHandler { [weak self] call, result in
      self?.handleDesktop(call, result: result)
    }

    super.awakeFromNib()
  }

  private func handleStorage(_ call: FlutterMethodCall, result: FlutterResult) {
    switch call.method {
    case "networkProxy":
      let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] ?? [:]
      let secure = (settings[kCFNetworkProxiesHTTPSEnable as String] as? NSNumber)?.boolValue == true
      let plain = (settings[kCFNetworkProxiesHTTPEnable as String] as? NSNumber)?.boolValue == true
      let host = secure ? settings[kCFNetworkProxiesHTTPSProxy as String] :
          plain ? settings[kCFNetworkProxiesHTTPProxy as String] : nil
      let port = secure ? settings[kCFNetworkProxiesHTTPSPort as String] :
          plain ? settings[kCFNetworkProxiesHTTPPort as String] : nil
      result(["host": host as? String ?? "", "port": port as? Int ?? 0,
              "exclusions": settings[kCFNetworkProxiesExceptionsList as String] as? [String] ?? []])
    case "availableBytes":
      let args = call.arguments as? [String: Any] ?? [:]
      var url = URL(fileURLWithPath: args["path"] as? String ?? NSHomeDirectory())
      while !FileManager.default.fileExists(atPath: url.path), url.path != "/" {
        url.deleteLastPathComponent()
      }
      do {
        let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        result(values.volumeAvailableCapacityForImportantUsage ?? 0)
      } catch {
        result(FlutterError(code: "disk_space", message: error.localizedDescription, details: nil))
      }
    case "deviceDiagnostics":
      result(["os": "macOS", "version": ProcessInfo.processInfo.operatingSystemVersionString,
              "processors": ProcessInfo.processInfo.processorCount,
              "memoryBytes": ProcessInfo.processInfo.physicalMemory])
    default: result(FlutterMethodNotImplemented)
    }
  }

  private func handleDesktop(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "focusWindow":
      makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      result(nil)
    case "pickPaths":
      let args = call.arguments as? [String: Any] ?? [:]
      let files = args["files"] as? Bool ?? false
      let panel = NSOpenPanel()
      panel.title = files ? "选择字幕或压缩包" : "选择音乐库文件夹"
      panel.canChooseFiles = files
      panel.canChooseDirectories = !files
      panel.allowsMultipleSelection = args["multiple"] as? Bool ?? false
      panel.canCreateDirectories = !files
      if let path = args["initialPath"] as? String { panel.directoryURL = URL(fileURLWithPath: path) }
      if files, let extensions = args["extensions"] as? [String] {
        panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
      }
      panel.beginSheetModal(for: self) { response in
        result(response == .OK ? panel.urls.map(\.path) : [])
      }
    case "showLyrics":
      showLyricPanel()
      result(nil)
    case "hideLyrics":
      lyricPanel?.orderOut(nil)
      result(nil)
    case "updateLyrics":
      lyricText?.stringValue = call.arguments as? String ?? ""
      result(nil)
    default: result(FlutterMethodNotImplemented)
    }
  }

  private func showLyricPanel() {
    if lyricPanel == nil {
      let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 108),
                          styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
      panel.isFloatingPanel = true
      panel.level = .floating
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      panel.isOpaque = false
      panel.backgroundColor = .clear
      panel.hasShadow = true
      panel.hidesOnDeactivate = false
      panel.isMovableByWindowBackground = true
      let effect = NSVisualEffectView(frame: panel.contentView!.bounds)
      effect.material = .hudWindow
      effect.state = .active
      effect.wantsLayer = true
      effect.layer?.cornerRadius = 18
      effect.autoresizingMask = [.width, .height]
      let text = NSTextField(wrappingLabelWithString: "RLPlayer · 等待歌词")
      text.alignment = .center
      text.font = .systemFont(ofSize: 23, weight: .medium)
      text.textColor = .labelColor
      text.translatesAutoresizingMaskIntoConstraints = false
      effect.addSubview(text)
      NSLayoutConstraint.activate([
        text.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 20),
        text.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -20),
        text.centerYAnchor.constraint(equalTo: effect.centerYAnchor),
      ])
      panel.contentView = effect
      if let screen = screen ?? NSScreen.main {
        let visible = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: visible.midX - 360, y: visible.minY + 40))
      }
      panel.setFrameAutosaveName("RLPlayerLyrics")
      lyricPanel = panel
      lyricText = text
    }
    lyricPanel?.orderFrontRegardless()
  }
}
