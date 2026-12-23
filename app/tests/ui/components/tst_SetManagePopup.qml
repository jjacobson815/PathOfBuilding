import QtQuick
import QtTest
import "qrc:/qml/components" as Widgets
import "../UiTestOracle.js" as Oracle

Item {
    id: container
    width: 1100
    height: 720

    Widgets.SetManagePopup {
        id: dlg
        title: "Manage Item Sets"
        noun: "item set"
        deleteTitle: "Delete Item Set"
        fn: ({
            list: "pob_itemsGetSetList",
            setActive: "pob_itemsSetActiveSet",
            create: "pob_itemsNewSet",
            copy: "pob_itemsCopySet",
            rename: "pob_itemsRenameSet",
            remove: "pob_itemsDeleteSet",
            move: "pob_itemsMoveSet",
        })
        sharedFn: ({
            list: "pob_itemsGetSharedSets",
            tooltip: "pob_itemsSharedSetTooltip",
            share: "pob_itemsShareSet",
            importSet: "pob_itemsImportSharedSet",
            rename: "pob_itemsRenameSharedSet",
            remove: "pob_itemsDeleteSharedSet",
        })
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
        name: "SetManagePopupTest"
        when: windowShown

        function initTestCase() {
            uiTest.resetEngineForTest()
        }

        function init() {
            uiTest.resetWarnings()
            dlg.close()
            wait(10)
        }

        function test_all_ac() {
            dlg.openFresh()
            tryCompare(dlg, "visible", true)

            Oracle.findRequired(tc, uiTest, dlg, "pob.setmanage.root")
            var btnCopy = Oracle.findRequired(tc, uiTest, container.Window.window, "pob.setmanage.btn_copy")
            var btnDel = Oracle.findRequired(tc, uiTest, container.Window.window, "pob.setmanage.btn_delete")
            Oracle.findRequired(tc, uiTest, container.Window.window, "pob.setmanage.btn_new")
            var btnRen = Oracle.findRequired(tc, uiTest, container.Window.window, "pob.setmanage.btn_rename")
            var btnUp = Oracle.findRequired(tc, uiTest, container.Window.window, "pob.setmanage.btn_up")
            var btnDown = Oracle.findRequired(tc, uiTest, container.Window.window, "pob.setmanage.btn_down")

            verify(dlg.count >= 1)
            verify(!dlg.hasSel)
            verify(!btnDel.controlEnabled)

            // AC-02 & AC-04: Synthetic 2-set QVariantList check
            dlg.sets = uiTest.toVariantList([
                { title: "Default", rawTitle: "Default", listLabel: "Default (Active)", isActive: true },
                { title: "Boss", rawTitle: "Boss", listLabel: "Boss", isActive: false }
            ])
            dlg.selIndex = 0
            wait(10)
            verify(btnCopy.controlEnabled)
            verify(btnRen.controlEnabled)
            verify(btnDel.controlEnabled)
            verify(!btnUp.controlEnabled)
            verify(btnDown.controlEnabled)

            dlg.selIndex = 1
            wait(10)
            verify(btnUp.controlEnabled)
            verify(!btnDown.controlEnabled)

            dlg.refresh()
            Oracle.assertMultiResLayout(tc, container, container.Window.window, uiTest, "SetManagePopup")

            keyClick(Qt.Key_Escape)
            tryCompare(dlg, "visible", false)
            Oracle.assertZeroWarnings(tc, uiTest, "SetManagePopup")
        }

        // Same trap as MasteryPopup: the drag label must not outlive the popup.
        function test_ac06_window_takes_clicks_after_drag_data() {
            return [{ tag: "drop, then Escape", drop: true }, { tag: "Escape while dragging", drop: false }]
        }
        function test_ac06_window_takes_clicks_after_drag(data) {
            for (var round = 1; round <= 2; round++) {
                dlg.openFresh()
                tryCompare(dlg, "opened", true)
                var before = dlg.sharedCount
                var from = Oracle.findRequired(tc, uiTest, container.Window.window, "pob.setmanage.list")
                var to = Oracle.findRequired(tc, uiTest, container.Window.window, "pob.setmanage.sharedList")
                mousePress(from, 40, 8)
                for (var i = 1; i <= 8; i++) {
                    var p = from.mapFromItem(to, 40, 40)
                    mouseMove(from, 40 + (p.x - 40) * i / 8, 8 + (p.y - 8) * i / 8, 10, Qt.LeftButton)
                }
                var ghost = uiTest.findObjectsByPrefix(container.Window.window, "pob.dragghost.root")[0]
                verify(ghost && ghost.active, "row drag is on, opening " + round)
                if (data.drop) mouseRelease(to, 40, 40)
                keyClick(Qt.Key_Escape)
                tryCompare(dlg, "visible", false)
                if (!data.drop) mouseRelease(below)
                compare(dlg.sharedCount, data.drop ? before + 1 : before)
                belowSpy.clear()
                mouseClick(below)
                compare(belowSpy.count, 1, "main window takes the click, closing " + round)
            }
            while (dlg.sharedCount > 0) dlg._runShared("remove", [1])
            Oracle.assertZeroWarnings(tc, uiTest, "SetManagePopup")
        }
    }
}
