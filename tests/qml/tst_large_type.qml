// largeTypeCells() under Qt's own JavaScript engine, which is not Node's.
//
//   QT_QPA_PLATFORM=offscreen qmltestrunner -input tests/qml
//
import QtQuick
import QtTest
import "../../BitwardenModel.js" as Model

TestCase {
  name: "LargeType"

  function test_cells() {
    var cells = Model.largeTypeCells("a1 ​🔑é󠁁")
    compare(cells.map(function(c) { return c.kind }).join(), "letter,digit,space,space,symbol,letter,space")
    compare(cells[3].display, "U+200B")
    compare(cells[4].ch, "🔑")
    compare(cells[6].display, "U+E0041")
  }
}
