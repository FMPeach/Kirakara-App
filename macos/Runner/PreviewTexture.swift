import CoreVideo
import Darwin
#if os(iOS)
import Flutter
#else
import FlutterMacOS
#endif
import Foundation

typealias ShowHostCopyPreviewFn = @convention(c) (UnsafeMutableRawPointer?) -> Unmanaged<CVPixelBuffer>?

final class ShowHostLibrary {
  static let shared = ShowHostLibrary()

  private let lock = NSLock()
  private var libraryHandle: UnsafeMutableRawPointer?
  private var copyPreviewFn: ShowHostCopyPreviewFn?

  private init() {}

  func resolveCopyPreview() -> ShowHostCopyPreviewFn? {
    lock.lock()
    defer { lock.unlock() }

    if let cached = copyPreviewFn {
      return cached
    }

    if libraryHandle == nil {
      #if os(iOS)
      let candidatePaths = ["@executable_path/Frameworks/KirakaraShow.framework/KirakaraShow"]
      #else
      var candidatePaths: [String] = []
      if let frameworksURL = Bundle.main.privateFrameworksURL {
        candidatePaths.append(frameworksURL.appendingPathComponent("libshow_host.dylib").path)
      }
      candidatePaths.append(
        Bundle.main.bundleURL
          .appendingPathComponent("Contents/Frameworks/libshow_host.dylib")
          .path
      )
      candidatePaths.append("@rpath/libshow_host.dylib")
      candidatePaths.append("libshow_host.dylib")

      #endif
      for path in candidatePaths {
        if let opened = dlopen(path, RTLD_NOW | RTLD_LOCAL) {
          libraryHandle = opened
          break
        }
      }
    }

    var symbol: UnsafeMutableRawPointer?
    if let handle = libraryHandle {
      symbol = dlsym(handle, "show_host_copy_preview")
    }
    if symbol == nil {
      symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "show_host_copy_preview")
    }

    guard let resolvedSymbol = symbol else {
      return nil
    }

    let fn = unsafeBitCast(resolvedSymbol, to: ShowHostCopyPreviewFn.self)
    copyPreviewFn = fn
    return fn
  }
}

final class PreviewTexture: NSObject, FlutterTexture {
  let hostHandleValue: Int64

  private let hostHandle: UnsafeMutableRawPointer
  private let copyPreviewFn: ShowHostCopyPreviewFn
  private weak var textureRegistry: FlutterTextureRegistry?
  private let pollQueue: DispatchQueue
  private let stateLock = NSLock()
  private var latestBuffer: CVPixelBuffer?
  private var textureId: Int64 = -1
  private var stopped = false
  private var timer: DispatchSourceTimer?

  init(
    hostHandleValue: Int64,
    hostHandle: UnsafeMutableRawPointer,
    copyPreviewFn: ShowHostCopyPreviewFn,
    textureRegistry: FlutterTextureRegistry
  ) {
    self.hostHandleValue = hostHandleValue
    self.hostHandle = hostHandle
    self.copyPreviewFn = copyPreviewFn
    self.textureRegistry = textureRegistry
    self.pollQueue = DispatchQueue(
      label: "com.kirakara.preview.poll.\(hostHandleValue)",
      qos: .userInteractive
    )
    super.init()
  }

  deinit {
    stateLock.lock()
    stopped = true
    let activeTimer = timer
    timer = nil
    latestBuffer = nil
    stateLock.unlock()
    activeTimer?.cancel()
  }

  func start(textureId: Int64) {
    stateLock.lock()
    self.textureId = textureId
    self.stopped = false
    let previousTimer = self.timer
    let source = DispatchSource.makeTimerSource(queue: pollQueue)
    source.schedule(
      deadline: .now(),
      repeating: .milliseconds(33),
      leeway: .milliseconds(4)
    )
    source.setEventHandler { [weak self] in
      self?.pollFrame()
    }
    self.timer = source
    stateLock.unlock()

    previousTimer?.cancel()
    source.resume()
  }

  func stop() {
    stateLock.lock()
    let alreadyStopped = stopped
    stopped = true
    let activeTimer = timer
    timer = nil
    stateLock.unlock()

    activeTimer?.cancel()
    if !alreadyStopped {
      pollQueue.sync {}
    }

    stateLock.lock()
    latestBuffer = nil
    textureId = -1
    stateLock.unlock()
  }

  private func pollFrame() {
    stateLock.lock()
    let isStopped = stopped
    stateLock.unlock()
    if isStopped {
      return
    }

    autoreleasepool {
      guard let unmanaged = copyPreviewFn(hostHandle) else {
        return
      }
      let buffer = unmanaged.takeRetainedValue()

      stateLock.lock()
      if stopped {
        stateLock.unlock()
        return
      }
      latestBuffer = buffer
      let currentTextureId = textureId
      stateLock.unlock()

      if currentTextureId >= 0 {
        DispatchQueue.main.async { [weak self] in
          self?.publishFrame(textureId: currentTextureId)
        }
      }
    }
  }

  private func publishFrame(textureId: Int64) {
    stateLock.lock()
    let shouldPublish = !stopped && self.textureId == textureId
    stateLock.unlock()
    if shouldPublish {
      textureRegistry?.textureFrameAvailable(textureId)
    }
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    stateLock.lock()
    defer { stateLock.unlock() }
    guard !stopped, let buffer = latestBuffer else {
      return nil
    }
    return Unmanaged.passRetained(buffer)
  }

  func onTextureUnregistered(_ texture: FlutterTexture) {
    stateLock.lock()
    stopped = true
    latestBuffer = nil
    stateLock.unlock()
  }
}
