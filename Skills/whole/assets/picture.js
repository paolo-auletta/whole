// osascript -l JavaScript picture.js page.html picture.png
// Saves a page as an image, for a chat that shows images but not pages. It opens no window, and follows the Mac's light
// or dark mode.
ObjC.import("WebKit"); ObjC.import("AppKit")
function run([page, picture]) {
  const until = (done, seconds) => {
    for (const end = Date.now() + seconds * 1000; !done(); ) {
      if (Date.now() > end) throw Error("The page took too long")
      $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(.02))
    }
  }
  $.NSApplication.sharedApplication.setActivationPolicy($.NSApplicationActivationPolicyProhibited)
  const settings = $.WKWebViewConfiguration.alloc.init
  settings.websiteDataStore = $.WKWebsiteDataStore.nonPersistentDataStore
  const view = $.WKWebView.alloc.initWithFrameConfiguration($.NSMakeRect(0, 0, 760, 100), settings)
  const url = $.NSURL.fileURLWithPath(page)
  view.loadFileURLAllowingReadAccessToURL(url, url)
  until(() => !view.loading, 10)
  let height = null, image = null
  view.evaluateJavaScriptCompletionHandler('document.body.style.padding = "16px 20px"; document.documentElement.scrollHeight', n => height = ObjC.unwrap(n))
  until(() => height, 5)
  view.setFrame($.NSMakeRect(0, 0, 760, height))
  view.takeSnapshotWithConfigurationCompletionHandler($(), i => image = i)
  until(() => image, 5)
  const png = $.NSBitmapImageRep.imageRepWithData(image.TIFFRepresentation).representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $())
  if (!png.writeToFileAtomically(picture, true)) throw Error("The picture couldn't be saved")
}
