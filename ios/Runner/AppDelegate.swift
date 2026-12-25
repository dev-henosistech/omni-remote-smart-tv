import Darwin
import Flutter
import Foundation
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var bonjourBridge: IosBonjourBridge?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "IosBonjourBridge") {
      let bridge = IosBonjourBridge()
      let methodChannel = FlutterMethodChannel(
        name: "com.omniremote.smarttv/bonjour",
        binaryMessenger: registrar.messenger()
      )
      let eventChannel = FlutterEventChannel(
        name: "com.omniremote.smarttv/bonjour_events",
        binaryMessenger: registrar.messenger()
      )
      eventChannel.setStreamHandler(bridge)
      methodChannel.setMethodCallHandler(bridge.handle)
      self.bonjourBridge = bridge
    }
  }
}

/// Native iOS Bonjour (mDNSResponder) browser using Foundation's NetServiceBrowser.
/// Works on iOS 14+ with free Apple IDs without requiring the paid
/// com.apple.developer.networking.multicast entitlement.
final class IosBonjourBridge: NSObject, FlutterStreamHandler, NetServiceBrowserDelegate, NetServiceDelegate {
  private var eventSink: FlutterEventSink?
  private var browsers: [NetServiceBrowser] = []
  private var resolvingServices: [NetService] = []

  private let defaultServiceTypes: [String] = [
    "_androidtvremote2._tcp.",
    "_googlecast._tcp.",
    "_samsungmsf._tcp.",
    "_lg-smart-tv._tcp.",
    "_viziocast._tcp.",
    "_airplay._tcp.",
    "_roku._tcp.",
  ]

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.eventSink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    self.eventSink = nil
    stopBrowsing()
    return nil
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "start":
      let types = (call.arguments as? [String]) ?? defaultServiceTypes
      DispatchQueue.main.async { [weak self] in
        self?.startBrowsing(serviceTypes: types)
        result(true)
      }
    case "stop":
      DispatchQueue.main.async { [weak self] in
        self?.stopBrowsing()
        result(true)
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func startBrowsing(serviceTypes: [String]) {
    stopBrowsing()
    for rawType in serviceTypes {
      let svcType = rawType.hasSuffix(".") ? rawType : "\(rawType)."
      let browser = NetServiceBrowser()
      browser.includesPeerToPeer = false
      browser.delegate = self
      browser.schedule(in: .main, forMode: .common)
      browser.searchForServices(ofType: svcType, inDomain: "local.")
      browsers.append(browser)
    }
  }

  private func stopBrowsing() {
    for browser in browsers {
      browser.stop()
      browser.remove(from: .main, forMode: .common)
      browser.delegate = nil
    }
    browsers.removeAll()
    for service in resolvingServices {
      service.stop()
      service.remove(from: .main, forMode: .common)
      service.delegate = nil
    }
    resolvingServices.removeAll()
  }

  func netServiceBrowser(
    _ browser: NetServiceBrowser,
    didNotSearch errorDict: [String: NSNumber]
  ) {
    let code = errorDict[NetService.errorCode]?.intValue ?? -1
    DispatchQueue.main.async { [weak self] in
      self?.eventSink?([
        "error": "iOS Bonjour browse blocked (code \(code)). Enable Local Network permission in iPhone Settings > Privacy & Security > Local Network > OmniRemote."
      ])
    }
  }

  func netServiceBrowser(
    _ browser: NetServiceBrowser,
    didFind service: NetService,
    moreComing: Bool
  ) {
    service.delegate = self
    service.schedule(in: .main, forMode: .common)
    resolvingServices.append(service)
    service.resolve(withTimeout: 6.0)
  }

  func netServiceDidResolveAddress(_ sender: NetService) {
    guard let ipv4 = extractIpv4(from: sender.addresses) else { return }

    var txtMap: [String: String] = [:]
    if let txtData = sender.txtRecordData() {
      let dict = NetService.dictionary(fromTXTRecord: txtData)
      for (key, valueData) in dict {
        if let str = String(data: valueData, encoding: .utf8) {
          txtMap[key] = str
        }
      }
    }

    let payload: [String: Any] = [
      "name": sender.name,
      "type": sender.type,
      "hostName": sender.hostName ?? "",
      "ip": ipv4,
      "port": sender.port,
      "txt": txtMap,
    ]
    DispatchQueue.main.async { [weak self] in
      self?.eventSink?(payload)
    }
  }

  private func extractIpv4(from addresses: [Data]?) -> String? {
    guard let addresses = addresses else { return nil }
    for data in addresses {
      var addr = sockaddr_storage()
      let len = min(data.count, MemoryLayout<sockaddr_storage>.size)
      withUnsafeMutableBytes(of: &addr) { dst in
        data.copyBytes(to: dst.bindMemory(to: UInt8.self), count: len)
      }
      if Int32(addr.ss_family) == AF_INET {
        var sin = sockaddr_in()
        memcpy(&sin, &addr, MemoryLayout<sockaddr_in>.size)
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var inAddr = sin.sin_addr
        if inet_ntop(AF_INET, &inAddr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil {
          return String(cString: buffer)
        }
      }
    }
    return nil
  }
}
