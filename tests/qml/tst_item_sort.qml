import QtQuick
import QtTest
import "../../BitwardenModel.js" as Model

// Qt's own Array.sort takes about n*n/4 compares on a sorted list with one
// early row at its end, which is what a create (or a new SSH key, a rename)
// leaves; Node's does not, so this runs in Qt's engine.
TestCase {
  name: "ItemSort"

  function test_create_into_a_sorted_list_stays_linear() {
    var reads = 0
    function row(id, name) {
      return { id: id, favorite: false, get name() { reads++; return name } }
    }
    var n = 2000, list = []
    for (var i = 0; i < n; i++) list.push(row("id" + i, "Item " + (10000 + i)))
    reads = 0
    var out = Model.replaceItemById(list, "new", row("new", "Aardvark"))
    compare(out.length, n + 1)
    compare(out[0].id, "new")
    compare(out[n].id, "id" + (n - 1))
    // About 2n name reads here; Qt's sort made about 2,000,000.
    verify(reads < 20 * n, reads + " name reads")
  }
}
