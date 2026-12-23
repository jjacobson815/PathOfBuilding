import QtQuick
import QtTest
import "qrc:/qml/components" as Widgets
import "../UiTestOracle.js" as Oracle

Item {
    id: container
    width: 1100
    height: 720

    Widgets.TimelessJewelPopup {
        id: dlg
    }

    // Stands in for the main window under the popup.
    MouseArea {
        id: below
        width: 60
        height: 60
    }
    SignalSpy { id: belowSpy; target: below; signalName: "clicked" }

    TestCase {
        id: tc
        name: "TimelessJewelPopupTest"
        when: windowShown

        function initTestCase() {
            uiTest.resetEngineForTest()
        }

        function init() {
            uiTest.resetWarnings()
            dlg.close()
            belowSpy.clear()
            wait(10)
        }

        function test_all_ac() {
            dlg.openFresh()
            tryCompare(dlg, "visible", true)
            wait(30)

            var rootObj = Oracle.findRequired(tc, uiTest, container.Window.window, "pob.timeless.root")
            Oracle.findRequired(tc, uiTest, container.Window.window, "pob.timeless.jewel_drop")
            var sockDrop = Oracle.findRequired(tc, uiTest, container.Window.window, "pob.timeless.socket_drop")
            Oracle.findRequired(tc, uiTest, container.Window.window, "pob.timeless.btn_search")
            Oracle.findRequired(tc, uiTest, container.Window.window, "pob.timeless.results")
            var tradeBtn = Oracle.findRequired(tc, uiTest, container.Window.window, "pob.timeless.trade_btn")

            verify(rootObj.width >= 900)
            compare(tradeBtn.controlEnabled, dlg.resultCount > 0)

            // Null/empty row lookup fallback
            var emptyRow = dlg.rowAt(999999)
            compare(emptyRow.label, "")

            // Mini viewer synchronization check
            if (sockDrop.model && sockDrop.model.length > 1) {
                sockDrop.currentIndex = 1
                sockDrop.selected(1)
                wait(20)
            }

            Oracle.assertMultiResLayout(tc, container, container.Window.window, uiTest, "TimelessJewelPopup")

            dlg.close()
            tryCompare(dlg, "visible", false)
            Oracle.assertZeroWarnings(tc, uiTest, "TimelessJewelPopup")
        }

        // Same trap as MasteryPopup: the result tooltip must not outlive the popup.
        function test_ac06_window_takes_clicks_after_close_data() {
            return [{ tag: "Cancel", cancel: true }, { tag: "Escape", cancel: false }]
        }
        function test_ac06_window_takes_clicks_after_close(data) {
            for (var round = 1; round <= 2; round++) {
                dlg.openFresh()
                tryCompare(dlg, "opened", true)
                dlg._rowCache = { 0: { label: "Seed 100", tooltip: ["^7Seed 100"] }, 1: { label: "Seed 200", tooltip: ["^7Seed 200"] } }
                dlg.st = Object.assign({}, dlg.st, { resultCount: 2 })
                var list = Oracle.findRequired(tc, uiTest, container.Window.window, "pob.timeless.results")
                tryCompare(list, "count", 2)
                mouseMove(list, 40, 24)
                tryVerify(function () { return dlg.resTip.visible && dlg.resTip.lines.length > 0 }, 2000,
                          "result tooltip shows, opening " + round)
                if (data.cancel)
                    mouseClick(Oracle.findRequired(tc, uiTest, container.Window.window, "pob.timeless.btn_cancel"))
                else keyClick(Qt.Key_Escape)
                tryCompare(dlg, "visible", false)
                verify(!dlg.resTip.visible, "no stray tooltip")
                mouseClick(below)
                compare(belowSpy.count, round, "main window takes the click, closing " + round)
            }
            Oracle.assertZeroWarnings(tc, uiTest, "TimelessJewelPopup")
        }
    }
}
