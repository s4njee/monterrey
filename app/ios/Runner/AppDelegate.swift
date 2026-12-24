import AVFoundation
import Flutter
import MediaPlayer
import PDFKit
import UIKit
import WebKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    excludeLibraryFromBackup()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  private func excludeLibraryFromBackup() {
    guard var directory = try? FileManager.default.url(
      for: .applicationSupportDirectory,
      in: .userDomainMask,
      appropriateFor: nil,
      create: true
    ) else { return }
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? directory.setResourceValues(values)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    InlineFilms.allow()
    // Files on this device that the reader plugin takes for the app's own:
    // fonts an admin uploaded (B3.9), and its page script with ours added.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MonterreyFonts") {
      FlutterMethodChannel(name: "dev.monterrey/fonts", binaryMessenger: registrar.messenger())
        .setMethodCallHandler { call, result in
          let arguments = call.arguments as? [String: Any]
          switch call.method {
          case "serve":
            result(ReaderBundle.serveFonts(from: arguments?["dir"] as? String ?? ""))
          case "tools":
            result(ReaderBundle.serveTools(at: arguments?["path"] as? String ?? ""))
          default:
            result(FlutterMethodNotImplemented)
          }
        }
    }
    // Books from other apps (B11.2, B11.3).
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MonterreyFiles") {
      IncomingFiles.shared.attach(registrar.messenger())
    }
    // The Continue reading widget (B12.7).
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MonterreyWidget") {
      ContinueReading.shared.attach(registrar.messenger())
    }
    // Look up (B4.6): the system's dictionary, one tap from the app's own.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MonterreyLookup") {
      FlutterMethodChannel(name: "dev.monterrey/lookup", binaryMessenger: registrar.messenger())
        .setMethodCallHandler { call, result in
          let arguments = call.arguments as? [String: Any]
          // A page of the Manga page's sites (B9.6), in the browser.
          if call.method == "open" {
            guard let address = arguments?["url"] as? String, let url = URL(string: address),
              url.scheme == "https"
            else { return result(FlutterError(code: "unavailable", message: nil, details: nil)) }
            return UIApplication.shared.open(url) { opened in
              result(opened ? nil : FlutterError(code: "unavailable", message: nil, details: nil))
            }
          }
          guard call.method == "lookUp" else { return result(FlutterMethodNotImplemented) }
          var top = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }
            .first
          while let over = top?.presentedViewController { top = over }
          guard let view = top, let term = arguments?["text"] as? String, !term.isEmpty else {
            return result(FlutterError(code: "unavailable", message: nil, details: nil))
          }
          view.present(UIReferenceLibraryViewController(term: term), animated: true)
          result(nil)
        }
    }
    // The reader's keys (B5.1): an iPad lists them while Command is held, and
    // sends them to the app even when the book's own page has the keyboard.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MonterreyKeys") {
      let channel = FlutterMethodChannel(
        name: "dev.monterrey/keys", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        guard call.method == "show" else { return result(FlutterMethodNotImplemented) }
        ReaderKeys.shared.show(call.arguments as? [[String: Any]] ?? []) { command in
          channel.invokeMethod("command", arguments: command)
        }
        result(nil)
      }
    }
    // What a tap at the sides of the book's pages does (B5.3, tap-zones.js).
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MonterreyPages") {
      FlutterMethodChannel(name: "dev.monterrey/pages", binaryMessenger: registrar.messenger())
        .setMethodCallHandler { call, result in
          if call.method == "pencil" { return pencil(call.arguments as? [String: Any] ?? [:], result) }
          // Players in the book's pages (B15.6, media.js).
          if call.method == "shown" || call.method == "quiet" {
            let path = (call.arguments as? String).flatMap { try? JSONEncoder().encode([$0]) }
              .flatMap { String(data: $0, encoding: .utf8) }
            let script = path.map { "window.__cafeShown && __cafeShown(\($0)[0])" } ?? "window.__cafeQuiet && __cafeQuiet()"
            for page in webViews() { page.evaluateJavaScript(script) }
            return result(nil)
          }
          if call.method == "drawing" {
            return drawing(call.arguments as? [String: Any] ?? [:], result)
          }
          if call.method == "aid" { return aid(call.arguments as? [String: Any] ?? [:], result) }
          guard call.method == "tapZones", let arguments = call.arguments as? [String: Any],
            let mode = arguments["mode"] as? String, mode.allSatisfy({ $0.isLetter })
          else { return result(FlutterMethodNotImplemented) }
          let rtl = arguments["rtl"] as? Bool ?? false
          for page in webViews() {
            page.evaluateJavaScript(
              "window.__cafeTapZones && __cafeTapZones('\(mode)', \(rtl))")
          }
          result(nil)
        }
    }
    // How a PDF's pages are coloured (B6.3), cropped (B6.4) and marked (B6.6).
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MonterreyPdf") {
      let channel = FlutterMethodChannel(
        name: "dev.monterrey/pdf", binaryMessenger: registrar.messenger())
      PdfPages.shared.chosen = { channel.invokeMethod("selected", arguments: $0) }
      channel.setMethodCallHandler(PdfPages.shared.handle)
    }
    // Reading a PDF aloud (B15.5), or playing an EPUB's own recording (B15.6). For other EPUBs the
    // reader plugin has a voice of its own.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MonterreySpeech") {
      BookVoice.shared.attach(registrar.messenger())
    }
    // The reader's device channel: the battery level for its clock (TAB-8),
    // which hides the status bar (0 to 100, or -1 where it isn't known, as in
    // the simulator), and the rotation lock (TAB-6).
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MonterreyDevice") {
      FlutterMethodChannel(name: "dev.monterrey/device", binaryMessenger: registrar.messenger())
        .setMethodCallHandler { call, result in
          switch call.method {
          case "battery":
            UIDevice.current.isBatteryMonitoringEnabled = true
            let level = UIDevice.current.batteryLevel
            result(level < 0 ? -1 : Int((level * 100).rounded()))
          case "model":
            result(deviceModel())
          case "timeZone":
            result(TimeZone.current.identifier)
          // Low Power Mode, and how warm the device is: 0 to 3 (B16.2, B16.9).
          case "savingPower":
            result(ProcessInfo.processInfo.isLowPowerModeEnabled)
          case "heat":
            result(ProcessInfo.processInfo.thermalState.rawValue)
          case "holdOrientation":
            result(MonterreyViewController.hold(call.arguments as? Bool ?? false))
          default:
            result(FlutterMethodNotImplemented)
          }
        }
    }
  }
}

