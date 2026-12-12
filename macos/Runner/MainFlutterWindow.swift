import AVFoundation
import AVKit
import Cocoa
import FlutterMacOS
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import MediaPlayer
import Network

class MainFlutterWindow: NSWindow {
  private var nativeEdrController: KineoMacNativeEdrController?
  private var platformMediaController: KineoMacPlatformMediaController?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    self.appearance = NSAppearance(named: .darkAqua)
    self.backgroundColor = NSColor(
      red: 0.039,
      green: 0.043,
      blue: 0.055,
      alpha: 1.0
    )

    RegisterGeneratedPlugins(registry: flutterViewController)

    let registrar = flutterViewController.registrar(forPlugin: "KineoNativeEdrPlugin")
    let controller = KineoMacNativeEdrController(messenger: registrar.messenger)
    self.nativeEdrController = controller
    registrar.register(
      KineoMacNativeEdrViewFactory(controller: controller),
      withId: "com.kineo.app/native_edr_view"
    )

    let mediaRegistrar = flutterViewController.registrar(forPlugin: "KineoPlatformMediaPlugin")
    self.platformMediaController = KineoMacPlatformMediaController(
      messenger: mediaRegistrar.messenger,
      window: self,
      edrController: controller
    )

    super.awakeFromNib()
  }
}

private final class KineoMacPlatformMediaController: NSObject, AVPictureInPictureControllerDelegate {
  private let channel: FlutterMethodChannel
  private weak var window: NSWindow?
  private weak var edrController: KineoMacNativeEdrController?

  private let pathMonitor = NWPathMonitor()
  private let pathQueue = DispatchQueue(label: "com.kineo.app.macos_network_monitor")
  private let networkLock = NSLock()
  private var currentNetworkType: String = "unknown"

  private var virtualBrightness: Double = 1.0
  private var sleepAssertionID: IOPMAssertionID = 0
  private var hasSleepAssertion = false
  private var explicitWakelock = false
  private var edrPlaying = false

  private var pipController: AVPictureInPictureController?
  private weak var pipLayer: AVPlayerLayer?
  private var routePickerView: AVRoutePickerView?
  private var remoteCommandTargets: [(MPRemoteCommand, Any)] = []

  init(
    messenger: FlutterBinaryMessenger,
    window: NSWindow,
    edrController: KineoMacNativeEdrController?
  ) {
    self.channel = FlutterMethodChannel(
      name: "com.kineo.app/platform_media",
      binaryMessenger: messenger
    )
    self.window = window
    self.edrController = edrController
    super.init()

    channel.setMethodCallHandler { [weak self] call, result in
      self?.handleMethodCall(call, result: result)
    }

    edrController?.onPlayerLayerAttached = { [weak self] layer in
      self?.preparePipController(for: layer)
    }
    edrController?.onPlayingStateChanged = { [weak self] isPlaying in
      self?.handleEdrPlayingChanged(isPlaying)
    }
    if let existingLayer = edrController?.activePlayerLayer {
      preparePipController(for: existingLayer)
    }

    startNetworkMonitor()
    registerRemoteCommands()
  }

