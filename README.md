# Float Prompter

Teleprompter for iPhone with a floating (Picture-in-Picture) window over the Camera app.

`index.html` is built from `src/src.html` with the mp4-muxer library (MIT) inlined.

## iPhone app (`ios/`)

Native SwiftUI app. The floating window is a Picture-in-Picture window fed by an
`AVSampleBufferDisplayLayer`, so it keeps scrolling while the Camera app is open.

Run it: open `ios/FloatPrompter.xcodeproj` in Xcode 26+, choose your Apple ID under
Signing & Capabilities → Team, connect the iPhone, press Run.
