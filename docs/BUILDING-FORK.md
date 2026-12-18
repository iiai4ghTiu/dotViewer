# Building the research fork

This note describes how the verified fork build was produced on 2026-12-18. It
supplements, rather than replaces, the upstream build instructions in
[`CLAUDE.md`](../CLAUDE.md) and the refresh script under `scripts/`.

The product change lives on `integration/quicklook-viewbased`. The two isolated
bug-fix branches do not require the extension split but still use the same
vendored tree-sitter build.

## Environment used

| Item | Version |
|---|---|
| macOS | 27.3 (26C62), arm64 |
| Xcode | 27.3 (27C47) |
| Swift | 6.4.4 |
| XcodeGen | 2.49.1 |

## 1. The checkout is not a complete build tree

`dotViewer/TreeSitterVendor` contains 55 gitlink entries, but the repository has
no `.gitmodules` and no submodule URL/branch metadata:

```bash
git ls-files -s dotViewer/TreeSitterVendor |
  awk '$1 == 160000 { print $2, $4 }'
```

The unpopulated checkout was about 28 MB. The populated tree used for the
verified build was about 551 MB:

```text
28M   fresh checkout's dotViewer/TreeSitterVendor
551M  populated build's dotViewer/TreeSitterVendor
```

Do not commit the populated vendor sources. Upstream tracks them as gitlinks,
and the resulting diff would be both enormous and impossible to review.

Recovery is therefore a two-stage operation:

1. obtain the upstream vendor tree used for the release build, or populate each
   grammar directory at its intended revision;
2. build only after the complete `parser.c` / `scanner.c` / grammar resources
   tree is present.

The vendor tree includes first-party/custom grammar directories as well as
ordinary upstream repositories. A naive script that maps every directory name
to a guessed GitHub URL is not reliable.

## 2. Vendor revisions that needed attention

The recorded gitlinks could not all be resolved during the verified recovery:

- the recorded `tree-sitter-d` revision was unavailable;
- the recorded `tree-sitter-fortran` revision was unavailable;
- the vendored `tree-sitter-perl` checkout needed `src/parser.c` generated from
  its grammar.

For the local verification build, current upstream heads were used for the two
unavailable revisions, and the Perl parser was generated with a compatible
tree-sitter CLI:

```bash
npx --yes tree-sitter-cli@0.24.2 generate
```

That produced a large generated parser at
`tree-sitter-perl/src/parser.c`. It is a build-time generated file and should
not be treated as an upstream source edit.

Before publishing a reproducible fork build, replace these fallback revisions
with tested, recorded pins. The absence of `.gitmodules` is the upstream
reproducibility problem to solve separately.

## 3. Header-search paths

The verified build added two parser source directories to the
`HighlightXPC` header search paths:

```yaml
HEADER_SEARCH_PATHS:
  - "$(SRCROOT)/TreeSitterVendor/tree-sitter/lib/include"
  - "$(SRCROOT)/TreeSitterVendor/tree-sitter-compat"
  - "$(SRCROOT)/TreeSitterVendor/tree-sitter-typescript/typescript/src"
  - "$(SRCROOT)/TreeSitterVendor/tree-sitter-xml/xml/src"
```

The test target also needed the XML path for its parser/highlighter coverage:

```yaml
HEADER_SEARCH_PATHS:
  - "$(SRCROOT)/TreeSitterVendor/tree-sitter/lib/include"
  - "$(SRCROOT)/TreeSitterVendor/tree-sitter-xml/xml/src"
```

Some generated grammar sources also used angle-bracket includes for local
parser headers. Those local includes were changed to quotes, consistent with
the repository rule in `AGENTS.md`. This should be reapplied after replacing a
vendor checkout if the new revision reintroduces the angle form.

These changes were local build recovery, not part of the view-based extension
patch. Do not mix them into the two small bug-fix branches.

## 4. Generate the Xcode project first

`project.yml` is the source of truth. Do not hand-edit the generated
`Info.plist` or entitlement files and expect the change to survive:

```bash
cd dotViewer
xcodegen generate
```

The generated project for the integration branch must contain two preview
appex targets:

```text
QuickLookExtension       view-based, two Markdown UTIs
QuickLookDataExtension   data-based, every other preview UTI
```

