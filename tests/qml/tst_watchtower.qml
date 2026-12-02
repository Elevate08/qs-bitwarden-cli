import QtQuick
import QtTest
import "../../BitwardenModel.js" as Model

// The shell's Watchtower analyzer in QML's own JS engine, which is what runs
// it for a vault held without the helper: tests/watchtower.test.js holds it
// to the helper's answers under Node.
TestCase {
  name: "Watchtower"

  function test_audit_runs_in_qml() {
    var report = Model.auditItems([
      { id: "a", type: 1, name: "A", login: { password: "hunter2", uris: [{ uri: "http://shop.test" }] } },
      { id: "b", type: 1, name: "B", login: { password: "hunter2", totp: "x" } },
      { id: "c", type: 1, name: "C", login: { password: "Pässwörd-Ünïcødé-✓-2024", totp: "x" } },
      { id: "d", type: 3, name: "D", card: { expMonth: "1", expYear: "2020" } }
    ], { year: 2026, month: 12, day: 2 })
    compare(JSON.stringify(report.items.map(function(e) { return [e.id, e.issues] })),
      JSON.stringify([["a", ["reused", "weak", "no2fa", "insecure"]], ["b", ["reused", "weak"]], ["d", ["expired"]]]))
    compare(Model.sha1Hex("hunter2"), "F3BBBD66A63D4BF1747940578EC3D0103530E21D")
    var rows = Model.watchtowerRows(Model.parseAuditReport(report),
      [{ id: "a", name: "A", typeCode: 1 }, { id: "d", name: "D", typeCode: 3 }], { a: 17043 }, "all")
    compare(rows[0].badges[0], "Breached (17,043 times)")
    verify(rows[0].rotatable && !rows[1].rotatable)
  }
}