/// What the reader asks of a PDF's pages that flutter_readium 0.10.1 has no
/// setting for: dark pages (B6.3), cropped margins (B6.4), and highlights and a
/// menu for selected text (B6.6). lib/reader/pdf_engine.dart asks.
/// PDFKit can't take a colour filter on iOS, but it asks each page to draw
/// itself, so Readium's pages become ReaderPdfPage as they come into view.
class PdfPages: NSObject {
  static let shared = PdfPages()

  /// White paper and black text become these; nil shows pages as made.
  fileprivate var page: UIColor?
  fileprivate var ink: UIColor?
  private var around = UIColor.white
  private weak var view: PDFView?
  /// Whether a column of pages shows them whole, not as wide as the screen.
  private var whole = false
  /// Readium 3.11 takes a column of pages to its smallest scale, a quarter,
  /// just before it's put on screen; it's fitted again once it's there.
  private var shrunk = false
  private var menuAdded = false
  /// The word a pencil came down on (B7.5), in its page's text.
  private var pencilFrom: (page: PDFPage, word: NSRange)?

  /// Tells the app what was done with selected text.
  var chosen: (([String: Any]) -> Void)?
  private var actions: [(id: String, title: String)] = []

  /// A highlight: its lines are fractions of the whole page, from the top left.
  fileprivate struct Mark {
    let id: String
    let colour: UIColor
    let underline: Bool
    let lines: [CGRect]

    /// What's coloured: a line's words, or only below them (B7.3).
    var drawn: [CGRect] {
      guard underline else { return lines }
      return lines.map {
        CGRect(x: $0.minX, y: $0.maxY - $0.height * 0.1, width: $0.width, height: $0.height * 0.1)
      }
    }
  }
  private var marks: [Int: [Mark]] = [:]

  /// What's shown of the odd and the even pages, and the pages left whole.
  private struct Crop: Equatable {
    let odd: CGRect
    let even: CGRect
    let whole: Set<Int>
  }
  private var crop: Crop?
  /// The document the crop was last put on, and its pages' own boxes.
  private weak var cropped: PDFDocument?
  private var boxes: [CGRect] = []
  /// The book opened apart from the view, for its text and pictures.
  private var file: PDFDocument?
  private let drawing = DispatchQueue(label: "dev.monterrey.pdf", qos: .userInitiated)

