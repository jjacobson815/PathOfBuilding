import QtQuick
import QtTest
import "qrc:/qml/views" as Views
import "../UiTestOracle.js" as Oracle

Item {
    id: container
    width: 1100
    height: 720

    Views.BuildListPage {
        id: page
        anchors.fill: parent
    }

    TestCase {
        id: tc
        name: "BuildListPageTest"
        when: windowShown

        function init() {
            uiTest.resetWarnings()
            uiTest.resetEngineForTest()
            page.listSelectedIndex = -1
            page.listSelectedName = ""
            page.listSelectedFullFileName = ""
            page.listSelectedIsFolder = false
            mouseMove(container, 1, 1)
            wait(10)
        }

        function cleanup() {
            uiTest.resetEngineForTest()
        }

        function rowOf(name) {
            var view = Oracle.findRequired(tc, uiTest, page, "pob.buildlist.view")
            for (var i = 0; i < view.count; i++) {
                var row = view.itemAtIndex(i)
                if (row && row.entryName === name) return i
            }
            return -1
        }

        // Delete must ask first, act on the highlighted row only, and leave
        // folders that still hold something alone.
        function test_delete_asks_and_matches_highlight() {
            var first = "!pob ui test a"
            var target = "!pob ui test b"
            var view = Oracle.findRequired(tc, uiTest, page, "pob.buildlist.view")
            var btnDel = Oracle.findRequired(tc, uiTest, page, "pob.buildlist.btn_del")
            var prompt = Oracle.findRequired(tc, uiTest, page, "pob.buildlist.delete_prompt")
            var refused = Oracle.findRequired(tc, uiTest, page, "pob.buildlist.delete_refused")
            var yes = Oracle.findRequired(tc, uiTest, prompt.contentItem, "pob.confirm.btn_confirm")
            var no = Oracle.findRequired(tc, uiTest, prompt.contentItem, "pob.confirm.btn_cancel")

            luaEngine.setMode("LIST")
            tryCompare(luaEngine, "currentMode", "LIST")
            verify(luaEngine.createFolder(target))
            tryVerify(function() { return rowOf(target) >= 0 })
            mouseClick(view.itemAtIndex(rowOf(target)))
            compare(page.listSelectedName, target)

            // A new entry above the selected one must not split highlight and target.
            verify(luaEngine.createFolder(first))
            tryVerify(function() { return rowOf(first) >= 0 })
            compare(page.listSelectedName, view.currentItem ? view.currentItem.entryName : "")

            // Cancel keeps it, Delete removes only the highlighted one.
            mouseClick(view.itemAtIndex(rowOf(target)))
            mouseClick(btnDel)
            tryCompare(prompt, "opened", true)
            verify(prompt.message.indexOf(target) >= 0)
            mouseClick(no)
            tryCompare(prompt, "visible", false)
            verify(rowOf(target) >= 0)
            mouseClick(btnDel)
            tryCompare(prompt, "opened", true)
            mouseClick(yes)
            tryCompare(prompt, "visible", false)
            tryVerify(function() { return rowOf(target) < 0 })
            verify(rowOf(first) >= 0)

            // A folder with something inside is refused, on the page and in the engine.
            verify(luaEngine.createFolder(first + "/inside"))
            mouseClick(view.itemAtIndex(rowOf(first)))
            mouseClick(btnDel)
            tryCompare(refused, "opened", true)
            compare(prompt.visible, false)
            refused.close()
            tryCompare(refused, "visible", false)
            compare(luaEngine.deleteFolder(first), false)

            verify(luaEngine.deleteFolder(first + "/inside"))
            verify(luaEngine.deleteFolder(first))
            Oracle.assertZeroWarnings(tc, uiTest, "BuildListPage delete")
        }

        function test_all_ac() {
            Oracle.findRequired(tc, uiTest, page, "pob.buildlist.root")
            var btnNew = Oracle.findRequired(tc, uiTest, page, "pob.buildlist.btn_new")
            var btnOpen = Oracle.findRequired(tc, uiTest, page, "pob.buildlist.btn_open")
            var btnDel = Oracle.findRequired(tc, uiTest, page, "pob.buildlist.btn_del")
            var btnMkdir = Oracle.findRequired(tc, uiTest, page, "pob.buildlist.btn_mkdir")
            var btnImport = Oracle.findRequired(tc, uiTest, page, "pob.buildlist.btn_import")
            var listView = Oracle.findRequired(tc, uiTest, page, "pob.buildlist.view")
            var folderInput = Oracle.findRequired(tc, uiTest, page, "pob.buildlist.input_folder")
            var urlInput = Oracle.findRequired(tc, uiTest, page, "pob.buildlist.input_import_url")

            // AC-01: Initial state
            verify(btnNew.controlEnabled)
            compare(btnOpen.controlEnabled, false)
            compare(btnDel.controlEnabled, false)
            compare(btnMkdir.controlEnabled, false)
            compare(btnImport.controlEnabled, false)
            verify(listView.width > 0 && listView.height > 0)

            // AC-02 & AC-03: Selection & folder open gate
            page.listSelectedIndex = 0
            page.listSelectedIsFolder = false
            page.listSelectedName = "Sample"
            page.listSelectedFullFileName = "Sample.xml"
            verify(btnOpen.controlEnabled)
            verify(btnDel.controlEnabled)

            page.listSelectedIsFolder = true
            compare(btnOpen.controlEnabled, false)
            verify(btnDel.controlEnabled)
            page.openSelected() // folder open must be a no-op

            // AC-04: Typing into folder & URL inputs enables buttons
            folderInput.text = "TestFolder"
            compare(btnMkdir.controlEnabled, true)
            folderInput.text = ""
            compare(btnMkdir.controlEnabled, false)

            urlInput.text = "https://pobb.in/test123"
            compare(btnImport.controlEnabled, true)
            urlInput.text = ""
            compare(btnImport.controlEnabled, false)

            // Clicking New Build switches mode to BUILD
            mouseClick(btnNew)
            tryCompare(luaEngine, "currentMode", "BUILD")

            Oracle.assertMultiResLayout(tc, container, page, uiTest, "BuildListPage", 1100, 720, { strict: true, checkSiblingOverlap: false })
            Oracle.assertZeroWarnings(tc, uiTest, "BuildListPage")
        }
    }
}
