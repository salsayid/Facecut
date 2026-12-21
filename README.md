# Facecut

Turn a separate facecam recording into a transparent MOV with its original audio. Drop the result above your gameplay in CapCut and position it in the corner.

Facecut runs locally on an Apple silicon Mac. It uses the person segmentation model built into macOS. No account, model download, server or upload is required.

![Example of a presenter wearing headphones layered over gameplay in the lower left](docs/gameplay.png)

*The intended look after compositing in an editor. This supplied reference screenshot is not an export from Facecut.*

## Set up on a Mac

You need macOS 14 or newer, an M-series Mac, and recent Apple Command Line Tools with Swift 5.9 or newer. To install the tools, open Terminal and run `xcode-select --install`. Wait for installation to finish. Skip that step if you already have the tools.

Run these commands in Terminal from the folder where you keep projects.

```sh
git clone https://github.com/salsayid/Facecut.git
cd Facecut
./build.sh --run
```

The script builds and locally signs `.build/Facecut.app`. To keep it in Applications, run `open -R .build/Facecut.app` and drag the selected app into Applications. You can then double-click it like any other local app. The build does not require Homebrew, Python, FFmpeg or a paid Apple developer account.

## Make a facecam overlay

1. Drop your camera MOV or MP4 into Facecut, or press **⌘O**. Use the original camera file. A recording that already contains gameplay can cause the model to keep game characters.
2. Scrub to a frame where you move your head or hands. Switch between **Original**, **Transparent**, **Black** and **White** to check the outline. These backgrounds only affect the preview.
3. Start with **Fine edges** and **ProRes 4444**. Choose **5s Sample** to export the first five seconds, or the full clip if shorter.
4. In CapCut Desktop, import your gameplay and the sample. Put gameplay on the main track and the sample on the track above. Check that gameplay shows through around your hair and headphones. A standalone player may show black in transparent areas.
5. Choose **Back to Export**, then **Export** (⌘E). Pick a new filename on a drive with enough free space. Use **Show in Finder** to locate the result.
6. Replace the sample with the full MOV, sync the audio, and scale and position the facecam. Mute duplicate microphone audio if your gameplay track also contains your voice. The cutout is already applied. Leave CapCut’s Remove BG off.

## Pick an export format

| Format | When to use it | Tradeoff |
| --- | --- | --- |
| ProRes 4444 (default) | Editing and compositing | Larger MOV, high-quality alpha |
| HEVC with alpha | Space is tight | Smaller MOV, some editors ignore its alpha channel |

**Check your exact editor version with a sample first.** If you see a solid rectangle over gameplay, test the other codec. Avoid converting the result to ordinary H.264 MP4 before layering it. That conversion loses the alpha channel.

**Fine edges** uses Vision’s accurate mask refinement. **Faster** uses the balanced model. The preview shows a single frame. Export uses one uninterrupted Vision sequence so the model can use earlier frames. Motion blur, backlighting, wispy hair and detached objects such as a boom mic can produce imperfect edges. Facecut keeps people it detects, with no individual subject selector.

## Large recordings

Facecut reads from the source path, processes frames as the encoder has capacity and writes to the chosen drive. It does not import the full file into memory or create a folder of extracted frames. It preserves source video timestamps, applies standard camera rotation and copies compatible audio tracks without re-encoding. The original file stays untouched.

There is no built-in input size limit. **Output space matters more than input size.** At 1080p and 30 fps, [Apple’s ProRes 4444 target rate](https://support.apple.com/en-us/guide/final-cut-pro/ver90ba496f/mac) works out to about 149 GB per hour before alpha and audio. At 4K and the same frame rate, budget roughly four times as much. Actual sizes vary with the scene. Use an external drive if needed.

- Facecut warns if the ProRes estimate exceeds available space and stops if free space drops below 500 MB. Keep the Mac plugged in, the lid open and the drive connected.
- **Cancel** removes the partial export. There is no resume after interruption. A forced quit may leave a hidden `.facecut-<UUID>.mov` beside the intended destination.
- Use a local copy of files stored in the cloud. Saving into a synced folder may cause your own sync service to upload the result.
- The supported path is a single camera video track in a macOS-decodable MOV or MP4, typically H.264 or HEVC with AAC audio. Output uses an 8-bit processing pipeline tagged Rec. 709. For predictable iPhone color, record SDR or convert HDR to SDR first. Dolby Vision metadata, captions, depth data and additional video angles are not preserved.

## How it works

Facecut follows the automatic person cutout workflow in [CapCut’s desktop guide](https://www.capcut.com/resource/cutout-effect-capcut). It uses [Apple Vision](https://developer.apple.com/documentation/vision/applying-matte-effects-to-people-in-images-and-video) to generate a soft mask, Core Image to composite against clear pixels, and AVFoundation to write a QuickTime movie with [alpha](https://developer.apple.com/videos/play/wwdc2019/506/). These system frameworks keep installation small and let the app work offline.

### Run the smoke test

Choose a short clip with a visible person, background and audio. Run from the project folder on a Mac with access to Vision and the video encoders.

```sh
mkdir -p .build
xcrun swiftc -swift-version 5 -target arm64-apple-macos14.0 \
  Sources/Media.swift Sources/Export.swift Tests/Smoke.swift -o .build/smoke
.build/smoke "/path/to/your/facecam.mov"
```

The test exports the whole clip to ProRes and up to five seconds to HEVC. It decodes them to check foreground and transparent pixels, dimensions, audio track count and duration. It also tests cancellation and overwrite protection. Temporary outputs are removed at exit.
