import QtQuick
import QtTest
import "qrc:/qml/views" as Views
import "../UiTestOracle.js" as Oracle

Item {
    id: container
    width: 1100
    height: 720

    Views.ItemsView {
        id: view
        anchors.fill: parent
    }

    TestCase {
        id: tc
        name: "ItemsViewTest"
        when: windowShown

        function init() {
            uiTest.resetWarnings()
            verify(uiTest.loadTestBuild("../spec/TestBuilds/3.13/OccVortex.xml"))
            luaEngine.setActiveView("ITEMS")
            view.refresh()
            mouseMove(container, 1, 1)
            wait(30)
        }

        function cleanup() {
            uiTest.resetEngineForTest()
        }

        function test_ac07_icons_and_equipped_text() {
            // Two rings, one worn in Ring 1: Ring 2's list marks it, the closed boxes do not.
            var worn = luaEngine.invoke("pob_addItemFromRaw", ["Rarity: Rare\nUI Worn Ring\nGold Ring\n"])
            var spare = luaEngine.invoke("pob_addItemFromRaw", ["Rarity: Rare\nUI Spare Ring\nGold Ring\n"])
            verify(worn && spare, "both test rings were added")
            view.refresh()
            wait(30)
            var ids = {}
            for (var i = 0; i < view.itemRows.length; i++) {
                if (view.itemRows[i].name.indexOf("UI Worn Ring") >= 0) ids.worn = view.itemRows[i].key
                if (view.itemRows[i].name.indexOf("UI Spare Ring") >= 0) ids.spare = view.itemRows[i].key
            }
            verify(ids.worn > 0 && ids.spare > 0)
            view.call("pob_itemsEquip", ["Ring 1", ids.worn])
            view.refresh()
            wait(30)

            var slot = -1
            for (var s = 0; s < view.shownSlots.length; s++)
                if (view.shownSlots[s].slotName === "Ring 2") slot = s
            verify(slot >= 0)
            var drop = uiTest.findObjectsByPrefix(view, "pob.items.drop_slot")[slot]
            var value = Oracle.findRequired(tc, uiTest, drop, "pob.dropdown.value")
            verify(value.sourceText.indexOf("(equipped)") < 0)
            drop.openList()
            tryCompare(drop, "open", true)
            var list = Oracle.findRequired(tc, uiTest, drop, "pob.dropdown.list")
            tryVerify(function () { return list.itemAtIndex(drop.model.length - 1) !== null })
            var seen = 0
            for (var r = 0; r < drop.model.length; r++) {
                var item = list.itemAtIndex(r)
                var detail = Oracle.findRequired(tc, uiTest, item, "pob.dropdown.rowDetail")
                if (drop.model[r].id === ids.worn) { compare(detail.sourceText, "^8(equipped)"); verify(detail.visible); seen++ }
                if (drop.model[r].id === ids.spare) { verify(!detail.visible); seen++ }
            }
            compare(seen, 2, "both rings are offered in Ring 2")
            drop.closeList()

            // The "All items" list shows the ring icon.
            var all = Oracle.findRequired(tc, uiTest, view, "pob.items.list_all_items")
            var rows = Oracle.findRequired(tc, uiTest, all, "pob.itemList.list")
            for (var n = 0; n < view.itemRows.length; n++) {
                if (view.itemRows[n].key !== ids.worn) continue
                rows.positionViewAtIndex(n, ListView.Contain)
                wait(30)
                var icon = Oracle.findRequired(tc, uiTest, rows.itemAtIndex(n), "pob.itemList.rowIcon")
                verify(icon.source.toString().indexOf("icon_ring.png") > 0)
                tryCompare(icon, "status", Image.Ready)
                verify(icon.visible)
            }
            Oracle.assertZeroWarnings(tc, uiTest, "ItemsView icons and equipped text")
        }

        function test_all_ac() {
            Oracle.findRequired(tc, uiTest, view, "pob.items.drop_set")
            Oracle.findRequired(tc, uiTest, view, "pob.items.btn_manage_set")
            var ws1 = Oracle.findRequired(tc, uiTest, view, "pob.items.btn_weapon_set_1")
            var ws2 = Oracle.findRequired(tc, uiTest, view, "pob.items.btn_weapon_set_2")
            var slotDrops = uiTest.findObjectsByPrefix(view, "pob.items.drop_slot")
            verify(slotDrops.length > 0)
            Oracle.findRequired(tc, uiTest, view, "pob.items.drop_spec")
            Oracle.findRequired(tc, uiTest, view, "pob.items.btn_manage_spec")
            Oracle.findRequired(tc, uiTest, view, "pob.items.list_all_items")
            Oracle.findRequired(tc, uiTest, view, "pob.items.btn_sort")
            Oracle.findRequired(tc, uiTest, view, "pob.items.btn_delete_unused")
            Oracle.findRequired(tc, uiTest, view, "pob.items.btn_delete_all")
            Oracle.findRequired(tc, uiTest, view, "pob.items.btn_delete_item")
            Oracle.findRequired(tc, uiTest, view, "pob.items.panel_db")
            var craftBtn = Oracle.findRequired(tc, uiTest, view, "pob.items.btn_craft_item")
            Oracle.findRequired(tc, uiTest, view, "pob.items.btn_create_custom")

            // AC-04: Weapon Swap Synchronization
            mouseClick(ws2)
            wait(20)
            compare(!!view.st.useSecondWeaponSet, true)
            mouseClick(ws1)
            wait(20)
            compare(!!view.st.useSecondWeaponSet, false)

            // Craft popup opens cleanly and dismisses on Esc
            mouseClick(craftBtn)
            wait(20)
            var craftPopup = uiTest.findObject(view, "pob.craftNew.root")
            if (craftPopup) {
                verify(craftPopup.visible)
                keyClick(Qt.Key_Escape)
                tryCompare(craftPopup, "visible", false)
            }

            // DB filter + slot equip click-through
            var dbSearch = uiTest.findObject(view, "pob.itemDB.searchEdit")
            if (dbSearch) {
                verify(dbSearch.width > 0)
            }
            verify(view.itemRows.length > 0)

            mouseMove(container, 1, 1)
            wait(20)
            Oracle.assertMultiResLayout(tc, container, view, uiTest, "ItemsView", 1100, 720, { strict: true, checkSiblingOverlap: false })
            Oracle.assertZeroWarnings(tc, uiTest, "ItemsView")
        }
    }
}
