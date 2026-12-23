import SwiftUI
import WidgetKit

/// The book to go on with, on the home screen (B12.7). The app leaves it in the
/// folder the two share: ContinueReading in Runner/SceneDelegate.swift.
struct Reading: Decodable {
  let book: String
  let title: String
  let author: String
  let percent: Int
}

struct ReadingEntry: TimelineEntry {
  let date: Date
  let reading: Reading?
  let cover: UIImage?

  static func kept() -> ReadingEntry {
    guard
      let folder = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: "group.dev.monterrey.monterrey"),
      let data = try? Data(contentsOf: folder.appendingPathComponent("continue.json")),
      let reading = try? JSONDecoder().decode(Reading.self, from: data)
    else { return ReadingEntry(date: Date(), reading: nil, cover: nil) }
    let cover = UIImage(contentsOfFile: folder.appendingPathComponent("continue-cover").path)
    return ReadingEntry(date: Date(), reading: reading, cover: cover)
  }
}

struct ReadingProvider: TimelineProvider {
  func placeholder(in context: Context) -> ReadingEntry {
    ReadingEntry(date: Date(), reading: nil, cover: nil)
  }

  func getSnapshot(in context: Context, completion: @escaping (ReadingEntry) -> Void) {
    completion(.kept())
  }

  /// One entry that stays: the app asks for a new one when the place moves.
  func getTimeline(in context: Context, completion: @escaping (Timeline<ReadingEntry>) -> Void) {
    completion(Timeline(entries: [.kept()], policy: .never))
  }
}

/// design/tokens.json's paper and paperNight.
private struct Paper {
  let page, ink, secondary, accent, track: Color

  init(_ scheme: ColorScheme) {
    let night = scheme == .dark
    page = Paper.color(night ? 0x110C09 : 0xF5EEE1)
    ink = Paper.color(night ? 0xECDCC0 : 0x3B2A1E)
    secondary = Paper.color(night ? 0xA08A6C : 0x715D4C)
    accent = Paper.color(night ? 0xE0A04A : 0x9E4721)
    track = Paper.color(night ? 0x2E2319 : 0xDCCDB4)
  }

  private static func color(_ rgb: Int) -> Color {
    Color(
      red: Double(rgb >> 16 & 0xFF) / 255,
      green: Double(rgb >> 8 & 0xFF) / 255,
      blue: Double(rgb & 0xFF) / 255)
  }
}

struct ReadingView: View {
  let entry: ReadingEntry
  @Environment(\.colorScheme) private var scheme
  @Environment(\.widgetFamily) private var family

  var body: some View {
    let paper = Paper(scheme)
    content(paper)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .onPage(paper.page)
      .widgetURL(link)
  }

  private var link: URL? {
    var link = URLComponents()
    link.scheme = "cafe"
    link.host = "read"
    link.path = "/" + (entry.reading?.book ?? "")
    return link.url
  }

  @ViewBuilder private func content(_ paper: Paper) -> some View {
    if let reading = entry.reading {
      if family == .systemSmall {
        VStack(alignment: .leading, spacing: 6) {
          cover
          Text(reading.title)
            .font(.system(.footnote, design: .serif).weight(.semibold))
            .foregroundColor(paper.ink)
            .lineLimit(entry.cover == nil ? 4 : 1)
          place(reading, paper)
        }
      } else {
        HStack(spacing: 14) {
          cover
          VStack(alignment: .leading, spacing: 4) {
            Text("Continue reading")
              .font(.caption2.weight(.semibold))
              .foregroundColor(paper.accent)
            Text(reading.title)
              .font(.system(.headline, design: .serif))
              .foregroundColor(paper.ink)
              .lineLimit(2)
            if !reading.author.isEmpty {
              Text(reading.author)
                .font(.caption)
                .foregroundColor(paper.secondary)
                .lineLimit(1)
            }
            place(reading, paper)
          }
        }
      }
    } else {
      Text("Open a book in Cafe")
        .font(.system(.subheadline, design: .serif))
        .foregroundColor(paper.ink)
    }
  }

  @ViewBuilder private var cover: some View {
    if let image = entry.cover {
      Image(uiImage: image)
        .resizable()
        .scaledToFit()
        .cornerRadius(4)
        .accessibilityHidden(true)
    }
  }

  private func place(_ reading: Reading, _ paper: Paper) -> some View {
    HStack(spacing: 8) {
      GeometryReader { bar in
        ZStack(alignment: .leading) {
          Capsule().fill(paper.track)
          Capsule().fill(paper.accent)
            .frame(width: bar.size.width * CGFloat(reading.percent) / 100)
        }
      }
      .frame(height: 4)
      .accessibilityHidden(true)
      Text("\(reading.percent)%")
        .font(.caption2)
        .foregroundColor(paper.secondary)
    }
  }
}

extension View {
  /// iOS 17 draws the background, and the margins, itself.
  @ViewBuilder fileprivate func onPage(_ page: Color) -> some View {
    if #available(iOS 17.0, *) {
      containerBackground(page, for: .widget)
    } else {
      padding().background(page)
    }
  }
}

@main
struct ContinueWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "ContinueWidget", provider: ReadingProvider()) { entry in
      ReadingView(entry: entry)
    }
    .configurationDisplayName("Continue reading")
    .description("The book you’re reading, and how far you are.")
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}
