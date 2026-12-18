# Quick Look Markdown controls: root cause, fix, and verification

**Date:** 2026-12-18

**Upstream base:** `ee1ac83ea031917ed598ea863f0b0e0aabc14b6e` (dotViewer 1.5.8,
build 15)

**Environment:** macOS 27.3 (26C62), arm64, Swift 6.4.4, Xcode 27.3

**Integration branch:** `integration/quicklook-viewbased` (`ada05ff`)

## 1. Summary

There is a real extension-side fix. It is not a CSS fix, and it is not a custom
CSS or settings issue.

Upstream renders HTML through a **data-based** Quick Look extension:

```swift
QLPreviewReply(dataOfContentType: .html, contentSize: size)
```

Quick Look then renders the reply in its own `com.apple.qldisplay.Web2`
process. For exactly two content types, `net.daringfireball.markdown` and
`net.ia.markdown`, that host sets `JavaScriptEnabled=false`. Every dotViewer
header control is installed by one inline script, so the controls are drawn but
never receive event handlers.

The verified fix moves only those two UTIs to a **view-based** extension that
owns a `WKWebView` with JavaScript enabled. Every other supported type remains
on a data-based extension, preserving `QLPreviewReply(fileURL:)` for video,
binary, and unknown-file fallback.

The integration branch also contains two independent HTML fixes discovered
during verification:

- the TOC default-open state was evaluated before its DOM references existed;
- Markdown's extra header controls could overflow a narrow Quick Look window.

## 2. Symptom

Selecting a `.md` or `.markdown` file in Finder and pressing Space shows the
normal dotViewer page, but:

- RAW/RENDERED does not switch modes;
- the copy button reports no action;
- search does not open or returns no UI;
- the TOC button can report an active state over a hidden panel;
- the table of contents default-open preference appears not to work.

The same build handles JSON, source code, configuration files, images, and video
normally. The failure is not limited to large or complicated Markdown. A
two-line document containing only `# hi` and `hello` reproduces it exactly.

That last fact rules out the Markdown parser, document length, table layout,
custom CSS, and CSS clearing as primary causes. It points to the execution
environment around the page.

## 3. Scope: which types are actually affected?

The investigation used real filenames rather than only forced UTI overrides.
Forced UTI mode (`qlmanage -p -c <uti>`) changes Quick Look routing and host
preferences; it can make an otherwise healthy file look affected. Each test
file was given a unique name, and the `qlmanage` PID was paired with
`WebPreferencesStore` logs.

| Family | Example extensions | dotViewer builds the page? | Inline JavaScript |
|---|---|---:|---|
| Markdown canonical | `.md`, `.markdown` | Yes | **Disabled by Web2** |
| Other Markdown spellings | `.mdown`, `.mkdn`, `.mdtxt`, `.mdx`, `.rmd`, `.qmd` | Yes | Runs |
| Code/config | `.json`, `.css`, `.yaml`, `.toml`, `.xml`, `.rss`, `.ts`, `.js`, `.py`, `.swift`, `.rst`, `.org`, `.tex` | Yes | Runs |
| System HTML family | `.html`, `.htm`, `.svg`, `.xhtml`, `.webarchive` | Mostly no; system `Web.qlgenerator` wins | Disabled there, but dotViewer is not invoked |
| Other text families | `.txt`, `.csv`, `.eml`, `.adoc`, `.ipynb`, `.mdtext`, `.mdwn`, `.ronn` | Usually no; system generator wins | Not applicable |

So the affected set **inside dotViewer's own rendered pages** is:

```text
net.daringfireball.markdown
net.ia.markdown
```

Not "all Markdown-ish extensions", not HTML, and not source code.

The distinction matters because `.html` proves the same host restriction
exists in other places, but dotViewer cannot fix a preview it never gets asked
to produce. Conversely, the custom UTI declarations for `.mdown`, `.mdx`, and
similar extensions keep them on the normal script-enabled path.

## 4. Root cause

### 4.1 The execution path

The upstream extension declares:

```text
QLIsDataBasedPreview = true
principal class      = PreviewProvider
return value         = QLPreviewReply(dataOfContentType: .html, ...)
```

The HTML is delivered to Quick Look. The extension does not own the WebView;
`quicklookd`'s display service does. Therefore the extension cannot set
`allowsContentJavaScript` on that view.

The host log shows the non-default preference:

```text
WebPreferencesStore: ... JavaScriptEnabled=false
```

This is a per-content-type policy in the host, not a dotViewer preference and
not a WebKit failure. The page is not crashing and WebContent is not dying; the
document simply never executes its script.

### 4.2 JavaScript-on and JavaScript-off A/B

The same generated dotViewer HTML was loaded in a `WKWebView` twice, changing
only `configuration.defaultWebpagePreferences.allowsContentJavaScript`.

