# The menu on a fresh machine. Recorded with VHS (https://github.com/charmbracelet/vhs) in a
# throwaway container: it installs ncdu and fzf for real.

Output demo.gif

Set Shell "bash"
Set FontSize 16
Set Width 1100
Set Height 600
Set Padding 20
Set Theme "Catppuccin Mocha"
Set TypingSpeed 60ms
Set Framerate 12

Type "./kickstart"
Sleep 400ms
Enter
Sleep 6s

Down@120ms 12
Sleep 600ms

Type "/"
Sleep 300ms
Type "fzf"
Sleep 600ms
Enter
Sleep 400ms
Space
Sleep 700ms
Escape
Sleep 500ms

Type "/"
Sleep 300ms
Type "ncdu"
Sleep 600ms
Enter
Sleep 400ms
Space
Sleep 700ms
Escape
Sleep 600ms

Enter
Sleep 1500ms
Enter
Sleep 2s
Enter
Sleep 9s