  func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "look":
      look(
        page: (arguments["page"] as? NSNumber).map { PdfPages.colour($0) },
        ink: (arguments["ink"] as? NSNumber).map { PdfPages.colour($0) },
        around: PdfPages.colour(arguments["around"] as? NSNumber ?? 0xFFFF_FFFF),
        crop: PdfPages.crop(arguments["crop"] as? [String: Any]),
        whole: arguments["whole"] as? Bool ?? false)
      result(nil)
    case "open":
      actions = (arguments["actions"] as? [[String: String]] ?? []).compactMap {
        guard let id = $0["id"], let title = $0["title"] else { return nil }
        return (id, title)
      }
      marks = [:]
      file = (arguments["path"] as? String).flatMap { PDFDocument(url: URL(fileURLWithPath: $0)) }
      result(true)
    case "close":
      actions = []
      marks = [:]
      crop = nil
      file = nil
      result(nil)
    case "marks":
      marks = [:]
      for mark in arguments["marks"] as? [[String: Any]] ?? [] {
        guard let id = mark["id"] as? String, let page = mark["page"] as? Int,
          let colour = mark["colour"] as? NSNumber
        else { continue }
        let lines = (mark["rects"] as? [Any] ?? []).compactMap(PdfPages.box)
        marks[page, default: []].append(
          Mark(
            id: id, colour: PdfPages.colour(colour, seeThrough: true),
            underline: mark["underline"] as? Bool ?? false, lines: lines))
      }
      if let view = view, view.document != nil { redraw(view) }
      result(nil)
    case "tap":
      result(tapped(CGPoint(x: arguments["x"] as? Double ?? -1, y: arguments["y"] as? Double ?? -1)))
    case "pencil":
      let point = CGPoint(x: arguments["x"] as? Double ?? -1, y: arguments["y"] as? Double ?? -1)
      result(pencil(arguments["step"] as? String ?? "", at: point))
    case "text":
      let page = (arguments["page"] as? Int ?? 0) - 1
      guard let file = file, page >= 0, page < file.pageCount else { return result(nil) }
      drawing.async {
        let text = file.page(at: page)?.string ?? ""
        DispatchQueue.main.async { result(text) }
      }
    case "lines":
      // Where a part of that text is, line by line (B15.5).
      let page = (arguments["page"] as? Int ?? 0) - 1
      let start = arguments["start"] as? Int ?? 0, end = arguments["end"] as? Int ?? 0
      guard let file = file, page >= 0, page < file.pageCount, start >= 0, end > start else { return result([]) }
      drawing.async {
        let lines = file.page(at: page).map { PdfPages.lines(on: $0, NSRange(location: start, length: end - start)) }
        DispatchQueue.main.async { result(lines ?? []) }
      }
    case "draw":
      let pages = arguments["pages"] as? [Int] ?? []
      let width = arguments["width"] as? Int ?? 200
      guard let file = file else { return result(nil) }
      drawing.async {
        let drawn = pages.map { number in
          autoreleasepool {
            (number < 1 ? nil : file.page(at: number - 1))
              .flatMap { PdfPages.picture($0, width: width) } ?? NSNull() as Any
          }
        }
        DispatchQueue.main.async { result(drawn) }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// The boxes of a part of a page's text, as fractions of the whole page.
  private static func lines(on page: PDFPage, _ range: NSRange) -> [[Double]] {
    guard range.location + range.length <= page.numberOfCharacters,
      let part = page.selection(for: range)
    else { return [] }
    let whole = page.bounds(for: .cropBox)
    return part.selectionsByLine().compactMap { line in
      let place = line.bounds(for: page)
      guard !place.isEmpty else { return nil }
      let box = seen(place, box: whole, rotation: page.rotation)
      return [box.minX, box.minY, box.maxX, box.maxY].map(Double.init)
    }
  }

  /// A whole page as made, as RGBA.
  private static func picture(_ page: PDFPage, width: Int) -> Any? {
    var size = page.bounds(for: .cropBox).size
    if page.rotation % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
    guard size.width > 0, size.height > 0 else { return nil }
    let height = min(4096, max(1, Int(CGFloat(width) * size.height / size.width)))
    var pixels = Data(count: width * height * 4)
    let done = pixels.withUnsafeMutableBytes { bytes -> Bool in
      guard
        let context = CGContext(
          data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.setFillColor(UIColor.white.cgColor)
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
      context.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
      page.draw(with: .cropBox, to: context)
      return true
    }
    return done
      ? ["width": width, "height": height, "pixels": FlutterStandardTypedData(bytes: pixels)] : nil
  }

  /// [left, top, right, bottom] as sent by the app.
  private static func box(_ raw: Any?) -> CGRect? {
    guard let sides = (raw as? [NSNumber])?.map({ CGFloat($0.doubleValue) }), sides.count == 4
    else { return nil }
    return CGRect(x: sides[0], y: sides[1], width: sides[2] - sides[0], height: sides[3] - sides[1])
  }

  private static func crop(_ raw: [String: Any]?) -> Crop? {
    guard let odd = box(raw?["odd"]), let even = box(raw?["even"]) else { return nil }
    return Crop(odd: odd, even: even, whole: Set(raw?["whole"] as? [Int] ?? []))
  }

  /// A page's own box, before any cropping.
  private func box(of index: Int, _ page: PDFPage) -> CGRect {
    boxes.indices.contains(index) ? boxes[index] : page.bounds(for: .cropBox)
  }

  /// Puts the crop on every page of the view's document, or takes it off. It's
  /// the open document's own copy: the file is only read.
  private func cropPages(of document: PDFDocument) {
    if cropped !== document {
      guard crop != nil else { return }
      cropped = document
      boxes = (0..<document.pageCount).map { document.page(at: $0)?.bounds(for: .cropBox) ?? .zero }
    }
    for index in boxes.indices {
      guard let page = document.page(at: index) else { continue }
      var part = CGRect(x: 0, y: 0, width: 1, height: 1)
      if let crop = crop, !crop.whole.contains(index + 1) {
        part = index % 2 == 0 ? crop.odd : crop.even
      }
      page.setBounds(PdfPages.onPage(part, box: boxes[index], rotation: page.rotation), for: .cropBox)
    }
  }

  /// A part of a page as it's seen, in the page's own space: from the bottom
  /// left, and before it's rotated.
  fileprivate static func onPage(_ part: CGRect, box: CGRect, rotation: Int) -> CGRect {
    let turned: CGRect
    switch ((rotation % 360) + 360) % 360 {
    case 90: turned = CGRect(x: part.minY, y: 1 - part.maxX, width: part.height, height: part.width)
    case 180: turned = CGRect(x: 1 - part.maxX, y: 1 - part.maxY, width: part.width, height: part.height)
    case 270: turned = CGRect(x: 1 - part.maxY, y: part.minX, width: part.height, height: part.width)
    default: turned = part
    }
    return CGRect(
      x: box.minX + turned.minX * box.width, y: box.maxY - turned.maxY * box.height,
      width: turned.width * box.width, height: turned.height * box.height)
  }

  /// The other way: a place on a page as fractions of it as it's seen.
  private static func seen(_ place: CGRect, box: CGRect, rotation: Int) -> CGRect {
    let part = CGRect(
      x: (place.minX - box.minX) / box.width, y: (box.maxY - place.maxY) / box.height,
      width: place.width / box.width, height: place.height / box.height)
    switch ((rotation % 360) + 360) % 360 {
    case 90: return CGRect(x: 1 - part.maxY, y: part.minX, width: part.height, height: part.width)
    case 180: return CGRect(x: 1 - part.maxX, y: 1 - part.maxY, width: part.width, height: part.height)
    case 270: return CGRect(x: part.minY, y: 1 - part.maxX, width: part.height, height: part.width)
    default: return part
    }
  }

  /// Draws a page's highlights over it, before a dark theme turns it.
  fileprivate func drawMarks(on page: PDFPage, box: PDFDisplayBox, to context: CGContext) {
    guard !marks.isEmpty, let index = page.document?.index(for: page),
      let marks = marks[index + 1]
    else { return }
    context.saveGState()
    page.transform(context, for: box)
    // The text stays as dark as it is under them.
    context.setBlendMode(.multiply)
    let whole = self.box(of: index, page)
    for mark in marks {
      context.setFillColor(mark.colour.cgColor)
      for line in mark.drawn {
        context.fill(PdfPages.onPage(line, box: whole, rotation: page.rotation))
      }
    }
    context.restoreGState()
  }

  /// The highlight at a point of the view, the smallest when they overlap.
  private func mark(at point: CGPoint, in view: PDFView) -> Mark? {
    guard let page = view.page(for: point, nearest: false),
      let index = view.document?.index(for: page)
    else { return nil }
    let place = view.convert(point, to: page)
    let whole = box(of: index, page)
    func area(_ mark: Mark) -> CGFloat { mark.lines.reduce(0) { $0 + $1.width * $1.height } }
    return (marks[index + 1] ?? []).filter { mark in
      mark.lines.contains {
        // The gap between two lines is part of it too.
        let line = $0.insetBy(dx: 0, dy: -$0.height * 0.3)
        return PdfPages.onPage(line, box: whole, rotation: page.rotation).contains(place)
      }
    }.min { area($0) < area($1) }
  }

  /// What a tap at a point of the window did: it put away a selection, or it
  /// opens the highlight whose id is returned.
  private func tapped(_ point: CGPoint) -> String? {
    guard let view = view, view.window != nil else { return nil }
    if view.currentSelection != nil {
      view.clearSelection()
      return ""
    }
    return mark(at: view.convert(point, from: nil), in: view)?.id
  }

  /// A pencil dragged over the text: whole words from where it came down,
  /// handed to the app when it's lifted. False when it isn't on text.
  private func pencil(_ step: String, at point: CGPoint) -> Bool {
    guard let view = view, view.window != nil else { return false }
    let place = view.convert(point, from: nil)
    if step == "start" {
      pencilFrom = nil
      view.clearSelection()
      guard let page = view.page(for: place, nearest: false) else { return false }
      guard let word = PdfPages.word(on: page, at: view.convert(place, to: page)) else { return false }
      pencilFrom = (page, word)
      view.setCurrentSelection(page.selection(for: word), animate: false)
      return true
    }
    guard let from = pencilFrom else { return false }
    if step == "move" || step == "end", view.page(for: place, nearest: false) === from.page,
      let word = PdfPages.word(on: from.page, at: view.convert(place, to: from.page))
    {
      let picked = from.page.selection(for: NSUnionRange(from.word, word))
      view.setCurrentSelection(picked, animate: false)
    }
    if step == "move" { return true }
    pencilFrom = nil
    if step == "end" { choose("pencil") } else { view.clearSelection() }
    return step == "end"
  }

  /// The word at a point of a page, as a part of the page's text.
  private static func word(on page: PDFPage, at point: CGPoint) -> NSRange? {
    guard let word = page.selectionForWord(at: point), word.numberOfTextRanges(on: page) > 0
    else { return nil }
    let range = word.range(at: 0, on: page)
    return range.length > 0 ? range : nil
  }

  /// Puts the reader's items in front of PDFKit's own in the menu over selected
  /// text. PDFKit shows it without asking the responders' buildMenu, so its
  /// delegate's answer is added to. Needs iOS 16; before, only Copy is offered.
  private func addToMenu(of view: PDFView) {
    guard #available(iOS 16.0, *), !menuAdded else { return }
    func find(_ view: UIView) -> UIEditMenuInteraction? {
      view.interactions.lazy.compactMap { $0 as? UIEditMenuInteraction }.first
        ?? view.subviews.lazy.compactMap(find).first
    }
    guard let delegate = find(view)?.delegate else { return }
    let selector = #selector(
      UIEditMenuInteractionDelegate.editMenuInteraction(_:menuFor:suggestedActions:))
    guard let method = class_getInstanceMethod(type(of: delegate), selector) else { return }
    typealias Answer = @convention(c) (AnyObject, Selector, AnyObject, AnyObject, NSArray) -> UIMenu?
    let own = unsafeBitCast(method_getImplementation(method), to: Answer.self)
    let added: @convention(block) (AnyObject, AnyObject, AnyObject, NSArray) -> UIMenu? = {
      delegate, interaction, configuration, suggested in
      let answer = own(delegate, selector, interaction, configuration, suggested)
      guard let items = PdfPages.shared.menu() else { return answer }
      return UIMenu(children: [items] + (answer.map { [$0] } ?? []))
    }
    method_setImplementation(method, imp_implementationWithBlock(added))
    menuAdded = true
  }

  /// The reader's items for the text selected in the PDF, if there's any.
  private func menu() -> UIMenu? {
    guard !actions.isEmpty, let view = view, view.window != nil, view.document != nil,
      let text = view.currentSelection?.string, !text.isEmpty
    else { return nil }
    return UIMenu(
      title: "", options: .displayInline,
      children: actions.map { action in
        UIAction(title: action.title) { [weak self] _ in self?.choose(action.id) }
      })
  }

  /// Sends the app the selected text and where it is. A selection over several
  /// pages keeps the part on its first: a highlight is on one page.
  func choose(_ action: String) {
    guard let view = view, let selection = view.currentSelection, let page = selection.pages.first,
      let index = view.document?.index(for: page)
    else { return }
    let whole = box(of: index, page)
    var text: [String] = []
    var rects: [[Double]] = []
    for line in selection.selectionsByLine() where line.pages.first === page {
      let place = line.bounds(for: page)
      guard !place.isEmpty else { continue }
      let part = PdfPages.seen(place, box: whole, rotation: page.rotation)
      rects.append([part.minX, part.minY, part.maxX, part.maxY].map(Double.init))
      text.append(line.string ?? "")
    }
    let range = selection.numberOfTextRanges(on: page) > 0 ? selection.range(at: 0, on: page) : NSRange()
    let all = (page.string ?? "") as NSString
    let end = min(all.length, range.location + range.length)
    let before = all.substring(with: NSRange(location: max(0, range.location - 100), length: min(100, range.location)))
    let after = all.substring(with: NSRange(location: end, length: min(100, all.length - end)))
    view.clearSelection()
    chosen?([
      "action": action, "page": index + 1, "text": PdfPages.joined(text.joined(separator: "\n")),
      "before": PdfPages.joined(before), "after": PdfPages.joined(after), "rects": rects,
    ])
  }

  /// Lines as running text: a word split over two is one again.
  private static func joined(_ text: String) -> String {
    text.replacingOccurrences(
      of: "-[\\r\\n]+(?=\\p{Ll})", with: "", options: .regularExpression
    ).replacingOccurrences(of: "\\s*[\\r\\n]+\\s*", with: " ", options: .regularExpression)
  }

  private override init() {
    super.init()
    for name in [
      Notification.Name.PDFViewDocumentChanged, .PDFViewVisiblePagesChanged, .PDFViewPageChanged,
      .PDFViewScaleChanged, .PDFViewSelectionChanged,
    ] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(changed(_:)), name: name, object: nil)
    }
  }

  static func colour(_ argb: NSNumber, seeThrough: Bool = false) -> UIColor {
    let value = argb.int64Value
    func part(_ shift: Int64) -> CGFloat { CGFloat((value >> shift) & 0xFF) / 255 }
    return UIColor(red: part(16), green: part(8), blue: part(0), alpha: seeThrough ? part(24) : 1)
  }

  private func look(page: UIColor?, ink: UIColor?, around: UIColor, crop: Crop?, whole: Bool) {
    let recrop = crop != self.crop
    let fitted = view.map(isFitted) ?? true
    self.whole = whole
    self.crop = crop
    self.page = page
    self.ink = ink
    self.around = around
    guard let view = view else { return }
    apply(to: view)
    if recrop, let document = view.document {
      cropPages(of: document)
      let page = view.currentPage
      // The pages are laid out again at their new size, unless zoomed into.
      view.layoutDocumentView()
      if fitted { fit(view) }
      if let page = page { view.go(to: page) }
    }
    redraw(view)
  }

  /// The scale Readium gives pages: all turning pages are whole, and a column
  /// fills the width or shows its largest page whole.
  private func fitting(_ view: PDFView) -> CGFloat {
    if view.isUsingPageViewController || !whole { return view.scaleFactorForSizeToFit }
    guard let document = view.document else { return view.scaleFactor }
    var largest = CGSize.zero
    for index in 0..<document.pageCount {
      guard let page = document.page(at: index) else { continue }
      let box = page.bounds(for: .cropBox).size
      let size = page.rotation % 180 == 0 ? box : CGSize(width: box.height, height: box.width)
      if size.width * size.height > largest.width * largest.height { largest = size }
    }
    guard largest.width > 0, largest.height > 0 else { return view.scaleFactor }
    return min(view.bounds.width / largest.width, view.bounds.height / largest.height)
  }

  private func isFitted(_ view: PDFView) -> Bool {
    let scale = fitting(view)
    return abs(view.scaleFactor - scale) < scale * 0.02
  }

  private func fit(_ view: PDFView) {
    let scale = fitting(view)
    guard scale > 0, !view.bounds.isEmpty else { return }
    if view.isUsingPageViewController { view.minScaleFactor = scale }
    view.scaleFactor = scale
  }

  /// Draws again what's drawn already. PDFKit has no call for it:
  /// annotationsChanged(on:) leaves the page as it was, and setNeedsDisplay on
  /// its layers leaves seams between tiles. It does start afresh for another
  /// display box.
  private func redraw(_ view: PDFView) {
    guard view.window != nil, !view.bounds.isEmpty else { return }
    let offset = scroller(view)?.contentOffset
    let scale = view.scaleFactor
    let box = view.displayBox
    view.displayBox = box == .mediaBox ? .cropBox : .mediaBox
    view.displayBox = box
    if view.scaleFactor != scale { view.scaleFactor = scale }
    if let offset = offset { scroller(view)?.contentOffset = offset }
  }

  private func scroller(_ view: UIView) -> UIScrollView? {
    for child in view.subviews {
      if let found = child as? UIScrollView ?? scroller(child) { return found }
    }
    return nil
  }

  @objc private func changed(_ note: Notification) {
    guard let view = note.object as? PDFView else { return }
    self.view = view
    addToMenu(of: view)
    if note.name == .PDFViewSelectionChanged { return }
    if view.window == nil {
      shrunk = !view.isUsingPageViewController && note.name == .PDFViewScaleChanged
    } else if shrunk {
      shrunk = false
      DispatchQueue.main.async { [weak self, weak view] in
        guard let view = view, let page = view.currentPage else { return }
        self?.fit(view)
        view.go(to: page)
      }
    }
    if let document = view.document, crop != nil, cropped !== document {
      cropPages(of: document)
      view.layoutDocumentView()
    }
    apply(to: view)
  }

  private func apply(to view: PDFView) {
    view.backgroundColor = around
    view.pageShadowsEnabled = page == nil
    guard let document = view.document else { return }
    for index in near(view) {
      // Only PDFKit's own class: ReaderPdfPage adds no stored properties.
      if let page = document.page(at: index), type(of: page) == PDFPage.self {
        object_setClass(page, ReaderPdfPage.self)
      }
    }
  }

  private func near(_ view: PDFView) -> Range<Int> {
    guard let document = view.document, document.pageCount > 0 else { return 0..<0 }
    let shown = view.visiblePages.map(document.index(for:)) + [view.currentPage.map(document.index(for:)) ?? 0]
    let known = shown.filter { $0 != NSNotFound }
    return max(0, (known.min() ?? 0) - 4)..<min(document.pageCount, (known.max() ?? 0) + 5)
  }
}

