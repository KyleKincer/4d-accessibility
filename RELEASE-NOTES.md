# 0.45.1, an action on a list row does nothing if the row has changed since it was read

**An action no longer reaches another record after a sort or a new selection**

- A list without configured keys names its rows by place. When a client read row 5, the list was then sorted or showed a new selection, and the client acted on row 5, the action reached whatever record was in row 5 by then. Earlier versions did this too.
- Now 4D compares the row with the values last given for it, just before it acts. If they differ, nothing is done and the row is read again.
- This covers selecting a row, pressing a cell, opening a cell for typing, setting a value and ticking a checkbox, in list boxes and AreaList Pro areas. There is nothing to configure.
- Only the rows an action is for are compared, and only at the action. A row that was just edited is read once more after the edit.
- How often an action sent right after the change selected a different record, in lists of 300 rows, interpreted and compiled together:

  | | New selection, before | New selection, 0.45.1 | Sort, before | Sort, 0.45.1 |
  | --- | --- | --- | --- | --- |
  | AreaList, arrays | 40 of 40 | 0 of 40 | 9 of 40 | 0 of 40 |
  | AreaList, fields | 40 of 40 | 0 of 40 | 7 of 40 | 0 of 40 |
  | List box, arrays | 40 of 40 | 0 of 40 | 28 of 140 | 0 of 40 |
  | List box, records | 40 of 40 | 0 of 40 | 0 of 40 | 0 of 40 |

- [Moved row acceptance](test_moved_rows.py).

**If you write a client: success means accepted, not done**

- The accessibility call returns 0 when the action is accepted, before 4D carries it out. So it still returns 0 when the action is then refused because the row changed. Other refused actions did this already.
- After each action, wait for its result: the table's `AXSelectedRows`, the open editor, or the cell's value. If it did not happen, read the row again, check that it is still the record you want, and repeat the action. [Actions](skills/4d-accessibility/references/AX-ACTIONS.md).
- AreaList Pro selects its first row by itself after a sort. A request sent at that moment is dropped, and its call too has returned 0.

**When an action still goes by place**

Check the result of the action in these cases:

- **A row nobody has read.** There is nothing to compare it with.
- **More than 32 rows selected at once.** Of the rows a selection adds, the first 32 that have been read are compared. If one of those has changed, nothing is selected. The others are selected by place.
- **A row just edited, for a moment.** Until the bridge has read the row again, one unchanged value in it is enough, because the application can work out the others again. The same holds while its editor is open. In 180 tries the latest that another record was selected was 0.46 seconds after an edit, and about 0.7 seconds after a cell's menu closed. A busy application can take longer.
- **A row off screen in an AreaList of database fields.** Comparing it would load its record.
- **A checkbox click, for a very short time.** The row is compared just before the click or the Space key is sent, and 4D receives that just after. A sort between the two is not caught. This is for list box checkboxes, and AreaList checkboxes that take the focus.
- **List subforms, grouped list boxes and list screens** are not covered.

Also, two rows that show the same text cannot be told apart. And once the new row has been published, its place means the new record.

**Limits that remain from 0.45.0**

- While the bridge is dormant, an AreaList Pro area is still named as a whole. Its cells, and scans into them, are not reported.
- After a sort or a new selection, a list can be read as it was up to 1.2 seconds ago. In that time a row of more than eight columns can have its first eight values from one record and the rest from another.
- In an AreaList of over 2,000 rows with hidden rows or rows of several heights, the places of rows off screen are estimates. Rows on screen are exact.
- A calculated AreaList column has no value for a row AreaList has not drawn.
- A barcode scan can be missed, or heard without being marked complete, when every processor core is busy. Under Rosetta this also happened now and then with scans sent with no pause between them.
- In a list box on a selection of records, when a method changes what was entered, a tool hears the typed text, marked complete, though 4D stored something else. To know what was stored, read the record.
- Other text changes are checked ten times a second. A value that code puts in a field and replaces sooner than that can be missed.
- After a watching tool quits, the timed check and the key check run until the focus and a value next change.
- Fast entry was tested on 4D 20.8 only, and not with VoiceOver.
- In a list subform, the field open for typing in a row is the focused element on 4D 20.8 only.
- An AreaList that shows an entity selection or a collection, or is transposed or hierarchical, is one table with its name and no rows.
- Reading a whole window while the bridge is active takes about 5% longer than with 0.44.1. The cause is not known. 0.45.1 takes as long as 0.45.0: a median of 5.23 and 5.25 seconds for the same window, ten runs of each.

**Also seen while testing**

- AreaList Pro 11.4.2 can crash 4D as a form opens with an AreaList that shows an entity selection. It happened on our test form with this version, with 0.45.0 and with no bridge installed. It did not happen with AreaList Pro 11.4.3 hf1.
- Scrolling costs no more than with 0.45.0. In 16 runs of each in turn, 30 seconds a run, on one Mac, compiled, Apple silicon, 0.45.1 had 30 pauses over 100 ms in all and 0.45.0 had 41. An earlier comparison on another Mac, six runs of each, had a median of 6 pauses with this change and 4.5 without. That did not repeat.
- The number of those pauses depends on the Mac and the hour. On the Mac of the 16 runs, a first performance check had 5, 4 and 3 pauses, over the limit of 2, and was stopped. 0.45.0, run there in turn with 0.45.1 straight after, had a median of 4.5, and 0.45.1 had 2.5. The performance check for this release was then made whole on another Mac, where 0.45.0 was timed first and was within the limits for scrolling. Compare releases on the same Mac.

The limits listed under 0.44.1 below still apply, except where 0.45.0 or this version says otherwise.

Upgrade the plugin, component and host helpers together. Quit and reopen 4D: a running 4D keeps the old plugin.

# 0.45.0, tools hear scans into table cells, every AreaList Pro area is in the tree, and passwords stay hidden

**Tools hear fast typing and barcode scans, with a few exceptions**

- This is for tools that watch 4D through accessibility without VoiceOver, while the bridge is dormant. They were told of changes ten times a second, so a scanner could fill a cell and leave it between two checks. The tool then heard part of the value, or nothing. Now it hears the finished value first, then where the focus went.
- The bridge looks at the focused field when Tab, Return, Enter or a click arrives, and briefly after. It keeps nothing about the key, and does this only while a tool watches. For up to about 0.2 seconds after a cell closes, its element still answers with what was entered, as long as 4D shows that text there.
- In a list subform, the field open for typing in a row is now the focused element, named by the title above its column. Before, only the list had the focus. This works on 4D 20.8 only.
- A list of blank rows now names its open cell and its column titles.
- There is nothing to configure.
- Scans heard whole, 5 ms between keys, 4D 20.8, compiled, on one Mac:

  | | Apple silicon, before | Apple silicon, 0.45.0 | Rosetta, before | Rosetta, 0.45.0 |
  | --- | --- | --- | --- | --- |
  | List cells, ended by Return | 0 of 48 | 48 of 48 | 0 of 48 | 48 of 48 |
  | List cells, ended by Tab | 0 of 96 | 96 of 96 | 0 of 96 | 93 of 96 |
  | Ordinary fields | 3 of 20 | 20 of 20 | 0 of 20 | 20 of 20 |

  No value was given for the wrong cell. The lists were collection, array and selection list boxes and a list subform. "Before" is this version without the change. [Fast entry acceptance](test_fast_entry_fixture.py).
- The three misses under Rosetta were in one run of eight scans sent with no pause between them. The text arrived, but was not marked as complete (`AXBValueComplete`). Scans half a second apart were all heard whole. In a later run on another Mac, all 164 were heard whole under Rosetta.
- With a method that takes 120 ms for each entry, all 164 were heard whole on Apple silicon, and 162 under Rosetta. For the other two, both sent with no pause, the full text was never heard.
- When every processor core is busy, some scans are still not heard whole. With eight busy processes on a Mac with eight cores, 164 scans a run, compiled, Apple silicon:

  | | Before, one run | 0.45.0, two runs |
  | --- | --- | --- |
  | Heard whole and marked complete when the cell was left | 4 | 137 and 136 |
  | Heard whole, but not when the cell was left | 6 | 0 and 0 |
  | Text arrived, but never marked complete | 93 | 25 and 26 |
  | Full text never heard | 61 | 2 and 2 |
  | Given for the wrong cell | 0 | 0 and 0 |

  The likely cause is that 4D handles the last keys after the bridge has looked. This has not been confirmed.
- **If you write such a tool,** take the value you read as the field loses the focus, and only if `AXBValueComplete` is 1 then. Otherwise treat it as possibly partial. While someone is still typing, 1 means only that this is all the text so far: in the tests, half-typed scans had it too.
- **A method that changes the entry:** in a list box on a selection of records, 4D keeps showing what was typed after a method corrects or clears the field, until it draws that row again. A tool hears that text, marked complete, though 4D stored something else. This happened for all 36 entries in each test. Before this change a tool was given the same text for 27 of the 36, never marked complete. In array and collection list boxes, list subforms and ordinary fields, the typed text was not given as the field's last value. To know what was stored, read the record.

**A list column with the `%password` font no longer gives its text while the bridge is dormant**

- An object or list column whose form definition has the `%password` font is now a secure text field with no value. 4D itself hides the text of a list column only when code sets that font, so what a tool gets here is less than what the screen shows. To let tools read such a column, use another font in the form.

**Every AreaList Pro area is in the accessibility tree, without configuration**

- An area without a grid configuration had cells only up to 2,000 rows. A longer one was missing, and so was one whose layout the adapter does not support. Now lists of up to 100,000 rows have their rows, columns, values as shown, checkbox states, selection and open editor.
- A layout whose cells cannot be told apart surely, such as a transposed or hierarchical area, is one table with its name.
- Reading an area runs none of your methods, scrolls nothing and selects nothing.
- Cells are now in the right place when an area scrolls sideways by whole columns, AreaList's compatibility setting. In an interpreted project, reading a calculated column that AreaList had not drawn yet no longer opens the 4D debugger.
- Without configured keys, a row's key is its place in the list, not its record. Configure keys where a client has to find the same record again. [AreaList grids](skills/4d-accessibility/references/AREALIST-GRIDS.md); [cell acceptance](test_alp_cells.py).

**A form with an AreaList of database fields no longer opens a Runtime Error window**