Check the generated extension metadata before building:

```bash
/usr/libexec/PlistBuddy \
  -c 'Print :NSExtension:NSExtensionPrincipalClass' \
  build/.../QuickLookExtension.appex/Contents/Info.plist

/usr/libexec/PlistBuddy \
  -c 'Print :NSExtension:NSExtensionAttributes:QLIsDataBasedPreview' \
  build/.../QuickLookDataExtension.appex/Contents/Info.plist
```

Expected:

```text
QuickLookExtension:     $(PRODUCT_MODULE_NAME).PreviewViewController
QuickLookDataExtension: true
```

There should be no `QLIsDataBasedPreview` key in the view-based extension.

## 5. Build and test

A Debug build of the product used:

```bash
xcodebuild \
  -project dotViewer/dotViewer.xcodeproj \
  -scheme dotViewer \
  -configuration Debug \
  -derivedDataPath /tmp/dvbuild \
  build
```

Unit tests:

```bash
xcodebuild \
  -project dotViewer/dotViewer.xcodeproj \
  -scheme dotViewerTests \
  -derivedDataPath /tmp/dvbuild-tests \
  test
```

The verification run exercised 264 cases with 2 skips. The preview, HTML,
sizing, theme, and transport-stream suites passed. Three existing
`SettingsSidebarTests` interactions were unable to click in the headless test
host; they do not cover this change.

Type-check both extension entry points in Release and with `-DDEBUG`. The data
provider intentionally retains a debug-only RTF experiment, so both conditional
paths need to compile.

## 6. Ad-hoc signing for local verification

A Debug product cannot be copied to `/Applications` and expected to keep its
original signatures. All nested executables must be signed with one consistent
identity, inside-out:

1. nested `Shared.framework` copies;
2. `HighlightXPC.xpc` with its entitlement file;
3. each `.appex` with the matching entitlement file;
4. the host app with `dotViewer.entitlements`;
5. `codesign --verify --deep --strict` on the whole app.

The verified local build used ad-hoc signing (`codesign -s -`) because no
Developer ID identity was installed. That is acceptable for a local research
build only. It is not suitable for distribution and is not notarizable.

### App Group limitation

Ad-hoc signatures have no Team ID. Quick Look can launch the extensions, and
the page JavaScript runs, but the sandbox may deny the App Group container:

```text
group.stianlars1.dotViewer.shared
```

Observed consequences:

- RAW/RENDERED, copy, and TOC still work;
- the optional Search button can fall back to its default off state;
- the in-page search implementation itself remains functional and was tested
  with a temporary test-only override that was removed before install.

A Developer ID build with the proper provisioning profile must recheck App
Group settings and the generalized search-button preference.

## 7. Install and trigger Quick Look

Keep a copy of the upstream app before replacing the installed one. Then:

```bash
codesign --verify --deep --strict /tmp/dvbuild/Build/Products/Debug/dotViewer.app
ditto /tmp/dvbuild/Build/Products/Debug/dotViewer.app /Applications/dotViewer.app

LSR=/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister
"$LSR" -f -R -trusted /Applications/dotViewer.app
qlmanage -r
qlmanage -r cache

pluginkit -e use -i com.stianlars1.dotViewer.QuickLookPreview
pluginkit -e use -i com.stianlars1.dotViewer.QuickLookDataPreview
```

Use a real `.md` filename so Quick Look selects the canonical Markdown UTI:

```bash
printf '# hi\nhello\n' > /tmp/ql-test/two.md
qlmanage -p /tmp/ql-test/two.md
```

Then check JSON routing separately:

```bash
printf '{"a":1,"b":[true,null,"x"]}\n' > /tmp/ql-test/a.json
qlmanage -p /tmp/ql-test/a.json
```

The Markdown page must execute its script; JSON must remain on
`QuickLookDataExtension` with `QLIsDataBasedPreview=true`.

## 8. What is not covered

- A Finder Space test in a notarized Developer ID build.
- Long-document memory pressure with many WebContent processes.
- A reproducible vendor fetch with verified pins for every grammar.
- Distribution packaging, signing, and notarization.

The two isolated bug-fix branches can be reviewed without accepting any of the
view-based architecture or local vendor recovery.
