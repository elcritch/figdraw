version = "0.55.1"
author = "Jaremy Creechley"
description = "UI Engine for Nim"
license = "MIT"
srcDir = "src"

# Dependencies
requires "nim >= 2.2.12"
requires "sigils >= 0.31.0"
requires "gh:elcritch/thetos >= 0.17.3"
requires "pixie >= 5.0.1"
requires "gh:elcritch/harfbuzzy >= 0.8.4 [runtime]"
requires "chroma >= 0.2.7"
requires "bumpy"
requires "stack_strings"
requires "chronicles >= 0.10.3"
requires "sdfy >= 0.8.5"
requires "nimsimd >= 1.2.5"
requires "variant"
requires "patty"
requires "supersnappy"
requires "opengl"
requires "vmath"

when defined(macosx):
  requires "gh:elcritch/metalx>= 0.4.4"
elif defined(ios):
  requires "gh:elcritch/metalx>= 0.4.4"
when defined(linux) or defined(bsd) or defined(windows):
  requires "https://github.com/treeform/vk14#183cf440d6460d97c6b35d6346079d9982f8cd57"

feature "cbor":
  requires "https://github.com/elcritch/cborious >= 0.7.2"
feature "harfbuzz":
  discard # Kept for compatibility with existing Atlas configurations.
feature "textBackendHarfbuzzy":
  discard
feature "textBackendHarfnimBidi":
  discard
feature "textBackendHarfnim":
  requires "gh:elcritch/harfbuzzy >= 0.8.4"
  requires "gh:nimbase/harfnim >= 0.4.0"
feature "textBackendUirelays":
  requires "gh:elcritch/uirelays#fix/native-font-lifetime"
feature "lottie":
  requires "jsony"
feature "pdf":
  requires "gh:nimbase/opendocs#62f298f6df7433d7122303f6900196c7e5147861"
feature "sdl2":
  requires "sdl2"
feature "windy":
  requires "windy"
feature "surfer":
  requires "surfer >= 0.2.5"
  requires "xkb#b4d50f4cccad1cd9e39d2f5a5e1fef2710edcc31"
  # TODO: Put this in surfer's manifest.
feature "siwin":
  # Upstream Siwin #72 added threaded frames and native resize coordination.
  # Siwin #73 loads Vulkan on Windows only when it is used.
  requires "gh:levovix0/siwin#7dbf2a1f1d76a1e7eab725f60c618b55a3067838"
feature "uirelays":
  requires "gh:elcritch/uirelays#fix/native-font-lifetime"
feature "vulkan":
  requires "https://github.com/treeform/vk14#183cf440d6460d97c6b35d6346079d9982f8cd57"
feature "metal":
  requires "gh:elcritch/metalx >= 0.4.4"
feature "sharedlib":
  requires "nim >= 2.4.2"
  requires "gh:elcritch/binny >= 0.14.1"
  requires "gh:nimbase/harfnim >= 0.4.0"

when defined(feature.figdraw.sharedlib):
  import std/os
  when fileExists("src/figdraw/build/tasks.nim"):
    import src/figdraw/build/tasks
  else:
    import figdraw/build/tasks

  task build_dynlib, "Stage native Nim dynlib artifacts in bin":
    buildAndStageNativeDynlib()

  task native_shared_example, "Stage the native dynlib and build the siwin example":
    buildAndStageNativeDynlib()
    runNativeNim(
      [
        "c", "-d:release", "--mm:arc", "-d:useMalloc", "--path:bin",
        "--out:examples/siwin_shared_native", "examples/siwin_shared_native.nim",
      ]
    )
