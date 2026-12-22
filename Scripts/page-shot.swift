// Takes a picture of a local web page with WebKit, at its full height.
//
//   page-shot <file.html[#hash]> <out.png> <width> [height]
//
// Scripts/site-shots.sh uses it for the picture at the top of the README.
import AppKit
import WebKit
let a = CommandLine.arguments
let parts = a[1].split(separator: "#", maxSplits: 1).map(String.init)
let file = URL(fileURLWithPath: parts[0])
let url = parts.count > 1 ? URL(string: file.absoluteString + "#" + parts[1])! : file
let width = Double(a[3])!
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
final class Loader: NSObject, WKNavigationDelegate {
    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            _ = try? await web.evaluateJavaScript("document.querySelectorAll('img').forEach(i => i.loading = 'eager'); 0")
            try? await Task.sleep(for: .seconds(1.5))
            let measured = (try? await web.evaluateJavaScript("Math.ceil(document.querySelector('html.shot .stage') ? document.querySelector('.stage').getBoundingClientRect().height : document.documentElement.scrollHeight)")) as? Double ?? 1000
            let wide = (try? await web.evaluateJavaScript("document.documentElement.scrollWidth")) as? Double ?? 0
            let height = a.count > 4 ? Double(a[4])! : measured
            web.frame = .init(x: 0, y: 0, width: width, height: height)
            try? await Task.sleep(for: .seconds(1))
            let c = WKSnapshotConfiguration(); c.rect = web.frame; c.snapshotWidth = NSNumber(value: width / (NSScreen.main?.backingScaleFactor ?? 1))
            let image = try! await web.takeSnapshot(configuration: c)
            let rep = NSBitmapImageRep(cgImage: image.cgImage(forProposedRect: nil, context: nil, hints: nil)!)
            try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
            print(rep.pixelsWide, rep.pixelsHigh, "page width", wide)
            exit(0)
        }
    }
}
let web = WKWebView(frame: .init(x: 0, y: 0, width: width, height: 1000))
let loader = Loader(); web.navigationDelegate = loader
web.loadFileURL(url, allowingReadAccessTo: file.deletingLastPathComponent())
DispatchQueue.main.asyncAfter(deadline: .now() + 40) { print("timed out"); exit(1) }
app.run()
