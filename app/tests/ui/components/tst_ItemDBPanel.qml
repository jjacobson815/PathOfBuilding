import QtQuick
import QtTest
import "qrc:/qml/components" as Widgets
import "../UiTestOracle.js" as Oracle

Item {
    id: container
    width: 1100
    height: 720

    Widgets.ItemDBPanel {
        id: panel
        x: 20
        y: 20
        width: 360
        height: 360
    }

    TestCase {
        id: tc
        name: "ItemDBPanelTest"
        when: windowShown

        function initTestCase() {
            uiTest.resetEngineForTest()
        }

        function cleanupTestCase() {
            uiTest.resetEngineForTest()
        }

        function init() {
            uiTest.resetWarnings()
            mouseMove(container, 1, 1)
            wait(10)
        }

        // The lists are fully loaded first: while one is still loading, the step
        // timer refreshes the panel anyway and hides a missed refresh.
        function test_ac02_switch_shows_the_chosen_list() {
            var selectDB = Oracle.findRequired(tc, uiTest, panel, "pob.itemDB.selectDB")
            var has = function (name) { return panel.rows.some(function (r) { return r.name.indexOf(name) >= 0 }) }
            var loaded = function () { return !panel.st.building && panel.rows.length > 0 }
            tryVerify(loaded, 90000)
            verify(has("Berek's Grip"))
            var unique = panel.rows.length
            for (var round = 0; round < 2; round++) {       // the second round has every list ready
                selectDB.selected(1)
                compare(panel.which, "rare")
                compare(panel.st.which, "rare")
                tryVerify(loaded, 60000)
                verify(!has("Berek's Grip"), "Rare Templates shows no uniques")
                selectDB.selected(2)
                compare(panel.which, "viscera")
                compare(panel.st.which, "viscera")
                tryVerify(loaded, 60000)
                verify(has("Greater Chimeral Eye") && !has("Berek's Grip"), "Viscera shows only Viscera")
                selectDB.selected(0)
                compare(panel.which, "unique")
                compare(panel.st.which, "unique")
                tryVerify(loaded, 60000)
                compare(panel.rows.length, unique)
            }
            Oracle.assertZeroWarnings(tc, uiTest, "ItemDBPanel list switch")
        }

        function test_all_ac() {
            var selectDB = Oracle.findRequired(tc, uiTest, panel, "pob.itemDB.selectDB")
            Oracle.findRequired(tc, uiTest, panel, "pob.itemDB.slotDrop")
            Oracle.findRequired(tc, uiTest, panel, "pob.itemDB.typeDrop")
            var sortDrop = Oracle.findRequired(tc, uiTest, panel, "pob.itemDB.sortDrop")
            Oracle.findRequired(tc, uiTest, panel, "pob.itemDB.leagueDrop")
            var searchEdit = Oracle.findRequired(tc, uiTest, panel, "pob.itemDB.searchEdit")
            Oracle.findRequired(tc, uiTest, panel, "pob.itemDB.dbList")

            // AC-01: Default Uniques mode
            verify(panel.isUnique)
            compare(panel.listTop, 104)
            verify(sortDrop.visible)

            // AC-02: Switch to Rare Templates
            selectDB.currentIndex = 1
            selectDB.selected(1)
            wait(20)
            verify(!panel.isUnique)
            compare(panel.listTop, 64)
            verify(!sortDrop.visible)

            // Switch back to Uniques
            selectDB.currentIndex = 0
            selectDB.selected(0)
            wait(20)
            verify(panel.isUnique)

            // AC-02: Viscera uses the same short filter set as Rare Templates
            compare(selectDB.model.length, 3)
            selectDB.currentIndex = 2
            selectDB.selected(2)
            wait(20)
            compare(panel.which, "viscera")
            verify(!panel.isUnique)
            compare(panel.listTop, 64)
            verify(!sortDrop.visible)
            tryVerify(function () { return !panel.st.building && panel.rows.length > 0 }, 60000)
            verify(panel.rows.some(function (r) { return r.name.indexOf("Greater Chimeral Eye") >= 0 }))
            compare(selectDB.currentIndex, 2)
            selectDB.currentIndex = 0
            selectDB.selected(0)
            wait(20)
            verify(panel.isUnique)

            // AC-05: focusSearch focuses searchEdit
            panel.focusSearch()
            tryCompare(searchEdit, "editing", true)
            searchEdit.edited("Tabula")
            wait(20)

            Oracle.assertMultiResLayout(tc, container, panel, uiTest, "ItemDBPanel")
            Oracle.assertZeroWarnings(tc, uiTest, "ItemDBPanel")
        }
    }
}