/// Lightness turned over with the hues kept, then white to the theme's page and
/// black to its ink, with the highlights under it: near enough the matrix in lib/reader/pdf_colours.dart, in
/// blend modes. As made when the theme is light.
class ReaderPdfPage: PDFPage {
  override func draw(with box: PDFDisplayBox, to context: CGContext) {
    let look = PdfPages.shared
    guard let page = look.page, let ink = look.ink else {
      return drawMarked(with: box, to: context)
    }
    let area = context.boundingBoxOfClipPath
    context.saveGState()
    context.setFillColor(UIColor.white.cgColor)
    context.fill(area)
    context.saveGState()
    drawMarked(with: box, to: context)
    context.restoreGState()
    context.setBlendMode(.difference)
    context.fill(area)
    context.setBlendMode(.color)
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    context.setBlendMode(.normal)
    context.fill(area)
    context.saveGState()
    drawMarked(with: box, to: context)
    context.restoreGState()
    context.endTransparencyLayer()
    context.setBlendMode(.multiply)
    context.setFillColor(ReaderPdfPage.between(page, ink).cgColor)
    context.fill(area)
    context.setBlendMode(.plusLighter)
    context.setFillColor(page.cgColor)
    context.fill(area)
    context.restoreGState()
  }

  private func drawMarked(with box: PDFDisplayBox, to context: CGContext) {
    context.saveGState()
    super.draw(with: box, to: context)
    context.restoreGState()
    PdfPages.shared.drawMarks(on: self, box: box, to: context)
  }

