#if os(iOS)
import Foundation
import UniformTypeIdentifiers
import UserNotifications

/// Adds a Harkstar notification's image, as iOS shows images: through a notification service
/// extension, which an app adds as a target of its own (contract §8). The extension's class is this
/// one, or a subclass:
///
/// ```swift
/// import HarkstarNotificationService
///
/// class NotificationService: HarkstarNotificationService {}
/// ```
///
/// The image is where Firebase puts a notification's image for Apple's devices, `fcm_options.image`,
/// or `image` in the data. Fetched within the same limits as the Android library's — `https` only,
/// five seconds in all, a megabyte — and a notification whose image cannot be had is shown without
/// one, never held back or lost. Needs no Firebase in the extension.
///
/// A subclass that changes the content further overrides `didReceive(_:withContentHandler:)` and calls
/// `super` with its own handler.
open class HarkstarNotificationService: UNNotificationServiceExtension, @unchecked Sendable {
    /// The most bytes an image may have: a megabyte, as on Android.
    public static let maxImageBytes = 1024 * 1024
    /// How long fetching an image may take, all of it: five seconds, as on Android.
    public static let imageTimeout: TimeInterval = 5

    private let lock = NSLock()
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var content: UNMutableNotificationContent?
    private var task: URLSessionDataTask?

    override open func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            contentHandler(request.content)
            return
        }
        lock.lock()
        self.contentHandler = contentHandler
        self.content = content
        lock.unlock()

        guard let url = Self.imageURL(content.userInfo) else {
            deliver()
            return
        }
        fetch(url) { [weak self] file in
            guard let self else { return }
            if let file, let attachment = try? UNNotificationAttachment(identifier: "image", url: file) {
                self.attach(attachment)
            }
            self.deliver()
        }
    }

    /// iOS is about to stop the extension: shown as it is, without the image.
    override open func serviceExtensionTimeWillExpire() {
        lock.lock()
        let task = self.task
        lock.unlock()
        task?.cancel()
        deliver()
    }

    private func attach(_ attachment: UNNotificationAttachment) {
        lock.lock()
        content?.attachments = [attachment]
        lock.unlock()
    }

    /// Hands the content to iOS, once.
    private func deliver() {
        lock.lock()
        let handler = contentHandler
        let content = self.content
        contentHandler = nil
        lock.unlock()
        if let handler, let content { handler(content) }
    }

    /// Where the image is, if anywhere: `https` only, as Android takes it.
    static func imageURL(_ userInfo: [AnyHashable: Any]) -> URL? {
        let options = userInfo["fcm_options"] as? [String: Any]
        let text = options?["image"] as? String ?? userInfo["image"] as? String
        guard let text, let url = URL(string: text), url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    private func fetch(_ url: URL, completion: @escaping @Sendable (URL?) -> Void) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = Self.imageTimeout
        configuration.timeoutIntervalForResource = Self.imageTimeout
        let session = URLSession(configuration: configuration)
        let task = session.dataTask(with: url) { data, response, error in
            session.finishTasksAndInvalidate()
            guard error == nil, let data, !data.isEmpty, data.count <= Self.maxImageBytes,
                  let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
                  let type = Self.imageType(http.mimeType, url) else {
                completion(nil)
                return
            }
            // iOS takes an attachment's type from its file's extension.
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(type.preferredFilenameExtension ?? "jpg")
            do {
                try data.write(to: file)
                completion(file)
            } catch {
                completion(nil)
            }
        }
        remember(task)
        task.resume()
    }

    private func remember(_ task: URLSessionDataTask) {
        lock.lock()
        self.task = task
        lock.unlock()
    }

    /// An image type iOS can attach: from the answer's MIME type, else the URL's extension.
    private static func imageType(_ mime: String?, _ url: URL) -> UTType? {
        let candidates = [mime.flatMap { UTType(mimeType: $0) }, UTType(filenameExtension: url.pathExtension)]
        return candidates.compactMap { $0 }.first { $0.conforms(to: .image) }
    }
}
#endif
