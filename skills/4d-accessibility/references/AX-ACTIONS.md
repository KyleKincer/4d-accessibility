# Exercise an existing window through AX

Run this from the matching checkout or complete kit in an unlocked session. First find the target PID with `pgrep -x 4D`, then use `inspect_ax.py` on its exact window title. Copy the full `AXIdentifier` of the ordinary field or button and of the bridge root beginning `axb/` from that report. Use synthetic data in a permitted test window. Bring that window to the foreground through the normal application UI before sending input. The read-only inspector does not activate it; native editor actions require the correct active window.

This Python recipe resolves ordinary controls without expanding logical tables. Replace the four example strings/numbers with the observed values. Keep this local test script out of the host project.

```python
import sys
sys.path.insert(0, "tests")
import mac_ax as ax

pid = 12345
window_title = "Customer details"
root_id = "axb/REPLACE_WITH_SCREEN_KEY"
field_id = "REPLACE_WITH_FULL_FIELD_IDENTIFIER"
app = ax.application(pid)
windows = [w for w in app.slice("AXWindows", 0, 100)
           if w.read("AXTitle") == window_title]
assert len(windows) == 1, "Window title must identify exactly one window"
window = windows[0]
assert app.read("AXFrontmost") is True, "Bring the selected application forward"
focused = app.read("AXFocusedWindow")
assert focused is not None and focused.same_as(window), "Focus the selected window"


def find(identifier):
    pending = [window]
    seen = []
    while pending and len(seen) < 2000:
        item = pending.pop()
        if any(item.same_as(old) for old in seen):
            continue
        seen.append(item)
        if item.read("AXIdentifier") == identifier:
            return item
        if item.read("AXRole") in {"AXTable", "AXOutline"}:
            continue
        try:
            count = item.count("AXChildren")
        except RuntimeError:
            continue
        assert count <= 100, "Use bounded slices for this larger branch"
        pending.extend(item.slice("AXChildren", 0, count))
    raise AssertionError("Identifier not found within the selected window and bound")


root = find(root_id)
field = find(field_id)
assert field.read("AXRole") == "AXTextField"
assert field.read("AXEnabled") is True
ax.wait_for(lambda: field.is_settable("AXValue"),
            "Selected field is not ready for editing", timeout=15)
assert field.set_text("Accessibility test") == 0  # Transport accepted only.
ax.wait_for(lambda: field.read("AXValue") == "Accessibility test",
            "Editor did not expose the requested text", timeout=15)
print("Receipt:", root.read("AXHelp"))
```

Next leave the field through its ordinary UI path and verify validation and committed application state. The displayed editor text can still be uncommitted. To test a known ordinary button, resolve its full identifier with `find`, require `AXPress` in `button.actions()`, then call `button.press()`. Verify the specific result, such as a changed synthetic value or the expected dialog, rather than only the return code. Wait for each action's observable outcome before sending another.

For a grid, resolve the table identifier with `find`. This function deliberately skips table children, so it cannot find a cell directly. Use `table.count("AXRows")` and `table.cell(column, row)` with zero-based logical indices, then confirm the cell's `AXIdentifier` against its expected row-key and column path. If the row index is unknown, inspect bounded `AXRows` slices to locate the row key; avoid enumerating the entire grid. Read the cell's value. If `"AXScrollToVisible" in cell.actions()`, call `cell.perform("AXScrollToVisible")` and verify the visible rows before separately selecting or editing. Reveal currently requires macOS 26; earlier versions remain unfinished. Keep retained `Element` objects to test stale-reference rejection after replacement; resolving a new element by identifier would skip that test.

Grid values and cell permissions load on demand. Before editing a cell you expect to be editable, wait with a bounded timeout for `cell.is_settable("AXValue")`. A newly added or distant cell can exist before that becomes true. Send the edit once, then verify the actual editor value and normal commit. `AXPress` follows the same permission: on a cell you can edit it opens the editor, and on any other it selects the row. In an enterable column, which is 4D's default, a press before the cell's value has loaded does nothing and returns `kAXErrorFailure` (-25200): press again, with a bounded timeout, until it returns 0. Do not repeat a press that returned `kAXErrorCannotComplete` (-25204), which can mean that it opened a modal dialog. Other refused actions still return 0, because AppKit does not pass a refusal on: a reveal sent while another action is under way is one. So a 0 is never proof that something happened. To select a row whatever its cells allow, press the row or set the table's `AXSelectedRows`. If the permission stays false, inspect the cell and application state; a read-only or disabled cell must remain protected.

**Success means accepted, not done.** A list action is queued: the call returns 0 when the plugin accepts it, and 4D carries it out a moment later. Just before it does, it compares the row with the values last published for it, because a list without configured keys names its rows by place. If the row has changed, as after a sort or a new selection, nothing is done and the row is read again. The call has already returned 0. So:

1. Perform the action once.
2. Wait, with a timeout, for its result: the table's `AXSelectedRows`, the open editor, or the cell's value.
3. If it did not happen, read the row again, check that it is still the record you want, and repeat the action.

Read a row again before acting on it if the list may have changed since. Once the new row has been published, its place is taken to mean the new record. Two rows that show the same text cannot be told apart.

The comparison has limits. In each of these, an action goes by place, so check the result:

- **A row nobody has read.** There is nothing to compare it with.
- **More than 32 rows selected at once.** Of the rows a selection adds, the first 32 whose values have been read are compared. If one of those has changed, nothing is selected.
- **A row just edited.** Until the bridge has read it again, a moment after the edit, one unchanged value in the row is enough, because the application can work out the others again.
- **A row of database fields off screen in an AreaList.** Comparing it would load its record.

Read `root.read("AXHelp")` before and after the action. Queued/waiting messages mean the application has not finished. A previous completed receipt can still be present immediately after sending another request. Use the expected control/model change as the completion check, and inspect failures before retrying. A rejected receipt does not prove rollback. For action/receipt correlation during deeper diagnosis, inspect `AXB_FormRoots[String(Current form window)].context.receipt` from the root's existing debugger context, for any root type; otherwise use the standard `AXHelp` receipt and resulting UI state.

This recipe exercises standard AX actions. It does not validate VoiceOver speech, keyboard order, native validation or business results by itself. Continue with [the scenario checks](VERIFY.md#scenario-checks).