  /// How much brighter [ink] is than [page], channel by channel.
  private static func between(_ page: UIColor, _ ink: UIColor) -> UIColor {
    let from = CIColor(color: page)
    let to = CIColor(color: ink)
    return UIColor(
      red: max(0, to.red - from.red), green: max(0, to.green - from.green),
      blue: max(0, to.blue - from.blue), alpha: 1)
  }
}

/// Tells the page under a pencil where it is (B7.5, pencil.js), and answers
/// with what the page says. The place is a point of the window.
private func pencil(_ arguments: [String: Any], _ result: @escaping FlutterResult) {
  let point = CGPoint(x: arguments["x"] as? Double ?? -1, y: arguments["y"] as? Double ?? -1)
  guard let step = arguments["step"] as? String, step.allSatisfy({ $0.isLetter }),
    let page = webViews().first(where: {
      $0.window != nil && $0.bounds.contains($0.convert(point, from: nil))
    })
  else { return result("") }
  let x = page.convert(point, from: nil).x
  // Down the page from its top, which a scrolled page may keep clear of the bars.
  let y = page.scrollView.convert(point, from: nil).y / page.scrollView.zoomScale
  page.evaluateJavaScript(
    "window.__cafePencil ? __cafePencil('\(step)', \(x), \(y) - window.scrollY) : ''"
  ) { answer, _ in result(answer as? String ?? "") }
}

