# Performance and activation

What the bridge costs an application, and how to control where it runs.

## Activation

A 4D process with the bridge starts **dormant**. Lifecycle areas do not start their forms' sessions, forms started by hand do not poll, and the providers for forms without an area and for 4D's own windows do not run. The form behaves as if it had no area.

The process becomes **active** when:
- VoiceOver runs, or Switch Control is on, when 4D starts or later;
- an accessibility client reads the contents of one of its windows: for example Voice Control, Full Keyboard Access, an automation tool or a test.

Window managers and other tools that read only window titles and frames do not wake it. Once active, a process stays active until 4D quits. A dormant form is published about 0.2 seconds after the first read of its window.

Each 4D client decides alone, so only the clients whose users run an assistive technology pay its cost. No application code is needed.

### Choosing the mode on a machine

The `Activation` setting in the `io.github.kylekincer.4d-accessibility` domain chooses the mode for every 4D on that Mac:

| Value | Meaning |
| --- | --- |
| `auto` (default) | Dormant until an assistive technology needs it, as above |
| `on` | Active from the start |
| `off` | Never active: the plugin installs none of its drawing hooks or observers and describes nothing, so the application runs as without the bridge |

```sh
defaults write io.github.kylekincer.4d-accessibility Activation -string off
defaults delete io.github.kylekincer.4d-accessibility Activation   # back to auto
```

A configuration profile can manage the same domain and key. The `AXB_ACTIVATION` environment variable overrides the setting for one 4D process, for tests and diagnosis. Restart 4D after changing the mode.

`AXB Status` ends with the 4D version, whether the plugin observes 4D's drawing, the action policy, and the mode and state: for example `4D 20.8; hooks not installed; actions all; light answers off; auto; dormant` or `4D 20.8; hooks installed; actions off; light answers on; auto; active; accessibility client`. `AXB Active` returns 1 when the process is active.

### Allowing actions

The `AllowActions` setting in the `io.github.kylekincer.4d-accessibility` domain controls whether accessibility clients may invoke actions (`AXPress`, `AXShowMenu`, `AXIncrement`, `AXDecrement`, `AXScrollToVisible`, custom actions) or write attribute values (`AXValue`, `AXFocused`, `AXSelected`, `AXSelectedRows`, text selection). Reading the accessibility tree and receiving `AXObserver` notifications remain enabled in every mode.

| Mode | Effect |
| --- | --- |
| `all` (default) | Every accessibility action and attribute write is allowed. Preserves full compatibility for assistive technologies and UI automation. |
| `assistive-only` | Actions and writes are allowed only while VoiceOver is running (`NSWorkspace.voiceOverEnabled` with a running `com.apple.VoiceOver` process) or Switch Control is enabled (`NSWorkspace.switchControlEnabled`). Other accessibility clients remain read-only. macOS does not expose public `NSWorkspace` signals for Voice Control or Full Keyboard Access; those require `all`. |
| `off` | Every accessibility action and attribute write is refused across bridge sessions, grids, generic forms, message dialogs, editors and progress windows. |

```sh
defaults write io.github.kylekincer.4d-accessibility AllowActions -string off
defaults write io.github.kylekincer.4d-accessibility AllowActions -string assistive-only
defaults delete io.github.kylekincer.4d-accessibility AllowActions   # back to all
```

A configuration profile can manage the same domain and key, and the `AXB_ALLOW_ACTIONS` environment variable overrides the setting for one 4D process. Restart 4D after changing the setting.

### Light answers while dormant

macOS lets any accessibility client ask an application two simple questions: which element is at a point, and which has the keyboard focus. A dormant process answers both itself, without waking the bridge. Automation tools and agents that only need to know what was clicked or typed into can use these answers in place of the full tree. They come from the layers 4D draws, the text it drew into them, the project's form definitions and 4D's own records of the form. They run no 4D code and ask 4D Server for nothing.

A client finds out through the `AXBLightAnswers` attribute of the application element, which reads no window:

| Value | Meaning |
| --- | --- |
| absent (an error) | Not supported, turned off, or the project's forms could not be read. Do not hit-test: it can wake the bridge |
| 0 | Supported, while the index of the project's forms loads. The first read starts it |
| 1 | Ready |
| 2 | The bridge is active, and answers in full instead |

The value can change while 4D runs, so read it before each question.

