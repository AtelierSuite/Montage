# The Mac shots, for capture-mac.sh and capture-mac-vm.sh to source.
# Every shot opens the Horizons sample; each says where the playhead stands,
# what it selects there and whether the window is dark.
typeset -A PROJECT_NAMES=(en Horizons ja ホライズン)
typeset -A STAGES=(
  01-editor "-ScreenshotTime 12 -ScreenshotSelect shape"
  02-layers "-ScreenshotTime 127 -ScreenshotSelect image -ScreenshotAppearance dark"
  03-export "-ScreenshotTime 250"
  04-mosaic "-ScreenshotTime 220 -ScreenshotSelect mosaic"
  05-audio "-ScreenshotTime 72.8 -ScreenshotSelect narration -ScreenshotAppearance dark"
)
SHOTS=(01-editor 02-layers 03-export 04-mosaic 05-audio)
