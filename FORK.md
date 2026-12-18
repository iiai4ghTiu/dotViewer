# dotViewer research fork

This fork exists to investigate, implement, and verify a real fix for two
Markdown preview defects that ship in dotViewer 1.5.8 (15):

1. RAW/RENDERED, Copy, Search, and Table of Contents controls render in Finder
   Quick Look but do nothing.
2. A narrow preview window pushes header controls outside the viewport.

It also carries an independent fix for the TOC default-open setting, which
reported itself as active over a hidden sidebar.

No pull request has been opened and nothing has been pushed to the upstream
repository. The two small fixes may be proposed later; the view-based extension
is an architectural change and remains a research branch.

## Base and branch map

Every branch starts from upstream `main` at
`ee1ac83ea031917ed598ea863f0b0e0aabc14b6e`.

| Branch | Tip | Contents |
|---|---|---|
| `main` | documentation commit | Upstream source plus this fork's README, build guide, and research report. No product code changes. |
| `fix/toc-default-open` | `1df8875` | Resolves the TOC DOM nodes before the first `setMode()` call. |
| `fix/narrow-header-wrap` | `2f5f7ae` | Lets Markdown's extra header controls wrap at narrow widths. |
| `feature/quicklook-viewbased` | `f7a7a6e` | Shared sizing refactor, then the two-extension Quick Look split. |
| `integration/quicklook-viewbased` | `ada05ff` | The feature branch plus both isolated bug fixes; this is the self-use build. |

The original combined development commit (`db1c4b2`) is retained only in the
local worktree for provenance. It is deliberately not published as a review
unit.

## What differs from upstream

### Markdown Quick Look controls

Upstream is **data-based**:

```swift
QLPreviewReply(dataOfContentType: .html, contentSize: size)
```

Quick Look renders that reply in `com.apple.qldisplay.Web2`, which sets
`JavaScriptEnabled=false` for `net.daringfireball.markdown` and
`net.ia.markdown`. The page's controls are all bound by one inline script, so
the buttons remain visible but have no handlers.

The fork's integration branch splits the extension at the content-type
boundary:

- `QuickLookExtension` is **view-based**. It declares only the two Markdown
  UTIs and owns a `WKWebView` with JavaScript enabled.
- `QuickLookDataExtension` is **data-based**. It keeps every other supported
  UTI and the original `QLPreviewReply(fileURL:)` fallback for video, binary,
  and other files the system should render.

This preserves non-Markdown routing and fallback behaviour while fixing the
two types that Quick Look disables.

### TOC default state

`setMode()` runs before `initTOCControls()` assigned the TOC elements. The
default-open path therefore saw `null` and left the panel hidden while marking
its button active. The isolated branch resolves the elements once during script
setup, after the end-of-body DOM exists.

### Narrow Markdown header

Markdown adds RAW/RENDERED and TOC controls to the right side of the header.
The old non-wrapping flex row could exceed the viewport and put Copy beyond the
clickable area. The isolated branch allows wrapping, lets the left side shrink,
and adds an 8 pt column gap.

## Behaviour after the integration branch

| Case | Upstream 1.5.8 | Integration branch |
|---|---|---|
| `.md` / `.markdown` inline script | Blocked by the data-based host | Runs in the extension-owned `WKWebView` |
| RAW/RENDERED | No effect | Bidirectional switching verified |
| Copy | No effect | Verified `# hi\nhello\n`, length 11 |
| Search | No effect | Search API and `1 of 1` verified with a temporary UI override |
| TOC default open | Button active, panel hidden | Panel visible when the preference is enabled |
| Narrow header | Copy can leave the viewport | Controls wrap and remain clickable |
| JSON, code, config, video, binary | Data-based | Same data-based extension and fallback path |
| `.ts` disambiguation | MPEG-TS UTI plus content detector | Unchanged |
| Window-size modes | `PreviewSizing.initialContentSize` | Shared `PreviewSizing.contentSize` |

The full evidence, rejected alternatives, and test matrix are in
[docs/research/quicklook-markdown-controls-2026-12.md](docs/research/quicklook-markdown-controls-2026-12.md).

## Build and install

The upstream checkout cannot build as-is because its 55 `TreeSitterVendor`
entries are gitlinks without a `.gitmodules` file. See
[docs/BUILDING-FORK.md](docs/BUILDING-FORK.md) for the exact recovery used for
the verified build.

The checked build was produced from the integration branch, ad-hoc signed as a
complete bundle, installed to `/Applications`, and exercised through the real
`net.daringfireball.markdown` UTI.

An ad-hoc signature has no Team ID, so the extension cannot read the
`group.stianlars1.dotViewer.shared` App Group in the normal way. RAW/RENDERED,
Copy, and TOC still work. The optional Search control can fall back to its
default off state; the underlying search API was verified with a temporary
test-only override that was removed before install.

Distribution requires a Developer ID signature and notarization. Do not publish
an ad-hoc build.

### Rollback

Keep the upstream app before replacing `/Applications/dotViewer.app`. To
restore it:

```bash
rm -rf /Applications/dotViewer.app
ditto /path/to/upstream/dotViewer.app /Applications/dotViewer.app
lsregister -f -R -trusted /Applications/dotViewer.app
qlmanage -r
qlmanage -r cache
```

Re-enable the upstream preview extension with `pluginkit -e use -i
com.stianlars1.dotViewer.QuickLookPreview` if PlugInKit retained a disabled
record from the fork.

## Known limitations

- View-based Quick Look preview is Apple's legacy extension form, but it remains
  supported and is the documented mechanism that lets the extension own a
  `WKWebView`.
- Each Markdown preview adds a WebContent process. Very large documents still
  need a memory-limit test in a Developer ID build.
- The view-based controller cannot decline after selection. It is safe here
  because both claimed Markdown UTIs always render, while every fallback-capable
  type remains in the data-based extension.
- A production build must retain the bundle identifiers' host prefix. Quick
  Look silently declines to launch otherwise.
- The fork has no release pipeline or binary distribution.

## Upstream follow-up

The appropriate order is:

1. File a focused upstream issue with the JavaScript-off evidence and the
   affected UTI boundary.
2. Offer the two isolated bug-fix branches as small pull requests if the
   maintainer wants them.
3. Discuss the two-extension architecture separately. It changes extension
   topology, signing, packaging size, and process lifetime, so it should not be
   mixed into either bug-fix review.