JavaScript enabled:

```json
{
  "scripts": 1,
  "dvSearch": "object",
  "dvSelection": "object",
  "afterClickRaw": {
    "raw": "block",
    "rendered": "none",
    "rawActive": true
  }
}
```

JavaScript disabled:

```json
{
  "scripts": 0,
  "dvSearch": "undefined",
  "dvSelection": "undefined",
  "afterClickRaw": {
    "raw": "none",
    "rendered": "block",
    "rawActive": false
  }
}
```

With JavaScript enabled, search returned `1 of 1`; with it disabled, no search
API existed. The two-line document produced the same split. This is the causal
isolation: **script execution**, not Markdown content or CSS.

### 4.3 Why clearing CSS had no effect

CSS can move, hide, or restyle the buttons. It cannot attach click handlers,
implement mode switching, or populate a search API. Removing or replacing the
custom stylesheet changed the page's appearance but left `scripts=0`,
`window.__dvSearch=undefined`, and the same dead controls.

## 5. Design constraints

The fix had to satisfy four constraints at once:

1. Let the two Markdown UTIs execute dotViewer's existing inline script.
2. Do not require changing Markdown rendering or CSS.
3. Do not alter routing, sizing, or fallback for any other file type.
4. Work in a sandboxed Quick Look app extension under a real Quick Look host.

The third constraint is the difficult one. A view-based Quick Look controller
cannot "return the file to the system" after Quick Look selects it. Its
completion handler has success/error semantics, not a
`QLPreviewReply(fileURL:)`-style handoff.

## 6. Alternatives considered

| Option | Result | Why rejected or accepted |
|---|---|---|
| Disable dead controls with `<noscript>` or CSS | Cosmetically hides the bug | RAW/RENDERED, copy, search, and TOC still do not work |
| Change custom CSS or clear custom CSS | No effect on execution | The script is blocked before CSS can participate |
| Keep one extension and make it view-based for everything | Enables JavaScript | Breaks `systemFallback`: video/binary previews can no longer be handed back to the system |
| Keep one data-based extension and ask the host to enable JavaScript | No supported hook | Web2 policy is outside the extension |
| Use private Quick Look reply/view APIs | Unsafe and unsupported | Not viable for a distributable build |
| Use an app-owned preview panel instead of Finder Quick Look | Would work as a separate product | Changes the Finder Space workflow and is out of scope |
| Split Markdown into a view-based appex, leave everything else data-based | Works and preserves fallback | **Accepted** |

The key product decision is not "do we want JavaScript?" It is "which
extension owns fallback-capable file types?" Once a view-based controller is
selected for a video or binary, returning a blank/unsupported view is a
regression. Keeping those types data-based avoids the question entirely.

## 7. Implemented architecture

```text
dotViewer.app
├── QuickLookExtension.appex          view-based
│   ├── PreviewViewController
│   ├── WKWebView with JS enabled
│   ├── declares:
│   │   net.daringfireball.markdown
│   │   net.ia.markdown
│   └── embeds HighlightXPC
├── QuickLookDataExtension.appex      data-based
│   ├── PreviewProvider
│   ├── QLPreviewReply(.html)
│   ├── QLPreviewReply(fileURL:)
│   ├── declares: all other dotViewer UTIs
│   └── embeds HighlightXPC
└── QuickLookThumbnailExtension.appex unchanged
```

The HTML pipeline is unchanged. Both preview extensions call
`PreviewContentBuilder`, which calls the same `PreviewHTMLBuilder` used by the
host app's Option-Space panel.

### 7.1 Routing

Quick Look matches exact UTI declarations. The two appex declarations must not
overlap:

```text
view-based: net.daringfireball.markdown, net.ia.markdown
data-based: every other UTI
```

The data extension may still declare broad inherited types such as
`public.text` or `public.data`; a more specific Markdown declaration wins for
`.md` in the tested split. Declaring the same Markdown UTI in both extensions
is not safe: the data-based extension won 3/3 in the spike and the view-based
extension was never invoked.

Bundle identifiers must also retain the host prefix:

```text
com.stianlars1.dotViewer.QuickLookPreview
com.stianlars1.dotViewer.QuickLookDataPreview
```

An unprefixed pair can register in PlugInKit and still never be launched by
Quick Look, with no useful error at the routing point.

### 7.2 Fallback boundary

`PreviewContentBuilder` returns `.systemFallback` for cases such as:

- an MPEG transport stream that the content detector does not classify as
  TypeScript;
- a non-textual file when unknown text preview is not forced.

On the data path this becomes:

```swift
QLPreviewReply(fileURL: url)
```

