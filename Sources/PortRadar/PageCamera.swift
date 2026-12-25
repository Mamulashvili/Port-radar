import AppKit
import WebKit

struct PageShot {
    var image: NSImage?
    var status: Int?
    /// title, message and file from a Vite or Next.js error overlay.
    var overlay: [String: String]?
}

/// Photographs pages one at a time in a single hidden browser, then lets it go.
/// Live previews cost about 1 GB and a third of a CPU core for two real sites; this costs nothing between photos.
@MainActor
final class PageCamera: NSObject, WKNavigationDelegate {
    static let page = CGSize(width: 1280, height: 707)
    private var view: WKWebView?
    private var status: Int?
    private var failed = false
    private var retire: Task<Void, Never>?

    func shoot(_ url: URL) async -> PageShot? {
        retire?.cancel()
        let view = self.view ?? makeView()
        self.view = view
        defer { putAway() }
        (status, failed) = (nil, false)
        view.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))

        // The first visit to a page can wait on a compile, so the limit is generous.
        let deadline = Date().addingTimeInterval(30)
        var readySince: Date?
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(150))
            if failed { return nil }
            guard let state = await ask(view), state["here"] as? Bool == true else { continue }
            if let overlay = state["overlay"] as? [String: String], overlay["message"]?.isEmpty == false {
                return PageShot(status: status, overlay: overlay)
            }
            guard state["ready"] as? Bool == true else { continue }
            let since = readySince ?? Date()
            readySince = since
            let waited = Date().timeIntervalSince(since)
            // The overlay arrives over a websocket and can miss a page this young, so ask for the failure itself.
            if let script = state["scriptFailed"] as? String, waited > 0.5 {
                return PageShot(status: status, overlay: await explain(script, in: view))
            }
            // Next.js answers 500 first and draws the reason a moment later.
            if (status ?? 0) >= 500, waited < 6 { continue }
            let quiet = (state["quiet"] as? Double ?? 0) > 500
            if (quiet && waited > 0.8) || waited > 5 { break }
        }
        guard readySince != nil else { return nil }
        let settings = WKSnapshotConfiguration()
        settings.snapshotWidth = 912
        let image = try? await view.takeSnapshot(configuration: settings)
        return PageShot(image: image.flatMap(Self.shrink), status: status)
    }

    private func makeView() -> WKWebView {
        let settings = WKWebViewConfiguration()
        settings.websiteDataStore = .nonPersistent()
        settings.mediaTypesRequiringUserActionForPlayback = .all
        settings.preferences.javaScriptCanOpenWindowsAutomatically = false
        // An isolated world: the page cannot see or change this script.
        settings.userContentController.addUserScript(WKUserScript(source: Self.observer, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        let view = WKWebView(frame: CGRect(origin: .zero, size: Self.page), configuration: settings)
        view.navigationDelegate = self
        return view
    }

    private func putAway() {
        view?.stopLoading()
        view?.loadHTMLString("", baseURL: nil)   // ends timers, sockets and animations at once
        retire = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.view?.navigationDelegate = nil
            self?.view = nil
        }
    }

    private func ask(_ view: WKWebView) async -> [String: Any]? {
        await withCheckedContinuation { done in
            view.evaluateJavaScript("window.portRadar ? portRadar() : null", in: nil, in: .defaultClient) { done.resume(returning: (try? $0.get()) as? [String: Any]) }
        }
    }

    /// Vite answers a request for a broken module with the full error, file and line included.
    private func explain(_ script: String, in view: WKWebView) async -> [String: String] {
        let found = try? await view.callAsyncJavaScript("return await portRadarFailure()", arguments: [:], in: nil, contentWorld: .defaultClient) as? [String: String]
        if let body = found?["body"], let start = body.range(of: "const error = "),
           let json = body[start.upperBound...].split(separator: "\n", maxSplits: 1).first,
           let error = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], let message = error["message"] as? String {
            let place = error["loc"] as? [String: Any]
            let file = (place?["file"] as? String) ?? (error["id"] as? String) ?? ""
            return ["title": "Build failed", "message": message, "file": file + ((place?["line"] as? Int).map { ":\($0)" } ?? "")]
        }
        let path = URL(string: found?["url"] ?? script)?.path ?? script
        return ["title": "Page error", "message": "A script failed to load: \(path)", "file": path]
    }

    /// Exactly two pixels per point on the card, resampled well so small text stays legible.
    private static func shrink(_ image: NSImage) -> NSImage? {
        let size = Layout.page
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: size.width * 2, height: size.height * 2))
        context.draw(source, in: CGRect(x: 0, y: 0, width: size.width * 2, height: size.height * 2))
        return context.makeImage().map { NSImage(cgImage: $0, size: size) }
    }

    // MARK: Navigation

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if action.targetFrame?.isMainFrame == false || url.scheme == "about" { return .allow }
        // Never follow a redirect off this Mac, such as to a sign-in service.
        return ["localhost", "127.0.0.1", "::1"].contains(url.host() ?? "") ? .allow : .cancel
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse { status = http.statusCode }
        return response.canShowMIMEType ? .allow : .cancel
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as? URLError)?.code != .cancelled { failed = true }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed = true }

    private static let observer = """
    (() => {
      if (location.protocol === 'about:') return;
      let changed = performance.now(), resources = 0, scriptFailed = null;
      new MutationObserver(() => { changed = performance.now(); }).observe(document, { childList: true, subtree: true });
      addEventListener('error', e => { if (e.target instanceof HTMLScriptElement && e.target.src.startsWith(location.origin + '/')) scriptFailed = e.target.src; }, true);
      const text = (root, list) => { for (const s of list) { const n = root.querySelector(s); const t = n && n.textContent.trim(); if (t) return t; } return ''; };
      const overlay = () => {
        const vite = document.querySelector('vite-error-overlay');
        if (vite && vite.shadowRoot) return { title: 'Build failed', message: text(vite.shadowRoot, ['.message-body', '.message']), file: text(vite.shadowRoot, ['.file']) };
        for (const portal of document.querySelectorAll('nextjs-portal')) {
          const root = portal.shadowRoot;
          const dialog = root && root.querySelector('[data-nextjs-dialog], [role="dialog"][aria-labelledby*="error"]');
          if (!dialog) continue;
          const label = text(dialog, ['#nextjs__container_errors_label', '[data-nextjs-error-label]']);
          return { title: /runtime|unhandled/i.test(label) ? 'Page error' : 'Build failed',
            message: text(dialog, ['#nextjs__container_errors_desc', '[data-nextjs-terminal]', '[data-nextjs-codeframe]']) || dialog.textContent.trim().slice(0, 1500),
            file: text(dialog, ['[data-nextjs-codeframe] p', '[data-nextjs-terminal]', '[data-nextjs-codeframe]']) + '\\n' + dialog.textContent.slice(0, 4000) };
        }
        // Next.js puts the same error in its 500 page, before any overlay is drawn.
        try {
          const error = JSON.parse(document.getElementById('__NEXT_DATA__').textContent).err;
          if (error && error.message) {
            const build = /^\\.{0,2}\\/\\S+/.test(error.message);
            return { title: build ? 'Build failed' : 'Page error', message: error.message.replace(/^(\\S+\\n)?Error: /, '$1'), file: error.message + '\\n' + (error.stack || '') };
          }
        } catch {}
        return null;
      };
      window.portRadarFailure = async () => {
        const loaded = performance.getEntriesByType('resource').map(r => r.name)
          .filter(u => u.startsWith(location.origin + '/') && !u.includes('/node_modules/') && !u.includes('/@') && /\\.(m?[jt]sx?|vue|svelte|css|astro)([?#]|$)/.test(u));
        for (const url of [...new Set([scriptFailed, ...loaded])].slice(0, 150)) {
          try { const answer = await fetch(url); if (answer.status >= 400) return { url, body: (await answer.text()).slice(0, 30000) }; } catch {}
        }
        return null;
      };
      window.portRadar = () => {
        const count = performance.getEntriesByType('resource').length;
        if (count !== resources) { resources = count; changed = performance.now(); }
        const images = [...document.images].every(i => i.complete || i.loading === 'lazy');
        return { here: true, ready: document.readyState === 'complete' && document.fonts.status === 'loaded' && images,
          quiet: performance.now() - changed, scriptFailed, overlay: overlay() };
      };
    })();
    """
}