- With 0.42.1 to 0.44.1, 4D opened this window when VoiceOver, or another accessibility client, read a form that has an AreaList showing database fields:

  > Error when executing the method "AXB_ALPGrid" at line number 244
  > An array was expected or the type of the array was not appropriate.

  It happens on forms with no bridge code, and an `ON ERR CALL` handler does not catch it. While the window is open the form's timer stops.
- If you see it before you upgrade, press **Abort**. The window closes and the form runs on, but its fields may be missing for accessibility clients until it is opened again. **Continue** brings the error back.
- With 0.42.1 to 0.44.1 the window opened for lists of up to 2,000 records. A longer list raised no error, but was missing.
- An AreaList of database fields now has its rows and columns, and the values of the records on screen. Other rows say "Not read: this row is not on screen", because reading them would load records. Its cells are read only.
- An AreaList that shows an entity selection or a collection is now one table with its name and no rows. These raised no error before, but were missing.
- [AreaList source acceptance](test_alp_sources.py); [field list acceptance](test_alp_fields.py).

**Text that AreaList Pro hides as a password is no longer published**

- With 0.42.1 to 0.44.1, opening a cell for typing published its real text to accessibility clients when the password format `•` was set on the column, or as the area's default for the column's type. That covers the value, the selected text, the character count and the value-change notifications. Closed cells gave the length of the text. This happened while the bridge was active, on forms with and without a grid configuration. Light answers never held the text.
- Those cells are now empty, open or closed, and a cell in an editable column is a secure text field. Row summaries leave the text out.
- A cell whose format cannot be read is withheld. So is a cell whose own format replaces its column's password format, though AreaList shows that one.
- A grid whose row keys come from a password column is now disabled, and its label says why: each row's identifier holds its key. Use another column for the keys.
- [Password acceptance](test_alp_password.py).

**Limits**

- While the bridge is dormant, an AreaList Pro area is still named as a whole. Its cells, and scans into them, are not reported.
- After a sort or a new selection, a list can be read as it was up to 1.2 seconds ago. In that time a row of more than eight columns can have its first eight values from one record and the rest from another. AreaList Pro areas and list boxes in 0.44.1 do the same.
- An action on a row read before the change selects whatever is in that place now, and reports success, as in 0.44.1. Read the row again first.
- In an AreaList of over 2,000 rows with hidden rows or rows of several heights, the places of rows off screen are estimates. Rows on screen are exact.
- A calculated AreaList column has no value for a row AreaList has not drawn.
- Other text changes are still checked ten times a second. A value that code puts in a field and replaces sooner than that can be missed.
- After a watching tool quits, the timed check, and now the key check with it, runs until the focus and a value next change.
- Fast entry was tested on 4D 20.8 only, and not with VoiceOver.
- Reading a whole window while the bridge is active takes about 5% longer than with 0.44.1. On a window of 14,618 elements, six runs of each in turn on one Mac, compiled, Apple silicon, the median was 5.29 seconds (5.23 to 5.32), and 5.04 (4.95 to 5.12) with the published 0.44.1 kit. The cause is not known. The performance check for this release recorded a median of 7.07 seconds on that Mac, against a limit of 8. That did not repeat in the six runs. CPU while scrolling was 32.5% with both.

Upgrade the plugin, component and host helpers together. Quit and reopen 4D: a running 4D keeps the old plugin.

# 0.44.1, a press on a list cell no longer depends on timing, and one session for each form

**A press on a cell in an editable column always opens its editor**

- `AXPress` on a cell of an editable list column opened the cell's editor if its value had loaded, and selected its row if not. Which one happened depended on timing. Now a press on an editable cell opens its editor, and a press on any other cell selects its row. Columns are editable unless the form says otherwise.
- Before the value has loaded, the press does nothing, asks for the value, and returns `kAXErrorFailure` (-25200) to the client. Press again until it returns 0: in the tests that took about 0.6 seconds. A press in a column that is not editable works at once, as before.
- To select a row whatever its cells allow, press the row or set the list's `AXSelectedRows`. [Actions](skills/4d-accessibility/references/AX-ACTIONS.md); [large list acceptance](test_large_auto_grids.py) and the `press` case in [test_stability.py](test_stability.py).

**A form with the bridge's own area starts one session, not two**

- While the bridge is active, both the form's area and the window watcher could start the same form. The second session replaced the first, and `AXB_Pulse` ran twice. The watcher now leaves an open session alone, and gives the form's area one second to start first. A form whose area never starts is still described.
- Sessions started for each of 20 compiled dialogs that have the area:

  | | Quick to load | Slow to load |
  | --- | --- | --- |
  | Before | 2 in 1 of 10 | 2 in 10 of 10 |
  | Now, two runs on Apple silicon and one under Rosetta | 1 in every one | 1 in every one |

- [One start acceptance](test_one_start_fixture.py).

**Limits**

- A refused action other than that press can still return success to the client. One case is a reveal (`AXScrollToVisible`) sent while another action is under way. macOS does not pass a refusal on, so check the result of an action, not only its return code.
- Text written through accessibility into a field that 4D draws itself is refused above 10,000 characters.
- An edit another client saves is not announced to this one. A client that asks for the value got the new one within 0.9 seconds in the tests. When none asks, allow about 31 seconds.
- A light answer for an AreaList Pro area names the area only. In a list with locked columns, or for a column that code adds after the form opens, it names no column.
- The enabled state, list columns and the row numbers of a scrolled list come from private 4D records, read only on 4D 20.8. On other versions a column is named only when the drawn columns match the form's definition.
- Focus and value changes are looked for ten times a second: a field filled and left faster can be missed.
- Under Rosetta, a hit-test on a very long list can take more than 10 ms. On a second, slower Mac the 95th percentile on the list of 8,746 records was 11.4 to 12.6 ms (commit `b9bbabd`).
- While the bridge is active, a list box it describes from what 4D draws can be given a wrong column name, mainly above 2,000 rows. 0.43.0 and 0.44.0 do the same.
- VoiceOver was not heard to speak a character deleted in a Request window, as with 0.43.0 and 0.44.0.
- Losing 4D Server while a list is being read was not tested. 4D 20.8 crashed in its own code in that case once, with 0.42.2.
- 4D can abort while quitting after a compiled form with the bridge's area was open, on Apple silicon: 1 of 12 launches with 0.44.0's list change, 2 of 12 on 0.43.0. The crashed stack is in 4D's own process cleanup and holds no bridge code. The cause is not known, and starting one session does not claim to fix it.
- 4D can abort in AppKit when an accessibility client reads a window's zoom button while windows open and close quickly. This also happens without the bridge. No bridge code was on the crashing thread in any of these runs. Each stress run opens up to 100 dialogs on Apple silicon, and the two columns were run in turn on the same Mac:

  | Compared | Runs that aborted | Fisher exact test |
  | --- | --- | --- |
  | 0.43.1 and no bridge | 17 of 40 (95% interval 28% to 58%) and 16 of 40 (26% to 55%) | p = 1.0 |
  | 0.44.0 and 0.43.1 | 12 of 40 (18% to 45%) and 7 of 40 (9% to 32%) | p = 0.29 |
  | 0.44.0 and 0.43.1, an earlier set | 6 of 20 (15% to 52%) and 2 of 20 (3% to 30%) | p = 0.24 |

  None of these shows a difference, but they are too few runs to rule out a moderate one. The first row used another client and another Mac, so its rates do not compare with the others. That client never read the bridge's own elements. 0.44.1 was not part of these comparisons.
- Under Rosetta, one client reading a whole window with a very large list (about 11,000 elements) took 25 to 43 seconds in 22 runs, over the 20 seconds the large list test allows. 0.43.1 took 29 seconds in one run, on the Mac used for 19 of those. On Apple silicon 0.44.1 took about 15.
- Long pauses while scrolling: on one Mac (active drop-in form, compiled, Apple silicon, five 30-second runs of each version), 0.44.1 had a median of 3 pauses over 100 ms per run, against a limit of 2. 0.43.1 had a median of 2. The totals were 15 and 10, a difference that could be chance. In ten recorded runs of each version on a second, faster Mac, 0.44.1 had 6 such pauses and 0.43.1 had 9. Thirteen of those 15 came from the bridge's regular refresh of the form, which both versions do. A slowdown that shows only on slower Macs hasn't been ruled out. Scroll CPU on the first Mac was also over the 36% limit with both versions: median 36.5% for 0.44.1 and 37.0% for 0.43.1.
- With VoiceOver, opening the editor of a cell that has just loaded can take more than one press, and the captions did not always say that it had opened. 0.43.1 does the same.
- The error for a refused press was tested on macOS 26.6.2 only.

Before the merge, 0.44.1's code (commit `3a0f973`) met every performance limit on one virtual Mac, in one attempt, with 0.43.1 timed there first. On another Mac 0.43.1 itself was over two of the limits, so that code was not timed there. The release files were timed after the merge, on a different Mac from the one that met the limits, and were over two of them: see the long pauses and scroll CPU under **Limits**. Compare releases on the same machine.

Upgrade the plugin, component and host helpers together. Quit and reopen 4D: a running 4D keeps the old plugin.

# 0.44.0, unchanged database lists are not read again, light answers while dormant, and fewer hangs and exceptions

Where a result names a commit, it was measured there, before these changes were combined with each other and with 0.43.1. All results are from 4D 20.8 on macOS 26.6.2.

**A list on 4D Server's records is no longer read again while nothing changes**

- A list box on the current or a named selection was read again on every description of its form, and the reads kept themselves going. The last read is now kept while the rows, their order, the highlight set and the list's drawing are unchanged. An action on the list, or a change to any of those, reads it again.
- When an accessibility client asks for a value more than half a second old, and on the check of an unchanged form every 30 seconds, only the values are fetched again.
- An idle list of 500 records, three minutes, a remote client of a local 4D Server, compiled, Apple silicon, three runs each (commit `e941d06`):

  | | List reads | Requests to 4D Server |
  | --- | --- | --- |
  | Dormant, either version | 0 | 0 |
  | 0.43.0, active | 462, 465, 465 | 2,472, 2,493, 2,489 |
  | This change, active | 0, 0, 0 | 53, 53, 54 |