  private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    switch call.method {
    case "getBrightness":
      result(virtualBrightness)
    case "setBrightness":
      let value = (args?["value"] as? NSNumber)?.doubleValue ?? 1.0
      virtualBrightness = max(0.0, min(1.0, value))
      result(nil)
    case "resetBrightness":
      virtualBrightness = 1.0
      result(nil)
    case "getBatteryInfo":
      result(getBatteryInfo())
    case "getNetworkType":
      result(readNetworkType())
    case "isPipSupported":
      if #available(macOS 11.0, *) {
        result(AVPictureInPictureController.isPictureInPictureSupported())
      } else {
        result(false)
      }
    case "enterPip":
      DispatchQueue.main.async { [weak self] in
        result(self?.startPictureInPicture() ?? false)
      }
    case "setBackgroundPlayback":
      result(nil)
    case "setWakelock":
      let enabled = (args?["enabled"] as? Bool) ?? false
      explicitWakelock = enabled
      syncDisplaySleepAssertion()
      result(nil)
    case "updateNowPlaying":
      updateNowPlaying(args: args ?? [:])
      result(nil)
    case "clearNowPlaying":
      clearNowPlaying()
      result(nil)
    case "showAirPlayPicker":
      DispatchQueue.main.async { [weak self] in
        result(self?.triggerAirPlayPicker() ?? false)
      }
    case "openUrl":
      let raw = (args?["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      guard let url = URL(string: raw),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https" else {
        result(false)
        return
      }
      DispatchQueue.main.async {
        result(NSWorkspace.shared.open(url))
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func getBatteryInfo() -> [String: Any] {
    guard
      let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
      let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
    else {
      return ["level": -1, "isCharging": false]
    }

    for source in sources {
      guard
        let desc = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue()
          as? [String: Any]
      else {
        continue
      }
      if let type = desc[kIOPSTypeKey] as? String, type != kIOPSInternalBatteryType {
        continue
      }
      guard
        let current = desc[kIOPSCurrentCapacityKey] as? Int,
        let maxCap = desc[kIOPSMaxCapacityKey] as? Int,
        maxCap > 0
      else {
        continue
      }
      let level = max(0, min(100, (current * 100) / maxCap))
      let chargingFlag = (desc[kIOPSIsChargingKey] as? Bool) ?? false
      let powerState = (desc[kIOPSPowerSourceStateKey] as? String) ?? ""
      let isCharging = chargingFlag || (powerState == kIOPSACPowerValue && level >= 99)
      return [
        "level": level,
        "isCharging": isCharging,
      ]
    }

    return ["level": -1, "isCharging": false]
  }

  private func startNetworkMonitor() {
    pathMonitor.pathUpdateHandler = { [weak self] path in
      guard let self else { return }
      let resolved = Self.resolveNetworkType(from: path)
      self.networkLock.lock()
      self.currentNetworkType = resolved
      self.networkLock.unlock()
    }
    pathMonitor.start(queue: pathQueue)
  }

  private func readNetworkType() -> String {
    networkLock.lock()
    let cached = currentNetworkType
    networkLock.unlock()
    if cached != "unknown" {
      return cached
    }
    return Self.resolveNetworkType(from: pathMonitor.currentPath)
  }

  private static func resolveNetworkType(from path: NWPath) -> String {
    if path.status != .satisfied {
      return "none"
    }
    if path.usesInterfaceType(.wifi) {
      return "wifi"
    }
    if path.usesInterfaceType(.wiredEthernet) {
      return "ethernet"
    }
    if path.usesInterfaceType(.cellular) {
      return "cellular"
    }
    return "unknown"
  }

  private func handleEdrPlayingChanged(_ isPlaying: Bool) {
    edrPlaying = isPlaying
    syncDisplaySleepAssertion()
  }

  private func syncDisplaySleepAssertion() {
    let shouldPreventSleep = explicitWakelock || edrPlaying
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      if shouldPreventSleep {
        guard !self.hasSleepAssertion else { return }
        var assertionID: IOPMAssertionID = 0
        let status = IOPMAssertionCreateWithName(
          "PreventUserIdleDisplaySleep" as CFString,
          IOPMAssertionLevel(kIOPMAssertionLevelOn),
          "Kineo video playback" as CFString,
          &assertionID
        )
        if status == kIOReturnSuccess {
          self.sleepAssertionID = assertionID
          self.hasSleepAssertion = true
        }
      } else if self.hasSleepAssertion {
        IOPMAssertionRelease(self.sleepAssertionID)
        self.sleepAssertionID = 0
        self.hasSleepAssertion = false
      }
    }
  }

  private func registerRemoteCommands() {
    let center = MPRemoteCommandCenter.shared()

    let playToken = center.playCommand.addTarget { [weak self] _ in
      self?.emitMediaCommand("play")
      return .success
    }
    let pauseToken = center.pauseCommand.addTarget { [weak self] _ in
      self?.emitMediaCommand("pause")
      return .success
    }
    let toggleToken = center.togglePlayPauseCommand.addTarget { [weak self] _ in
      self?.emitMediaCommand("togglePlayPause")
      return .success
    }
    let nextToken = center.nextTrackCommand.addTarget { [weak self] _ in
      self?.emitMediaCommand("next")
      return .success
    }
    let prevToken = center.previousTrackCommand.addTarget { [weak self] _ in
      self?.emitMediaCommand("previous")
      return .success
    }
    let seekToken = center.changePlaybackPositionCommand.addTarget { [weak self] event in
      guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
        return .commandFailed
      }
      let posMs = Int64(max(0.0, posEvent.positionTime * 1000.0))
      self?.emitMediaCommand("seekTo", positionMs: posMs)
      return .success
    }

    remoteCommandTargets = [
      (center.playCommand, playToken),
      (center.pauseCommand, pauseToken),
      (center.togglePlayPauseCommand, toggleToken),
      (center.nextTrackCommand, nextToken),
      (center.previousTrackCommand, prevToken),
      (center.changePlaybackPositionCommand, seekToken),
    ]
    setRemoteCommandsEnabled(false)
  }

  private func setRemoteCommandsEnabled(_ enabled: Bool) {
    let center = MPRemoteCommandCenter.shared()
    center.playCommand.isEnabled = enabled
    center.pauseCommand.isEnabled = enabled
    center.togglePlayPauseCommand.isEnabled = enabled
    center.nextTrackCommand.isEnabled = enabled
    center.previousTrackCommand.isEnabled = enabled
    center.changePlaybackPositionCommand.isEnabled = enabled
  }

  private func updateNowPlaying(args: [String: Any]) {
    let title = (args["title"] as? String) ?? ""
    let artist = (args["artist"] as? String) ?? ""
    let album = (args["album"] as? String) ?? ""
    let durationMs = (args["durationMs"] as? NSNumber)?.int64Value ?? 0
    let positionMs = (args["positionMs"] as? NSNumber)?.int64Value ?? 0
    let isPlaying = (args["isPlaying"] as? Bool) ?? false
    let speed = (args["speed"] as? NSNumber)?.doubleValue ?? 1.0

    DispatchQueue.main.async { [weak self] in
      self?.setRemoteCommandsEnabled(true)
      var info: [String: Any] = [
        MPMediaItemPropertyTitle: title,
        MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(max(0, positionMs)) / 1000.0,
        MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? max(0.25, min(4.0, speed)) : 0.0,
        MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
      ]
      if !artist.isEmpty {
        info[MPMediaItemPropertyArtist] = artist
      }
      if !album.isEmpty {
        info[MPMediaItemPropertyAlbumTitle] = album
      }
      if durationMs > 0 {
        info[MPMediaItemPropertyPlaybackDuration] = Double(durationMs) / 1000.0
      }
      let center = MPNowPlayingInfoCenter.default()
      center.nowPlayingInfo = info
      center.playbackState = isPlaying ? .playing : .paused
    }
  }

  private func clearNowPlaying() {
    DispatchQueue.main.async { [weak self] in
      let center = MPNowPlayingInfoCenter.default()
      center.nowPlayingInfo = nil
      center.playbackState = .stopped
      self?.setRemoteCommandsEnabled(false)
    }
  }

  private func preparePipController(for layer: AVPlayerLayer?) {
    guard #available(macOS 11.0, *) else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      guard AVPictureInPictureController.isPictureInPictureSupported(), let layer else {
        self.pipController = nil
        self.pipLayer = nil
        return
      }
      if self.pipLayer === layer, self.pipController != nil {
        return
      }
      if let controller = AVPictureInPictureController(playerLayer: layer) {
        controller.delegate = self
        self.pipController = controller
        self.pipLayer = layer
      }
    }
  }

  private func startPictureInPicture() -> Bool {
    guard #available(macOS 11.0, *) else { return false }
    guard AVPictureInPictureController.isPictureInPictureSupported() else {
      return false
    }
    if pipController == nil, let layer = edrController?.activePlayerLayer {
      if let controller = AVPictureInPictureController(playerLayer: layer) {
        controller.delegate = self
        pipController = controller
        pipLayer = layer
      }
    }
    guard let pip = pipController else {
      return false
    }
    if pip.isPictureInPictureActive {
      return true
    }
    guard pip.isPictureInPicturePossible else {
      return false
    }
    pip.startPictureInPicture()
    return true
  }

  func pictureInPictureControllerDidStartPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    emitPipState(true)
  }

  func pictureInPictureControllerDidStopPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    emitPipState(false)
  }

  func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    failedToStartPictureInPictureWithError error: Error
  ) {
    emitPipState(false)
  }

  private func triggerAirPlayPicker() -> Bool {
    guard let contentView = window?.contentView else {
      return false
    }
    let picker: AVRoutePickerView
    if let existing = routePickerView {
      picker = existing
    } else {
      let created = AVRoutePickerView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
      created.alphaValue = 0.01
      routePickerView = created
      picker = created
    }
    if picker.superview !== contentView {
      picker.removeFromSuperview()
      contentView.addSubview(picker)
    }
    picker.frame = NSRect(
      x: max(0, contentView.bounds.midX),
      y: max(0, contentView.bounds.midY),
      width: 1,
      height: 1
    )
    guard let button = findButton(in: picker) else {
      return false
    }
    button.performClick(nil)
    return true
  }

  private func findButton(in view: NSView) -> NSButton? {
    if let button = view as? NSButton {
      return button
    }
    for subview in view.subviews {
      if let found = findButton(in: subview) {
        return found
      }
    }
    return nil
  }

  private func emitPipState(_ inPip: Bool) {
    DispatchQueue.main.async { [weak self] in
      self?.channel.invokeMethod("onPipModeChanged", arguments: inPip)
    }
  }

  private func emitMediaCommand(_ command: String, positionMs: Int64? = nil) {
    DispatchQueue.main.async { [weak self] in
      var payload: [String: Any] = ["command": command]
      if let positionMs {
        payload["positionMs"] = positionMs
      }
      self?.channel.invokeMethod("onMediaCommand", arguments: payload)
    }
  }

  deinit {
    pathMonitor.cancel()
    if hasSleepAssertion {
      IOPMAssertionRelease(sleepAssertionID)
      hasSleepAssertion = false
    }
    for (command, token) in remoteCommandTargets {
      command.removeTarget(token)
    }
    remoteCommandTargets.removeAll()
    let pickerToRemove = routePickerView
    DispatchQueue.main.async {
      pickerToRemove?.removeFromSuperview()
    }
  }
}