- **What an answer holds.** Role, identifier, label (`AXDescription`), help, placeholder, value and frame. Identifiers are the bridge's own: `axb/<form>/<subform>/<object>`, with automation keys for the form and the object where the definitions have them, and the subform's object name. A button nothing names still has its identifier. Forms with the same object names are told apart by where the objects are and by the column titles their lists draw. When two forms cannot be told apart, the form's segment is `form`. Then only what their definitions agree on is used. `AXEnabled` is present only where 4D's record says.
- **Tick boxes in lists.** A point on a list's tick box answers with the checkbox in the cell, `<list>/cell/<row>/<column>/checkbox`, as the bridge does: role `AXCheckBox`, named by its column, with the value 4D drew it with (0, 1, or 2 for mixed). When that is not certain there is no value. While a client observes the application, a value change is posted for a box that is ticked or cleared by mouse or keyboard in the list with the focus, or in the list the client last asked about. It is not posted when the row's text changes with it, as after a sort or when the tick fills in another cell, or when the row has no text: another row could be there now. 4D changes the box as the mouse button goes down, and its focus stays on the list itself.
- **Focus.** The focused element is the object 4D's own record names. Fields of the same name in two subforms are told apart by that record on 4D 20.8, and by where the caret is on other versions. When a subform has the focus but none of its fields is open, or nothing tells which field it is, there is no focused element.
- **Lists.** A point on a drawn row answers with its cell, `<list>/cell/<row>/<column>`, and the text drawn there. The row is its place in the list where that is known; otherwise the identifier is `<list>/visible/<row>/<column>`, with its place on screen. A list with row keys of its own always answers with `visible`. AreaList Pro areas and list subforms answer a point as a whole, except for the cell of a list subform that is open for typing.
- **Columns.** On 4D 20.8 a cell's column comes from 4D's own record of the list, so hidden, moved and resized columns are told apart. The titles 4D drew, and the lines between them, have to agree with it. On other versions the columns come from those lines alone, and only when they match the form's definition one for one and in width. Otherwise, and in a list with locked columns, a point on a row answers with the list and names no column. So does a point on a column that code added after the form opened. Within a point of the edge between two columns, two rows, or the titles and the first row, the list itself answers too, as 4D rounds the place of a click there; where the edges are measured from the picture, within three points.
- **Cells being edited.** While a list box cell is open for typing, it is the focused element, with its place in the list and the text in 4D's editor. Moving to another cell, and closing the cell, are focus changes. For a moment after it closes, the cell's element still answers with what was entered, as far as 4D shows that it took it. In a list subform too, the field open for typing in a row is the focused element: a cell `<list>/visible/<row>/<column>`, named by the title above its column, with the row's place in the list in `AXRowIndexRange`. The bridge names those rows by their records' keys when active, which a dormant process does not know. This is read only on 4D 20.8. A cell's value is left out when it is not known, as for a checkbox column; an empty value means a blank cell.
- **Passwords.** A field that draws a password's marks, is named for a password, or has the `%password` font in its definition, has the subrole `AXSecureTextField` and no value.
- **Cut-off text.** 4D draws only the part of a long value that fits. `AXBValueComplete` is 1 when a field's value is its whole text, as while it has the focus, and 0 when only the drawn part is known.
- **Messages.** In a standard alert, confirm or request window, the focused element is the Request field or the default button, and every control's help is the message.
- **Notifications.** While a client observes the application, changes of the focused element and of its value are posted, checked ten times a second. Text can be entered faster than that, as by a barcode scanner. So the focused element is also checked as Tab, Return, Enter or a click arrives, before 4D handles it, and up to three times in the 50 ms or so after. While 4D has not yet drawn a cell that closed, or a method changed what was entered, that can go on for about 0.2 seconds. A client is then told of the finished value first, and of the next focus after it. When 4D is slow to handle the keys, as with every core busy, the value can come without `AXBValueComplete`, or not at all. Take the value read as the field loses the focus, and treat it as possibly partial unless `AXBValueComplete` is 1 then. During typing, 1 means only that the value is all the text so far. In a list box on a selection, 4D goes on showing what was typed after a method changes the field, until it draws the row again, and that text is given as complete. Nothing about a key is kept, and other keys change nothing. Nothing is checked without an observer. [Fast entry acceptance](test_fast_entry_fixture.py).
- **Windows.** An answer is an element of the plugin's own and leads to no window. Over a title bar, an empty background or a closing window there is no answer. An element a client holds keeps its last facts after its window closes.

