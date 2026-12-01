//
//  HelpGuideTests.swift
//  PlowRTests
//

import CryptoKit
import Foundation
import Testing
@testable import PlowR

/// PlowR's help copy lives in PlowR/Help/HelpGuide.json, which the app
/// bundles. The website's docs/help.html describes the version on the App
/// Store, so scripts/help_guide.py makes it from a copy of the JSON as that
/// version shipped, scripts/help_guide_published.json. These tests keep the
/// page in step with that copy (the page carries its hash and its own), the
/// copy pinned to the newest release, and both JSON files to the copy rules.
struct HelpGuideTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()

    private func repoFile(_ path: String) throws -> Data {
        try Data(contentsOf: Self.root.appendingPathComponent(path))
    }

    private func repoGuide() throws -> HelpGuide {
        try JSONDecoder().decode(HelpGuide.self, from: repoFile(Self.sourcePath))
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static let sourcePath = "PlowR/Help/HelpGuide.json"
    /// The help as the newest release shipped, which the website shows.
    private static let publishedPath = "scripts/help_guide_published.json"
    /// Both JSON files: the copy rules hold for each.
    private static let guidePaths = [sourcePath, publishedPath]
    private static let scriptPath = "scripts/help_guide.py"

    /// The page's `<meta name="…" content="…">` value.
    private static func meta(_ name: String, in page: String) -> String? {
        let open = "<meta name=\"\(name)\" content=\""
        guard let start = page.range(of: open),
              let end = page[start.upperBound...].firstIndex(of: "\"") else { return nil }
        return String(page[start.upperBound..<end])
    }

    /// Whether the page is the one help_guide.py made from this source: the
    /// source's hash matches, and so does the page's own, taken with its
    /// field blank, as the script takes it.
    static func pageIsMade(from source: Data, script: Data, page: String) -> Bool {
        guard let sourceHash = meta("plowr-help-source", in: page),
              let scriptHash = meta("plowr-help-script", in: page),
              let pageHash = meta("plowr-help-page", in: page) else { return false }
        let blanked = page.replacingOccurrences(
            of: "<meta name=\"plowr-help-page\" content=\"\(pageHash)\">",
            with: "<meta name=\"plowr-help-page\" content=\"\">")
        return sourceHash == sha256(source) && scriptHash == sha256(script)
            && pageHash == sha256(Data(blanked.utf8))
    }

    @Test func websitePageIsMadeFromTheSource() throws {
        let source = try repoFile(Self.publishedPath)
        let script = try repoFile(Self.scriptPath)
        let page = try #require(String(data: repoFile("docs/help.html"), encoding: .utf8))
        #expect(Self.pageIsMade(from: source, script: script, page: page),
                "docs/help.html isn't what HelpGuide.json makes: edit the JSON, then run python3 scripts/help_guide.py")
    }

    /// The check above can fail: a page edited by hand, or the source or the
    /// script edited without remaking the page, is caught.
    @Test func aPageSourceOrScriptEditedAloneIsCaught() throws {
        let source = try repoFile(Self.publishedPath)
        let script = try repoFile(Self.scriptPath)
        let page = try #require(String(data: repoFile("docs/help.html"), encoding: .utf8))
        #expect(Self.pageIsMade(from: source, script: script, page: page))
        let handEdited = page.replacingOccurrences(of: "Create a route", with: "Make a route")
        #expect(handEdited != page)
        #expect(!Self.pageIsMade(from: source, script: script, page: handEdited))
        #expect(!Self.pageIsMade(from: source + Data(" ".utf8), script: script, page: page))
        #expect(!Self.pageIsMade(from: source, script: script + Data(" ".utf8), page: page))
    }

    /// The newest version in CHANGELOG.md: its first `## [x.y.z]` heading
    /// (`[Unreleased]` isn't one). The release PR adds the heading.
    static func newestRelease(in changelog: String) -> String? {
        changelog.firstMatch(of: /(?m)^## \[(\d+\.\d+\.\d+)\]/).map { String($0.1) }
    }

    /// Whether the published copy and the page are the newest release's.
    static func publishedIsNewestRelease(published: Data, page: String, changelog: String) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: published) as? [String: Any],
              let version = object["version"] as? String,
              let newest = newestRelease(in: changelog) else { return false }
        return version == newest && meta("plowr-help-version", in: page) == newest
    }

    /// The website describes what's on the App Store: the published copy is
    /// pinned to the newest release. A release PR that adds a version to
    /// CHANGELOG.md fails here until it copies the JSON over and remakes the
    /// page, so the page moves with each release and never ahead of it.
    @Test func thePageIsTheNewestRelease() throws {
        let changelog = try #require(String(data: repoFile("CHANGELOG.md"), encoding: .utf8))
        let page = try #require(String(data: repoFile("docs/help.html"), encoding: .utf8))
        #expect(Self.publishedIsNewestRelease(published: try repoFile(Self.publishedPath), page: page, changelog: changelog),
                "Copy PlowR/Help/HelpGuide.json to \(Self.publishedPath), set its version to \(Self.newestRelease(in: changelog) ?? "?"), then run python3 scripts/help_guide.py")
    }

    /// The check above can fail: a release cut without moving the pin is caught.
    @Test func aReleaseWithoutMovingThePinIsCaught() throws {
        let changelog = try #require(String(data: repoFile("CHANGELOG.md"), encoding: .utf8))
        let page = try #require(String(data: repoFile("docs/help.html"), encoding: .utf8))
        let published = try repoFile(Self.publishedPath)
        #expect(Self.publishedIsNewestRelease(published: published, page: page, changelog: changelog))
        let cut = changelog.replacingOccurrences(of: "## [Unreleased]", with: "## [Unreleased]\n\n## [99.0.0] - 2099-01-01")
        #expect(Self.newestRelease(in: cut) == "99.0.0")
        #expect(!Self.publishedIsNewestRelease(published: published, page: page, changelog: cut))
    }

    /// The app ships the same file (the PlowR folder is synchronized, so a
    /// resource in it is bundled) and reads it.
    @Test func theAppBundlesTheSameGuide() throws {
        let bundled = try HelpGuide.load(from: .main)
        let repo = try repoGuide()
        #expect(bundled.topics.map(\.id) == repo.topics.map(\.id))
        #expect(bundled.topics.map(\.summary) == repo.topics.map(\.summary))
        #expect(HelpGuide.shared.topics.count == repo.topics.count)
        #expect(!repo.topics.isEmpty)
    }

    @Test func idsAreUniqueAndCopyIsThere() throws {
        let guide = try repoGuide()
        let ids = guide.sections.map(\.id) + guide.topics.map(\.id) + guide.topics.flatMap { $0.tips.map(\.id) }
        #expect(Set(ids).count == ids.count, "Duplicate ids: \(ids.filter { id in ids.filter { $0 == id }.count > 1 })")
        for topic in guide.topics {
            #expect(!topic.title.isEmpty && !topic.summary.isEmpty, "\(topic.id)")
            #expect(topic.id.range(of: "^[a-z0-9-]+$", options: .regularExpression) != nil,
                    "\(topic.id) is a web anchor: lower case, digits and dashes")
        }
    }

    /// Screens with no Help item, and why. The route screen keeps its bar to
    /// End Route while driving; its help is on the route's page (`routeDetail`).
    private static let screensWithoutAHelpItem: Set<HelpScreen> = [.activeRoute]

    /// Each screen with a Help item has something to list.
    @Test(arguments: HelpScreen.allCases.filter { !screensWithoutAHelpItem.contains($0) })
    func screensWithAHelpItemHaveTopics(_ screen: HelpScreen) throws {
        #expect(!(try repoGuide()).topics(for: screen).isEmpty)
    }

    /// A topic tagged for a screen is one tap away there: every screen
    /// shows its Help item (`HelpToolbarButton` or `HelpTopicsSheet`) in
    /// some view, and a screen without one has no topics to lose.
    @Test func everyScreenShowsItsHelpItem() throws {
        let views = Self.root.appendingPathComponent("PlowR/Views")
        let files = try #require(FileManager.default.enumerator(at: views, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        let source = try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        let guide = try repoGuide()
        for screen in HelpScreen.allCases {
            let shown = source.range(of: "(HelpToolbarButton|HelpTopicsSheet)\\(screen: \\.\(screen.rawValue)\\)",
                                     options: .regularExpression) != nil
            if Self.screensWithoutAHelpItem.contains(screen) {
                #expect(!shown, "\(screen) has a Help item now: take it out of screensWithoutAHelpItem")
                #expect(guide.topics(for: screen).isEmpty, "Topics tagged \(screen) show nowhere")
            } else {
                #expect(shown, "No view shows the Help item for \(screen)")
            }
        }
    }

    /// The JSON as plain values, every field included (`emoji` and the
    /// screenshots are web-only, so `HelpGuide` doesn't decode them).
    private func rawGuide(_ path: String = sourcePath) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: repoFile(path)) as? [String: Any])
    }

    private static func topics(of guide: [String: Any]) -> [[String: Any]] {
        (guide["sections"] as? [[String: Any]] ?? []).flatMap { $0["topics"] as? [[String: Any]] ?? [] }
    }

    /// Every string in a value, at any depth, skipping the keys given.
    private static func strings(in value: Any, skipping: Set<String> = []) -> [String] {
        switch value {
        case let text as String: return [text]
        case let list as [Any]: return list.flatMap { strings(in: $0, skipping: skipping) }
        case let object as [String: Any]:
            return object.filter { !skipping.contains($0.key) }.flatMap { strings(in: $0.value, skipping: skipping) }
        default: return []
        }
    }

    @Test(arguments: guidePaths)
    func everyScreenshotIsInDocs(_ path: String) throws {
        let shots = Self.topics(of: try rawGuide(path)).flatMap { $0["shots"] as? [[String: Any]] ?? [] }
        // At least the 23 the page had when it moved to the JSON, less the
        // role screen's (gone when Client Mode was hidden); more is fine.
        #expect(shots.count >= 22)
        for shot in shots {
            let file = try #require(shot["file"] as? String)
            #expect(!(shot["alt"] as? String ?? "").isEmpty, "\(file) has no alt text")
            let path = Self.root.appendingPathComponent("docs/help/\(file)").path
            #expect(FileManager.default.fileExists(atPath: path), "docs/help/\(file) is missing")
        }
    }

    /// Tips (from 1.8): a title of five words at most, one short sentence.
    /// Empty until the 1.8 tips land; `theTipRuleRejectsLongCopy` tests the rule.
    @Test func tipsAreShort() throws {
        for tip in try repoGuide().topics.flatMap(\.tips) {
            #expect(HelpTip.isShort(title: tip.title, message: tip.message), "\(tip.id): \(tip.title) / \(tip.message)")
        }
    }

    @Test(arguments: [
        ("Optimize the order", "Let PlowR put your stops in the shortest order.", true),
        ("One two three four five", "Fine.", true),
        ("One two three four five six", "Too many words in the title.", false),
        ("Two sentences", "Tap Save. Then wait.", false),
        ("Exclaims", "Tap Save! Then wait.", false),
        ("Asks", "Done?", false),
        ("No stop", "No full stop at the end", false),
        ("", "No title.", false),
        ("At the limit", String(repeating: "a", count: 119) + ".", true),
        ("Over the limit", String(repeating: "a", count: 120) + ".", false),
    ])
    func theTipRuleRejectsLongCopy(_ title: String, _ message: String, _ short: Bool) {
        #expect(HelpTip.isShort(title: title, message: message) == short)
    }

    /// The Service-language guard reads Swift only, so the guide's own copy is
    /// held to it here: outside topics marked snow-only, no snow action and no
    /// snowflake, in any field (the web-only emoji and alt text too), the
    /// guide's and sections' own copy included. Listing snow removal among
    /// the trades is fine. The words follow the guard's COPY and ICON patterns
    /// in .github/workflows/guards.yml: a word added there belongs here too.
    private static let snow = /(Start|Begin|End|Finish|Next|Resume|Complete) (Plow|Snow)|Plow(ing|ed)? (Route|Stop|Job|Complete|History|Day|Done)|Snow (Route|Stop|Job|Day|Done)|\b(Plowed|Plowing|Plow)\b|Snow Plowing|Salting|Shoveling|Roof Snow|snowflake|\.snow\b/

    private static func snowCopy(in guide: [String: Any]) -> [String] {
        var copy = strings(in: guide, skipping: ["sections"])
        for section in guide["sections"] as? [[String: Any]] ?? [] {
            copy += strings(in: section, skipping: ["topics"])
            for topic in section["topics"] as? [[String: Any]] ?? [] where topic["snowOnly"] as? Bool != true {
                copy += strings(in: topic)
            }
        }
        // The snowflake by its scalar: "❄️" is one character with its
        // variation selector, so a regex for "❄" never matches it.
        return copy.filter { $0.firstMatch(of: snow) != nil || $0.unicodeScalars.contains("\u{2744}") }
    }

    @Test(arguments: guidePaths)
    func sharedCopyAvoidsSnowWording(_ path: String) throws {
        #expect(Self.snowCopy(in: try rawGuide(path)) == [])
    }

    /// The check above can fail: the storm card, made shared, is caught (by
    /// its snowflake), and so is snow wording put into a shared topic.
    @Test func aSnowTopicMadeSharedIsCaught() throws {
        var guide = try rawGuide()
        var sections = try #require(guide["sections"] as? [[String: Any]])
        for (s, section) in sections.enumerated() {
            var topics = section["topics"] as? [[String: Any]] ?? []
            for (t, topic) in topics.enumerated() {
                if topic["id"] as? String == "storm-card" { topics[t]["snowOnly"] = false }
                if topic["id"] as? String == "create-route" { topics[t]["title"] = "Snow Route" }
            }
            sections[s]["topics"] = topics
        }
        guide["sections"] = sections
        let caught = Self.snowCopy(in: guide)
        #expect(caught.contains("Snow Route"))
        #expect(caught.contains { $0.unicodeScalars.contains("\u{2744}") })
    }

    /// Only the markup both the app and the script read the same way:
    /// **bold**, [PRO], and links to https: or mailto:. The app's Markdown
    /// would also read *x*, _x_ and `x`, which the website shows as typed.
    @Test(arguments: guidePaths)
    func onlySharedMarkup(_ path: String) throws {
        // Only what's shown as text: ids, file names and the like aren't.
        let notText: Set<String> = ["id", "file", "screens", "style", "web", "version"]
        for text in Self.strings(in: try rawGuide(path), skipping: notText) {
            let links = text.matches(of: /\[([^\]]+)\]\(([^)]*)\)/)
            for link in links {
                let url = String(link.2)
                #expect(url.hasPrefix("https://") || url.hasPrefix("mailto:"), "\(url)")
            }
            var rest = text.replacing(/\*\*[^*]+\*\*/, with: "")
            rest = rest.replacing(/\[([^\]]+)\]\([^)]*\)/, with: "")
            rest = rest.replacingOccurrences(of: "[PRO]", with: "")
            #expect(rest.firstMatch(of: /[*_`\[\]<>]/) == nil, "Markup the website and the app would show differently: \(text)")
        }
    }

    @Test func markupBecomesText() {
        let text = HelpText.attributed("Tap **Save**, then [Support](https://getplowr.app/support.html). [PRO]")
        #expect(String(text.characters) == "Tap Save, then Support. Pro")
        let save = text.runs.first { String(text[$0.range].characters) == "Save" }
        #expect(save?.inlinePresentationIntent == .stronglyEmphasized)
        let pro = text.runs.first { String(text[$0.range].characters) == "Pro" }
        #expect(pro?.inlinePresentationIntent == .stronglyEmphasized)
        let link = text.runs.first { $0.link != nil }
        #expect(link?.link?.absoluteString == "https://getplowr.app/support.html")
    }

    @Test func aTopicLinksToItsPlaceOnTheWeb() throws {
        let guide = try repoGuide()
        let topic = try #require(guide.topic("create-route"))
        #expect(guide.webURL(for: topic).absoluteString == "https://getplowr.app/help.html#create-route")
    }
}
