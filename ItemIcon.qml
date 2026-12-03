import QtQuick
import QtQuick.Window
import "BitwardenModel.js" as Model

// An item's icon, drawn as Bitwarden's clients draw it: a login's website
// icon when "Show website icons" is on and the icon service has one, the
// glyph from itemIconGlyph() (type, app or card-brand mark) otherwise. The
// glyph stays until the image has loaded, and comes back if it fails or the
// image is too small to draw sharply.
Item {
  id: icon

  property var item: null
  property bool showWebsiteIcons: false
  property string serverUrl: ""
  // Spins the reload glyph while the row is being saved.
  property bool pending: false
  property color color: "white"
  property color pendingColor: color
  property string fontFamily: ""
  property int size: 20
  property int glyphSize: Math.round(size * 0.85)

  // Nothing is loaded until the decode ratio is known.
  readonly property string imageUrl: pending || !ratioKnown ? ""
    : Model.websiteIconUrl(item, showWebsiteIcons, serverUrl)
  // The window's device pixel ratio, which on a scaled Wayland output is not
  // Screen's (1.33 against 2); 0 while there is no window. Qt before 6.11 has
  // no such property on a window.
  readonly property real windowRatio: Window.window
    ? (Window.window.devicePixelRatio || Screen.devicePixelRatio) : 0
  // The ratio the icon is decoded for. Assigned, never bound: each new decode
  // size is another request to the icon service, and a window being shown
  // reads 1 for a moment, then its real ratio, and has none once hidden.
  property real decodeRatio: 0
  property bool ratioKnown: false
  readonly property real ratio: decodeRatio || Screen.devicePixelRatio || 1
  // In the window's device pixels: the plate behind a website icon, its
  // margin on each side, and the image inside it.
  readonly property int platePx: Math.round(size * ratio)
  readonly property int insetPx: Math.round(platePx * 0.12)
  readonly property int pixelSize: platePx - 2 * insetPx
  // The decoded image's long side: the source's own where that is smaller than
  // asked for, as Qt only scales down on the default fill mode.
  readonly property int decodedPx: Math.max(favicon.implicitWidth, favicon.implicitHeight)
  readonly property bool imageShown: imageUrl !== "" && favicon.status === Image.Ready
    && Model.websiteIconSharpEnough(decodedPx, pixelSize)

  implicitWidth: size
  implicitHeight: size

  function takeRatio() {
    if (windowRatio <= 0) return
    decodeRatio = windowRatio
    ratioKnown = true // after the ratio, so the first load has its size
  }

  // A window not yet on screen reports whole numbers (the screen's 2, then 1)
  // before its own ratio. So a fraction is taken at once, and a row scrolled
  // into view has no delay; a whole number has to hold still first.
  function watchRatio() {
    if (windowRatio <= 0) return
    if (windowRatio === decodeRatio) ratioSettle.stop() // back before it held
    else if (!ratioKnown && windowRatio % 1 !== 0) takeRatio()
    else ratioSettle.restart()
  }

  onWindowRatioChanged: watchRatio()
  Component.onCompleted: watchRatio()

  Timer {
    id: ratioSettle
    interval: 50
    onTriggered: icon.takeRatio()
  }

  Text {
    id: glyph
    anchors.centerIn: parent
    width: parent.width
    visible: !icon.imageShown
    textFormat: Text.PlainText
    text: icon.pending ? "󰑐" : Model.itemIconGlyph(icon.item, icon.showWebsiteIcons)
    color: icon.pending ? icon.pendingColor : icon.color
    font.family: icon.fontFamily
    font.pixelSize: icon.glyphSize
    // Centred so it spins on its own axis.
    horizontalAlignment: Text.AlignHCenter
    transformOrigin: Item.Center

    RotationAnimation on rotation {
      running: icon.pending
      loops: Animation.Infinite
      from: 0
      to: 360
      duration: 900
    }
  }

  // Light behind every website icon, so a dark or transparent one shows on a
  // dark panel: which of them need it cannot be told cheaply from here.
  Rectangle {
    id: plate
    // Whole logical pixels, which at 1.33 can still start part-way into a
    // device pixel; see the image's `smooth`.
    x: Math.round((parent.width - width) / 2)
    y: Math.round((parent.height - height) / 2)
    width: icon.platePx / icon.ratio
    height: width
    radius: Math.round(icon.platePx * 0.22) / icon.ratio
    color: "#f2f2f2"
    visible: icon.imageShown
  }

  Image {
    id: favicon
    // Centred on the plate in device pixels.
    x: plate.x + Math.round((icon.platePx - width * icon.ratio) / 2) / icon.ratio
    y: plate.y + Math.round((icon.platePx - height * icon.ratio) / 2) / icon.ratio
    // The box's long side, keeping the source's shape: a PreserveAspect fill
    // mode would have Qt enlarge a small source on load and hide its size.
    width: Math.round(icon.pixelSize * implicitWidth / Math.max(1, icon.decodedPx)) / icon.ratio
    height: Math.round(icon.pixelSize * implicitHeight / Math.max(1, icon.decodedPx)) / icon.ratio
    visible: icon.imageShown
    source: icon.imageUrl
    // Off the GUI thread, and kept: a list scrolls back past the same rows.
    asynchronous: true
    cache: true
    // Nearest sampling for a source drawn 1:1: each texel then lands on one
    // device pixel wherever the row sits. A smaller source that is stretched
    // is filtered.
    smooth: icon.decodedPx < icon.pixelSize
    // Decoded at no more than the device pixels it is drawn on, so a large
    // icon is scaled once and then drawn 1:1. sourceSize is in device pixels
    // for a raster image. One binding: width and height set apart load twice.
    sourceSize: Qt.size(icon.pixelSize, icon.pixelSize)
  }
}
