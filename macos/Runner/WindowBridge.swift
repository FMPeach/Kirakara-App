import Cocoa
import CoreGraphics
import CoreWLAN
import Darwin
import FlutterMacOS
import Foundation
import SystemConfiguration

final class WindowBridge {
  private weak var window: NSWindow?
  private weak var flutterViewController: FlutterViewController?
  private let channel: FlutterMethodChannel
  private let stageChannel: FlutterMethodChannel
  private let textureRegistry: FlutterTextureRegistry
  private var previewTextures: [Int64: PreviewTexture] = [:]
  private var screenObserver: NSObjectProtocol?
  private var closeObserver: NSObjectProtocol?
  private var terminateObserver: NSObjectProtocol?
  private var fullscreenObserver: NSObjectProtocol?
  private var fullscreenTimeout: DispatchWorkItem?

  init(window: NSWindow, flutterViewController: FlutterViewController) {
    self.window = window
    self.flutterViewController = flutterViewController
    let registrar = flutterViewController.registrar(forPlugin: "KirakaraWindowBridge")
    self.textureRegistry = registrar.textures
    self.channel = FlutterMethodChannel(
      name: "kirakara/window",
      binaryMessenger: registrar.messenger
    )

    stageChannel = FlutterMethodChannel(name: "kirakara/stage_texture", binaryMessenger: registrar.messenger)
    stageChannel.setMethodCallHandler { [weak self] call, result in
      self?.handleMethodCall(call, result: result)
    }
    self.channel.setMethodCallHandler { [weak self] call, result in
      self?.handleMethodCall(call, result: result)
    }

    self.screenObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.channel.invokeMethod("onDisplayChange", arguments: nil)
    }

