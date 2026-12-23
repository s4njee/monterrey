import Flutter
import UIKit
import UniformTypeIdentifiers
import WidgetKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    IncomingFiles.shared.take(connectionOptions.urlContexts)
    ContinueReading.shared.take(connectionOptions.urlContexts)
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    super.scene(scene, openURLContexts: URLContexts)
    IncomingFiles.shared.take(URLContexts)
    ContinueReading.shared.take(URLContexts)
  }
}

/// The Continue reading widget (B12.7): what it shows goes into the folder shared with it,
/// and a tap on it comes back as a cafe://read/ address. lib/data/home_widget.dart is the
/// other end.
class ContinueReading {
  static let shared = ContinueReading()

  private var channel: FlutterMethodChannel?
  private var ready = false
  private var tapped: String?

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "dev.monterrey/widget", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return result(nil) }
      switch call.method {
      case "ready":
        self.ready = true
        result(self.tapped)
        self.tapped = nil
      case "show":
        self.show(call.arguments as? [String: Any])
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
  }

  func take(_ contexts: Set<UIOpenURLContext>) {
    guard let url = contexts.map({ $0.url }).first(where: { $0.scheme == "cafe" && $0.host == "read" })
    else { return }
    let book = url.lastPathComponent
    guard !book.isEmpty, book != "/" else { return }
    if ready {
      channel?.invokeMethod("open", arguments: book)
    } else {
      tapped = book
    }
  }

  private func show(_ book: [String: Any]?) {
    let files = FileManager.default
    // None when the app was signed without its group: the widget then says to open Cafe.
    guard
      let folder = files.containerURL(
        forSecurityApplicationGroupIdentifier: "group.dev.monterrey.monterrey")
    else { return }
    let reading = folder.appendingPathComponent("continue.json")
    let cover = folder.appendingPathComponent("continue-cover")
    try? files.removeItem(at: reading)
    try? files.removeItem(at: cover)
    if let book = book {
      // A widget has little memory, so it gets the cover small.
      if let path = book["cover"] as? String, let image = UIImage(contentsOfFile: path),
        image.size.height > 0
      {
        let height = min(image.size.height, 400)
        let size = CGSize(width: image.size.width * height / image.size.height, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).jpegData(
          withCompressionQuality: 0.85
        ) { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        try? small.write(to: cover, options: .atomic)
      }
      let shown: [String: Any] = [
        "book": book["book"] as? String ?? "",
        "title": book["title"] as? String ?? "",
        "author": book["author"] as? String ?? "",
        "percent": book["percent"] as? Int ?? 0,
      ]
      try? JSONSerialization.data(withJSONObject: shown).write(to: reading, options: .atomic)
    }
    WidgetCenter.shared.reloadAllTimelines()
  }
}

/// Books other apps open with this one, share to it or drop on it (B11.2, B11.3), and
/// quotes dragged out of it. lib/data/incoming_files.dart is the other end.
class IncomingFiles: NSObject, UIDropInteractionDelegate, UIDragInteractionDelegate {
  static let shared = IncomingFiles()

  private var channel: FlutterMethodChannel?
  private var ready = false
  private var waiting: [[String: Any]] = []
  private let copying = DispatchQueue(label: "dev.monterrey.files", qos: .userInitiated)

  /// The quote under the finger, set by the app as it's touched.
  private var quote: String?