/// What the page at a point of the window knows of the tap just made there: a
/// drawing, or that it wasn't on one (B3.3, drawings.js).
private func drawing(_ arguments: [String: Any], _ result: @escaping FlutterResult) {
  let point = CGPoint(x: arguments["x"] as? Double ?? -1, y: arguments["y"] as? Double ?? -1)
  guard
    let page = webViews().first(where: {
      $0.window != nil && $0.bounds.contains($0.convert(point, from: nil))
    })
  else { return result("none") }
  page.evaluateJavaScript("window.__cafeDrawing ? __cafeDrawing() : 'none'") { answer, _ in
    result(answer as? String ?? "")
  }
}

/// The ruler, scrolling and held taps (B3.11, B3.12, aids.js), in the page on
/// the screen or in every one.
private func aid(_ arguments: [String: Any], _ result: @escaping FlutterResult) {
  let script = "window.__cafeAid ? __cafeAid(\(arguments["ask"] as? String ?? "{}")) : ''"
  if arguments["all"] as? Bool ?? false {
    for page in webViews() { page.evaluateJavaScript(script) }
    return result("")
  }
  // The neighbours are beside the screen: the one shown covers most of it.
  func seen(_ page: WKWebView) -> CGFloat {
    guard let window = page.window else { return 0 }
    let shown = page.convert(page.bounds, to: nil).intersection(window.bounds)
    return shown.isNull ? 0 : shown.width * shown.height
  }
  guard let page = webViews().max(by: { seen($0) < seen($1) }), seen(page) > 0 else { return result("") }
  page.evaluateJavaScript(script) { answer, _ in result(answer as? String ?? "") }
}

/// The open book's pages, which are web views: the one shown and its neighbours.
func webViews() -> [WKWebView] {
  func inside(_ view: UIView) -> [WKWebView] {
    if let page = view as? WKWebView { return [page] }
    return view.subviews.flatMap(inside)
  }
  return UIApplication.shared.connectedScenes
    .compactMap { $0 as? UIWindowScene }
    .flatMap { $0.windows }
    .flatMap(inside)
}

/// Reads sentences aloud with the device's own voices, on with the screen locked, and hands the lock
/// screen's and headphones' controls to the app (B15.5): lib/reader/device_voice.dart.
class BookVoice: NSObject, AVSpeechSynthesizerDelegate {
  static let shared = BookVoice()

