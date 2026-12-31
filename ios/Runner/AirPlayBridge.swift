import AVFoundation
import AVKit
import Flutter
import Network
import UIKit

private final class AirPlayRoutePicker: AVRoutePickerView, FlutterPlatformView {
  nonisolated func view() -> UIView { self }
}

@MainActor
final class AirPlayBridge: NSObject, @preconcurrency FlutterPlatformViewFactory,
                           @preconcurrency AVRoutePickerViewDelegate {
  private let channel: FlutterMethodChannel
  private var session: AirPlaySession?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "kirakara/airplay", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(FlutterMethodNotImplemented) }
      let arguments = call.arguments as? [String: Any]
      let generation = arguments?["generation"] as? Int
      switch call.method {
      case "start":
        guard let generation, let address = arguments?["url"] as? String,
              let url = URL(string: address), url.scheme == "http",
              let host = url.host, IPv4Address(host) != nil,
              let port = url.port.flatMap(UInt16.init(exactly:)), port != 0,
              url.path == "/cast/stage.m3u8",
              let handle = arguments?["hostHandle"] as? Int, handle > 0,
              let hostHandle = UnsafeMutableRawPointer(bitPattern: handle),
              let activate = ShowHostLibrary.shared.airPlayActivation(for: hostHandle, port: port),
              let scene = SceneDelegate.controllerScene,
              scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive
        else { return result(false) }
        result(self.start(url: url, generation: generation, activate: activate))
      case "stop":
        if let generation, self.session?.generation == generation { self.session = nil }
        result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  private func start(url: URL, generation: Int, activate: @escaping (Bool) -> Bool) -> Bool {
    if let session, generation <= session.generation {
      return generation == session.generation && url == session.url
    }
    session = nil
    session = AirPlaySession(url: url, generation: generation, activate: activate) { [weak self] state, error in
      guard let self, self.session?.generation == generation else { return }
      if state != "playing" { self.session = nil }
      var event: [String: Any] = ["generation": generation, "state": state]
      event["error"] = error
      self.channel.invokeMethod("state", arguments: event)
    }
    return true
  }

  func stop() {
    session?.report("stopped", nil)
  }

  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64,
              arguments args: Any?) -> FlutterPlatformView {
    let picker = AirPlayRoutePicker(frame: frame)
    picker.prioritizesVideoDevices = true
    picker.tintColor = .white
    picker.delegate = self
    return picker
  }

  func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
    session?.picker = routePickerView
    session?.pickerClosedAt = nil
  }

  func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
    guard let session, session.picker === routePickerView else { return }
    session.picker = nil
    session.pickerClosedAt = ProcessInfo.processInfo.systemUptime
  }
}

@MainActor
private final class AirPlaySession {
  let url: URL
  let generation: Int
  let report: (String, String?) -> Void
  weak var picker: AVRoutePickerView?
  var pickerClosedAt: TimeInterval?

  private let player = AVPlayer()
  private let activate: (Bool) -> Bool
  private var timer: Timer?
  private var externalPlayback: NSKeyValueObservation?
  private var observers: [NSObjectProtocol] = []
  private var previousTime: Double?
  private var lastProgress: TimeInterval?

  init(url: URL, generation: Int, activate: @escaping (Bool) -> Bool,
       report: @escaping (String, String?) -> Void) {
    self.url = url
    self.generation = generation
    self.activate = activate
    self.report = report
    let item = AVPlayerItem(url: url)
    player.isMuted = true
    player.allowsExternalPlayback = true
    player.usesExternalPlaybackWhileExternalScreenIsActive = false
    player.replaceCurrentItem(with: item)

    let center = NotificationCenter.default
    observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                        object: nil, queue: nil) { [weak self, weak player] _ in
      if !Self.hasAirPlayRoute { player?.isMuted = true }
      DispatchQueue.main.async { [weak self] in self?.update() }
    })
    for name in [AVPlayerItem.failedToPlayToEndTimeNotification, AVPlayerItem.didPlayToEndTimeNotification] {
      observers.append(center.addObserver(forName: name, object: item, queue: nil) { [weak self] _ in
        DispatchQueue.main.async { [weak self] in self?.report("failed", "AirPlay 视频流已中断") }
      })
    }
    externalPlayback = player.observe(\.isExternalPlaybackActive) { [weak self] player, _ in
      if !player.isExternalPlaybackActive { player.isMuted = true }
      DispatchQueue.main.async { [weak self] in self?.update() }
    }
    let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.update() }
    }
    self.timer = timer
    RunLoop.main.add(timer, forMode: .common)
    player.play()
  }

  private nonisolated static var hasAirPlayRoute: Bool {
    let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
    return !outputs.isEmpty && outputs.allSatisfy { $0.portType == .airPlay }
  }

  private func update() {
    guard let item = player.currentItem, player.status != .failed, item.status != .failed else {
      return report("failed", "AirPlay 视频流播放失败")
    }

    let now = ProcessInfo.processInfo.systemUptime
    let wireless = Self.hasAirPlayRoute
    if lastProgress != nil && (!wireless || !player.isExternalPlaybackActive) {
      player.isMuted = true
      return report("stopped", nil)
    }
    if !wireless, !player.isExternalPlaybackActive, let pickerClosedAt, now - pickerClosedAt >= 5 {
      return report("stopped", nil)
    }
    if let lastProgress, now - lastProgress >= 15 {
      return report("failed", "AirPlay 视频播放超时")
    }

    let time = player.currentTime().seconds
    guard wireless, player.isExternalPlaybackActive, item.status == .readyToPlay,
          item.presentationSize.width > 0, item.presentationSize.height > 0,
          player.timeControlStatus == .playing, time.isFinite else {
      previousTime = nil
      return
    }
    let previous = previousTime
    previousTime = time
    guard let previous, time > previous else { return }
    let starting = lastProgress == nil
    if starting && !activate(true) {
      return report("failed", "无法切换 AirPlay 音频输出")
    }
    lastProgress = now
    if player.isMuted {
      guard player.isExternalPlaybackActive, Self.hasAirPlayRoute else {
        return report("stopped", nil)
      }
      player.isMuted = false
      guard player.isExternalPlaybackActive, Self.hasAirPlayRoute else {
        player.isMuted = true
        return report("stopped", nil)
      }
    }
    if starting { report("playing", nil) }
  }

  deinit {
    timer?.invalidate()
    externalPlayback?.invalidate()
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    player.isMuted = true
    player.pause()
    player.replaceCurrentItem(with: nil)
    if lastProgress != nil { _ = activate(false) }
  }
}