  private static let kinds: [UTType] =
    [.epub, .pdf] + ["cbz", "cbr"].compactMap { UTType(filenameExtension: $0) }

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "dev.monterrey/files", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return result(nil) }
      switch call.method {
      case "ready":
        self.ready = true
        result(self.waiting)
        self.waiting = []
      case "drag":
        self.quote = call.arguments as? String
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
  }

  /// Takes dropped books, and lets quotes be dragged, anywhere in [view].
  func watch(_ view: UIView) {
    view.addInteraction(UIDropInteraction(delegate: self))
    let drag = UIDragInteraction(delegate: self)
    drag.isEnabled = true // off by default on an iPhone
    view.addInteraction(drag)
  }

  func take(_ contexts: Set<UIOpenURLContext>) {
    let urls = contexts.map { $0.url }.filter { $0.isFileURL }
    guard !urls.isEmpty else { return }
    copying.async {
      // iOS doesn't say whether a file was opened or shared, so the app asks.
      self.deliver(urls.compactMap { self.copy($0, name: $0.lastPathComponent) })
    }
  }

  private func copy(_ url: URL, name: String) -> [String: Any]? {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let files = FileManager.default
    let folder = files.temporaryDirectory
      .appendingPathComponent("incoming/\(UUID().uuidString)", isDirectory: true)
    let copy = folder.appendingPathComponent(name)
    do {
      try files.createDirectory(at: folder, withIntermediateDirectories: true)
      try files.copyItem(at: url, to: copy)
    } catch {
      return nil
    }
    // iOS leaves what it hands over in Documents/Inbox.
    if url.deletingLastPathComponent().lastPathComponent == "Inbox" {
      try? files.removeItem(at: url)
    }
    return ["path": copy.path, "name": name, "shared": true]
  }

  private func deliver(_ files: [[String: Any]]) {
    DispatchQueue.main.async {
      if self.ready {
        self.channel?.invokeMethod("opened", arguments: files)
      } else {
        self.waiting += files
      }
    }
  }

  // MARK: Dropping books here

  func dropInteraction(
    _ interaction: UIDropInteraction, canHandle session: UIDropSession
  ) -> Bool {
    session.localDragSession == nil
      && session.hasItemsConforming(toTypeIdentifiers: IncomingFiles.kinds.map { $0.identifier })
  }

  func dropInteraction(
    _ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession
  ) -> UIDropProposal {
    UIDropProposal(operation: .copy)
  }

  func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
    let group = DispatchGroup()
    var files: [[String: Any]] = []
    for item in session.items {
      let provider = item.itemProvider
      guard
        let kind = IncomingFiles.kinds.first(where: {
          provider.hasItemConformingToTypeIdentifier($0.identifier)
        })
      else { continue }
      group.enter()
      _ = provider.loadFileRepresentation(forTypeIdentifier: kind.identifier) { url, _ in
        // The file is gone once this returns, so it's copied here.
        var copied: [String: Any]?
        if let url = url {
          var name = provider.suggestedName ?? url.lastPathComponent
          name = name.replacingOccurrences(of: "/", with: "_")
          if (name as NSString).pathExtension.lowercased() != url.pathExtension.lowercased() {
            name += "." + url.pathExtension
          }
          copied = self.copy(url, name: name)
        }
        DispatchQueue.main.async {
          if let copied = copied { files.append(copied) }
          group.leave()
        }
      }
    }
    group.notify(queue: .main) { self.deliver(files) }
  }

  // MARK: Dragging a quote out

  func dragInteraction(
    _ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession
  ) -> [UIDragItem] {
    guard let quote = quote else { return [] }
    let item = UIDragItem(itemProvider: NSItemProvider(object: quote as NSString))
    item.localObject = quote
    return [item]
  }

  func dragInteraction(
    _ interaction: UIDragInteraction, previewForLifting item: UIDragItem, session: UIDragSession
  ) -> UITargetedDragPreview? {
    guard let view = interaction.view, let quote = item.localObject as? String else { return nil }
    let label = UILabel()
    label.text = quote
    label.numberOfLines = 4
    label.font = .preferredFont(forTextStyle: .callout)
    label.textColor = .label
    let size = label.sizeThatFits(CGSize(width: 260, height: CGFloat.greatestFiniteMagnitude))
    let card = UIView(
      frame: CGRect(x: 0, y: 0, width: min(size.width, 260) + 24, height: size.height + 24))
    card.backgroundColor = .secondarySystemBackground
    label.frame = card.bounds.insetBy(dx: 12, dy: 12)
    card.addSubview(label)
    return UITargetedDragPreview(
      view: card, parameters: UIDragPreviewParameters(),
      target: UIDragPreviewTarget(container: view, center: session.location(in: view)))
  }
}
