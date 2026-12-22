import QtQuick
import QtTest
import "qrc:/qml/components" as Widgets
import "../UiTestOracle.js" as Oracle

Item {
    id: container
    width: 1100
    height: 720

    Item {
        id: ddHost
        x: 40
        y: 40
        width: 200
        height: 24

        Widgets.DropDownControl {
            id: dd
            x: 0
            y: 0
            width: 200
            model: ["Alpha", "Beta", "Gamma", "Deadeye", "Deadly Ailments"]
            currentIndex: 0
        }
    }

    Component {
        id: boundDropDown

        Widgets.DropDownControl {
            property int sourceIndex: 1
            property int selectionCount: 0
            x: 300
            width: 200
            model: ["Alpha", "Beta", "Gamma"]
            currentIndex: sourceIndex
            onSelected: selectionCount++
        }
    }

    SignalSpy {
        id: selectedSpy
        target: dd
        signalName: "selected"
    }

    TestCase {
        id: tc
        name: "DropDownControlTest"
        when: windowShown

        function init() {
            uiTest.resetWarnings()
            dd.closeList()
            ddHost.x = 40
            ddHost.y = 40
            dd.width = 200
            dd.popupMinWidth = 0
            dd.maxVisibleItems = 12
            dd.searchable = false
            dd.controlEnabled = true
            dd.itemEnabled = null
            dd.detailFor = null
            dd.model = ["Alpha", "Beta", "Gamma", "Deadeye", "Deadly Ailments"]
            dd.currentIndex = 0
            selectedSpy.clear()
            wait(10)
        }

        // Open the list with search on, start from index 2 so an unwanted jump
        // to the first row or first match is visible, then type `text`.
        function openSearch(text) {
            dd.searchable = true
            dd.currentIndex = 2
            selectedSpy.clear()
            mouseClick(dd)
            tryCompare(dd, "open", true)
            for (var i = 0; i < text.length; i++)
                keyClick(text.charAt(i))
            wait(10)
        }

        function test_ac01_initial_render_and_empty_map_safety() {
            Oracle.findRequired(tc, uiTest, dd, "pob.dropdown.root")
            var val = Oracle.findRequired(tc, uiTest, dd, "pob.dropdown.value")
            Oracle.findRequired(tc, uiTest, dd, "pob.dropdown.arrow")
            Oracle.findRequired(tc, uiTest, dd, "pob.dropdown.popup")
            Oracle.findRequired(tc, uiTest, dd, "pob.dropdown.list")
            Oracle.findRequired(tc, uiTest, dd, "pob.dropdown.search")

            compare(dd.count, 5)
            compare(val.sourceText, "Alpha")

            // Empty Lua table marshals as QVariantMap with length === undefined
            dd.model = uiTest.toVariantMap({})
            wait(10)
            compare(dd.count, 0)

            dd.model = uiTest.toVariantList(["Alpha", "Beta", "Gamma"])
            dd.currentIndex = 0
            wait(10)
            compare(dd.count, 3)

            Oracle.assertMultiResLayout(tc, container, dd, uiTest, "DropDownControl")
            Oracle.assertZeroWarnings(tc, uiTest, "DropDownControl AC-01")
        }

        function test_ac02_user_pick_signal() {
            mouseClick(dd)
            tryCompare(dd, "open", true)
            var list = Oracle.findRequired(tc, uiTest, container.Window.window, "pob.dropdown.list")
            mouseClick(list, list.width / 2, dd._rowHeight * 2 + dd._rowHeight / 2)
            tryCompare(dd, "open", false)
            compare(selectedSpy.count, 1)
            compare(selectedSpy.signalArguments[0][0], 2)
            compare(dd.currentIndex, 2)
            Oracle.assertZeroWarnings(tc, uiTest, "DropDownControl AC-02")
        }

        function test_ac03_programmatic_index_silence() {
            dd.currentIndex = 1
            wait(10)
            compare(dd.currentIndex, 1)
            compare(selectedSpy.count, 0)
            Oracle.assertZeroWarnings(tc, uiTest, "DropDownControl AC-03")
        }

        function test_ac03_declarative_binding_silence() {
            var bound = createTemporaryObject(boundDropDown, container)
            verify(bound !== null)
            var value = Oracle.findRequired(tc, uiTest, bound, "pob.dropdown.value")

            function checkSelection(index, label) {
                wait(10)
                compare(bound.currentIndex, index)
                compare(value.sourceText, label)
                compare(bound.selectionCount, 0, "Binding to index " + index + " must stay silent")
            }

            checkSelection(1, "Beta")
            bound.sourceIndex = 2
            checkSelection(2, "Gamma")
            bound.sourceIndex = 0
            checkSelection(0, "Alpha")
            bound.sourceIndex = 1
            checkSelection(1, "Beta")
            Oracle.assertZeroWarnings(tc, uiTest, "DropDownControl AC-03 binding")
        }

        function test_ac04_mouse_wheel() {
            dd.currentIndex = 2
            selectedSpy.clear()
            mouseMove(dd, dd.width / 2, dd.height / 2)
            mouseWheel(dd, dd.width / 2, dd.height / 2, 0, 120)
            wait(10)
            compare(dd.currentIndex, 1)
            compare(selectedSpy.count, 1)
            compare(selectedSpy.signalArguments[0][0], 1)

            // Reaching zero emits the new index once.
            mouseWheel(dd, dd.width / 2, dd.height / 2, 0, 120)
            wait(10)
            compare(dd.currentIndex, 0)
            compare(selectedSpy.count, 2)
            compare(selectedSpy.signalArguments[1][0], 0)

            // A further tick at the lower bound must stay silent.
            mouseWheel(dd, dd.width / 2, dd.height / 2, 0, 120)
            wait(10)
            compare(dd.currentIndex, 0)
            compare(selectedSpy.count, 2)
            Oracle.assertZeroWarnings(tc, uiTest, "DropDownControl AC-04")
        }

        function test_ac05_searchable_filtering() {
            dd.searchable = true
            mouseClick(dd)
            tryCompare(dd, "open", true)
            keyClick(Qt.Key_D)
            keyClick(Qt.Key_E)
            keyClick(Qt.Key_A)
            keyClick(Qt.Key_D)
            wait(10)
            compare(dd.viewCount, 2)
            keyClick(Qt.Key_Return)
            tryCompare(dd, "open", false)
            compare(dd.currentIndex, 3)
            compare(selectedSpy.count, 1)
            compare(selectedSpy.signalArguments[0][0], 3)
            Oracle.assertZeroWarnings(tc, uiTest, "DropDownControl AC-05")
        }

        function test_ac05_no_match_enter_changes_nothing() {
            var keys = [Qt.Key_Return, Qt.Key_Enter]
            var names = ["Return", "Enter"]
            for (var k = 0; k < keys.length; k++) {
                openSearch("zz")
                compare(dd.viewCount, 0, "'zz' must match nothing")
                keyClick(keys[k])
                wait(10)
                compare(dd.currentIndex, 2, names[k] + " with no matches must keep currentIndex at 2")
                compare(selectedSpy.count, 0, names[k] + " with no matches must emit no selected signal")
                compare(dd.open, true, names[k] + " with no matches must keep the popup open")
                dd.closeList()
                tryCompare(dd, "open", false)
            }
            Oracle.assertZeroWarnings(tc, uiTest, "DropDownControl no-match Enter")
        }

        function test_ac05_backspace_restores_matches() {
            openSearch("deadz")
            compare(dd.viewCount, 0, "'deadz' must match nothing")
            keyClick(Qt.Key_Backspace)
            wait(10)
            compare(dd.viewCount, 2, "Backspace to 'dead' must restore both matches")
            compare(dd._viewIdx[0], 3)
            compare(dd._viewIdx[1], 4)
            compare(dd.currentIndex, 2, "Backspace must not change the selection")
            compare(selectedSpy.count, 0, "Backspace must emit no selected signal")
            keyClick(Qt.Key_Return)
            tryCompare(dd, "open", false)
            compare(dd.currentIndex, 3, "Return after Backspace must pick the first match")
            compare(selectedSpy.count, 1)
            compare(selectedSpy.signalArguments[0][0], 3)
            Oracle.assertZeroWarnings(tc, uiTest, "DropDownControl Backspace recovery")
        }

        function test_ac05_escape_clears_search_before_closing() {
            openSearch("dead")
            compare(dd.viewCount, 2)
            keyClick(Qt.Key_Escape)
            wait(10)
            compare(dd.open, true, "First Escape must keep the popup open")
            compare(dd.viewCount, 5, "First Escape must restore the full list")
            compare(dd.currentIndex, 2, "First Escape must keep currentIndex at 2")
            compare(selectedSpy.count, 0, "First Escape must emit no selected signal")
            keyClick(Qt.Key_Escape)
            tryCompare(dd, "open", false)
            compare(dd.currentIndex, 2, "Second Escape must keep currentIndex at 2")
            compare(selectedSpy.count, 0, "Second Escape must emit no selected signal")
            Oracle.assertZeroWarnings(tc, uiTest, "DropDownControl Escape order")
        }

        function test_ac11_row_detail_only_in_open_list() {
            dd.model = ["Alpha", "Beta", "A very long item name that has to make room for the detail text"]
            dd.detailFor = function (item) { return item === "Alpha" ? "" : "^8(equipped)" }
            dd.currentIndex = 1
            var value = Oracle.findRequired(tc, uiTest, dd, "pob.dropdown.value")
            compare(value.sourceText, "Beta", "The closed box must not show the detail")
            mouseClick(dd)
            tryCompare(dd, "open", true)
            var list = Oracle.findRequired(tc, uiTest, container.Window.window, "pob.dropdown.list")
            tryVerify(function () { return list.itemAtIndex(2) !== null })
            for (var i = 0; i < 3; i++) {
                var row = list.itemAtIndex(i)
                var detail = Oracle.findRequired(tc, uiTest, row, "pob.dropdown.rowDetail")
                var label = Oracle.findRequired(tc, uiTest, row, "pob.dropdown.rowLabel")
                compare(detail.visible, i > 0, "Only rows with a detail show one")
                verify(label.x + label.width <= row.width, "The name must stay inside the row")
                if (i > 0) {
                    compare(detail.sourceText, "^8(equipped)")
                    verify(detail.x + detail.width <= row.width, "The detail must stay inside the row")
                    verify(label.x + label.width <= detail.x, "The name must not run under the detail")
                }
            }
            Oracle.assertZeroWarnings(tc, uiTest, "DropDownControl row detail")
        }

        function test_ac06_viewport_flip_and_clamping() {
            var win = container.Window.window
            verify(win !== null)
            var popup = Oracle.findRequired(tc, uiTest, dd, "pob.dropdown.popup")

            // 1. Move ANCESTOR container (dd.x/dd.y stay 0, reproducing TreeView's
            //    bottom bar where mapToItem() bindings went stale) to bottom edge.
            ddHost.x = 40
            ddHost.y = win.height - dd.height - 6
            wait(10)
            dd.openList()
            tryCompare(dd, "open", true)
            verify(dd._flipUp, "Dropdown near bottom edge must flip upward")
            var originBottom = dd.mapToItem(win.contentItem, 0, 0)
            var popTop = originBottom.y + popup.y
            var popBottom = popTop + popup.height
            verify(popTop >= 0, "Flipped popup top must stay inside window: " + popTop)
            verify(popBottom <= originBottom.y + 1, "Flipped popup must sit above control: " + popBottom + " vs " + originBottom.y)
            verify(popBottom <= win.height, "Flipped popup bottom must stay inside window: " + popBottom)
            dd.closeList()
            tryCompare(dd, "open", false)

            // 2. Horizontal right-edge clamping when popupMinWidth > width.
            dd.width = 80
            dd.popupMinWidth = 260
            ddHost.x = win.width - dd.width - 10
            ddHost.y = 40
            wait(10)
            dd.openList()
            tryCompare(dd, "open", true)
            var originRight = dd.mapToItem(win.contentItem, 0, 0)
            var popLeft = originRight.x + popup.x
            var popRight = popLeft + popup.width
            verify(popLeft >= 0, "Right-clamped popup left must stay inside window: " + popLeft)
            verify(popRight <= win.width, "Right-clamped popup right must stay inside window: " + popRight + " vs " + win.width)
            dd.closeList()
            tryCompare(dd, "open", false)

            // 3. Tight vertical space (neither side fits all rows) -> clamp height & keep on-screen.
            var many = []
            for (var i = 0; i < 40; i++) many.push("Option " + i)
            dd.model = many
            dd.maxVisibleItems = 40
            dd.width = 180
            dd.popupMinWidth = 0
            ddHost.x = 40
            ddHost.y = Math.round(win.height * 0.55)
            wait(10)
            dd.openList()
            tryCompare(dd, "open", true)
            var originMid = dd.mapToItem(win.contentItem, 0, 0)
            var midTop = originMid.y + popup.y
            var midBottom = midTop + popup.height
            verify(dd._flipUp, "Tall list below midpoint should choose the taller side above")
            verify(midTop >= 0, "Clamped popup top must stay inside window: " + midTop)
            verify(midBottom <= win.height, "Clamped popup bottom must stay inside window: " + midBottom)

            // 4. Live searchable filtering while flipped up stays anchored cleanly on screen.
            dd.searchable = true
            keyClick(Qt.Key_3)
            keyClick(Qt.Key_9)
            wait(10)
            compare(dd.viewCount, 1)
            var filtTop = originMid.y + popup.y
            var filtBottom = filtTop + popup.height
            verify(filtTop >= 0, "Filtered flipped popup top must stay inside window: " + filtTop)
            verify(filtBottom <= originMid.y + 1, "Filtered flipped popup should stay anchored above control")
            dd.closeList()
            tryCompare(dd, "open", false)

            Oracle.assertZeroWarnings(tc, uiTest, "DropDownControl AC-06")
        }

        function test_ac07_disabled_wheel_rejected_in_place() {
            dd.currentIndex = 2
            dd.itemEnabled = function (item, index) { return index !== 1 }
            selectedSpy.clear()
            mouseMove(dd, dd.width / 2, dd.height / 2)
            mouseWheel(dd, dd.width / 2, dd.height / 2, 0, 120)
            wait(10)
            compare(dd.currentIndex, 2, "Wheeling onto disabled index 1 must keep currentIndex at 2")
            compare(selectedSpy.count, 0, "Wheeling onto disabled index 1 must emit no selected signal")
            Oracle.assertZeroWarnings(tc, uiTest, "DropDownControl disabled wheel")
        }

        function test_ac08_disabled_filtered_return_and_enter_rejected() {
            var keys = [Qt.Key_Return, Qt.Key_Enter]
            var names = ["Return", "Enter"]
            for (var k = 0; k < keys.length; k++) {
                dd.closeList()
                dd.searchable = true
                dd.currentIndex = 0
                dd.itemEnabled = function (item, index) { return index !== 3 }
                selectedSpy.clear()
                mouseClick(dd)
                tryCompare(dd, "open", true)
                keyClick(Qt.Key_D)
                keyClick(Qt.Key_E)
                keyClick(Qt.Key_A)
                keyClick(Qt.Key_D)
                wait(10)
                compare(dd.viewCount, 2)
                compare(dd._viewIdx[0], 3, "First match for 'dead' must target original index 3")
                var list = Oracle.findRequired(tc, uiTest, container.Window.window, "pob.dropdown.list")
                compare(list.currentIndex, 0)
                keyClick(keys[k])
                wait(10)
                compare(dd.currentIndex, 0, "Filtered " + names[k] + " on disabled index 3 must keep currentIndex at 0")
                compare(selectedSpy.count, 0, "Filtered " + names[k] + " on disabled index 3 must emit no selected signal")
                compare(dd.open, true, "Filtered " + names[k] + " on disabled index 3 must keep popup open")
                dd.closeList()
                tryCompare(dd, "open", false)
            }
            Oracle.assertZeroWarnings(tc, uiTest, "DropDownControl disabled filtered keyboard")
        }

        function test_ac09_disabled_click_rejected_in_place() {
            dd.currentIndex = 0
            dd.itemEnabled = function (item, index) { return index !== 2 }
            selectedSpy.clear()
            mouseClick(dd)
            tryCompare(dd, "open", true)
            var list = Oracle.findRequired(tc, uiTest, container.Window.window, "pob.dropdown.list")
            mouseClick(list, list.width / 2, dd._rowHeight * 2 + dd._rowHeight / 2)
            wait(10)
            compare(dd.currentIndex, 0, "Clicking disabled row 2 must keep currentIndex at 0")
            compare(selectedSpy.count, 0, "Clicking disabled row 2 must emit no selected signal")
            compare(dd.open, true, "Clicking disabled row 2 must keep popup open")
            Oracle.assertZeroWarnings(tc, uiTest, "DropDownControl disabled click")
        }

        function test_ac10_enabled_filtered_pick_with_disabled_neighbor() {
            dd.searchable = true
            dd.currentIndex = 0
            dd.itemEnabled = function (item, index) { return index !== 3 }
            selectedSpy.clear()
            mouseClick(dd)
            tryCompare(dd, "open", true)
            keyClick(Qt.Key_D)
            keyClick(Qt.Key_E)
            keyClick(Qt.Key_A)
            keyClick(Qt.Key_D)
            wait(10)
            compare(dd.viewCount, 2)
            compare(dd._viewIdx[0], 3)
            compare(dd._viewIdx[1], 4)
            var list = Oracle.findRequired(tc, uiTest, container.Window.window, "pob.dropdown.list")
            list.currentIndex = 1
            wait(10)
            keyClick(Qt.Key_Return)
            tryCompare(dd, "open", false)
            compare(dd.currentIndex, 4, "Enabled filtered pick must commit original index 4")
            compare(selectedSpy.count, 1)
            compare(selectedSpy.signalArguments[0][0], 4)
            // Direct assignment stays silent
            dd.currentIndex = 1
            wait(10)
            compare(dd.currentIndex, 1)
            compare(selectedSpy.count, 1)
            Oracle.assertZeroWarnings(tc, uiTest, "DropDownControl enabled filtered pick")
        }
    }
}