- A client asking for an off-screen cell every 10 ms until its value comes gets it as soon as it did without this change. 30 cells each, compiled, Apple silicon, drop-in install (commits `779f8a2` and `2b76c79`): median 490 ms and longest 645 ms with it, 506 and 656 without.
- `measure_cost.py --check` has a new mode, `active-server-list`: no list reads, at most nine requests for each 30-second check, and none between checks. [What each request is for](PERFORMANCE.md#lists-on-4d-servers-records); [server list acceptance](test_server_list_fixture.py).

**A dormant process answers what is at a point and what has the focus, without waking the bridge**

- Automation tools that only need to know what was clicked or typed into can use these answers in place of the full tree. An answer has the element's role, the bridge's own identifier, label, help, placeholder, value and frame. List rows, cells and tick boxes are included, and standard message windows give their message.
- They run no 4D code and ask 4D Server for nothing. A client finds them through the `AXBLightAnswers` attribute of the application element, and `AXB Status` advertises `lightAnswers 1`.
- Password fields have the subrole `AXSecureTextField` and no value.
- Focus and value changes are posted only while a client observes the application.
- Reading a window's children still wakes the bridge, and so do VoiceOver and Switch Control. A pop-up menu that opens or closes no longer does.
- `defaults write io.github.kylekincer.4d-accessibility LightAnswers -string off`, or `AXB_LIGHT_ANSWERS=off` for one process, turns them off. [Light answers](PERFORMANCE.md#light-answers-while-dormant); [failure cases](test_light_answers.py).
- Measured on 14 windows of a large interpreted application with a local server (commit `2b76c79`):

  | | Result |
  | --- | --- |
  | Stayed dormant through a sweep of hit-tests and 1,000 focus reads | 14 of 14 windows, under Rosetta and on Apple silicon |
  | Hit-test time, 95th percentile for each window, Apple silicon | 0.30 to 5.66 ms |
  | The same, Rosetta | 0.66 to 7.86 ms on 13 windows; 8.74 to 10.25 ms over six sweeps of a list of 8,746 records |
  | Requests to the server for the same scripted steps, Rosetta | 162 with a client asking, 162 without |

  On Apple silicon the application's calls to its external database were stubbed, as that plug-in has no Apple silicon build.

**Failures and repeated work found by reading the whole bridge**

Found after 0.43.1's crash. Each has a case in [test_stability.py](test_stability.py), which also builds an older checkout with `--source` to show what it did there. Times are from an Apple silicon Mac.

**No longer ends 4D**

- An accessibility client can ask whether the selected text of a field 4D draws, as in its Request window, or a list row's disclosure can be written. Before, the question overflowed the stack (`SIGSEGV`), with VoiceOver too.
- An Objective-C exception in work the bridge queues for the main thread is logged and costs only that work.
- `AXB Native layout` with half a surrogate pair, a project archive with a form entry that has no name, and a form property that is `null` are read as invalid or absent.
- `AXB Form metadata` with half a surrogate pair finds no form.

**No longer stops describing windows**

- A press that opens a modal dialog no longer keeps that dialog from being described until it closes.
- A window that 4D releases without closing gives its session back. Before, a new window at the same address could be refused with "window already has another session", and 64 such windows refused every later one.
- A window whose content view 4D replaces is described again in the new one. Before, it stayed undescribed for as long as it was open.
- Closing a database while the main thread is busy, then opening another, no longer tears down the new one's sessions, runs work left from the first, or describes the new project with the first one's forms.

**Less work**

- A form that keeps failing to start is retried more and more slowly, up to once a minute, instead of continuously.
- An idle list box with more visible pages than one exchange carries goes quiet after about 2 seconds. Before, it kept exchanging for as long as it was open.
- Drawing a tab or a drop-down list no longer searches the paints before it, also while the bridge is dormant: about 70 us less for each draw once 512 are waiting.
- Many redraws of the same layers while the main thread is busy are handled in one pass: 2 observer calls for 5,001 redraws instead of 5,001.
- Asking what changed after 200,000 object names takes 0.1 ms instead of 14 ms.

**Limits**

- Text written through accessibility into a field that 4D draws itself is refused above 10,000 characters.
- An edit another client saves is not announced to this one. A client that asks for the value got the new one within 0.9 seconds in the tests. When none asks, allow about 31 seconds.
- A light answer for an AreaList Pro area names the area only. In a list with locked columns, or for a column that code adds after the form opens, it names no column.
- The enabled state, list columns and the row numbers of a scrolled list come from private 4D records, read only on 4D 20.8. On other versions a column is named only when the drawn columns match the form's definition.
- Focus and value changes are looked for ten times a second: a field filled and left faster can be missed.
- Under Rosetta, a hit-test on a very long list can take more than 10 ms. On a second, slower Mac the 95th percentile on the list of 8,746 records was 11.4 to 12.6 ms (commit `b9bbabd`).
- While the bridge is active, a list box it describes from what 4D draws can be given a wrong column name, mainly above 2,000 rows. 0.43.0 does the same.
- VoiceOver was not heard to speak a character deleted in a Request window, as with 0.43.0.
- Losing 4D Server while a list is being read was not tested. 4D 20.8 crashed in its own code in that case once, with 0.42.2.
- 4D can abort while quitting after a compiled form with the bridge's area was open, on Apple silicon: 1 of 12 launches with the list change, 2 of 12 on 0.43.0. The crashed stack is in 4D's own process cleanup and holds no bridge code. The cause is not known.

For developers: `AXB_SelectionCurrent` and `AXB_SelectionOutdated` are new host helpers.

The performance limits were met on one virtual Mac. On two others 0.43.1 itself was over the limit for waking an area form, and on one of them also for scrolling, so compare releases on the same machine. The disk of the Mac that passed logged errors during the last area run and the server list runs. The area runs before it meet every limit without it, and the server list was run again on another Mac, with the same result.

Upgrade the plugin, component and host helpers together. Quit and reopen 4D: a running 4D keeps the old plugin.

# 0.43.1, a closing window no longer makes the bridge end 4D

- **The bridge no longer aborts 4D when a window closes while an accessibility client is reading another.** 4D can release a window's last reference on one of its own threads. AppKit then leaves the window waiting for the main thread to deallocate it, still reachable from its views. In every earlier version with tab support, the bridge's next refresh of any open window, or its next focus read, made a weak reference to that dying window, which macOS answers by ending the process: `Cannot form weak reference to instance ... of class NSKVONotifying_V4DNSWindow`. The crash report shows `SIGABRT` with `DrainPaints` in `AccessibilityBridge`. VoiceOver does not have to be running: any client that has read a 4D window's contents makes the bridge active.
- The bridge now takes a reference of its own to every window, view and layer it reaches through a pointer that owns nothing, or skips the object when it is already being deallocated, before it keeps it weakly or publishes it. The dormant bridge's own window table had the same defect and has the same fix.
- [test_window_churn_fixture.py](test_window_churn_fixture.py) opens and closes a dialog in compiled 4D 20.8 while a client reads; `--kit` runs a released kit. [test_dying_windows.py](test_dying_windows.py) reproduces each case without 4D.

**Not fixed:** AppKit can reach the same abort by itself when a client reads the title bar buttons of a window that is closing. It also happens in 4D without the bridge. Those crash reports have `NSThemeWidgetRemoteView`, and no `AccessibilityBridge`, on the crashed thread.

Upgrade the plugin and compiled component together. Quit and reopen 4D: a running 4D keeps the old plugin.

# 0.43.0, AllowActions preference for read-only or assistive-only operation

- **`AllowActions` preference (`all`, `assistive-only`, `off`).** Controls whether accessibility clients may invoke actions (`AXPress`, `AXShowMenu`, `AXIncrement`, `AXDecrement`, `AXScrollToVisible`, custom actions) or write attribute values (`AXValue`, `AXFocused`, `AXSelected`, `AXSelectedRows`, text selection), while keeping read-only accessibility tree inspection and `AXObserver` notifications enabled in every mode. Configured via `defaults write io.github.kylekincer.4d-accessibility AllowActions -string <mode>` (MDM-manageable) or overridden per process with `AXB_ALLOW_ACTIONS`.
  - **`all` (default):** Every accessibility action and attribute write is allowed, preserving full backward compatibility for assistive technologies and UI automation.
  - **`assistive-only`:** Actions and attribute writes are allowed only while VoiceOver is running (`NSWorkspace.voiceOverEnabled` with a running `com.apple.VoiceOver` process) or Switch Control is enabled (`NSWorkspace.switchControlEnabled`). Other accessibility clients stay read-only. (Voice Control and Full Keyboard Access do not expose public `NSWorkspace` signals on macOS and require `all`.)
  - **`off`:** Refuses every accessibility action and attribute write across bridge sessions, grids, generic forms, message dialogs, editors and progress windows, both in advertised selectors/attributes and at direct execution.
- **`AXB Status` action-policy reporting.** `AXB Status` advertises `allowActions 1` and reports `actions all`, `actions assistive-only; allowed`, `actions assistive-only; withheld`, or `actions off` ahead of the activation mode and state. See [performance and configuration](PERFORMANCE.md#allowing-actions).
- [Activation acceptance](test_activation_fixture.py) and [native provider tests](tests/NativeProviderTests.mm) cover `all`, `assistive-only` and `off` in live compiled 4D 20.8 and unit tests.

Upgrade the plugin and compiled component together.

# 0.42.2, a missing highlight set or a non-object grid row no longer stops a window

- **A collection list box row that isn't an object reads as unavailable instead of raising -20007.** 0.42.1 read a collection list box's source element straight into an Object variable in `AXB_GridValue`, so a scalar or Null element, or a binding whose source was gone or shorter than the list box, raised "-20007 Attempting to retype by using a pointer or a variant" in front of the user. The new `AXB_GridRow` helper returns the row only when the source is a collection or entity selection, the row is in range and the element is an object; otherwise the cell reads "Row is unavailable". A collection of scalars shown through `This.value` reads the element itself. Row metadata and the visible-row label reader skip non-object rows the same way. [test_grid_row.py](test_grid_row.py) reproduces it in interpreted and compiled modes.
- **A list box whose highlight set doesn't exist no longer takes the window's accessibility down.** A classic current- or named-selection list box can name a highlight set that the host's code never creates or clears, typically one with selection mode none. 0.42.1 copied that set to read the selection, hit 4D error 39, and stopped the bridge for the whole window, logging `Form accessibility adapter stopped: {"error":"callbackError","code":39,"method":"AXB_SelectionSource",...}`, so none of the window's controls were published. The bridge now reads no selection from a missing set and publishes the window and the list box's rows as usual.
- [Selection acceptance](prepare_selection_fixture.py) gains `--missing-highlight`, which fails on 0.42.1 ("Classic table missing") and passes now.

Upgrade the plugin and compiled component together.

# 0.42.1, large automatic grids at 0.41 cost, and the AreaList Pro adapter in the release

- **Large unconfigured list boxes stay complete grids, at 0.41.0's cost.** 0.42.0 exposed every unconfigured list box of up to 2,000 rows as a full grid, but described it by running 4D commands and building collections for every row each time the form was described, and served two page reads per poll. Once an assistive technology read a window, a 600-button form with a 2,000-row list box doubled its idle CPU, paused 47 times in 30 seconds of scrolling, and took about 137 seconds to read whole. The 2,000-row limit is unchanged: such list boxes still expose every row, their selection, AXPress, reveal and editing. Now:
  - a positional grid reuses its row keys, positions and selection flags while they do not change, visits only selected rows, and lays out rows of one height from three measurements;
  - the plugin receives such a grid's rows as a count, with uniform rows as an origin and a height, instead of 2,000 keys and 2,000 frames on every scroll;
  - grid discovery asks only list boxes, subforms, hierarchical lists and plug-in areas whether they are visible, rather than every object;
  - page reads are served together for each grid, against the description just made, up to 12 ms per poll, and answer the client on the next poll instead of after the idle interval;
  - a grid cell's text no longer scans every node of the form for children, links and a title, which a client reading a large grid whole called thousands of times.

  On the benchmark form, drop-in and active, median of three runs: idle CPU 3.6% (0.42.0: 8.0%), scrolling 33% (43%), 2 pauses over 100 ms in 30 s (47), the part of the window 0.42.0 read in 138 s now read in 1.9 s, and the whole window, all 14,618 elements, in 4.9 s. See [performance](PERFORMANCE.md#042-active-grids).
- **The AreaList Pro adapter is in the release.** 0.42.0's downloads left out `AccessibilityBridge_ALP.4dbase`, so AreaList Pro areas were no longer accessible in a drop-in install. The macOS kit now includes it under `Components/`, and `4d-accessibility-area-list-VERSION-macos.zip` holds it alone; `SHA256SUMS` lists both. It still needs the AreaList Pro plugin, which is not included. Building it needs that licensed plugin, so `ci/release.py` builds it on the maintainer's Mac and the signed workflow packages and signs it with the rest.
- **A performance gate for every release.** `measure_cost.py --check` measures the dormant drop-in install and the active drop-in and area installs against `performance-budget.json` (idle and scrolling CPU, pauses, memory, how long the window takes to read whole, attribute-read, AXPress and off-screen cell latency, and that the 2,000-row list box stays a full grid) and writes a receipt for the exact source. Tagging (`ci/release.py`), the release workflow and the preview job refuse a release without a matching passing receipt. Pull requests run fast structural checks of the grid code. See [releases](RELEASING.md#performance-gate).

Upgrade the plugin and compiled component together.

# 0.42.0, zero-touch drop-in accessibility

- **Native form metadata reader (`AXB Form metadata`).** Reads `.4DForm` definitions, `catalog.4DCatalog` table mappings, inherited forms, and `tips.json` directly from `Project/Sources/` (with live mtime invalidation) or a compiled `.4DZ` archive via zlib, removing any requirement for a generated `AXB.FormMetadata.json` build step. Handles interpreted and compiled client/server project paths and tokenized 4D expressions (`Form:C1466.*`, `This:C1470.*`, `[Table:N]Field:M`).
- **Compiled universal component + zero-touch window watcher (`AXB Watcher`).** `AccessibilityBridge.4dbase` ships the entire runtime compiled for Apple Silicon and Intel, suppresses `GenericForms` when present, and attaches sessions to open 4D windows automatically without `%AXB Area` widgets or generated host `AXB_*.4dm` methods. Includes dropped-`CALL FORM` recovery so in-place Browse/Modify form switches on the same window reference re-attach cleanly.
- **Auto-discovered grids with positional row keys.** List boxes (`array`, `collection`, `entity`, `selection`) and AreaList Pro areas (via optional `AccessibilityBridge_ALP.4dbase` built with `--area-list --alp-plugin`) discover automatically using 1-based visible positional row keys (skipping hidden rows, capping unconfigured auto-discovery at 2,000 rows), accept partial `axb.grid` / column overrides without explicit `kind`, and preserve custom `AXB_Configure` formulas.
- **Multi-signal labels & viewport-safe list screens.** Discovers labels from overlapping static text on invisible buttons, left/stacked captions, `tips.json` / placeholder / `dataSource` hints, and trailing `*` wildcards in `AXB_Configure`, plus viewport-safe `DISPLAY SELECTION` list screens.

Upgrade the plugin and compiled component together.

# 0.41.0, form options and grids stored in the form definition

- **A form's own options can live in its definition.** Put `"axb": {"label": "Customers", "automationKey": "customers.main", "omitOutsideWindow": true}` at the top level of the form. It takes `label`, `automationKey`, `omitOutsideWindow`, `idleRefresh` and `enabled`; a derived form does not inherit it. A form whose `AXB_Configure` returns no label uses the stored one ahead of its window title. [Static metadata](skills/4d-accessibility/references/INTEGRATION.md#keep-static-control-metadata-on-the-forms-objects).
- **So can a grid's static configuration.** A list box or AreaList area takes `axb.grid` with `kind`, `label`, `keyColumn`, `keyProperty` and `columns`, and a list box column takes its own `axb` label, `decorative` or `automationKey`. `AXB_Configure` keeps only the formulas and pointers (`ready`, `onSelection`, a column's `value`, an AreaList grid's `keys`); its entries override stored ones key by key, and columns merge column by column. A stored grid with a `kind` needs no `AXB_Configure` entry, except an AreaList grid.
- **The installer packages both** into `Resources/AXB.FormMetadata.json` as `options` and `grids`, refuses unknown keys and wrong types, naming the form and object, and leaves the digest of a resource without them unchanged.
- [Area acceptance](prepare_area_fixture.py) (`--configuration form-labels`) now takes the root's label and automation key from its definition; [grid acceptance](prepare_grid_fixture.py) gains `--stored-grid`; installer tests.

For developers: the new host helper `AXB_FormStored` reads the current form's stored sections; `AXB_FormControls` and `AXB_Area` use it. Refresh host helpers with the plugin and component.

Upgrade the plugin, component and host helpers together.

# 0.40.0, labels stored on the form's objects

- **A form object can carry its own accessibility metadata.** Put `"axb": {"label": "Save contact"}` on the object in its form definition, beside 4D's properties. 4D ignores the key, the project compiles, and the Form Editor keeps it when it saves. The label follows the object through a rename, where a `controls` entry in `AXB_Configure` stays behind. `axb` takes `label`, `description`, `automationKey`, `protected`, `decorative`, `multiline`, `layer`, `step` and `cells`; formulas and form-level options stay in `AXB_Configure`, whose `controls` entries override stored values key by key. [Static control metadata](skills/4d-accessibility/references/INTEGRATION.md#keep-static-control-metadata-on-the-forms-objects).
- **The installer packages it.** `Resources/AXB.FormMetadata.json` gains a `controls` section, generated with the list-subform metadata (`--form-metadata` or any area install), so compiled applications read it too. An unknown key or a wrong type stops the install, naming the form and object, and two objects sharing a label or `automationKey`, as a copied object does, are reported. A resource without stored metadata keeps its earlier digest.
- **Forms without a bridge area use a stored label** ahead of titles, help tips, captions and object names.
- [Area acceptance with stored labels](prepare_area_fixture.py) (`--configuration form-labels`); native provider and installer tests.

For developers: the new host helper `AXB_FormControls` merges stored metadata into the options `AXB_ViewCreate` receives; refresh host helpers with the plugin and component.

Upgrade the plugin, component and host helpers together.

# 0.39.0, forms that stay accessible through real applications, and 4D's error window

- **The application's form data is its own again.** The bridge kept its state in properties of the form's data object, one of them circular, so `JSON Stringify(Form)` failed and `OB Copy(Form)` copied the bridge. It now keeps that state in process registries. After a failure, `axbError` and `axbFailure` are still set on plain local data, as before.
- **One control no longer costs the whole window.** The plugin refused a form's whole description for a single value outside its bounds, so the window stayed empty. It now repairs such a control and publishes the rest:
  - a label longer than 512 characters, such as a static text's instructions, is shortened with an ellipsis; a static text's value stays whole;
  - a value longer than the text bound, 1 MB, is shortened, and can no longer be written back;
  - a character cut in half, as `Substring` leaves of an emoji, becomes U+FFFD;
  - a second control with the same identifier is left out, and one with the same locator gets `~2`, `~3` on its last segment;
  - controls beyond 4,096 are left out, with their children.

  `AXB_Form("diagnostics")` reports the repairs since the form opened as `repairs`.
- **A window recovers from a failure by itself.** An error in a callback, or a description the plugin refuses, stopped the window's session until the window was reopened. A window the bridge's area serves now starts again after a pause of one second, doubling after each failure that follows a start, up to a minute. Its area reports `retrying` meanwhile.
- **An action behind a floating palette runs.** With a palette that has the keyboard, a button behind it offered Press and reported success, but 4D, which sends its input to its key window, dropped the click. An action now makes its window key first, as a click does.
- **4D's error window is published.** When a method fails and no error handler takes the error, 4D shows its own window. The plugin publishes its message, the error's description, the failing line, Details with the process and error list, and Edit, Trace, Continue and Abort, with no host change. In a compiled application, Edit and Trace are unavailable. Focus starts on Abort, and the error is announced as the window opens. [Error window](skills/4d-accessibility/references/MESSAGES.md#4ds-error-window).
- **The field being edited reports where each character is.** `AXBoundsForRange` and `AXRangeForPosition` answer from 4D's own editor, so Zoom and VoiceOver follow the caret.
- **Coverage reports issues found while reading a grid's pages.** Since 0.37.0, an issue found while reading values, such as a column whose value needs a description, did not reach `AXB_Form("diagnostics")`.
- **A press on 4D's own windows is an ordinary click.** 4D keeps its own modifier state and can miss the release of VoiceOver's keys; a press now tells it no modifier is held.
- **Exceptions no longer reach 4D.** An Objective-C exception in a plugin command or in posted input ends the call, instead of ending 4D.
- [Real-world acceptance](test_real_world_fixture.py); [error window acceptance](test_error_window_fixture.py).

For developers:
- `AXB_FormView` and `AXB_FormViewSet` hold registered views; `Form.axbView`, `Form.axbForm` and `Form.axb` are gone. Read a root's receipt from `AXB_FormRoots[String(Current form window)].context.receipt`.
- Binary (`.4DB`) databases must be converted to projects for the installer and for forms without an area: see [coverage](COVERAGE.md).
- Fixtures that read `$context.state`, removed in 0.37.0, read `$context.sentNodes` and `$context.sentEnabled`. Area-owned fixtures read the window while they wait for startup.

Upgrade the plugin, component and host helpers together.

# 0.38.0, typed text published while 4D is in the background, and no lost actions

- **A field keeps publishing the text typed into it while another application or another 4D window is in front.** This covers fields, styled and multi-line text, and a list box cell's editor, until the edit is committed or cancelled. Before, an accessibility client that brought itself to the front read the field's stored value, often empty. Password fields still publish no text, and accessibility focus still follows 4D's key window. This also holds when the bridge first wakes with 4D already in the background, as when an inspector brings itself to the front and then reads 4D.
- **While 4D is in the background, actions are refused instead of being accepted and then dropped.** 4D's editors and the input that drives them need its key window. No action is offered and no value is settable, on forms with or without the area. macOS reports success for any attribute write regardless, so check the action list or `AXIsAttributeSettable`, or bring 4D to the front first.
- **An action requested while another is under way waits for it, instead of being dropped.**
  - Up to eight wait, for at most fifteen seconds each.
  - Each runs only if the control it targets, with that control's ancestors and label, is unchanged apart from focus and selection.
  - A request identical to one under way or waiting is refused, so a press repeated before the first completes runs once.
  - Reveals, such as those VoiceOver sends as its cursor moves, never wait, and nothing waits behind one.
- [Integration guide](skills/4d-accessibility/references/INTEGRATION.md); [background acceptance](test_inactive_edit_fixture.py).

For developers:
- `AXB Native focus` reports a visible window that is not key, behind another application or another 4D window, as `backgroundWindow`, with its caret and selection. `AXB_Focus(True)` resolves focus from it for describing the form. Actions use `AXB_Focus` without it, as before.
- New fixture: `test_inactive_edit_fixture.py`, with `--compiled`, `--intel`, `--dormant` and `--other-window`.

Upgrade the plugin, component and host helpers together.

# 0.37.0, faster whole descriptions, a backstop without a whole description, and only changed nodes sent

- **A whole description reads only what can change.**
  - 4D finds a form object by searching the form for its name, so each property read costs more on a larger form, and a whole description's cost grows with the square of the form's size.
  - An object's type and variable, a button's pop-up menu setting and the page's entry order are now read once per form. A button's menu setting is read again once 4D reports that the button changed.
  - On a compiled form with 600 buttons and a 2,000-row list box, a whole description takes about 46 ms on the form's own process, instead of 80 ms.
  - An action on a control discovers the form once, instead of twice.
- **The 30-second backstop no longer describes the form whole.** It reads about 60 objects on each of the next pulses and compares them with what was published. It describes the form whole only if an object changed in a way that can alter other controls' nodes. On that form, the check takes 11 steps of 2–11 ms. A change 4D does not draw, such as a new help tip, is still published.
- **Only the nodes that changed are passed to the plugin.** The plugin rebuilds the whole tree from the one it holds, and validates it as if it had been sent whole. A changed button title sends one node, where 0.36.0 sent the whole tree: about 215 KB on that form.
- **A changed caption no longer describes the form whole.** A caption that keeps its place is described with the controls it labels, which take its new text.
- **Measured on that form:**

  | | No bridge | 0.36.0, active | 0.37.0, active |
  | --- | --- | --- | --- |
  | Quiet form | 3.0% | 4.1% | 4.0% |
  | Pauses over 100 ms in 30 s | 0 | 1, when an assistive technology first reads it | 1, the same |
  | Scrolling a list box every tick | 25% | 31% | 30% |
  | A whole description | | 80 ms | 46 ms |
  | The 30-second backstop | | one whole description | 11 steps of 2–11 ms |

  [Performance and activation](PERFORMANCE.md); [incremental acceptance](test_incremental_fixture.py).

For developers:
- The exchange accepts `{"version": 1, "revision": n, "base": m, "label": …, "enabled": …, "changed": [nodes]}`, where `m` is the revision the session holds. Each changed node replaces the node with its id; `changed` can be empty when only the window's metadata changed.
- For the backstop, `AXB Changes` returns `"verify": true` with `"whole": true` and the changed names. An earlier host describes the form whole. `AXB Status` advertises `changedObjects 2`.
- `AXB_Form("diagnostics")` adds `verifiedObjects`, the objects the backstop read again, and `sentNodes`, the nodes the last exchange that changed the tree passed to the plugin.
- `AXB_Discover` takes a seventh parameter, what a form's objects cannot change. `AXB_ControlAction` takes a fifth, the discovery the action was checked against.

Upgrade the plugin, component and host helpers together: the pulse continues the backstop's check, and the plugin accepts changed nodes.

# 0.36.0, an active form costs almost nothing until it changes, and forms in archives and remote clients

- **An active form is described only once it changes, and only where it changed.**
  - Before, a form was described whole every 0.1–1 second, whether or not it changed. On a compiled form with 600 buttons and a 2,000-row list box, that took about 100 ms on the form's own process each time.
  - **When:** a form is described again when 4D draws one of its objects with a different image, hides, shows or moves one, the user types, clicks or scrolls, a window gains or loses key status, the form changes page or loads a record, or an assistive technology acts. Changes still under way, such as a list scrolling, are described once they pause for a quarter second, and at least once a second while they continue.
  - **What:** only the objects that changed are described again; the others' nodes are reused. Each new image is compared with the object's last one by a hash of its pixels, since 4D draws every object of a form again after many changes. A change that can alter other controls' nodes, such as a caption or a control appearing, still describes the form whole.
  - **Backstop:** an unchanged form is described whole every 30 seconds, or every 5 without the plugin's observation of 4D's drawing. A form can choose its own interval with `$options.idleRefresh` (1 to 60 seconds).
  - **Unchanged trees:** when a description finds the form unchanged, only its revision is passed to the plugin.
  - **Measured on that form:**

    | | No bridge | 0.35.0, active | 0.36.0, active |
    | --- | --- | --- | --- |
    | Quiet form | 3.4% | 24% | 4.1% |
    | Pauses over 100 ms in 30 s | 0 | 47 | 1, when an assistive technology first reads it |
    | Scrolling a list box every tick | 28% | 39% | 31% |

    A description of a few changed objects takes about 8 ms, and a whole description about 60 ms.
  - [Performance and activation](PERFORMANCE.md); [incremental acceptance](test_incremental_fixture.py).
- **A dormant process uses 7 MB more memory than without the bridge, instead of 30 MB.** The drawing observation kept CoreText's framesetters and frames alive.
- **The plugin checks the 4D version before observing its drawing.**
  - The observation depends on how 4D renders. By default it runs on 4D 20, its LTS and R releases.
  - The `Hooks` setting in the same domain overrides it: `on` observes on any version, `off` never observes. The `AXB_HOOKS` environment variable overrides the setting for one process.
  - Without the observation, forms with the area are still published and operated, but forms without one, 4D's standard messages and editors, and list boxes without a grid entry are not.
  - `AXB Status` reports the 4D version and whether drawing is observed, for example `4D 20.8; hooks installed; auto; dormant`.
- **Forms without an area are published when 4D runs the project from its archive.** This covers a built application, 4D opening a `.4DZ`, and a 4D remote client, which runs its server's project from an archive in its cache folder. Before, their forms without an area were published as nothing. [Archived projects](test_archived_project_fixture.py).
- **The release page says which download to use.** `4d-accessibility.zip`, whose name 4D's Dependency Manager requires, holds only the component.
- **Windows needs nothing installed.** A project with areas and host methods compiles and runs without the plugin and component, and an area without its plugin does nothing. This was checked on macOS with the packages removed, not on Windows.

For developers:
- `AXB Refresh due` and `AXB Changes` are new plugin commands. `AXB_Host("changes")` returns the objects whose drawing changed since the last description. `AXB_Form("diagnostics")` counts `wholeDescriptions` and `partialDescriptions`.
- The exchange accepts `{"version": 1, "revision": n, "unchanged": true}` for the session's current revision.
- `AXB_Discover` can describe only named objects, with known captions and entry order. `AXB_View` keeps each view's last description and replaces changed objects' nodes in place.
- Unloading the plugin no longer waits on the main thread without bound.
- New fixtures: `test_incremental_fixture.py`, `test_archived_project_fixture.py`, `test_first_click_fixture.py`, and `test_area_pixels.py --missing plugin|all`.

Upgrade the plugin, component and host helpers together: the component's pulse uses `AXB Refresh due`, and the host's description uses `AXB_Host("changes")`.

# 0.35.0, accessibility only when it is needed, and list boxes in every form with the area

- **A 4D process now pays for the bridge only when an assistive technology uses it.**
  - It starts dormant. Lifecycle areas wait to start their forms' sessions, forms started by hand do not poll, and the providers for forms without an area and for 4D's own windows wait.
  - It becomes active, until 4D quits, when VoiceOver runs, Switch Control is on, or an accessibility client reads one of its windows' contents. Window managers, which read only titles and frames, do not wake it.
  - A dormant form is published about 0.2 seconds after the first read.
  - **Measured on a compiled form with 600 buttons and a 2,000-row list box:** an area used to cost 22.6% of a core at idle and paused the form's process 48 times in 30 seconds, for up to 191 ms. Dormant, it costs 3.8% with no pauses, against 3.0% with no bridge.
  - **Per-Mac setting:** `Activation` in the `io.github.kylekincer.4d-accessibility` domain chooses `auto` (the default), `on` or `off`. A configuration profile can manage it, and the `AXB_ACTIVATION` environment variable overrides it for one process. `off` installs no hooks or observers.
  - `AXB Active` returns 1 when the process is active, and `AXB Status` ends with the mode and state.
  - [Performance and activation](PERFORMANCE.md); [activation acceptance](validation/activation-development.json).
- **List boxes without a grid adapter are published in forms with the area.**
  - Before, a list box with no `grids` entry in `AXB_Configure` was reported as `providerPending` and not published, though the plugin publishes it in a form without an area.
  - Now the bridge publishes it as a table of the rows 4D draws, in its place in the form's reading order:
    - its column titles as 4D shows them;
    - a row press that runs the list box's own On Selection Change;
    - its focus, and paging.
  - A `grids` entry still gives the complete table, with every row and editing.
  - [Drawn list boxes](tests/DRAWN-LIST-BOXES.md); [acceptance](validation/drawn-listboxes-development.json).
- **A button nothing labels is named by the words of its object name**, in a form with the area as without one: `btnRefreshOrders` is Refresh Orders. An invisible button that nothing labels, such as a keyboard shortcut, is not published.
- **A tab control used as a container has its tabs where 4D draws them, along its top edge.**
  - Before, the bridge placed them at the control's middle. A press there could reach another object, or was refused as overlapped.
  - [Tabs](tests/TABS.md).
- **A press made while 4D is busy runs once 4D is free**, as a click queued by macOS would.
  - Before, a queued action expired three seconds after it was queued, however long the form took to describe. On a form described slowly, such as a large form interpreted under Rosetta, a tab pressed after a column change was refused.
  - It now expires after two and a half description intervals, at least three seconds and at most fifteen.
- **[Coverage and gaps](COVERAGE.md)** summarizes what is accessible, what is not and what has never been tested.

Give every detail form the area (`install_host_methods.py --all-forms`): a dormant area costs what the form costs without the bridge.

For developers:
- `src/Activation.{h,mm}` holds the process state, and `AXBWhenActive` defers work until activation.
- Internal-form overlays accept an `embeddingParent`, and `AXBIntegratedFormView` finds a bridge window's form view.
- Session nodes accept the role `drawnTable` with a `table` of columns.
- `measure_cost.py` measures a form's cost with and without an assistive technology.

Upgrade the plugin, component and host helpers together. Tests and harnesses that read a form's state from 4D before any accessibility client reads its window should read the window first, or set `AXB_ACTIVATION=on`.

# 0.34.1, integrated forms are not described twice while they open

0.34.1 contains everything in 0.34.0 below, which was not published, and one fix:
- **A form with the bridge's area is left to that area while it opens.** While 4D loads an integrated form, it draws the form's objects before the bridge area's view exists. A refresh of forms without a bridge area could fall in that interval and publish the window as one, until the area's own description replaced it about half a second later. An assistive technology holding an element from that interval, such as VoiceOver's cursor, lost it. With 0.34.0, a form did this each time it switched to Modify mode. A form whose definition holds the bridge's area (`%AXB Area`) is now never described as a form without one. [Forms without a bridge area](tests/GENERIC-FORMS.md); [acceptance](validation/generic-forms-development.json).

Upgrade the plugin, component and host helpers together.

# 0.34.0, the formula editor, and long lists read one at a time and paged

4D's formula editor is published, and drawn lists are read as lists and paged through, by the native plugin alone, with no host change:
- **The formula editor**, which `EDIT FORMULA` and the Order By editor's Add Formula… and Modify… open, is published. The Fields, Operators and Commands lists' lines are buttons that insert them into the formula with a double click, as with the mouse; tables and themes of commands are disclosure triangles, read from the chevron 4D draws and pressed on it. The menus that choose what each list shows (Tables, Kind of operators, Order of commands) open 4D's native menus. The formula is an editable text field; while it holds 4D's caret it is the focused element, so VoiceOver echoes typing. Load…, Save…, Cancel and OK are published by their titles. [Formula editor](tests/FORMULA-EDITOR.md); [acceptance](validation/formula-editor-development.json).
- **Lists are read one at a time.** In the formula, Order By and Quick Report editors, each drawn list is a list element that holds its lines, which VoiceOver enters with VO-Shift-Down. VoiceOver used to read side-by-side lists interleaved row by row. VoiceOver stays on a theme it expands.
- **Long lists page.** A list, or a list box in a form without a bridge area, whose drawn scroll bar shows more lines scrolls a page with `AXScrollDownByPage` and `AXScrollUpByPage`, and VoiceOver offers Scroll down and Scroll up in its actions menu (VO-Command-Space). A page keeps one line. The scroll is a mouse-wheel event at the list, so it changes no selection and runs no object method; the pointer does not move. The Query editor's field chooser keeps its fields as the window's own elements and pages through its scroll bar, Fields, with Increment and Decrement. Before, only the lines 4D draws were reachable. [Forms without a bridge area](tests/GENERIC-FORMS.md); [Query editor](tests/QUERY-EDITOR.md); [Quick Report editor](tests/QUICK-REPORT.md); [Order By editor](tests/ORDER-BY.md).
- Closing the Query editor's field chooser returns focus to the criterion's field.

For developers: internal-form entries accept `list` (a list element, or a scroll bar, that holds lines) and `pressArea`, and the role `NSAccessibilityDisclosureTriangleRole`; the overlay scrolls a layer with `scrollLayer:down:points:`. Scrolling uses CoreGraphics's `CGEventSetWindowLocation`, looked up at run time; without it, lists offer no scrolling.

Upgrade the plugin, component and host helpers together.

# 0.33.0, the Quick Report sheet and the Order By editor

4D's own editors are described more fully, by the native plugin alone, with no host change:
- **The Quick Report sheet** is a table named Report. Its first column, Row, holds the row titles 4D draws: Title, Format, the totals and subtotals. Each other column is a report column, named by its header button. Pressing a cell clicks it. **Show Menu** on a cell, a row title or a column title opens 4D's own context menu, a native menu: Edit and Clear Contents, Hide this row, or New column, Duplicate, Edit the formula…, Hide and Delete this column. Writing a report column's cell edits it in place, as a keyboard user would, which sets a column's title, its format or a total's text. The sheet reads where the pointer is rather than where a click is, so the pointer moves to each of these clicks and returns once the action is over. [Quick Report editor](tests/QUICK-REPORT.md); [acceptance](validation/quick-report-development.json).
- **The Order By editor**, which `ORDER BY([Table])` opens without criteria, is published. Its available fields are buttons that order by them, and its ordered fields are buttons that select them. Each ordered field has a **Descending** checkbox, read from the triangle 4D draws and pressed on it. The arrow buttons are labelled Add field, Remove field and Remove all fields, and Add Formula…, Modify…, Cancel and Sort are published by their titles. [Order By editor](tests/ORDER-BY.md); [acceptance](validation/order-by-development.json).

For developers: the internal table model accepts `cellActions`, `menus`, `editableColumns` and `pointer`, and the internal form overlay gains `clickArea:inLayer:secondary:movingPointer:` and `editText:inArea:ofLayer:movingPointer:`.

Upgrade the plugin, component and host helpers together.

# 0.32.0, focus on buttons, and names for untitled buttons and list boxes in forms without a bridge area

Forms without a bridge area are described more fully, still by the native plugin alone:
- **Keyboard focus on buttons** is reported. 4D draws no focus ring on a button, and its text-input caret does not move there. 4D's form record names the focused object, and the plugin now reads that name, so VoiceOver follows Tab onto buttons. The record is private to 4D: every read is checked, a name that is not one of the window's objects is ignored, and the caret and focus rings still decide when the record can't be read.
- **Untitled buttons and picture buttons** are named by the words of their object names, without a button prefix or suffix (`pbNextPageBtn` is Next Page), or else by their picture files (`Cog_Icon.png` is Cog). Before, a button without a title or help tip was not published. 4D's default names (`Button1`, `Picture Button`) name nothing. Invisible buttons, which draw nothing and serve as keyboard shortcuts or click areas, are not published.
- **List boxes without a caption** are named by their object names in the same way (`listboxVendors` is Vendors, `TargetLB` is Target).
- **4D Widgets' buttons**: the search picker's magnifier is Search options, and the date picker's month buttons are Previous month and Next month.

[Forms without a bridge area](tests/GENERIC-FORMS.md); [acceptance](validation/generic-forms-development.json).

On an unintegrated application window, VoiceOver reads the list as the Vendors table and the cog picture button as Cog. Tab onto the Add button moves the focused element there, and VoiceOver reads it.

For developers: the generic forms test hook `AXBGenericFormsObjectNameForTesting` names an object as a list box or a button, and `AXBGenericFormsPictureNameForTesting` names a button by its picture file.

Upgrade the plugin, component and host helpers together.

# 0.31.0, tab controls, column titles and keyboard focus in forms without a bridge area

Forms without a bridge area are described more fully, still by the native plugin alone:
- **List box column titles** are the ones 4D draws. 4D's GUI framework draws them with HIToolbox, which the plugin now observes in 4D's own images. A column the application renamed, hid or resized keeps its drawn title, and the titles follow the application's run-time column changes. Two titles drawn side by side split a column whose separator was not found.
- **Tab controls** are published as a radio button per tab, named by the label 4D draws in its segment. The chosen tab is the segment macOS draws lighter. A press is an ordinary click, so the tab control's own action, such as going to a page, runs.
- **Keyboard focus** follows 4D's, so VoiceOver follows Tab and Shift-Tab. 4D's form view is the window's text-input client, and the first rectangle of its selection is where its focus is: the caret in a field, a list box's top left corner. That finds focus even where a form hides its focus ring, as many applications do on list boxes. macOS's focus ring, drawn into the focused control's own layer, is also read on fields, drop-down lists, list boxes, checkboxes and radio buttons. Buttons have neither, so focus on a button is not reported.

[Forms without a bridge area](tests/GENERIC-FORMS.md); [acceptance](validation/generic-forms-development.json).

On an unintegrated application window, the plugin alone publishes all three list boxes' drawn column titles and both tab controls. Pressing a tab of its column filter changes the list's columns, and the published titles follow. Tab moves the focused element from list box to list box, and VoiceOver follows.

For developers: `AXBDrawnTextForLayer` and `AXBDrawnTextOriginsForLayer` are unchanged and leave HIToolbox's themed text out. `AXBDrawnTextWithThemedForLayer`, `AXBDrawnTextOriginsWithThemedForLayer` and `AXBDrawnTextThemedBoxesForLayer` include it. Internal-form entries accept `focused`.

Upgrade the plugin, component and host helpers together.

# 0.30.0, forms without a bridge area, and the Quick Report editor

An application form without a bridge area is now described by the native plugin alone, with no host change. The plugin indexes the open project's form definitions, and those of its components and of 4D's own, such as 4D Widgets. It matches each window to its form by the objects 4D draws, and publishes, in reading order:
- buttons;
- captions;
- inputs labelled by their captions;
- checkboxes and radio buttons, whose states are read from what 4D draws;
- drop-down lists;
- the visible rows of list boxes, as tables;
- page subforms' own forms.

Presses are ordinary clicks, and values are typed into 4D's own fields. A list box's columns are found as 4D draws them, since an application can hide and resize them at run time. A column title is kept only where the drawn width matches the definition, so no column is misnamed. An integrated form keeps the bridge's complete description. [Forms without a bridge area](tests/GENERIC-FORMS.md); [acceptance](validation/generic-forms-development.json).

On an unintegrated application window, the plugin alone published its buttons, its list boxes as tables and its search field. Writing in the search field through accessibility filtered the list through the application's own search.

4D's Quick Report editor (`QR REPORT` with the editor) is published by the plugin alone: its toolbar, its Destination and Options panels, the report's columns and the Fields sheet. A columnar report can be built and executed through accessibility. [Quick Report editor](tests/QUICK-REPORT.md); [acceptance](validation/quick-report-development.json).

For developers: DrawnText keeps up to 4096 strings per drawing, and every published frame is the part its subforms and form show.

Upgrade the plugin, component and host helpers together.


# 0.29.0, the Query editor, progress windows and button menus

4D's Query editor, which `QUERY([Table])` opens, is published by the native plugin alone, with no host change. Without it, macOS published only the window's title. Each criterion is published as its conjunction, field, comparison and value, followed by Remove line and Add line. The destination, the options and the Query and Cancel buttons are published too. Presses are ordinary clicks, so the comparison, conjunction and destination open 4D's own native menus. Values are typed into 4D's own fields, and focusing a value field gives it 4D's keyboard focus. The Field pop-up opens 4D's field list, whose items are published as buttons, and VoiceOver starts on the current field. [Query editor](tests/QUERY-EDITOR.md); [acceptance](validation/query-editor-development.json).

The Progress component's windows (`Progress New` and its commands) are published by the plugin alone too. Each progress is an indicator labelled by its title and valued in percent, with no value while indeterminate, followed by its message and its Stop button. A press on Stop reaches `Progress Stopped`. [Progress windows](tests/PROGRESS-WINDOWS.md); [acceptance](validation/progress-windows-development.json).

Buttons with pop-up menus offer Show Menu beside Press. Show Menu clicks a linked button, or a separated button's arrow, so the button's own On Alternative Click shows its native menu, which stays open to be chosen from. The regular and toolbar styles draw no separate arrow; their separated menus report `buttonMenuArrowPending`. [Button menus](tests/BUTTON-MENUS.md); [acceptance](validation/button-menus-development.json).

A button in a classic list subform's row is a button cell, pressed with an ordinary click at its own row, so 4D makes that row's record current and runs the button's handler. A grouped list box's leaf can be selected through accessibility, using 4D's own keyboard handling; group rows are not selectable.

For developers: standard messages and the Query editor share one internal-form overlay, and DrawnText records where each string is drawn.

Upgrade the plugin, component and host helpers together.

# 0.28.0, quieter help tips and the Request caret

4D shows each help tip in a new borderless window, which macOS published as an untitled window. VoiceOver moves the pointer with its cursor, so it announced "4D has new window" for nearly every control it reached, sometimes instead of that control. The plugin now removes help tip windows and their text from the accessibility tree; each control already carries its help tip as its label or help. This made the picture-controls VoiceOver run pass only half its attempts on 0.27.0; it now passes in every mode.

The `Request` field's selection is now 4D's own caret, read from its editor, so Left/Right and mouse moves are reported. Writing the answer replaced it only because 4D starts with the answer selected; after a caret move, the new answer was inserted mid-text. A write now goes to the end of the answer and deletes it first. VoiceOver does not yet speak the characters a caret move passes in that field. [Message dialogs](skills/4d-accessibility/references/MESSAGES.md).

A multiple selection the user extends in a hierarchical list with Shift and an arrow key is published in full, and is now covered by acceptance. Extending a selection through accessibility stays unavailable, because 4D needs the physical modifier key. The message window's empty title element is AppKit's own, which any untitled window publishes.

Upgrade the plugin, component and host helpers together.

# 0.27.0, picture popup menus, editable pictures and two regression fixes

Picture popup menus are published as popups whose value is the chosen cell. Name the cells with `controls.<name>.cells`, as for a button grid. 4D's own palette is a menu holding one unlabeled picture, with no keyboard navigation. Pressing the popup through accessibility therefore opens a native menu of the cell labels, with the current cell checked and highlighted. A choice opens 4D's palette with the control's own click, and the plugin selects that cell there. 4D then sets the value and runs the control's own On Clicked. Mouse use is unchanged.

Editable pictures are published as images with Cut, Copy, Paste and Clear as accessibility actions. While empty, a picture offers only Paste and reads "No picture". Each action focuses the picture and runs 4D's standard action, so the field's After Edit and Data Change run as they do for the keyboard commands. VoiceOver performs a single action with VO-Space and lists several in its action menu. [Picture-based controls](tests/PICTURE-CONTROLS.md); [acceptance](validation/picture-controls-development.json), 216 checks.

Sorting a classic current- or named-selection list box no longer retires its table and every retained row. This regression came from 0.25.0's cheaper polling: reordering reported the grid as loading until its private read finished. A published grid now waits briefly for that read.

An action queued just before 4D assigned initial focus to its own text field was rejected as changed before dispatch, because the field gains its editor's selection with focus. The dispatch check now accepts that selection on the exact target. Values, existing selections and focus elsewhere remain strict guards.

Live fixtures now bring their own 4D window to the front, which current macOS no longer does for an application launched from a script. Several stale fixtures were repaired.

Upgrade the plugin, component and host helpers together.

# 0.26.0, hierarchical lists, button grids and splitters

Classic hierarchical lists (`New list`, `APPEND TO LIST`) are discovered automatically and published as outlines, with no configuration. Each visible item is a row keyed by its list reference, with its depth, its expanded state and the list's own selection. Selection, expansion, collapse and reveal use 4D's own keyboard handling, so the list's normal events run: On Selection Change, On Clicked, On Expand and On Collapse. Pointer clicks were rejected for these actions, because 4D reports a list's scroll position rounded up to a whole line. [Hierarchical lists](tests/HIERARCHICAL-LISTS.md); [acceptance](validation/hierarchical-lists-development.json).

Button grids are published as groups of cell buttons. A press is an ordinary click on the cell, so the grid's own On Clicked runs with that cell's value. Name the cells with `controls.<name>.cells`; otherwise they are numbered and the grid reports `missingLabel`. Picture buttons and spinners were already published and are now covered by acceptance; picture popup menus report `picturePopupPending`. [Picture-based controls](tests/PICTURE-CONTROLS.md); [acceptance](validation/picture-controls-development.json).

Splitters are published as splitters whose value is their position in the window. Increment and decrement move them by one step (`controls.<name>.step`, default 10), and VoiceOver moves them by writing a position. The bridge assigns the offset, which runs 4D's own splitter handling, limits and attached-object resizing; an accessibility adjustment does not run the On Clicked a mouse drag sends. [Splitters](tests/SPLITTERS.md); [acceptance](validation/splitters-development.json).

Selecting a row of a single-selection grid through accessibility now requests only that row; it previously requested the old selection as well, which the bridge rejected. Each family passes AX and VoiceOver acceptance in interpreted and compiled modes, native ARM and Rosetta, with forms pixel-identical to their plugin-free baselines. Upgrade the plugin, component and host helpers together.

# 0.25.0 development, standard messages and VoiceOver corrections

Standard 4D `ALERT`, `CONFIRM` and `Request` windows are accessible with only the native plugin installed. The plugin publishes the message, the Request field and named buttons from the text 4D draws, and presses with an ordinary click. Input is held until a window has been published for half a second, because 4D discards input that arrives before its modal loop starts. `OK` and answers are unchanged, and VoiceOver echoes typing. No host method or component change is needed. Every window is pixel-identical to the plugin-free window. [The acceptance record](validation/native-messages-provider.json) passes 264 checks: interpreted and compiled, native ARM and Rosetta, with and without VoiceOver. Client/server, Request caret movement and other built-in windows remain open.

A host mode change that makes the focused field editable now keeps VoiceOver on that field. The layout change that replaces the field names the newly focused element and precedes the focus change. An owned AppKit fixture announces the editable field in every trial. [Evidence](validation/focus-replacement-speech.json).

Applications can declare `omitOutsideWindow` for a form in a fixed window. Top-level controls parked wholly outside the window then leave the tree; partly visible, focused and subform controls remain. [Evidence](validation/parked-controls.json). An input with 4D's default **Automatic** Multiline setting can be declared with `controls.<name>.multiline` when 4D treats it as multi-line. Accessibility text entry, including whole-value writes, then accepts line breaks.

Polling a large form is about four times cheaper. The form tree is rebuilt after a pending step only when a receipt must be published, and each view copies its clip rectangle instead of sharing it. [Evidence](validation/description-performance.json).

Upgrade the plugin, component and host helpers together. The new snapshot options need matching helpers; the standard message windows need only the plugin. This is a development build; signed distribution is separate.

# 0.24.0 development, application-controlled grouped disclosure

Text/date array hierarchies can use a stable `setExpanded` Formula to collapse or expand a semantic group through the application's targeted native command. The bridge supplies fresh backing-row and break-level coordinates, calls the controller once, and confirms the resulting group and native editor state before reporting completion. Idempotent requests do not call the controller. Scope, membership, readiness, generation and controller changes reject stale authority.

Rows and their disclosure triangles support VoiceOver activation. A receipt-backed English announcement reports the confirmed caption and expanded/collapsed state when stationary value notifications do not speak it. Capability removal permanently retires old triangle handles. Disclosure skips ancestor reveal, preserving scrolling in repeated nested forms and pending text in an unrelated resolved editor.

[The acceptance record](validation/grouped-disclosure-development.json) passes 904 live 4D checks, 37 whole-window comparisons with zero changed RGBA pixels, 37 pure host checks and nine fresh flat-grid speech cases with 135 checks. Read [configuration and gate reproduction](tests/GROUPED-DISCLOSURE.md). Complete break selection, reveal, editing, classic trees and real application hierarchy workflows remain pending. Upgrade the plugin, component and helpers together; this is a development build, with signed distribution separate.

# 0.23.0 development, read-only grouped arrays

Array listbox hierarchies can expose their text/date groups and disclosed leaves through the parent lifecycle area. Configure `kind: outline` and an existing hidden column of stable row keys. The adapter preserves native arrays, visible layout, handlers and selection. Group identity includes the exact typed caption value, parent and member keys. Changed membership retires old handles.

Selection state is unknown and omitted. Disclosure, selection, reveal, editing and header actions remain unavailable. Caption formats, protected captions and hidden rows fail closed. Classic trees and real application hierarchy workflows remain separate work.

Cold text values update AX immediately and coalesce a layout notification for one second so stationary VoiceOver can read fast arrivals. Weak references and identity checks discard stale notifications. Checkbox and popup arrivals retain their previous behavior.

The [development gate](validation/grouped-outlines-development.json) records both 4D modes, compiled VoiceOver, 26 zero-difference full-window comparisons and supporting outline/flat speech regressions. See [configuration, reproduction and limits](tests/GROUPED-OUTLINES.md). Upgrade plugin, component and helpers together; signed distribution remains pending.

# 0.22.0 classic list subforms, source and CI kit

A parent lifecycle area can now discover classic list subforms and expose every logical record as an accessible table. Named project and table input parents use the same installer. The repeated row form needs no new accessibility area, row method or field hook. Native layout, editors, key filters, selection and save handlers retain control of application behavior.

The installer also generates `Resources/AXB.FormMetadata.json` beside `Project`. Commit and ship this resource, and regenerate it after form-definition changes. Updating an existing area integration can add it with `--form-metadata`, keeping the application's existing installer options. Until that resource is present, an existing list subform appears as a disabled table with `listSubformDefinitionRequired`, replacing the earlier one-row child description. See [installation, configuration and limits](skills/4d-accessibility/references/LIST-SUBFORMS.md).

Stored scalar fields and a stored primary key provide automatic columns and row identity. A table without a declared primary key can use an existing unique text or integer field through central `keyProperty` configuration. Inspection uses a private read-only process and preserves the current record buffer and selection. Actions use verified native clicks and editors; they never assign or save fields directly. Unsupported row controls remain explicit diagnostics.

Confirmed grid-checkbox feedback now survives a follow-up reveal of the same cell while its changed value loads. Rejected requests, retired controls and unrelated actions still cancel success feedback. This uses the shared provider and adds no application hooks.

The [current acceptance gate](skills/4d-accessibility/references/STATUS.md#classic-list-subforms-in-0220) records scoped acceptance and unresolved layouts. Upgrade the plugin, component, helpers and generated resource together. The adapter requires native `listSubforms 1`. Signed distribution remains subject to the exact-download gate; source and ad hoc CI artifacts are identified separately.

# 0.21.1 compound-form focus

Generated nonblocking forms can have identically named parent/child editors. Version 0.21.1 fixes initial focus, intentional restart and child replacement through the existing form observer. Native editors, business handlers, timers and layout retain their behavior.

Most forms still need only the lifecycle area. Add a focus observer only when testing shows wrong or ambiguous editor focus, then complete the affected descendant branch. A parent-only call can make a same-named parent editor ambiguous. Unique native pointers continue to work without child observers. See the [decision and integration recipe](skills/4d-accessibility/references/INTEGRATION.md#repeated-controls-with-ambiguous-focus).

Upgrade the plugin, component and helpers together. [Candidate acceptance](validation/compound-form-focus-0.21.1.json) records the exercised layouts; hierarchy, classic list subforms and advanced embedded editors remain follow-up work. CI kits are development builds. Signed distribution follows acceptance of the exact signed download.

# 0.21.0

This release combines area-owned form integration with stable automation identifiers and broader native-control support. Install the native plugin, compiled component and host helpers from the same versioned macOS kit. The release workflow signs the packages and notarizes the ZIP and DMG. Publication requires live checks of those exact downloads.

## What changes

- Ordinary forms need one invisible lifecycle area. The installer preserves existing objects and methods; generated forms use a prepared copy. One optional central configuration supplies application knowledge such as row identity and loading readiness.
- Public identifiers now use readable paths such as `axb/CustomerSearch/SearchFld`. They repeat across form openings. Internal session UUIDs still reject actions against closed forms. Find the selected live window first and reacquire its elements; identifiers are not globally unique handles. Optional screen, control and column keys let an application preserve locators through renames.
- Native tabs, ordinary styled fields and flat classic current/named-selection grids use their existing UI, editors, validation and business handlers. Static tabs with repeated reference values receive distinct choice identifiers. Styled edits preserve formatting. Classic grids read through a private entity selection without changing the form's current record buffer.
- A changed column alias retires cached grid cells even if no column header was previously inspected. Public locator changes cannot leave an old cell usable.

## Validation and scope

Local candidate acceptance includes 628 tab checks, 164 classic-selection checks, 388 existing native-grid action checks, 116 styled-field checks and 121 AreaList checks. Four whole-window comparisons are pixel-identical. The native provider passes 276 checks. [Candidate evidence](validation/stable-identifiers-0.21.0.json) records actual run hashes and distinguishes the earlier tab matrix from final native corrections. Signed-download evidence is attached to the release after its acceptance gate passes.

The tested host is 4D 20.8 on macOS 26.7, with native Apple Silicon fixtures. The plugin and component contain both ARM and Intel code; this does not establish Intel hardware, Windows accessibility or remote-client delivery. Support is defined by the [family checklist](skills/4d-accessibility/references/FULL-FORMS.md). Hierarchical grids, list subforms and advanced embedded/custom editors remain separate work. AreaList supplementary-Unicode editing retains its documented vendor restriction.

See [installation and migration](skills/4d-accessibility/references/AREA-INTEGRATION.md), [stable identifier rules](skills/4d-accessibility/references/IDENTIFIERS.md) and [the integration skill](skills/4d-accessibility/SKILL.md). Earlier recordings demonstrate the workflows, but are not acceptance evidence for this version.

# 0.20.0 integration history

The new integration path adds an invisible, non-focusable plug-in area to each form. The area starts the existing accessibility adapters after ordinary initialization and releases its captured session when the form closes. Most ordinary forms need no bridge code in their form method. One optional `AXB_Configure` method supplies names, grid providers and other application-specific metadata.

The installer adds the area to page zero, resolves shared named bases, reports affected descendants, and protects existing methods and conflicting areas before writing anything. Generated forms use `AXB_AreaForm`, which returns a prepared copy without wrapping application events or changing form data. Root registration supports plain data, entities, class instances and shared objects. Existing manual lifecycle APIs remain available for integrations that need them.

This branch also fixes duplicate-named root/child text selection and ordinary button dispatch into nested modal loops. Actions still use native editors and existing handlers. An AX receipt acknowledges dispatch; the application must confirm its business result.

Database close/reopen now reinitializes the native bridge through 4D's plugin callbacks. Sessions from the closed database remain retired; newly opened forms get fresh identities. The regression fixture exercises the complete controls workflow after a real reopen in interpreted and compiled mode.

Version 0.20.0 introduced this integration path on main. Version 0.21.0 includes it in the matching release kit. The native plugin, component and helpers must be installed together. See [area integration](skills/4d-accessibility/references/AREA-INTEGRATION.md) for setup and migration. The supported control families and vendor restrictions are unchanged.

# 0.19.7 published release

4D Accessibility 0.19.7 is the initial release for integrating supported 4D forms with macOS accessibility. The plugin, compiled component, host helpers and agent skill ship together under the MIT license. Download the versioned macOS kit; the smaller `4d-accessibility.zip` contains only the component.

The ZIP and DMG are Developer ID signed and notarized by Apple. The DMG includes a stapled notarization ticket. Check `SHA256SUMS` before installation. Install both runtime packages and the matching host helpers, then restart 4D.

## Included behavior

- Ordinary fields, buttons, choices, dropdowns and supported adjustable controls expose names, values and actions through the standard accessibility tree.
- Native array, collection and entity-selection grids and AreaList Pro expose logical rows beyond the viewport. Supported editors preserve application validation, Undo/Redo and existing handlers. Stable keys and record scopes reject stale requests.
- Repeated and nested page subforms and JSON-generated forms use the same lifecycle, with documented ownership and replacement rules.
- Existing application alert and confirmation forms can use the ordinary-form adapter. Applications can route inaccessible built-in prompts through those forms without designing another dialog system.

This release includes the validated helper corrections made after 0.19.5: complete timed-search input, calculated AreaList values, complete editor commits during cell transitions, legacy Boolean hidden-row arrays, overlapping button layers and bounded confirmation after slow selection callbacks. They require no new application hooks beyond the documented configuration. The native VoiceOver distant-checkbox speech correction from 0.19.5 is retained.

## Scope and limits

The target is 4D 20.8 on macOS. The plugin contains Apple Silicon and Intel code; live checks cover native Apple Silicon fixtures and interpreted/compiled application workflows under Rosetta. This does not establish Intel hardware or Windows accessibility support. Client/server delivery has a separate validation gate.

This release is ready to prove out the documented form families in an application. It does not make every existing form accessible automatically. Tabs, hierarchy, classic table-backed subforms and advanced custom/vendor editors still need implementation or validation. Voice Control and Switch Control are unvalidated. Read the [support status](https://github.com/KyleKincer/4d-accessibility/blob/main/skills/4d-accessibility/references/STATUS.md) before choosing a workflow.

Standard 4D `CONFIRM` and `ALERT` remain inaccessible on the tested installation without an application-owned dialog path. AreaList supplementary-Unicode editing remains blocked before mutation because of a reproduced vendor defect. Ordinary 4D text editors are unaffected. Both limitations have small standalone reproductions in the repository.

The exact signed 0.19.7 download passes 39 compiled VoiceOver checks and 127 interpreted action checks in native ARM 4D 20.8 on macOS 26.7. Manifest checks, matching helpers, code signatures, the stapled ticket and Gatekeeper acceptance also pass. [Asset hashes and checks](https://github.com/KyleKincer/4d-accessibility/blob/main/validation/signed-release-0.19.7.json).

[Watch the recorded examples](https://github.com/KyleKincer/4d-accessibility/blob/main/DEMOS.md) for native grids and AreaList, with visible AX calls, VoiceOver captions and completion assertions. The videos use the signed 0.19.6 draft; this release preserves the same provider and helper behavior. `DEMO-SHA256SUMS` covers the videos separately from the installation kit. Signing establishes provenance; the recorded live checks establish the supported behavior.