Reading a window's children still wakes the bridge, unless AppKit itself reads them to place a pop-up menu, and VoiceOver and Switch Control still start it, as before. For a second after a client wakes it, the two questions still get light answers. The full bridge's answers can include windows, so a client that must not receive one reads the attribute first.

The `LightAnswers` setting turns them off:

```sh
defaults write io.github.kylekincer.4d-accessibility LightAnswers -string off
defaults delete io.github.kylekincer.4d-accessibility LightAnswers   # back on
```

The `AXB_LIGHT_ANSWERS` environment variable overrides the setting for one process. Restart 4D after changing it. They are also off while `Activation` is `off`, and wherever the plugin does not observe 4D's drawing. The enabled state, a scrolled list's row numbers and the cell being edited are read only on 4D 20.8, the version they were checked on.

### Observing 4D's drawing

Forms without a bridge area, 4D's standard messages, editors and Progress windows, and list boxes without a grid entry are published from what 4D draws. The plugin observes the text 4D draws into its form-object layers, and the tab and pop-up cells AppKit draws for it. This depends on how 4D renders, which a new 4D version can change. So by default the plugin installs these observations only on 4D versions it was validated on: currently 4D 20, its LTS and R releases. It installs them when 4D loads it, even while dormant, because 4D builds each line of text once and draws it again from its cache: text built before the observation started could never be read. This is the dormant cost measured below. The `off` mode installs nothing.

The `Hooks` setting in the same domain overrides the version check: `on` observes on any 4D version, `off` never observes. The `AXB_HOOKS` environment variable overrides the setting for one process. Without the observations, forms with a bridge area are still published and operated, but forms without one, 4D's standard messages and editors, and list boxes without a grid entry are not.

```sh
defaults write io.github.kylekincer.4d-accessibility Hooks -string off
```

Lifecycle areas also follow `AXB_Configure`'s `enabled` per form, as before.

## Measurements

`measure_cost.py` builds one compiled project per variant and runs the same script in each. The project opens a small dialog five times and a large form three times. It then leaves the large form idle for 30 seconds, and scrolls its list box for 30 seconds. The large form has 600 buttons, a field and a 2,000-row list box. A one-tick timer records how long the form's process waits between ticks. Work on that process, such as polling, delays the next tick and so the user's next keystroke or click. CPU time and memory are read from outside.

4D 20.8, compiled, Apple Silicon, macOS 26, median of two runs. CPU is the share of one core.

| Variant | Idle CPU | Memory | Pauses over 100 ms in 30 s | Longest pause | Scrolling CPU | Large form opens in |
| --- | --- | --- | --- | --- | --- | --- |
| No bridge | 3.0% | 280 MB | 0 | 65 ms | 23% | 196 ms |
| 0.34.1, plugin only, no areas | 5.8% | 313 MB | 0 | 58 ms | 25% | 204 ms |
| 0.34.1, area in every form | 22.6% | 322 MB | 48 | 191 ms | 39% | 226 ms |
| 0.35.0, area in every form, dormant | 3.8% | 309 MB | 0 | 64 ms | 27% | 199 ms |
| 0.35.0, area in every form, active | 24.2% | 323 MB | 47 | 200 ms | 39% | 213 ms |
| 0.36.0, no bridge | 3.4% | 279 MB | 0 | 62 ms | 28% | 201 ms |
| 0.36.0, area in every form, dormant | 3.4% | 286 MB | 0 | 55 ms | 29% | 198 ms |
| 0.36.0, area in every form, active | 4.1% | 300 MB | 1 | 139 ms | 31% | 227 ms |
| 0.37.0, no bridge | 3.0% | 280 MB | 0 | 57 ms | 25% | 193 ms |
| 0.37.0, area in every form, dormant | 3.2% | 286 MB | 0 | 55 ms | 26% | 203 ms |
| 0.37.0, area in every form, active | 4.0% | 299 MB | 1 | 128 ms | 30% | 232 ms |