That is what lets Quick Look's system/MediaExtension pipeline render the file.
Those UTIs stay in `QuickLookDataExtension`. The view-based Markdown extension
only claims two types that always produce `.rendered`, so its fallback branch
is unreachable in the tested product configuration.

### 7.3 TypeScript must stay on the data path

`.ts` is not a safe type to move or remove. In the tested system it resolves to
an MPEG transport-stream UTI. dotViewer declares that UTI and uses
`TransportStreamDetector` to distinguish:

- MPEG sync bytes and binary shape: send to system video preview;
- text shape: render as TypeScript.

Removing the transport-stream UTI to simplify extension ownership stops
TypeScript files from reaching dotViewer at all. The fork therefore leaves the
UTI and detector exactly where they were, in the data-based extension.

## 8. Required entitlements

The view-based extension needs both:

```text
com.apple.security.network.client
com.apple.security.cs.jit
```

They were tested by causal isolation:

| Entitlements | Result |
|---|---|
| sandbox + `network.client` + `cs.jit` | WebContent starts, navigation finishes, JavaScript runs |
| sandbox + `cs.jit`, no `network.client` | `WebContentProcessDidTerminate` on first load |
| sandbox only | `WebContentProcessDidTerminate` on first load |

`network.client` is the causal switch for the WebContent/WebKit Mach
handshake. `cs.jit` is retained for JavaScript JIT under the extension's
sandbox and ad-hoc/development signing. The extension also keeps the existing
App Group and read-only user-selected file entitlements.

## 9. Window sizing

The old data-based path supplied a size hint through
`QLPreviewReply(contentSize:)`. The view-based path has to set
`preferredContentSize` itself. If the two paths calculate separately, Markdown
will open at a different initial size after the extension split.

`PreviewSizing.contentSize(...)` now centralizes:

- reading the saved window-size mode;
- computing Fixed/Auto/Aspect/Fit Content/Remember dimensions;
- writing the last size in Remember mode.

Both `PreviewViewController` and `QuickLookDataExtension/PreviewProvider` call
it. This is why the architecture change does not intentionally change initial
window sizing for any type. User resize behaviour remains controlled by Quick
Look.

## 10. Independent HTML defects

The control fix exposes two previously easy-to-miss defects:

### 10.1 TOC default-open

`setMode()` runs from the first `safeInit` and checks `tocPanel`. Originally
`tocPanel` was assigned later inside `initTOCControls()`, so the first call saw
`null`. The toggle was marked active but the panel stayed `display:none`.

The fix resolves `tocToggle`, `tocPanel`, and `tocResizeHandle` once during
script setup. The script is at the end of `<body>`, so the DOM is available.

Verified:

```json
{"tocToggleActive":true,"tocPanel":"block","tocResize":"block"}
```

### 10.2 Narrow header

Markdown adds RAW/RENDERED and TOC controls to the header's right side. The old
non-wrapping flex row could exceed the viewport:

| Preview width | Before | After |
|---:|---|---|
| 260 px | `scrollWidth=304`; Copy occupied `[278,304]`, outside the viewport | `scrollWidth=260`; Copy occupied `[222,248]`, clickable |
| 300 px | Copy outside | Clickable |
| 340 px | Normal | Normal, no unnecessary visual change |

The fix adds `flex-wrap: wrap`, `justify-content: flex-end`, and
`min-width: 0` to the right side, plus a shrinkable left side and an 8 pt gap.

## 11. Verification

### 11.1 Real Markdown UTI in the complete app

The complete ad-hoc-signed app was installed at `/Applications/dotViewer.app`
and invoked through `qlmanage -p` using the real filename
`/tmp/ql-test/two.md` (11 bytes, two lines). A temporary in-extension probe
reported:

```json
{
  "scripts": 1,
  "dvSelection": "object",
  "initErrors": [],
  "rawDisplayBefore": "block",
  "renderedDisplayBefore": "none",
  "rawDisplayAfterRendered": "none",
  "renderedDisplayAfterRendered": "block",
  "rawDisplayAfterRaw": "block",
  "renderedDisplayAfterRaw": "none",
  "searchBar": "flex",
  "searchCount": "1 of 1",
  "copyLength": 11,
  "copyHead": "# hi\nhello\n"
}
```

This covers the two-line reproducer, both RAW/RENDERED directions, search,
copy, and the absence of uncaught initialization errors. The probe and a
temporary `forceSearchUI` test flag were removed before the installed build was
finalized.

![View-based Markdown preview showing RAW mode and a 1-of-1 search result](assets/quicklook-viewbased-search-raw.png)

### 11.2 Non-Markdown regression

`a.json` still routes to `QuickLookDataExtension`, whose generated Info.plist
has `QLIsDataBasedPreview=true`. The page is unchanged and its search/copy
controls remain script-enabled because Web2 only applies the Markdown policy
to the two named UTIs.

