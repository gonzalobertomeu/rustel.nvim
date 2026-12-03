# Records docs/demo.gif with VHS (https://github.com/charmbracelet/vhs).
# From the repo root:  vhs docs/demo/demo.tape
# Needs nvim, rustel and the JetBrainsMono Nerd Font. Audio is silent; the GIF shows the editor side.

Output docs/demo.gif

Require nvim

Set Shell "bash"
Set FontFamily "JetBrainsMono Nerd Font"
Set FontSize 20
Set Width 1400
Set Height 400
Set Padding 18
Set Framerate 24
Set TypingSpeed 40ms
Set Theme "TokyoNight"
Set WindowBar Colorful

Hide
Type `export PATH="$HOME/.rustel/bin:$PATH" DEMO="$PWD/docs/demo"; cd "$(mktemp -d)" && cp "$DEMO/song.strudel" . && clear && nvim -u "$DEMO/init.lua" song.strudel`
Enter
Sleep 2s
Show
Sleep 1.5s

# Play (<leader>me, same as <C-CR>) and watch the tokens flash
Type " me"
Sleep 4.5s

# Add a bass line and hot-reload it: the music never stops
Type "Go"
Type `bass:  note("<c2 ab1 f1 g1>").s("sawtooth").lpf(800)`
Escape
Type " me"
Sleep 4s

# Mute the drums lane, then bring it back
Type "3G"
Sleep 300ms
Type " mm"
Sleep 3s
Type " mm"
Sleep 1.5s

# Tempo up, live
Type ":RustelTempo +12"
Sleep 400ms
Enter
Sleep 3s

# A typo is rejected: the previous score keeps playing and the error shows up in place
Type "5G0fl"
Type "ix"
Escape
Type " me"
Sleep 4s

# Undo and re-evaluate: back to normal
Type "u"
Type " me"
Sleep 3.5s

Hide
Type ":qa!"
Enter
Sleep 1s