    self.closeObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification,
      object: window,
      queue: .main
    ) { [weak self] _ in
      self?.shutdown()
    }

    self.terminateObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.shutdown()
    }
  }

  deinit {
    shutdown()
  }

  func shutdown() {
    clearFullscreenObserver()
    if let observer = screenObserver {
      NotificationCenter.default.removeObserver(observer)
      screenObserver = nil
    }
    if let observer = closeObserver {
      NotificationCenter.default.removeObserver(observer)
      closeObserver = nil
    }
    if let observer = terminateObserver {
      NotificationCenter.default.removeObserver(observer)
      terminateObserver = nil
    }
    unregisterAllPreviews()
  }

  private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "attach":
      handleRegisterPreview(arguments: call.arguments, result: result)
    case "detach":
      unregisterAllPreviews()
      result(nil)
    case "setActive":
      let options = call.arguments as? [String: Any]
      let active = options?["active"] as? Bool ?? false
      for (id, texture) in previewTextures {
        if active {
          texture.start(textureId: id)
        } else {
          texture.stop()
        }
      }
      result(nil)
    case "getFlutterViewHandle":
      handleGetFlutterViewHandle(result: result)
    case "getDisplays":
      result(enumerateDisplays())
    case "isControllerFullscreen":
      let isFullscreen = window?.styleMask.contains(.fullScreen) ?? false
      result(isFullscreen)
    case "setControllerFullscreen":
      handleSetControllerFullscreen(arguments: call.arguments, result: result)
    case "getAppVersion":
      result(appVersionString())
    case "getAppInfo":
      result([
        "name": appDisplayName(),
        "version": appVersionString(),
        "developer": "Project Kirakara",
      ])
    case "getLanNetworkInfo":
      handleGetLanNetworkInfo(arguments: call.arguments, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func handleRegisterPreview(arguments: Any?, result: @escaping FlutterResult) {
    guard
      let map = arguments as? [String: Any],
      let handleValue = readInt64(map["hostHandle"]),
      handleValue != 0,
      let hostPointer = UnsafeMutableRawPointer(bitPattern: Int(truncatingIfNeeded: handleValue))
    else {
      result(
        FlutterError(
          code: "INVALID_ARGS",
          message: "attach requires a non-zero integer hostHandle",
          details: nil
        )
      )
      return
    }

    guard let copyPreviewFn = ShowHostLibrary.shared.resolveCopyPreview() else {
      result(
        FlutterError(
          code: "SYMBOL_NOT_FOUND",
          message: "Unable to resolve show_host_copy_preview from libshow_host.dylib",
          details: nil
        )
      )
      return
    }

    let texture = PreviewTexture(
      hostHandleValue: handleValue,
      hostHandle: hostPointer,
      copyPreviewFn: copyPreviewFn,
      textureRegistry: textureRegistry
    )

    let textureId = textureRegistry.register(texture)
    if textureId < 0 {
      result(
        FlutterError(
          code: "TEXTURE_REGISTRATION_FAILED",
          message: "Failed to register preview texture",
          details: nil
        )
      )
      return
    }

    unregisterAllPreviews()
    previewTextures[textureId] = texture
    result(NSNumber(value: textureId))
  }

  private func unregisterAllPreviews() {
    let entries = previewTextures
    previewTextures.removeAll()
    for (textureId, texture) in entries {
      texture.stop()
      textureRegistry.unregisterTexture(textureId)
    }
  }

  private func handleGetFlutterViewHandle(result: @escaping FlutterResult) {
    if let view = flutterViewController?.view {
      let ptr = Int(bitPattern: Unmanaged.passUnretained(view).toOpaque())
      result(NSNumber(value: Int64(ptr)))
      return
    }
    result(NSNumber(value: Int64(0)))
  }

  private func clearFullscreenObserver() {
    fullscreenTimeout?.cancel()
    fullscreenTimeout = nil
    if let observer = fullscreenObserver {
      NotificationCenter.default.removeObserver(observer)
      fullscreenObserver = nil
    }
  }

  private func handleSetControllerFullscreen(arguments: Any?, result: @escaping FlutterResult) {
    guard let targetWindow = window, fullscreenObserver == nil else {
      result(false)
      return
    }
    let currentlyFullscreen = targetWindow.styleMask.contains(.fullScreen)
    let desiredFullscreen: Bool
    if let boolArg = arguments as? Bool {
      desiredFullscreen = boolArg
    } else if let numberArg = arguments as? NSNumber {
      desiredFullscreen = numberArg.boolValue
    } else {
      desiredFullscreen = !currentlyFullscreen
    }

    if currentlyFullscreen == desiredFullscreen {
      result(true)
      return
    }

    if !targetWindow.collectionBehavior.contains(.fullScreenPrimary) {
      targetWindow.collectionBehavior.insert(.fullScreenPrimary)
    }
    let complete = { [weak self, weak targetWindow] in
      self?.clearFullscreenObserver()
      result(targetWindow?.styleMask.contains(.fullScreen) == desiredFullscreen)
    }
    fullscreenObserver = NotificationCenter.default.addObserver(
      forName: desiredFullscreen ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification,
      object: targetWindow,
      queue: .main
    ) { _ in complete() }
    let timeout = DispatchWorkItem(block: complete)
    fullscreenTimeout = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: timeout)
    targetWindow.toggleFullScreen(nil)
  }

  private func enumerateDisplays() -> [[String: Any]] {
    let screens = NSScreen.screens
    var displays: [[String: Any]] = []
    displays.reserveCapacity(screens.count)

    for (index, screen) in screens.enumerated() {
      let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
      let displayID = CGDirectDisplayID(screenNumber?.uint32Value ?? 0)
      let bounds: CGRect
      let isPrimary: Bool
      let idString: String

      if displayID != 0 {
        guard CGDisplayMirrorsDisplay(displayID) == kCGNullDirectDisplay else { continue }
        bounds = CGDisplayBounds(displayID)
        isPrimary = CGDisplayIsMain(displayID) != 0
        idString = String(displayID)
      } else {
        bounds = screen.frame
        isPrimary = index == 0
        idString = "display-\(index + 1)"
      }

      let rawName = screen.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
      let name = rawName.isEmpty ? (isPrimary ? "Primary Display" : "Display \(index + 1)") : rawName

      displays.append([
        "id": idString,
        "name": name,
        "isPrimary": isPrimary,
        "isMirrored": displayID != 0 && CGDisplayIsInMirrorSet(displayID) != 0,
        "left": Int(bounds.origin.x.rounded()),
        "top": Int(bounds.origin.y.rounded()),
        "width": Int(bounds.size.width.rounded()),
        "height": Int(bounds.size.height.rounded()),
      ])
    }

    return displays
  }

  private func handleGetLanNetworkInfo(arguments: Any?, result: @escaping FlutterResult) {
    guard let rawAddress = arguments as? String else {
      result(nil)
      return
    }
    let address = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !address.isEmpty, let info = readLanNetworkInfo(forIPv4: address) else {
      result(nil)
      return
    }
    result(info)
  }

  private func readLanNetworkInfo(forIPv4 address: String) -> [String: Any]? {
    guard let bsdName = bsdInterfaceName(forIPv4: address) else {
      return nil
    }
    let wifiIface = wifiInterface(for: bsdName)
    let interfaceInfo = scInterfaceInfo(for: bsdName)
    let serviceInfo = scServiceInfo(for: bsdName)
    let isWifi = wifiIface != nil || interfaceInfo.isWifi || serviceInfo.isWifi

    let rawName: String?
    if isWifi {
      let ssid = wifiSsid(from: wifiIface ?? CWWiFiClient.shared().interface(withName: bsdName))
      rawName = ssid ?? serviceInfo.name ?? interfaceInfo.displayName ?? bsdName
    } else {
      rawName = serviceInfo.name ?? interfaceInfo.displayName ?? bsdName
    }

    guard let name = rawName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
      return nil
    }
    return [
      "name": name,
      "wifi": isWifi,
    ]
  }

  private func bsdInterfaceName(forIPv4 address: String) -> String? {
    var wanted = in_addr()
    guard address.withCString({ inet_pton(AF_INET, $0, &wanted) }) == 1 else {
      return nil
    }

    var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
      return nil
    }
    defer { freeifaddrs(firstAddr) }

    var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
    while let entry = cursor {
      let interface = entry.pointee
      let flags = Int32(bitPattern: interface.ifa_flags)
      if (flags & IFF_UP) != 0,
        (flags & IFF_LOOPBACK) == 0,
        let sockaddrPtr = interface.ifa_addr,
        sockaddrPtr.pointee.sa_family == UInt8(AF_INET),
        Int(sockaddrPtr.pointee.sa_len) >= MemoryLayout<sockaddr_in>.size
      {
        var sin = sockaddr_in()
        memcpy(&sin, sockaddrPtr, MemoryLayout<sockaddr_in>.size)
        if sin.sin_addr.s_addr == wanted.s_addr, let namePtr = interface.ifa_name {
          return String(cString: namePtr)
        }
      }
      cursor = interface.ifa_next
    }
    return nil
  }

  private func wifiInterface(for bsdName: String) -> CWInterface? {
    return CWWiFiClient.shared().interfaces()?.first { $0.interfaceName == bsdName }
  }

  private func wifiSsid(from wifiInterface: CWInterface?) -> String? {
    guard let wifiInterface = wifiInterface else {
      return nil
    }
    if let ssid = wifiInterface.ssid()?.trimmingCharacters(in: .whitespacesAndNewlines), !ssid.isEmpty {
      return ssid
    }
    if let data = wifiInterface.ssidData(),
      let decoded = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
      !decoded.isEmpty
    {
      return decoded
    }
    return nil
  }

  private func scInterfaceInfo(for bsdName: String) -> (displayName: String?, isWifi: Bool) {
    guard let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else {
      return (nil, false)
    }
    let wifiType = kSCNetworkInterfaceTypeIEEE80211 as String
    for interface in interfaces {
      guard let name = SCNetworkInterfaceGetBSDName(interface) as String?, name == bsdName else {
        continue
      }
      let isWifi = (SCNetworkInterfaceGetInterfaceType(interface) as String?) == wifiType
      let displayName = (SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return (displayName?.isEmpty == false ? displayName : nil, isWifi)
    }
    return (nil, false)
  }

  private func scServiceInfo(for bsdName: String) -> (name: String?, isWifi: Bool) {
    guard let prefs = SCPreferencesCreate(nil, "Kirakara" as CFString, nil),
      let currentSet = SCNetworkSetCopyCurrent(prefs),
      let services = SCNetworkSetCopyServices(currentSet) as? [SCNetworkService]
    else {
      return (nil, false)
    }

    let wifiType = kSCNetworkInterfaceTypeIEEE80211 as String
    var fallback: (name: String?, isWifi: Bool)?
    for service in services {
      guard let serviceInterface = SCNetworkServiceGetInterface(service) else {
        continue
      }
      var candidate: SCNetworkInterface? = serviceInterface
      var matched = false
      var isWifi = false
      while let current = candidate {
        if (SCNetworkInterfaceGetInterfaceType(current) as String?) == wifiType {
          isWifi = true
        }
        if let name = SCNetworkInterfaceGetBSDName(current) as String?, name == bsdName {
          matched = true
          break
        }
        candidate = SCNetworkInterfaceGetInterface(current)
      }
      guard matched else { continue }

      let rawName = (SCNetworkServiceGetName(service) as String?)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let cleanName = rawName?.isEmpty == false ? rawName : nil
      if SCNetworkServiceGetEnabled(service) {
        if cleanName != nil {
          return (cleanName, isWifi)
        }
        if fallback == nil || fallback?.name == nil {
          fallback = (nil, (fallback?.isWifi ?? false) || isWifi)
        }
      } else if fallback == nil {
        fallback = (cleanName, isWifi)
      }
    }
    return fallback ?? (nil, false)
  }

  private func readInt64(_ value: Any?) -> Int64? {
    if let int64Value = value as? Int64 {
      return int64Value
    }
    if let intValue = value as? Int {
      return Int64(intValue)
    }
    if let numberValue = value as? NSNumber {
      return numberValue.int64Value
    }
    return nil
  }

  private func appDisplayName() -> String {
    if let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
      !displayName.isEmpty
    {
      return displayName
    }
    if let bundleName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String,
      !bundleName.isEmpty
    {
      return bundleName
    }
    return "Kirakara"
  }

  private func appVersionString() -> String {
    for key in ["KirakaraDisplayVersion", "CFBundleShortVersionString"] {
      if let version = Bundle.main.object(forInfoDictionaryKey: key) as? String, !version.isEmpty {
        return version
      }
    }
    return "未知版本"
  }
}
