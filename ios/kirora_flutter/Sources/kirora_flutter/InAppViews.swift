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

private final class WindowAwareView: UIView {
    var onWindowChange: (@MainActor () -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChange?()
    }
}

/// `KiroraPlacement` in Dart: the SDK's placement, and a channel that tells Dart how tall its
/// message is. The placement has Flutter's width and its message's own height.
///
/// Flutter takes the view out of its window while another page covers it, or it's scrolled away. The
/// SDK then takes the message down, and asks Kirora for one again once the view is back. Its height
/// is kept meanwhile, so the page doesn't jump.
private final class PlacementPlatformView: NSObject, FlutterPlatformView {
    /// How long a view that is back waits for its message before it closes: the SDK's own request
    /// takes 3 seconds at most.
    private static let returnLimit: TimeInterval = 4
    /// How late the SDK may still say that the message left: it checks four times a second, then
    /// animates it out.
    private static let leavingLimit: TimeInterval = 1

    private let container = WindowAwareView()
    private let channel: FlutterMethodChannel
    private var height: CGFloat = 0
    /// The message left because the view was out of its window: `height` is still what it had.
    private var isKeepingHeight = false
    private var closing: DispatchWorkItem?
    /// When the view last came back to a window, until its message has a height again.
    private var returnedAt: Date?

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
            self?.reportHeight()
            result(nil)
        }
        placement.onHeightChange = { [weak self] height in self?.heightChanged(to: height) }
        container.onWindowChange = { [weak self] in self?.windowChanged() }
    }

    @MainActor
    private func heightChanged(to newHeight: CGFloat) {
        if newHeight == 0, height > 0 {
            let justReturned = returnedAt.map { Date().timeIntervalSince($0) < Self.leavingLimit } ?? false
            if container.window == nil || justReturned {
                isKeepingHeight = true
                closeUnlessMessageReturns()
                return
            }
        }
        isKeepingHeight = false
        returnedAt = nil
        closing?.cancel()
        height = newHeight
        reportHeight()
    }

    @MainActor
    private func windowChanged() {
        returnedAt = container.window == nil ? nil : Date()
        closeUnlessMessageReturns()
    }

    @MainActor
    private func closeUnlessMessageReturns() {
        closing?.cancel()
        guard isKeepingHeight, container.window != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            // The SDK doesn't say 0 again when no message comes back.
            MainActor.assumeIsolated { self?.heightChanged(to: 0) }
        }
        closing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.returnLimit, execute: work)
    }

    private func reportHeight() {
        channel.invokeMethod("height", arguments: Double(height))
    }

    func view() -> UIView { container }

    deinit {
        channel.setMethodCallHandler(nil)
    }
}
