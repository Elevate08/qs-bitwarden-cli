// Click-to-copy on DetailField: the box copies once, and the Reveal and Copy
// buttons on top of it take their own clicks without copying twice.
//
//   tests/qml-kit/run.sh tests/qml-kit/tst_copy_field.qml
import QtQuick
import QtTest
import "../.."

TestCase {
  id: tc
  name: "CopyField"
  when: windowShown
  width: 360
  height: 120
  visible: true

  DetailField {
    id: field
    width: 360
    label: "Card Number"
    value: "4111111111111111"
    sensitive: true
    foreground: "white"
    fontFamily: "monospace"
  }

  SignalSpy { id: copies; target: field; signalName: "copyRequested" }
  SignalSpy { id: reveals; target: field; signalName: "revealToggled" }
  SignalSpy { id: largeTypes; target: field; signalName: "largeTypeRequested" }

  function init() { copies.clear(); reveals.clear(); largeTypes.clear(); field.copied = false }

  // The box's middle, left of the buttons.
  function box() { return field.children[1] }

  function test_box_copies_once() {
    mouseClick(box(), 30, box().height / 2)
    compare(copies.count, 1)
    compare(reveals.count, 0)
    compare(largeTypes.count, 0)
  }

  function test_buttons_do_not_double_fire() {
    // Right to left: the copy button, large type button, then the reveal button.
    for (var x = box().width - 8; x > box().width / 2; x -= 4) {
      var before = copies.count + reveals.count + largeTypes.count
      mouseClick(box(), x, box().height / 2)
      compare(copies.count + reveals.count + largeTypes.count, before + 1, "one signal per click at " + x)
    }
    verify(largeTypes.count > 0, "the large type button was reached")
    verify(reveals.count > 0, "the reveal button was reached")
  }
}
