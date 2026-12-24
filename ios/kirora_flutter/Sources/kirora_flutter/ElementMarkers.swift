@preconcurrency import Flutter
import UIKit
#if !KIRORA_BUNDLED
@_spi(Wrapper) import Kirora
#endif

/// `KiroraElement` in Dart: a widget isn't a view, so each has an invisible one here, over it in
/// the Flutter view, for the SDK's tooltips to point at. Dart says where, and when the widget can't
/// be seen. Used on the main thread only.
@MainActor
final class ElementMarkers {
    private struct Marker {
        var id: String
        /// Nil while the widget can't be seen.
        var frame: CGRect?
        var view: UIView?
    }

    private let channel: FlutterMethodChannel
    private weak var registrar: FlutterPluginRegistrar?
    private var markers: [Int: Marker] = [:]

    init(registrar: FlutterPluginRegistrar) {
        self.registrar = registrar
        channel = FlutterMethodChannel(name: "io.kirora.flutter/elements", binaryMessenger: registrar.messenger())
        channel.setMethodCallHandler { [weak self] call, result in
            MainActor.assumeIsolated { self?.handle(call, result) }
        }
    }

    private func handle(_ call: FlutterMethodCall, _ result: FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        let key = args["key"] as? Int
        switch call.method {
        case "set":
            guard let key = key else { break }
            func number(_ name: String) -> CGFloat { CGFloat((args[name] as? NSNumber)?.doubleValue ?? 0) }
            let visible = args["visible"] as? Bool == true
            var marker = Marker(id: args["id"] as? String ?? "", frame: nil, view: markers[key]?.view)
            if visible { marker.frame = CGRect(x: number("x"), y: number("y"), width: number("width"), height: number("height")) }
            let placed = place(&marker)
            markers[key] = marker
            return result(placed)
        case "remove":
            if let key = key { Self.remove(markers.removeValue(forKey: key)?.view) }
        case "reset":
            clear()
        default:
            return result(FlutterMethodNotImplemented)
        }
        result(nil)
    }

    /// False when there is no Flutter view to put the marker in: Dart sends the element again.
    private func place(_ marker: inout Marker) -> Bool {
        guard let parent = registrar?.viewController?.view else { return false }
        let view = marker.view ?? Self.newView()
        marker.view = view
        // The app may show this engine in another Flutter view by now.
        if view.superview !== parent { parent.addSubview(view) }
        if let frame = marker.frame { view.frame = frame }
        view.isHidden = marker.frame == nil
        if view.kiroraElementId != marker.id { view.kiroraElementId = marker.id }
        return true
    }

    private static func newView() -> UIView {
        let view = UIView()
        // Clear, not transparent: the SDK takes a view with no alpha as hidden.
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    /// Asks Dart to scroll the element into view. Dart moves its marker before it answers.
    func scroll(to elementId: String) async -> Bool {
        await withCheckedContinuation { continuation in
            let reply = AnswerOnce(continuation)
            channel.invokeMethod("scrollToElement", arguments: elementId) { reply.resume($0 as? Bool ?? false) }
            // The SDK stops waiting after 1.5 s; the question ends even if the engine goes away.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { reply.resume(false) }
        }
    }

    private static func remove(_ view: UIView?) {
        view?.kiroraElementId = nil
        view?.removeFromSuperview()
    }

    private func clear() {
        markers.values.forEach { Self.remove($0.view) }
        markers = [:]
    }

    func dispose() {
        channel.setMethodCallHandler(nil)
        clear()
    }
}