  private let synthesizer = AVSpeechSynthesizer()
  private var channel: FlutterMethodChannel?
  /// What's being said, and who is told when it's over.
  private var saying: (utterance: AVSpeechUtterance?, result: FlutterResult)?
  /// A book's own recording, and how far it's to be played.
  private var player: (path: String, sound: AVAudioPlayer)?
  private var watch: Timer?
  private var targets: [(MPRemoteCommand, Any)] = []

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "dev.monterrey/speech", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
    self.channel = channel
    synthesizer.delegate = self
    NotificationCenter.default.addObserver(
      self, selector: #selector(interrupted(_:)), name: AVAudioSession.interruptionNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(rerouted(_:)), name: AVAudioSession.routeChangeNotification, object: nil)
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "voices":
      // Every one of them speaks on the device.
      result(
        AVSpeechSynthesisVoice.speechVoices().map {
          ["id": $0.identifier, "name": $0.name, "language": $0.language, "network": false] as [String: Any]
        })
    case "begin":
      do {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio)
        try session.setActive(true)
      } catch {
        return result(FlutterError(code: "unavailable", message: error.localizedDescription, details: nil))
      }
      MPNowPlayingInfoCenter.default().nowPlayingInfo = [
        MPMediaItemPropertyTitle: arguments["title"] as? String ?? "",
        MPMediaItemPropertyArtist: arguments["author"] as? String ?? "",
      ]
      listen()
      result(nil)
    case "speak":
      stop()
      let utterance = AVSpeechUtterance(string: arguments["text"] as? String ?? "")
      utterance.voice = (arguments["voice"] as? String).flatMap(AVSpeechSynthesisVoice.init(identifier:))
      let rate = AVSpeechUtteranceDefaultSpeechRate * Float(arguments["speed"] as? Double ?? 1)
      utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, rate))
      saying = (utterance, result)
      synthesizer.speak(utterance)
    case "play":
      play(arguments, result)
    case "stop":
      stop()
      result(nil)
    case "playing":
      let playing = arguments["playing"] as? Bool ?? false
      let center = MPNowPlayingInfoCenter.default()
      center.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] = playing ? 1.0 : 0.0
      center.playbackState = playing ? .playing : .paused
      result(nil)
    case "end":
      stop()
      player = nil
      for (command, target) in targets { command.removeTarget(target) }
      targets = []
      MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
      // Other apps' sound may go on.
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// A part of a recording. The sound goes on after it, so that the next part, asked for at once,
  /// follows without a gap.
  private func play(_ arguments: [String: Any], _ result: @escaping FlutterResult) {
    finish(false)
    let path = arguments["path"] as? String ?? ""
    let begin = arguments["begin"] as? Double ?? 0
    let end = arguments["end"] as? Double ?? .infinity
    if player?.path != path {
      player?.sound.stop()
      player = nil
      do {
        let sound = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
        sound.enableRate = true
        sound.prepareToPlay()
        player = (path, sound)
      } catch {
        return result(FlutterError(code: "unavailable", message: error.localizedDescription, details: nil))
      }
    }
    guard let sound = player?.sound else { return }
    if !sound.isPlaying || abs(sound.currentTime - begin) > 0.35 { sound.currentTime = begin }
    sound.rate = Float(arguments["speed"] as? Double ?? 1)
    guard sound.isPlaying || sound.play() else {
      return result(FlutterError(code: "unavailable", message: "The recording could not be played", details: nil))
    }
    saying = (nil, result)
    let watch = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
      // It stops by itself at its very end.
      if !sound.isPlaying || sound.currentTime >= end - 0.02 { self?.finish(true) }
    }
    RunLoop.main.add(watch, forMode: .common)
    self.watch = watch
  }

  private func listen() {
    guard targets.isEmpty else { return }
    let center = MPRemoteCommandCenter.shared()
    for (command, name) in [
      (center.playCommand, "play"), (center.pauseCommand, "pause"), (center.togglePlayPauseCommand, "toggle"),
      (center.nextTrackCommand, "next"), (center.previousTrackCommand, "previous"),
    ] {
      command.isEnabled = true
      let target = command.addTarget { [weak self] _ in
        self?.tell(name)
        return .success
      }
      targets.append((command, target))
    }
  }

  private func tell(_ command: String) {
    DispatchQueue.main.async { self.channel?.invokeMethod("command", arguments: command) }
  }

  private func stop() {
    if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
    player?.sound.pause()
    finish(false)
  }

  private func finish(_ done: Bool) {
    watch?.invalidate()
    watch = nil
    let over = saying
    saying = nil
    over?.result(done)
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    // One that was stopped may be reported after the next has begun.
    DispatchQueue.main.async { if self.saying?.utterance === utterance { self.finish(true) } }
  }

  /// A phone call or an alarm.
  @objc private func interrupted(_ note: Notification) {
    let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
    if !targets.isEmpty, type == AVAudioSession.InterruptionType.began.rawValue { tell("pause") }
  }

  /// Headphones pulled out: nobody wants the book read to the whole train.
  @objc private func rerouted(_ note: Notification) {
    let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
    if !targets.isEmpty, reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { tell("pause") }
  }
}

/// Lets a film in a book play in its place on an iPhone (B15.6), as it does on an iPad. The reader
/// plugin makes the configuration of its web views itself, with no setting for it, and gives it the
/// book's address before the web view is made: that's when this is turned on.
enum InlineFilms {
  private static var allowed = false