Dormant, a form with an area costs what the same form costs without the bridge. Two costs remain:
- about 7 MB, the loaded plugin and component and the text the plugin records. It was 30 MB until the plugin stopped keeping CoreText's framesetters and frames alive;
- 2–4 points of CPU while 4D redraws continuously, here a list box scrolling every tick. The plugin records the text 4D draws from load, so that a window open when an assistive technology arrives can be described: see [observing 4D's drawing](#observing-4ds-drawing).

Active, the bridge describes a form again only when what it shows can have changed: 4D draws one of its objects with a different image, or hides, shows or moves one; the user types, clicks or scrolls; a window gains or loses key status; the form changes page or loads a record; or an assistive technology acts or reads a grid's rows. Changes still under way, such as a list scrolling or a field being typed in, are described once they pause for a quarter second, and at least once a second while they continue.

It describes only the objects that changed and reuses the nodes of the rest. 4D draws every object of a form again after many changes, so the plugin compares each new image with the object's last one, by a hash of its pixels. Images over 256 KB, such as a scrolling list box's, count as changed without a comparison: hashing them on every frame would cost more than describing them. A list's drawn rows are read again once its redrawing pauses, like the form's description. A changed caption that keeps its place is described with only the controls it labels. A change that can alter other controls' nodes, such as a control appearing or a radio button changing, still describes the form whole.

4D finds a form object by searching the form for its name, so every property read costs more on a larger form: up to 20 µs on this one, and reading an object's coordinates or format always searches the whole form. A whole description's cost therefore grows with the square of the form's size. It reads only what can change: a button's visibility, title, coordinates and whether it is enabled. An object's type and variable, a button's pop-up menu setting until 4D reports that the button changed, and the page's entry order are read once per form. On this form a whole description takes about 46 ms on the form's own process, against 80 ms in 0.36.0, and a description of a few changed objects about 8 ms in all. An action on a control discovers the form once, not twice.

Only the nodes that changed are passed to the plugin, which rebuilds the whole tree from the one it holds and validates it as if it had been sent whole. When the tree comes out unchanged, as it often does while a list without a grid entry scrolls, only its revision is passed. A changed title sends one node, where 0.36.0 sent every node: about 215 KB on this form.

Before, every form was described whole every 0.1–1 second whether or not it changed, which cost 24% of a core and paused the form 47 times in 30 seconds. Now an unchanged form is checked again every 30 seconds, as a backstop for a change no signal reports. The check reads about 60 objects on each of the next pulses and compares them with what was published: on this form, 11 steps of 2–11 ms, where 0.36.0 described the form whole at once. It describes the form whole only if an object changed in a way that can alter other controls' nodes. Active, the form costs 4.0% of a core, against 3.0% with no bridge, with one pause over 100 ms in 30 seconds: the first description when an accessibility client first reads the window. The form's own one-tick timer, which redraws nothing, triggers no description. While a list box scrolls every tick, the form costs 30% of a core against 25% with no bridge, with the same single pause. In a large customer form, about 650 described elements, one whole description took about 280 ms under Rosetta.

Without the plugin's observation of 4D's drawing, code that runs without redrawing anything counts as a change, at most once a second, and an unchanged form is described every 5 seconds. A form whose controls change without any of these signals can shorten the interval: see `idleRefresh` in the [integration guide](skills/4d-accessibility/references/INTEGRATION.md).

Building the plugin with `-O2` instead of `-O1` changed none of these figures beyond run-to-run noise: the time goes to 4D running the form's description, not to the plugin.

The small dialog opens in 40–80 ms in every variant, with no pattern between them.

Records: [0.34.1](validation/cost-0.34.1.json), [0.35.0](validation/cost-0.35.0-development.json), [refresh on change](validation/cost-refresh-development.json), [changed objects only](validation/cost-incremental-development.json), [in place](validation/cost-in-place-development.json), [whole descriptions, the checked backstop and changed nodes](validation/cost-backstop-development.json), [memory](validation/memory-development.json); [activation acceptance](validation/activation-development.json); [drawing observation and first clicks](validation/hooks-policy-development.json).

### 0.42 active grids

0.42.0 exposes every unconfigured list box of up to 2,000 rows as a full grid. On this form, once a client read the window, 0.42.0 described the 2,000-row list box row by row on every scroll. 0.42.1 keeps the full grid and describes it at a cost independent of its rows. The drop-in install is the plugin and compiled component with no host methods or areas. 4D 20.8 compiled, Apple Silicon, macOS 26, median of three runs unless noted; 0.41.0 and 0.42.0 from the previous measurement on the same kind of Mac.

| | Idle CPU | Scrolling CPU | Pauses over 100 ms (longest) | Memory scrolling | Window read whole (elements) |
| --- | --- | --- | --- | --- | --- |
| 0.41.0, area in every form | 3.7% | 30.8% | 1 (129 ms) | 295 MB | 0.3 s (857: no grid) |
| 0.42.0, drop-in (two runs) | 8.0% | 43.1% | 47 (244 ms) | 372 MB | 138 s (5,610) |
| 0.42.0, area in every form (one run) | 7.1% | 40.9% | 52 (194 ms) | 335 MB | 137 s (5,610) |
| 0.42.1, drop-in | 3.6% | 33.3% | 2 (105 ms) | 341 MB | 1.9 s (5,610); whole: 4.9 s (14,618) |
| 0.42.1, area in every form | 3.3% | 32.2% | 0 (87 ms) | 310 MB | whole: 4.8 s (14,618) |
| 0.42.1, drop-in, dormant | 2.9% | 29.0% | 0 (54 ms) | 283 MB | — |

The earlier harness stopped reading a subtree at 5,000 elements, so 0.42.0's 137 seconds read only part of the grid; 0.42.1 reads that part in 1.9 seconds, and the whole window, every row, cell and cell text of the 2,000-row grid, in 4.9. Active, an attribute read takes 0.07 ms, AXPress on a button 2 ms, and an off-screen cell shows its value 0.2–0.5 s after it is first asked for. `measure_cost.py --check` judges each release against `performance-budget.json`; [the receipt](validation/performance-receipt.json) records the runs for the released source.

### Lists on 4D Server's records

A list box on the current or a named selection takes its rows from the database, so describing it can cost the server work. Before 0.44.0 every description of its form read the list again, and the reads kept themselves going: each started a process, 4D made a hidden window for it and redrew parts of its own interface, the plugin counted that drawing as a change to the form, and the form was described again.

The last read is now kept while the rows, their order, the highlight set and the list box's drawing are unchanged. An idle list of 500 records on a local 4D Server, over three minutes on a remote client, 4D 20.8 compiled, Apple Silicon, macOS 26, median of three runs:

| | List reads | Requests to 4D Server |
| --- | --- | --- |
| Dormant, either version | 0 | 0 |
| 0.43.0, active | 465 | 2,492 |
| 0.44.0's change, active, before it was combined with the others | 0 | 53 |

The remaining requests all belong to the check of an unchanged form every 30 seconds, which is how an edit saved by another client is found when no accessibility client asks for the value. Each check makes 8 or 9:

- four compare the highlight set with the one last read: its difference, two counts, and clearing the result;
- one fetches the rows on screen again;
- three or four are 4D's own. It sends one whenever the client's process handles an event, even one that runs no command, and one more on most checks whose purpose is not known.

The number does not grow with the list: a check compares sets on the server and fetches only the rows on screen. Five to seven checks can fall within three minutes, so the budget limits each check to nine requests and allows none between checks.

Nothing between the checks asks the server for anything. A client that reads values makes more requests: each value more than half a second old is fetched again. See [classic selections](skills/4d-accessibility/references/GRIDS.md#use-a-classic-current-or-named-selection) for when a list is read again.

## Reproduce

```sh
python3 measure_cost.py --server /path/to/4D\ Server.app --variant none --variant plugin --variant area --repeat 2
python3 measure_cost.py --server /path/to/4D\ Server.app --variant plugin --variant area --wake
python3 test_activation_fixture.py --server /path/to/4D\ Server.app --voiceover
```

`--variant dropin` installs only the plugin and compiled component, as a drop-in host does. `--check` runs every mode in `performance-budget.json` three times and fails when a median is over its limit; with `--receipt` it records the result for the release gate (see [releases](RELEASING.md#performance-gate)). With `--wake`, the client reads the window until it settles and then times attribute reads, AXPress and an off-screen grid cell.

`--wake` reads each window with an accessibility client first, as VoiceOver does when it enters a window. `--intel` runs 4D under Rosetta. The activation test checks that reading only a window's title and frame leaves the process dormant, that reading its contents or starting VoiceOver wakes it, and the `on` and `off` modes.
