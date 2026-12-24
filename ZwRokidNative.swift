import Foundation

private final class RokidReply: NSObject {
    let callback: ([String]) -> Void
    init(_ callback: @escaping ([String]) -> Void) { self.callback = callback }
    @objc func deliver(_ values: [String]) { callback(values) }
}

public final class ZwRokidNative: NSObject {
    private static var driver: AnyObject?
    public static func supported() -> Bool {
        if #available(iOS 16.0, *) {
            return Bundle.main.privateFrameworksURL.map {
                FileManager.default.fileExists(atPath: $0.appendingPathComponent("ZWRokid.framework/ZWRokid").path)
            } ?? false
        }
        return false
    }

    public static func call(_ op: String, _ value: String, _ callback: @escaping ([String]) -> Void) {
        if driver == nil && supported(), let root = Bundle.main.privateFrameworksURL,
           let bundle = Bundle(url: root.appendingPathComponent("ZWRokid.framework")), bundle.load() {
            driver = NSClassFromString("ZWRokidSession")
        }
        guard let driver else { callback(["请使用包含眼镜插件的 iOS 16 或更高版本客户端", "{}"]); return }
        _ = driver.perform(NSSelectorFromString("run:reply:"), with: [op, value] as NSArray, with: RokidReply(callback))
    }

    public static func handleOpenURL(_ url: URL) -> Bool {
        guard driver != nil, url.scheme?.lowercased() == "tcwangagent",
              url.host?.lowercased() == "auth", url.path == "/callback" else { return false }
        call("url", url.absoluteString) { _ in }
        return true
    }
}