  static func allow() {
    guard !allowed,
      let theirs = class_getInstanceMethod(
        WKWebViewConfiguration.self, #selector(WKWebViewConfiguration.setURLSchemeHandler(_:forURLScheme:))),
      let ours = class_getInstanceMethod(
        WKWebViewConfiguration.self, #selector(WKWebViewConfiguration.cafeSetHandler(_:forURLScheme:)))
    else { return }
    allowed = true
    method_exchangeImplementations(theirs, ours)
  }
}

extension WKWebViewConfiguration {
  @objc fileprivate func cafeSetHandler(_ handler: WKURLSchemeHandler?, forURLScheme scheme: String) {
    allowsInlineMediaPlayback = true
    // The system's own, now that the two have changed places.
    cafeSetHandler(handler, forURLScheme: scheme)
  }
}

/// The main bundle, which also finds the reader's files kept on this device.
/// The reader plugin looks up its files with Bundle.main.path(forResource:):
/// - a book's fonts: the ones an admin uploaded (B3.9) answer to the asset name
///   cafe-fonts/<file>, as they do on Android;
/// - the script it adds to every page: the app's copy has our styles and
///   scripts after it, which the plugin (0.10.1) only adds on Android.
/// Every other lookup goes to the app's own files.
/// It takes over an existing Bundle, so it can't have stored properties.
class ReaderBundle: Bundle {
  private static var fonts: String?
  private static var tools: String?

  /// Whether books can load the fonts kept in [directory].
  static func serveFonts(from directory: String) -> Bool {
    guard !directory.isEmpty, takeOver() else { return false }
    fonts = directory
    return true
  }

  /// Whether books get the page script at [path].
  static func serveTools(at path: String) -> Bool {
    guard FileManager.default.fileExists(atPath: path), takeOver() else { return false }
    tools = path
    return true
  }

  private static func takeOver() -> Bool {
    if !(Bundle.main is ReaderBundle) {
      object_setClass(Bundle.main, ReaderBundle.self)
    }
    return Bundle.main is ReaderBundle
  }

  override func path(forResource name: String?, ofType ext: String?) -> String? {
    if ext == nil, let name = name {
      let parts = name.split(separator: "/")
      if let fonts = ReaderBundle.fonts, parts.count >= 2, parts[parts.count - 2] == "cafe-fonts" {
        let file = "\(fonts)/\(parts[parts.count - 1])"
        return FileManager.default.fileExists(atPath: file) ? file : nil
      }
      if let tools = ReaderBundle.tools, parts.last == "flutterReadiumTools.js",
        FileManager.default.fileExists(atPath: tools) {
        return tools
      }
    }
    return super.path(forResource: name, ofType: ext)
  }
}

/// The name the server shows for this device (PR-3). iOS 16 and later give
/// apps "iPad" for the owner's device name, so the hardware identifier names the
/// iPad minis, the tablets this app is tested on; other models are "iPad" or
/// "iPhone", and can be renamed in Settings.
func deviceModel() -> String {
  var identifier = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
  if identifier.isEmpty {
    var system = utsname()
    uname(&system)
    identifier = withUnsafeBytes(of: system.machine) { bytes in
      String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
  }
  let minis = ["iPad11,1", "iPad11,2", "iPad14,1", "iPad14,2", "iPad16,1", "iPad16,2"]
  return minis.contains(identifier) ? "iPad mini" : UIDevice.current.model
}

/// The keys the open book takes, as iOS key commands (B5.1). Empty when no
/// book is in front, and without the plain letters while something is typed.
class ReaderKeys {
  static let shared = ReaderKeys()

  private(set) var commands: [UIKeyCommand] = []
  private var run: (String) -> Void = { _ in }

  func show(_ keys: [[String: Any]], run: @escaping (String) -> Void) {
    self.run = run
    commands = keys.compactMap { key in
      guard let name = key["key"] as? String, let command = key["command"] as? String,
        let title = key["title"] as? String
      else { return nil }
      var held: UIKeyModifierFlags = []
      if key["shift"] as? Bool == true { held.insert(.shift) }
      if key["primary"] as? Bool == true { held.insert(.command) }
      let made = UIKeyCommand(
        title: title, action: #selector(MonterreyViewController.readerKey(_:)),
        input: ReaderKeys.input(name), modifierFlags: held, propertyList: command)
      // Without this the system keeps the arrows and Space for scrolling.
      made.wantsPriorityOverSystemBehavior = true
      return made
    }
  }

  func pressed(_ command: UIKeyCommand) {
    if let name = command.propertyList as? String { run(name) }
  }

  private static func input(_ name: String) -> String {
    switch name {
    case "Right": return UIKeyCommand.inputRightArrow
    case "Left": return UIKeyCommand.inputLeftArrow
    case "Up": return UIKeyCommand.inputUpArrow
    case "Down": return UIKeyCommand.inputDownArrow
    case "Page Up": return UIKeyCommand.inputPageUp
    case "Page Down": return UIKeyCommand.inputPageDown
    case "Home": return UIKeyCommand.inputHome
    case "End": return UIKeyCommand.inputEnd
    case "Esc": return UIKeyCommand.inputEscape
    case "Space": return " "
    case "Enter": return "\r"
    default: return name.lowercased()
    }
  }
}

/// The app's Flutter view, able to hold the orientation the iPad is in while a
/// book is open (TAB-6). iPadOS 26 ignores an app's list of orientations, so
/// SystemChrome.setPreferredOrientations does nothing there; asking the system
/// to lock the current one is the supported way (TN3192). In a window (Stage
/// Manager, Split View) the system decides, and the app doesn't ask.
class MonterreyViewController: FlutterViewController {
  private var orientationHeld = false

  override func viewDidLoad() {
    super.viewDidLoad()
    IncomingFiles.shared.watch(view)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    makeRoomForWindowControls()
  }

  /// In a window, iPadOS 26 puts its close and resize buttons over the top left
  /// corner, where Back is (B5.6). Everything moves down below them: Flutter
  /// takes the safe area as its padding. It's measured on the window, which this
  /// controller's own additions don't change.
  private func makeRoomForWindowControls() {
    guard #available(iOS 26.0, *), let window = view.window, let scene = window.windowScene
    else { return }
    let screen = scene.screen.bounds.size
    let windowed = window.bounds.width < screen.width - 1 || window.bounds.height < screen.height - 1
    let below = window.edgeInsets(for: .safeArea(cornerAdaptation: .vertical)).top
    let room = windowed ? max(0, below - window.safeAreaInsets.top) : 0
    if abs(additionalSafeAreaInsets.top - room) > 0.5 { additionalSafeAreaInsets.top = room }
  }

  override var prefersInterfaceOrientationLocked: Bool { orientationHeld }

  override var keyCommands: [UIKeyCommand]? {
    (super.keyCommands ?? []) + ReaderKeys.shared.commands
  }

  @objc func readerKey(_ command: UIKeyCommand) {
    ReaderKeys.shared.pressed(command)
  }

  /// Holds or lets go; whether a view was there to ask.
  static func hold(_ on: Bool) -> Bool {
    let views = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .compactMap { $0.rootViewController as? MonterreyViewController }
    for view in views where view.orientationHeld != on {
      view.orientationHeld = on
      if #available(iOS 26.0, *) {
        view.setNeedsUpdateOfPrefersInterfaceOrientationLocked()
      }
    }
    return !views.isEmpty
  }
}
