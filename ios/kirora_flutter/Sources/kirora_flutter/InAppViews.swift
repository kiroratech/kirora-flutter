@preconcurrency import Flutter
import UIKit
#if !KIRORA_BUNDLED
@_spi(Wrapper) import Kirora
#endif

/// The SDK's placement, inbox button or inbox list, as a Flutter widget shows it.
final class SdkViewFactory: NSObject, FlutterPlatformViewFactory {
    private let make: @MainActor (_ viewId: Int64, _ args: [String: Any]) -> FlutterPlatformView

    init(_ make: @escaping @MainActor (_ viewId: Int64, _ args: [String: Any]) -> FlutterPlatformView) {
        self.make = make
    }

    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol { FlutterStandardMessageCodec.sharedInstance() }

    func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
        // Flutter creates platform views on the main thread.
        MainActor.assumeIsolated { make(viewId, args as? [String: Any] ?? [:]) }
    }

    static func register(with registrar: FlutterPluginRegistrar) {
        let messenger = registrar.messenger()
        registrar.register(SdkViewFactory { viewId, args in
            PlacementPlatformView(placementId: args["placementId"] as? String ?? "", viewId: viewId, messenger: messenger)
        }, withId: "io.kirora.flutter/placement")
        registrar.register(SdkViewFactory { _, _ in
            SdkPlatformView(KiroraInboxButtonView(), size: CGSize(width: 44, height: 44))
        }, withId: "io.kirora.flutter/inbox_button")
        registrar.register(SdkViewFactory { _, _ in SdkPlatformView(KiroraInboxView()) }, withId: "io.kirora.flutter/inbox")
    }
}

/// An SDK view filling the space Flutter gives, or at its own size in the middle.
private final class SdkPlatformView: NSObject, FlutterPlatformView {
    private let container = UIView()

    @MainActor
    init(_ content: UIView, size: CGSize? = nil) {
        super.init()
        content.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(content)
        if let size = size {
            NSLayoutConstraint.activate([
                content.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                content.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                content.widthAnchor.constraint(equalToConstant: size.width),
                content.heightAnchor.constraint(equalToConstant: size.height),
            ])
        } else {
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: container.topAnchor),
                content.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                content.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            ])
        }
    }

    func view() -> UIView { container }
}

/// `KiroraPlacement` in Dart: the SDK's placement, and a channel that tells Dart how tall its
/// message is. The placement has Flutter's width and its message's own height.
private final class PlacementPlatformView: NSObject, FlutterPlatformView {
    private let container = UIView()
    private let channel: FlutterMethodChannel
    private var height: CGFloat = 0

    @MainActor
    init(placementId: String, viewId: Int64, messenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: "io.kirora.flutter/placement_\(viewId)", binaryMessenger: messenger)
        super.init()
        let placement = KiroraPlacementView(placementId: placementId)
        placement.translatesAutoresizingMaskIntoConstraints = false
        container.clipsToBounds = true
        container.addSubview(placement)
        NSLayoutConstraint.activate([
            placement.topAnchor.constraint(equalTo: container.topAnchor),
            placement.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            placement.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        channel.setMethodCallHandler { [weak self] call, result in
            guard call.method == "ready" else { return result(FlutterMethodNotImplemented) }
            self?.tellHeight()
            result(nil)
        }
        placement.onHeightChange = { [weak self] height in
            self?.height = height
            self?.tellHeight()
        }
    }

    private func tellHeight() {
        channel.invokeMethod("height", arguments: Double(height))
    }

    func view() -> UIView { container }

    deinit {
        channel.setMethodCallHandler(nil)
    }
}