private final class KineoMacNativeEdrView: NSView {
  let playerLayer = AVPlayerLayer()

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer = CALayer()
    layer?.backgroundColor = NSColor.black.cgColor
    playerLayer.videoGravity = .resizeAspect
    if #available(macOS 14.0, *) {
      playerLayer.wantsExtendedDynamicRangeContent = true
    }
    layer?.addSublayer(playerLayer)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    playerLayer.frame = bounds
    CATransaction.commit()
  }
}

private final class KineoMacNativeEdrViewFactory: NSObject, FlutterPlatformViewFactory {
  private weak var controller: KineoMacNativeEdrController?

  init(controller: KineoMacNativeEdrController) {
    self.controller = controller
    super.init()
  }

  func create(withViewIdentifier viewId: Int64, arguments args: Any?) -> NSView {
    let view = KineoMacNativeEdrView(frame: .zero)
    controller?.attach(layer: view.playerLayer)
    return view
  }
}

private final class KineoMacNativeEdrController: NSObject {
  private let channel: FlutterMethodChannel
  private let player = AVPlayer()
  private weak var attachedLayer: AVPlayerLayer?

  var activePlayerLayer: AVPlayerLayer? { attachedLayer }
  var onPlayerLayerAttached: ((AVPlayerLayer?) -> Void)?
  var onPlayingStateChanged: ((Bool) -> Void)?