![JSON preview still rendered by the data-based extension](assets/quicklook-json-data-based.png)

### 11.3 Routing

| File | Extension invoked | Result |
|---|---|---|
| `.md` with canonical UTI | `QuickLookExtension` (`PreviewViewController`) | JavaScript runs; controls work |
| `.json` | `QuickLookDataExtension` (`PreviewProvider`) | Data-based HTML; controls work |
| data extension declaring broad `public.text` / `public.data` in a spike | Markdown still went to the view extension | Specific UTI wins over inherited types |
| both extensions declaring the same Markdown UTI | Data extension won 3/3 | Do not overlap declarations |

### 11.4 Tests

`xcodebuild test` exercised 264 cases, with 2 skips. The relevant suites —
`PreviewContentBuilder`, `PreviewHTMLBuilder`, `PreviewSizing`,
`ThemePalette`, and `TransportStreamDetector` — passed. Three existing
`SettingsSidebarTests` interactions failed because the headless test host had
no window for the synthetic click; they do not exercise this change.

The final installed code path was also type-checked in Release and with
`-DDEBUG`, because the data provider retains a pre-existing debug-only RTF
experiment.

## 12. Original versus modified behaviour

| Behaviour | Original 1.5.8 | Integration branch |
|---|---|---|
| Markdown inline script | Blocked by Web2 | Runs in extension-owned WebKit |
| RAW/RENDERED | Buttons visible, no action | Both directions verified |
| Copy | No action | Header copy verified |
| Search | No action | API and result count verified; release UI follows the user's setting |
| TOC default open | Active button, hidden panel | Open panel when enabled |
| Narrow header | Copy can leave viewport | Controls wrap and stay reachable |
| Markdown window size | Data-reply size hint | Same helper, translated to `preferredContentSize` |
| JSON/code/config | Data-based | Same data-based extension |
| Video/binary/unknown fallback | `QLPreviewReply(fileURL:)` | Same data-based path |
| `.ts` video/TypeScript split | UTI + content detector | Unchanged |
| Extension count | Preview + thumbnail | Two preview extensions + thumbnail |
| Markdown preview process | Host Web2 view | Additional extension-owned WebContent process |

## 13. Build constraints found during the spike

The upstream source checkout is not a complete buildable tree by itself:

- `TreeSitterVendor` contains 55 gitlinks but the repository has no
  `.gitmodules`;
- the checkout's vendor tree was about 28 MB versus about 551 MB in the
  populated build tree;
- the verified build needed TypeScript and XML parser include paths in
  `project.yml`;
- one vendored parser had to be generated with a compatible tree-sitter CLI;
- two recorded vendor commits were unavailable and required fallback revisions.

The exact recovery used for this build is documented in
[`../BUILDING-FORK.md`](../BUILDING-FORK.md). These are fork-build notes, not
claims that upstream's release pipeline fails.

## 14. Remaining limitations

- View-based Quick Look preview is an older API surface than
  `QLPreviewProvider`, although Apple still supports it. Its lifecycle and
  responder behavior must be retested on each major macOS release.
- The Markdown path uses one WebContent process per preview. Long documents
  still need an explicit memory-envelope test with a Developer ID build.
- Ad-hoc signing cannot fully exercise App Group reads. The optional search
  button can default to off even though the in-page search API is functional.
- Finder Space and a notarized Developer ID build should be tested before any
  distribution; the spike used `qlmanage` and an ad-hoc complete package.
- This fork does not include a release/signing pipeline.

## 15. Upstream follow-up

Recommended order:

1. Open a focused issue for the data-based JavaScript restriction, including
   the affected UTI list and A/B evidence.
2. Offer the TOC and narrow-header patches as isolated pull requests.
3. Discuss the view-based split separately. It is a product and packaging
   decision, not a cleanup of the two small HTML bugs.

The integration branch is useful for local use and review, but the three
changes should not be presented upstream as one unreviewable commit.

## References

- Apple, `QLPreviewingController`:
  <https://developer.apple.com/documentation/quicklookui/qlpreviewingcontroller>
- Apple, `QLPreviewProvider`:
  <https://developer.apple.com/documentation/quicklookui/qlpreviewprovider>
- Apple, `QLPreviewReply`:
  <https://developer.apple.com/documentation/quicklookui/qlpreviewreply>
- WebKit bug 219632, network access from a Quick Look extension:
  <https://bugs.webkit.org/show_bug.cgi?id=219632>
- Prior art, Markdown-only view-based extension:
  <https://github.com/pluk-inc/markdown-preview>
- Prior art, data-based Markdown extension:
  <https://github.com/sbarex/QLMarkdown>
- Prior art, `NSViewController` plus WebKit:
  <https://github.com/nathanielng/markdown-quicklook>
