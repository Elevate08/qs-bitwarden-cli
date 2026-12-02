// A shared item's text has several lines, and the Send form grows the field to
// LineField's contentHeight so all of them can be reviewed.
import QtQuick
import QtTest
import "../.."

TestCase {
  id: tc
  name: "LineFieldLines"
  when: windowShown
  width: 400; height: 300; visible: true

  Component { id: fieldComponent; LineField { width: 300 } }

  function test_content_height_counts_every_line() {
    var field = createTemporaryObject(fieldComponent, tc)
    field.text = "one"
    var one = field.contentHeight
    field.text = "one\ntwo\nthree"
    verify(one > 0)
    tryVerify(function() { return field.contentHeight > one * 2.5 }, 1000, "three lines: " + field.contentHeight + " vs " + one)
    compare(field.text, "one\ntwo\nthree", "the newlines are kept")
  }
}