  private var timeObserver: Any?
  private var statusObs: NSKeyValueObservation?
  private var bufferEmptyObs: NSKeyValueObservation?
  private var keepUpObs: NSKeyValueObservation?
  private var durationObs: NSKeyValueObservation?
  private var endObserver: NSObjectProtocol?
  private var failedObserver: NSObjectProtocol?

  private var targetSpeed: Float = 1.0
  private var isCompleted = false
  private var didEmitFailure = false
  private var lastReportedPlaying = false
  private var currentGravity: AVLayerVideoGravity = .resizeAspect

  init(messenger: FlutterBinaryMessenger) {
    self.channel = FlutterMethodChannel(
      name: "com.kineo.app/native_edr_channel",
      binaryMessenger: messenger
    )
    super.init()
    player.automaticallyWaitsToMinimizeStalling = true
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handleMethodCall(call, result: result)
    }
  }

  func attach(layer: AVPlayerLayer) {
    attachedLayer = layer
    layer.videoGravity = currentGravity
    layer.player = player
    onPlayerLayerAttached?(layer)
  }

  private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    switch call.method {
    case "open":
      guard let urlStr = args?["url"] as? String, let url = URL(string: urlStr) else {
        result(FlutterError(code: "INVALID_URL", message: "Invalid stream URL", details: nil))
        return
      }
      let headers = (args?["headers"] as? [String: String]) ?? [:]
      let positionMs = (args?["positionMs"] as? NSNumber)?.int64Value ?? 0
      let speed = (args?["speed"] as? NSNumber)?.floatValue ?? 1.0
      let volume = (args?["volume"] as? NSNumber)?.floatValue ?? 100.0
      let autoplay = (args?["autoplay"] as? Bool) ?? true
      open(
        url: url,
        headers: headers,
        positionMs: positionMs,
        speed: speed,
        volume: volume,
        autoplay: autoplay
      )
      result(nil)
    case "play":
      isCompleted = false
      player.rate = max(0.25, targetSpeed)
      emitState()
      result(nil)
    case "pause":
      player.pause()
      emitState()
      result(nil)
    case "seekTo":
      let ms = (args?["positionMs"] as? NSNumber)?.int64Value ?? 0
      let target = CMTime(value: max(0, ms), timescale: 1000)
      player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
        self?.emitState()
      }
      result(nil)
    case "setSpeed":
      let speed = (args?["speed"] as? NSNumber)?.floatValue ?? 1.0
      targetSpeed = max(0.25, min(4.0, speed))
      if player.timeControlStatus == .playing || player.rate > 0 {
        player.rate = targetSpeed
      }
      result(nil)
    case "setVolume":
      let vol = (args?["volume"] as? NSNumber)?.floatValue ?? 100.0
      player.volume = max(0.0, min(1.0, vol / 100.0))
      result(nil)
    case "setVideoGravity":
      let mode = (args?["mode"] as? String) ?? "fit"
      currentGravity = (mode == "cover") ? .resizeAspectFill : .resizeAspect
      attachedLayer?.videoGravity = currentGravity
      result(nil)
    case "getTracks":
      result(collectTracks())
    case "setAudioTrack":
      let trackId = args?["id"] as? String
      result(selectAudioTrack(id: trackId))
    case "setSubtitleTrack":
      let trackId = args?["id"] as? String
      result(selectSubtitleTrack(id: trackId))
    case "dispose":
      teardownCurrentItem()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func collectTracks() -> [String: Any] {
    guard let item = player.currentItem else {
      return ["audio": [], "subtitle": []]
    }
    let asset = item.asset
    let audioTracks = serializeMediaGroup(
      item: item,
      group: asset.mediaSelectionGroup(forMediaCharacteristic: .audible)
    )
    let subtitleTracks = serializeMediaGroup(
      item: item,
      group: asset.mediaSelectionGroup(forMediaCharacteristic: .legible)
    )
    return [
      "audio": audioTracks,
      "subtitle": subtitleTracks,
    ]
  }

  private func serializeMediaGroup(
    item: AVPlayerItem,
    group: AVMediaSelectionGroup?
  ) -> [[String: Any]] {
    guard let group else { return [] }
    let playable = AVMediaSelectionGroup.playableMediaSelectionOptions(from: group.options)
    let selected = item.currentMediaSelection.selectedMediaOption(in: group)
    return playable.enumerated().map { index, option in
      [
        "id": String(index),
        "title": option.displayName,
        "language": option.extendedLanguageTag ?? option.locale?.identifier ?? "",
        "selected": option == selected,
      ]
    }
  }

  private func selectAudioTrack(id: String?) -> Bool {
    guard
      let item = player.currentItem,
      let group = item.asset.mediaSelectionGroup(forMediaCharacteristic: .audible)
    else {
      return false
    }
    let trimmed = id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if trimmed.isEmpty || trimmed == "auto" {
      item.selectMediaOptionAutomatically(in: group)
      return true
    }
    let playable = AVMediaSelectionGroup.playableMediaSelectionOptions(from: group.options)
    guard let idx = Int(trimmed), idx >= 0, idx < playable.count else {
      return false
    }
    item.select(playable[idx], in: group)
    return true
  }

  private func selectSubtitleTrack(id: String?) -> Bool {
    guard
      let item = player.currentItem,
      let group = item.asset.mediaSelectionGroup(forMediaCharacteristic: .legible)
    else {
      return false
    }
    let trimmed = id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if trimmed.isEmpty || trimmed == "no" || trimmed == "off" {
      item.select(nil, in: group)
      return true
    }
    if trimmed == "auto" {
      item.selectMediaOptionAutomatically(in: group)
      return true
    }
    let playable = AVMediaSelectionGroup.playableMediaSelectionOptions(from: group.options)
    guard let idx = Int(trimmed), idx >= 0, idx < playable.count else {
      return false
    }
    item.select(playable[idx], in: group)
    return true
  }

  private func open(
    url: URL,
    headers: [String: String],
    positionMs: Int64,
    speed: Float,
    volume: Float,
    autoplay: Bool
  ) {
    teardownCurrentItem()

    targetSpeed = max(0.25, min(4.0, speed))
    player.volume = max(0.0, min(1.0, volume / 100.0))
    isCompleted = false
    didEmitFailure = false

    let options: [String: Any]? = headers.isEmpty
      ? nil
      : ["AVURLAssetHTTPHeaderFieldsKey": headers]
    let asset = AVURLAsset(url: url, options: options)
    let item = AVPlayerItem(asset: asset)
    if #available(macOS 11.0, *) {
      item.appliesPerFrameHDRDisplayMetadata = true
    }

    attachedLayer?.player = player
    if let layer = attachedLayer {
      onPlayerLayerAttached?(layer)
    }
    player.replaceCurrentItem(with: item)

    statusObs = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
      guard let self else { return }
      if observed.status == .readyToPlay {
        if positionMs > 0 {
          let target = CMTime(value: positionMs, timescale: 1000)
          self.player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            if autoplay {
              self.player.rate = self.targetSpeed
            }
            self.emitState()
          }
        } else if autoplay {
          self.player.rate = self.targetSpeed
        }
      } else if observed.status == .failed {
        self.didEmitFailure = true
      }
      self.emitState()
    }

    bufferEmptyObs = item.observe(\.isPlaybackBufferEmpty, options: [.new]) { [weak self] _, _ in
      self?.emitState()
    }
    keepUpObs = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] _, _ in
      self?.emitState()
    }
    durationObs = item.observe(\.duration, options: [.new]) { [weak self] _, _ in
      self?.emitState()
    }

    endObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: item,
      queue: .main
    ) { [weak self] _ in
      self?.isCompleted = true
      self?.emitState()
    }

    failedObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemFailedToPlayToEndTime,
      object: item,
      queue: .main
    ) { [weak self] _ in
      self?.didEmitFailure = true
      self?.emitState()
    }

    let interval = CMTime(seconds: 0.25, preferredTimescale: 1000)
    timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] _ in
      self?.emitState()
    }

    if autoplay {
      player.play()
    }
    emitState()
  }

  private func updatePlayingWakeState(_ isPlaying: Bool) {
    if isPlaying == lastReportedPlaying {
      return
    }
    lastReportedPlaying = isPlaying
    onPlayingStateChanged?(isPlaying)
  }

  private func teardownCurrentItem() {
    if let obs = timeObserver {
      player.removeTimeObserver(obs)
      timeObserver = nil
    }
    statusObs?.invalidate()
    statusObs = nil
    bufferEmptyObs?.invalidate()
    bufferEmptyObs = nil
    keepUpObs?.invalidate()
    keepUpObs = nil
    durationObs?.invalidate()
    durationObs = nil
    if let endObs = endObserver {
      NotificationCenter.default.removeObserver(endObs)
      endObserver = nil
    }
    if let failObs = failedObserver {
      NotificationCenter.default.removeObserver(failObs)
      failedObserver = nil
    }
    player.pause()
    player.replaceCurrentItem(with: nil)
    isCompleted = false
    didEmitFailure = false
    updatePlayingWakeState(false)
  }

  private func emitState() {
    let item = player.currentItem
    let currentSec = player.currentTime().seconds
    let posMs = (currentSec.isFinite && currentSec > 0) ? Int64(currentSec * 1000.0) : 0
    let durSec = item?.duration.seconds ?? 0
    let durMs = (durSec.isFinite && durSec > 0) ? Int64(durSec * 1000.0) : 0
    let isPlaying = (player.timeControlStatus == .playing) || (player.rate > 0 && !isCompleted)
    let isBuffering = (player.timeControlStatus == .waitingToPlayAtSpecifiedRate) ||
      (item?.isPlaybackBufferEmpty ?? false && !(item?.isPlaybackLikelyToKeepUp ?? false))
    let failed = didEmitFailure || (item?.status == .failed)
    let errorMsg = item?.error?.localizedDescription ?? ""

    updatePlayingWakeState(isPlaying)

    channel.invokeMethod("onState", arguments: [
      "isPlaying": isPlaying,
      "isBuffering": isBuffering,
      "positionMs": posMs,
      "durationMs": durMs,
      "failed": failed,
      "error": errorMsg,
      "completed": isCompleted,
    ])
  }

  deinit {
    teardownCurrentItem()
  }
}
