import QtQuick
import QtTest
import "qrc:/qml/components" as Widgets
import "../UiTestOracle.js" as Oracle

Item {
    id: container
    width: 1100
    height: 720

    Widgets.MasteryPopup {
        id: dlg
    }

    SignalSpy { id: selectedSpy; target: dlg; signalName: "selectedEffect" }

    // Stands in for the main window under the popup.
    MouseArea {
        id: below
        width: 60
        height: 60
    }
    SignalSpy { id: belowSpy; target: below; signalName: "clicked" }

    TestCase {
        id: tc
        name: "MasteryPopupTest"
        when: windowShown

        function init() {
            uiTest.resetWarnings()
            dlg.close()
            selectedSpy.clear()
            belowSpy.clear()
            wait(10)
        }

        function test_all_ac() {
            // Invalid node returns false cleanly
            verify(!dlg.openFor(99999999, []))
            verify(!dlg.visible)

            // Populate effects list and open
            dlg.nodeId = 12345
            dlg.effects = uiTest.toVariantList([
                { id: 101, label: "^715% increased maximum Life if there are no Life Modifiers on Equipped Body Armour", selected: false },
                { id: 102, label: "^7+50 to maximum Life", selected: true }
            ])
            dlg.open()
            tryCompare(dlg, "visible", true)
            wait(20)

            Oracle.findRequired(tc, uiTest, container.Window.window, "pob.mastery.root")
            var rows = uiTest.findObjectsByPrefix(container.Window.window, "pob.mastery.row")
            verify(rows.length === 2)
            var cancelBtn = Oracle.findRequired(tc, uiTest, container.Window.window, "pob.mastery.cancel")

            Oracle.assertMultiResLayout(tc, container, container.Window.window, uiTest, "MasteryPopup")

            mouseClick(cancelBtn)
            tryCompare(dlg, "visible", false)
            Oracle.assertZeroWarnings(tc, uiTest, "MasteryPopup")
        }

        // The hover preview must not outlive the popup: left in the window's popup
        // layer, it kept the closed popup blocking every click in the main window.
        function test_ac06_window_takes_clicks_after_close_data() {
            return [{ tag: "pick an effect", pick: true }, { tag: "Escape", pick: false }]
        }
        function test_ac06_window_takes_clicks_after_close(data) {
            verify(luaEngine.createBuild())
            for (var round = 1; round <= 2; round++) {
                verify(dlg.openFor(45358, []), "Armour Mastery has effects")   // 3.30 tree
                tryCompare(dlg, "opened", true)
                var row = null
                tryVerify(function () {
                    row = uiTest.findObjectsByPrefix(container.Window.window, "pob.mastery.row")[1] || null
                    return row !== null
                })
                mouseMove(row, 20, 8)
                tryVerify(function () { return dlg.tip.visible && dlg.tip.lines.length > 0 }, 2000,
                          "hover preview shows, opening " + round)
                if (data.pick) mouseClick(row, 20, 8)
                else keyClick(Qt.Key_Escape)
                tryCompare(dlg, "visible", false)
                compare(selectedSpy.count, data.pick ? round : 0)
                verify(!dlg.tip.visible, "no stray preview")
                mouseClick(below)
                compare(belowSpy.count, round, "main window takes the click, closing " + round)
            }
            uiTest.resetEngineForTest()
            Oracle.assertZeroWarnings(tc, uiTest, "MasteryPopup")
        }
    }
}
