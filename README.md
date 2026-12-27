<img src="docs/images/icon.png" width="96" height="96" alt="Runner DJ app icon">

# Runner DJ

**An iPhone AR game that makes your first runs fun: your body mixes the music, and the streets around you are the playlist.**

Most beginners quit running because it is boring and hard. Runner DJ gives them a reason to go a little further: there is always another arch down the road, and it changes what you hear.

<p>
  <img src="docs/images/home.jpg" height="400" alt="Start screen: streets by a lake coloured by genre, genre buttons and the Run button">
  <img src="docs/images/run-arch.jpg" height="400" alt="Running along a lake towards a pink arch 22 metres away, with the map below">
  <img src="docs/images/run-switch.jpg" height="400" alt="A green arch 17 metres away where the street changes from Hyperpop to Garage">
  <img src="docs/images/finish.jpg" height="400" alt="Finish screen: the route coloured by genre, the pace as bars and a button to play the track of the run">
</p>

*Screenshots from the simulator. It has no camera, so the park above the map is drawn; on an iPhone you see the real road there:*

<img src="docs/images/arches.jpg" height="400" alt="Two orange arches standing across a park road, the nearer one 12 metres away">

*Design render of the arches on a photo of a road.*

## What it does

- **Your pace is the mixer.** Stand still and you hear a soft pad. Walk and a light beat comes in. Jog and the drums join. Run and the whole band plays.
- **Streets have genres.** Roads around you are split into coloured zones: Funk, Hyperpop, Industrial, Orchestral and Garage. You pick which ones you want before the run.
- **Arches change the music.** Run through an arch of another colour and the track builds up, drops and switches genre. An arch in the colour of your street starts a solo. White arches with a "?" are a surprise.
- **AR on real roads.** Raise the phone and the arches stand on the road ahead. Lower it and you get the map. Keep it in your pocket and the game still works by GPS and sound.
- **Holograms hide memes.** Closed holograms stand by the road. Samantha notices something glowing on your left or right; point the camera at it and it opens.
- **Samantha runs with you.** A voice companion tells you what is ahead and jokes a little. After a couple of minutes of running she asks a question and listens to how easily you answer: the "talk test", a simple way to tell whether you are going too hard.
- **Your run becomes a track.** At the finish you see your pace as coloured bars and can play back the music you made, while a runner on the map follows it.

It is made for beginners and 20-30 minute runs. Walking is never punished: the music just gets lighter.

## Try it

### On your iPhone with TestFlight

**https://testflight.apple.com/join/PTf792Wu**

The public beta is open. Install Apple's TestFlight app first, then open the link on your iPhone (iOS 18 or later).

1. Go outside with headphones on. Allow location, camera and motion.
2. Do the short intro, or skip it.
3. Pick your genres and press Run.
4. Walk first, then run: the beat fills up and the bottom panel takes the colour of the genre.
5. Follow the arrow to the next arch and run through it.

**Trying it indoors?** During a run, press and hold the timer. Buttons for Stand, Walk, Jog and Run appear, and the music reacts as if you were moving.

### Build from source

You need a Mac with Xcode, an iPhone with iOS 18 or later, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
git clone https://github.com/mlnchk/longevity-hackaton.git
cd longevity-hackaton/ios
xcodegen
open Trek.xcodeproj
```

Then in Xcode:

1. Open the Trek target, Signing & Capabilities, and choose your Team. A free Apple ID works. If the bundle identifier is taken, add a few letters to it.
2. Connect your iPhone, turn on Developer Mode in its settings, select it at the top of Xcode and press Run.

"Trek" is the working name used in the code.

**No iPhone?** Choose a simulator and add the launch arguments `-demo YES -sound YES -onboarding NO` in Product > Scheme > Edit Scheme. A virtual runner goes around the lakes of the Chiang Mai University campus. The simulator has no camera, so the road is drawn.

### Run the tests

The game rules live in a Swift package with no UI, so they run on a Mac:

```sh
cd ios/Core
swift test
```

## How it works

| Part | What it does |
|---|---|
| `ios/Core` | The rules, without UI or sensors: reads roads from OpenStreetMap, splits them into genre zones, places arches, tracks the runner, detects steps and pace, arranges the music, decides what Samantha says |
| `ios/App` | The app: SwiftUI screens, ARKit and RealityKit for the camera, the map, sensors and audio |
| `tools/stems` | Prepares music clips: splits them into drums, bass and melody |
| `tools/render-run` | Renders the music of a simulated run to a file, to listen without a phone |
| `app` | The first web prototype, no longer developed |

- **Music** is not a playlist. Every clip is split into layers, and the app combines layers of the same tempo and key while you run.
- **Pace** comes from the accelerometer, with the phone's pedometer and GPS as backup.
- **Privacy.** Camera pictures and microphone sound are processed on the phone. They are not saved or sent. The app keeps your last three runs (music, route and motion data) only on the phone. To load roads, the app asks OpenStreetMap servers for the area around you.

More detail, in Russian: [game rules and code structure](docs/README.ru.md), [research](docs/research.md).

## Status

This is a hackathon prototype, built in December 2026. It has been tried on short outdoor runs, not yet with a group of beginners, so we do not claim any health effect.

## Credits

- Map data © [OpenStreetMap](https://www.openstreetmap.org/copyright) contributors, ODbL.
- Music clips were generated with AI and split into layers with SCNet.
- Road photo in the design render: [Walking path at Lumphini Park](https://commons.wikimedia.org/wiki/File:Walking_path_at_Lumphini_Park.jpg) by Thanapas.som, [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). We added the arches; the edited picture is under the same licence.
