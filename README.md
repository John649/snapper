# Snapper

A small menu bar app for screenshots and screen recordings, made because macOS
stopped showing its corner preview. Everything stays on this Mac.

| Shortcut | What it does |
| --- | --- |
| ⌥⇧4 (Option + Shift + 4) | Capture an area. Space picks a window, Esc cancels. |
| ⌥⇧3 | Capture the whole screen the mouse is on. |
| ⌥⇧5 | Record: drag an area or choose Record Entire Screen, and pick MP4 or GIF. Press again to stop. |
| ⌥⇧6 | Past captures. |

Cmd + Shift + 3, 4 and 5 still belong to macOS and save to the Desktop as before.
Snapper notices those files and shows its preview for them too. That can be turned
off in the menu.

New captures are copied right away and saved in `~/Pictures/Snapper`. The preview
stays for 10 seconds, or as long as the mouse is on it. Drag it into another app,
click it to open it, or swipe it right to dismiss it.

Past captures lists that folder, macOS captures on the Desktop, and
`Desktop/Screen Captures`. It never moves or changes them. Deleting puts the file
in the Trash.

## Recordings

Select a recording in Past captures and open the Recording menu, or use the ⋯ button
on its preview:

- **Save as GIF, Save as MP4, Save Sound as MP3.** This makes a new file and leaves
  the original alone. GIFs have no sound, run at 15 frames a second and are at most
  960 pixels wide or high.
- **Frame by Frame.** ← and → move one frame, with Shift ten, and Space plays. It can
  copy or save the frame on screen, or copy 12 frames as one picture with their times.

ffmpeg makes these files. `build.sh` puts a copy of the one on this Mac inside the app.

## Permissions

- **Screen & System Audio Recording**, to take captures.
- **Desktop folder**, to list past screenshots and notice new ones.

## Build

`./build.sh` builds `build/Snapper.app` and runs the tests, which use made-up
files. To install, quit Snapper and copy the app to `~/Applications`.

To test real capturing with the app's own permission, run this and read
`report.txt` in the folder. It takes one screenshot and a 3 second recording, and tries the converter and the frame viewer.

    open -n ~/Applications/Snapper.app --args --self-check <folder>

## Remove

Turn off Open at Login in the menu, quit, and delete the app.
