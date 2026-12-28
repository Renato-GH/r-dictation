# Third-Party Notices

R-Dictation does not bundle or link any third-party libraries. It uses only Apple's system frameworks, which are part of macOS and the Xcode SDK and are not redistributed here.

## App icon

The app icon (`R_ASR-Dictation/Resources/Assets.xcassets/AppIcon.appiconset`) was made for this project, modeled and rendered in Blender. Blender itself is not included. The image contains no lettering, fonts, or third-party models or textures.

## Sounds

`dictation_start.wav` and `dictation_stop.wav` in `R_ASR-Dictation/Resources/Sounds/` are original to this project. They are synthesized by `scripts/generate-sounds.py` and covered by the project's [MIT license](LICENSE).

If a bundled sound cannot be loaded, the app plays a macOS system sound by name. No system sound files are included.

## Online services

The app can connect to APIs from StepFun, Z.AI, Microsoft, Google, OpenAI, DeepSeek and Inception. No SDK or other code from these providers is included. Your use of each service is subject to that provider's terms.
