# Contour

macOS menu-bar utility. Splits system audio into two independently processed
paths on one multi-channel interface: speakers on outputs 1/2, headphones on
outputs 3/4, each with its own EQ and AU plugin chain. Menu bar toggle:
Speakers / Headphones / Both.

Solves one problem: switching between speakers and headphones currently means
changing the system output device *and* turning a hardware volume knob.
Per-chain output gain, set once, removes the knob.

Personal tool, source-only distribution. Not a product.

---

## Build

No Xcode project. SwiftPM builds the executable; the Makefile assembles and
signs the `.app`.

```
make build     # swift build only
make bundle    # assemble build/Contour.app
make sign      # codesign with identity "Contour Dev"
make run       # sign + relaunch
make install   # sign, copy to /Applications, relaunch from there
make icon      # regenerate Resources/AppIcon.icns from scripts/make-icon.swift
make verify    # print signing authority + embedded entitlements
make version   # current version, and what `make release` would cut
make release   # bump Info.plist, commit, tag vX.Y.Z (BUMP=major|minor|patch|X.Y.Z)
make clean
```

Override with `make IDENTITY="..."` or `make CONFIG=debug`.

**The macOS 27 SDK does not build this with Command Line Tools alone.** It makes
`@State` a macro, and CLT 27 ships no `SwiftUIMacros` plugin: `plugin for module
'SwiftUIMacros' not found`. The Makefile therefore pins the 26 SDK when it is
installed, and falls back to the default when it is not. Override with
`make SDKROOT=...`.

Running `swift` directly skips the Makefile, so it needs the same SDK. `swift test`
also needs the testing macros pointed at. Without that a recompile fails on
`TestingMacros`, and the run *after* that failure reports a pass from stale build
state, so a green result without the flag proves nothing:

```
export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
swift test -Xswiftc -plugin-path -Xswiftc \
  /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

SwiftPM emits a bare Mach-O. SwiftUI needs a real bundle structure
(`Contents/MacOS`, `Contents/Info.plist`) — hence bundle assembly in the
Makefile. This is not a workaround to be replaced with an Xcode project.

---

## Settled decisions — do not relitigate

| Decision | Reason |
|---|---|
| Bundle ID `com.nahak.contour` is **permanent** | macOS keys the audio-capture TCC grant to bundle ID + signing identity. Changing either resets the grant. |
| Signing identity `Contour Dev`, self-signed, committed to the build | Same reason. Ad-hoc signing re-prompts for permission on every rebuild. Each person building the repo makes their own cert in Keychain Access. |
| `com.apple.security.cs.disable-library-validation: true` | Required to host third-party AU plugins under the hardened runtime. |
| `com.apple.security.device.audio-input: true` + `NSMicrophoneUsageDescription` | **Both** are mandatory, even for Backend B. See "Microphone TCC" below. |
| `app-sandbox: false` | Sandbox blocks the aggregate-device and tap work outright. |
| Menu-bar only — `LSUIElement: true`, `MenuBarExtra` + `.menuBarExtraStyle(.window)` | No dock icon, no main window. |
| **Do not use `AVAudioEngine`** | With the tap backend it silently fails: `kAudioOutputUnitProperty_CurrentDevice` returns `noErr` and the engine keeps reading the default input anyway. Use one `AudioDeviceCreateIOProcIDWithBlock` on the aggregate. |
| EQ built in-house, not `AUNBandEQ` | Its generic parameter-list UI cannot do grab-a-handle-and-drag, which is the point. ~200 lines of DSP costs less RAM too. |
| No cross-chain latency compensation | Comb filtering needs one listener hearing both chains. Two people on two headphone pairs each hear only their own. Dropped permanently, not deferred. |
| Inactive chains are torn down, not bypassed | Plugins deallocated, RAM returned. |
| Presets are a **single shared library**, not per chain | Departs from the spec. A pair of headphones arrives on chain B through the interface's 3/4 pair, or on chain A as a stereo-only Bluetooth device. Per-chain lists would hide a headphone curve from half the ways you can plug those headphones in. |
| Plugins referenced by *any preset of an active chain* stay instantiated but bypassed | Makes preset switching the click-free fast path. `Unload unused plugins` action exists for when RAM matters more. |
| Shelf Q is limited to 1/√2 in the UI, not in the design | Above it an RBJ shelf resonates: a "+6 dB" shelf at Q=18 swings +25/−19 dB. Correct filter behaviour, almost never wanted. Imports keep any Q they carry. |
| Launch at login and crash restart are one bundled LaunchAgent | `KeepAlive { SuccessfulExit = false }` gives both. Quitting from the menu stays quit. |
| No installer, notarization, DMG, auto-update, App Store | Repo is the distribution channel. |
| BlackHole stays unbundled | Link the official installer from the README. Also avoids interacting with its GPL-3.0. MIT for this repo. |

### Non-goals (v1)

Per-app processing. Output device picker. Spectrum analyser. 31-band graphic
mode. More than two chains. First-run wizard, onboarding, crash reporting,
analytics, preferences migration.

---

## Architecture

### Two input backends, one interface

```swift
protocol AudioSource {
    var format: AVAudioFormat { get }
    func start(_ render: @escaping RenderBlock) throws
    func stop()
}
```

Everything downstream — chains, EQ, plugins, routing — is identical either way.

```
Backend A:  apps → [muted tap] → Contour → interface ch 1/2 + 3/4
Backend B:  apps → BlackHole   → Contour → interface ch 1/2 + 3/4
```

**Backend B — BlackHole (build first).** System output set to BlackHole 2ch.
One private aggregate device: BlackHole 2ch as input sub-device with drift
compensation on; the interface as output sub-device *and* clock master
(`kAudioAggregateDeviceMainSubDeviceKey`); `kAudioAggregateDeviceIsPrivateKey:
true`.

**Backend A — process tap (preferred, build last).** `CATapDescription` with
`initStereoGlobalTapButExcludeProcesses([own PID])` — excluding our own PID is
mandatory or the render feeds back into itself — `muteBehavior = .muted`,
`privateTap = true`. Aggregate with the interface as main sub-device and
`kAudioAggregateDeviceTapListKey` referencing the tap UUID. Needs macOS 14.2+
and the audio-capture TCC grant.

The spec called for `kAudioAggregateDeviceTapAutoStartKey: true`; it must be
**false** — see below.

Both end at the same place: one `AudioDeviceCreateIOProcIDWithBlock` on the
aggregate, 2 channels in, 4 out. One callback, one clock domain.

### Aggregate channel layout — measured, not assumed

Probed on an SSL 2+ (2 in / 4 out) + BlackHole 2ch, sub-device list
`[interface, capture]`:

```
full sub-device list order  = as supplied, interface first
input   4 ch, streams [2,2] → ch 0-1 SSL in,    ch 2-3 BlackHole   ← read here
output  6 ch, streams [4,2] → ch 0-3 SSL 1-4,   ch 4-5 BlackHole
```

Sub-devices are concatenated in list order, one `AudioBuffer` each, interleaved
within that buffer. `AggregateDevice.slot(logicalChannel:in:)` derives
(buffer, offset, stride) from the stream configuration — never hardcode indices,
the interface's own input count shifts the capture pair.

**The capture device's output channels are inside the aggregate**, and anything
written there loops straight back into its input. The IOProc silences *every*
output buffer before writing the destination pairs; do not "optimise" that
memset away.

Streams are verified 32-bit float at aggregate creation and creation fails
otherwise, so the render path can assume `Float`.

### The tap backend: what was measured before writing any of it

**A stuck system-wide mute cannot happen.** The spec calls that the worst
possible failure, and it is why this step was left last. Measured, with a tone
playing and a process holding a *running* muted global tap, killed with SIGKILL
and no teardown at all:

```
baseline              peak 0.6103
tap running + muted   peak 0.0000     the mute really does silence the original path
after kill -9         peak 0.6103     audio came back by itself
live taps             []              nothing leaked
```

**`kAudioAggregateDeviceTapAutoStartKey` must be 0.** This one cost the most.
With it set to 1 the tap runs itself and the client IOProc is *never called* —
measured at exactly 0 callbacks, against 375 in 4 s (93.75/s at 512 frames)
with it off. Nothing fails: `AudioHardwareCreateAggregateDevice`,
`AudioDeviceCreateIOProcIDWithBlock` and `AudioDeviceStart` all return `noErr`
and the device simply never calls back.

Worse, it is not even consistent. The first probe ran while the BlackHole
backend already had the interface open, and *every* variant got callbacks —
auto-start only starves the IOProc when nothing else is already running the
device. Reproducing it meant quitting the app first. Auto-start exists to hold
a tap open with no client; Contour is the client.

**A tap only mutes while it is running**, but "running" starts at *creation*,
not at `AudioDeviceStart`: `HALS_Client::AddMuter … muted by Contour` appears in
the `coreaudiod` log the moment `AudioHardwareCreateProcessTap` returns. So a
tap that is created but never rendered gives silence, not passthrough — which is
exactly what the auto-start bug produced.

**`CATapDescription` wants audio process objects, not Unix PIDs.** Passing
`getpid()` fails with `kAudioHardwareBadObjectError` ('!obj') and logs
"can't find specified process object", which reads like a permissions problem
and is not. Translate with `kAudioHardwarePropertyTranslatePIDToProcessObject`.

**Swift sees the refined ObjC names**: `CATapDescription(__stereoGlobalTapButExcludeProcesses:)`,
and the mute enum does not import — use `CATapMuteBehavior(rawValue: 1)` for
`CATapMuted`.

**The aggregate takes only the interface as a sub-device**, with the tap in
`kAudioAggregateDeviceTapListKey` and `kAudioAggregateDeviceTapAutoStartKey`.
No BlackHole anywhere. Input streams come back as `[interface inputs, tap]`, so
the tap is *not* buffer zero — derive its index rather than assuming, exactly as
for the BlackHole backend.

`kAudioHardwarePropertyTapList` enumerates live taps, which is the recovery path
if one ever is leaked.

**A stereo tap is a mixdown of the system output device's whole bus**, and it
costs exactly 6 dB on a 4-output interface. The mixdown averages the pairs that
fold into each side — `L = 0.5·(ch1 + ch3)` — and ordinary stereo content lives
only on 1/2, so half the sum is silence. BlackHole is 2 channels and never
showed it. Measured, 250 Hz at −6.02 dBFS, median block peak:

```
system output 2 ch (BlackHole)    -6.02 dBFS   unity
system output 4 ch (SSL 2+)      -12.04 dBFS   exactly 0.5
```

`TapSource.captureGain(systemOutputChannels:)` inverts it at the deinterleave,
ahead of the meters, so the Input reading means much the same thing on both
backends — without which the Tap/BlackHole A/B the switch exists for is
worthless. The divisor is the pair count, verified at 1 and 2 and **clamped to
2** rather than extrapolated: an 8-channel device might want 4, and guessing
upward means a sudden +12 dB into headphones. The compensation follows the
*system output* device, so a change of its channel count restarts the engine.

`headroomDB` holds it 1 dB below the exact inverse, so restoring the loss does
not put material mastered near 0 dBFS onto the converter's ceiling with the EQ
still to come. That is a preference, not a measurement, and it costs exactly
that much of the level match — applied only where there is a mixdown to undo,
since a 2-channel system output loses nothing and pulling it down would
attenuate a capture that was already unity.

**Measuring anything about the tap has two traps.** A player stays bound to
whatever device it opened, so the system output must be set *before* it starts
— two attempts here read `-inf` for BlackHole and made the tap look
level-accurate. And mean level is useless: a device's first buffers hold stale
memory far above full scale, and one such block moves an average by several dB.
Median over blocks is stable to a hundredth.

**Two aggregates cannot share a UID.** Creating a second one with
`com.nahak.contour.aggregate` while the first is alive fails with `'nope'`
(`kAudioHardwareIllegalOperationError`), so a backend switch must tear the old
one down before building the new one — which it does, since `start()` calls
`stop()` first.

### Excluding an app from the capture

A DAW that applies its own room calibration must not also go through Contour's
EQ — the two corrections in series are neither of them. The mechanism was
already there: `initStereoGlobalTapButExcludeProcesses` takes a list, and
Contour had only ever put its own PID in it.

Exclusion is exact in both directions — an excluded app is neither captured nor
muted. Measured, 250 Hz at -6.02 dBFS from a process playing to the 4-output
SSL 2+, median block peak:

```
excluded      0.0000   ( -inf dBFS)   not captured, and audible on the interface
not excluded  0.2500   (-12.04 dBFS)  captured, original path muted
```

The -12.04 is the documented 0.5 mixdown of a 4-channel system output, which is
what says the probe was measuring the real path rather than a mistake.

Persisted by **bundle ID**. Process objects and PIDs both change every launch,
and an exclusion has to survive a restart of Contour *and* of the app it
excludes. Resolution matches a bundle ID or any dotted extension of one, because
a browser does not play from the process carrying the app's bundle ID: Chrome
renders from `com.google.Chrome.helper`, and excluding "Google Chrome" has to
catch that too.

**A tap's exclusion list is fixed at creation**, so an app launched after the
tap was built is not in it and gets captured like anything else.
`kAudioHardwarePropertyProcessObjectList` is watched and the tap rebuilt when
the *resolved* set changes. Comparing resolved sets rather than acting on the
notification is the whole point: that property fires whenever any process
registers with the HAL, and rebuilding the engine each time would be constant.

Two consequences, both intended:

- An excluded app plays to whatever device and channel pair **it** is configured
  for, so Contour's destination switch does not move it. Ableton on outputs 1/2
  stays on 1/2 while Contour sends music to 3/4.
- On the BlackHole backend the list does nothing, and the row is hidden. There
  is no tap; an app bypasses Contour there by not being pointed at BlackHole.

This is not the per-app processing the non-goals rule out. There is still one
chain per output pair, and an app is either inside the capture or outside it.

### Hosting plugins: what cannot be worked around

Plugins are hosted **in-process** deliberately (§6) — out-of-process isolation
adds IPC jitter a realtime insert cannot absorb. The consequence is that a badly
behaved plugin is Contour's problem. Three mitigations are in place and each was
a real freeze, not a precaution:

- **Instantiation is hopped onto the main thread, with a 20 s timeout.**
  SoundID Reference deadlocks anywhere else: it holds an internal
  `recursive_mutex` while constructing and at the same moment schedules work
  onto the host's main run loop that wants that same mutex. On the main thread
  the second acquisition is re-entrant and passes straight through; on any other
  thread it is a cross-thread wait and both sides stop dead — the main thread
  inside `CFRunLoopDoSource0`, the loader inside `AUAudioUnitV2Bridge init`,
  both in `__psynch_mutexwait`. Measured, with no saved plugin state involved:

      main thread        instantiated in 0.21-0.26 s, every time
      background thread  deadlock, every time

  This inverts the earlier rule, which was to load entirely off the main actor
  so that a plugin blocking inside its own load could not freeze the app. For a
  saved chain holding this plugin that is precisely what froze it, on *every
  start*, with no way in to remove it. `allocateRenderResources` and the buffer
  allocation still run off the main actor; only the construction call is hopped.
  The timeout wraps instantiation alone, and a plugin blocking inside its own
  load still does not honour cancellation — it frees *us*, not it.
- **Editor windows are kept, never rebuilt.** Closing one used to drop it, so
  reopening asked the unit for a second `requestViewController` — which some
  plugins do not survive.
- **A chain whose plugins are all loaded is rebuilt synchronously.** Bypass and
  reorder need no instantiation, and routing them through the async path let a
  blocking plugin stall the rebuild, leaving the *previous* graph running. That
  presents as a bypass that does nothing.

**SoundID Reference cannot be isolated.** Measured: `isV3 = false`,
`isSandboxSafe = false`. macOS only truly isolates AUv3 app extensions; a v2
component accepts `.loadOutOfProcess` and is bridged in-process regardless, so
the option reports success while changing nothing. It also schedules heavy work
onto the host's main run loop — visible in a sample as
`CFRunLoopDoSource0 → SoundID Reference Plugin → _platform_memmove` on the main
thread. That work cannot be prevented from here, but it is survivable: what made
it fatal was constructing the unit off the main thread, which deadlocks against
it (above). Hosted correctly the plugin restores its 3.7 MB saved state and
joins the chain in 1.53 s. Using its own Systemwide driver instead of hosting
the plugin remains a legitimate answer.

### Microphone TCC — the trap that cost an afternoon

Reading BlackHole is reading an **input device**, and macOS gates every input
device behind the microphone grant. This applies to Backend B, not just the tap.

Three separate things are all required, and each fails differently:

1. `NSMicrophoneUsageDescription` in `Info.plist`.
2. `com.apple.security.device.audio-input` in the entitlements. Under the
   hardened runtime, without it tccd logs
   `service: kTCCServiceMicrophone requires entitlement
   com.apple.security.device.audio-input but it is missing` →
   `Policy disallows prompt` → **denied without ever prompting**, and the
   process is killed with `SIGTRAP` when it asks.
3. The user actually granting it. Contour is `LSUIElement`, so the prompt
   cannot take focus and may sit behind another window.

**Without the grant, Core Audio returns silence and `noErr`.** No error, no
failed IOProc, correct callback rate, correct buffer layout, all zeros. If input
peaks read exactly 0.0 while a command-line process reading the same device sees
audio, it is this — not the channel map.

Do not call the completion-handler form of `AVCaptureDevice.requestAccess` from
`AudioEngine`. Swift infers the closure as `@MainActor` because the type is,
TCC invokes it on an XPC queue, and `swift_task_isCurrentExecutorWithFlags`
traps the process. Use the `async` form.

**Diagnosing anything on the audio path:** a command-line probe run with
`swift file.swift` inherits Terminal's TCC grants, so probe-versus-app is the
fastest way to separate a permissions problem from a Core Audio one. Probes that
read a loopback device must still zero their output buffers — one that doesn't
reads back its own stale buffer and reports sustained peaks above 1.0 that look
exactly like a real signal.

### Measuring CPU — `ps` lies here

`ps -o pcpu` reported 15–45% for a process that `sample` showed almost entirely
idle. It misaccounts CoreAudio's realtime IOThread. Measure consumed CPU time
over a wall-clock interval instead:

```sh
P=$(pgrep -f 'Contour.app/Contents/MacOS' | head -1)
ps -o time= -p $P   # sample twice, N seconds apart, take the delta
```

Real figure with the popover closed is ~1.7% of one core.

### SwiftUI redraw scope

`@Observable` invalidates whichever view *reads* a property. Reading
`engine.levels` from `PopoverView` invalidates the entire popover on every meter
tick, re-evaluating the EQ `Canvas`, the pickers and three
`TextField(value:format:)` number formatters. Meters therefore live in their own
leaf views (`MeterRows.swift`) — keep them there.

Meter polling runs at 50 ms while a UI is watching and 500 ms otherwise, decided
by `AudioEngine.meterViewCount`. That is a *count*, not a flag, because both the
popover and the EQ window show meters and either alone must raise the rate — a
single `isPopoverVisible` flag left the window's meters stepping along at two
updates per second whenever the popover was closed.

### Naming a chain after its device

With two output pairs, "Speakers" and "Headphones" are roles the user assigned to
outputs 1/2 and 3/4; Contour cannot see what is plugged into either, so it does
not guess. With a single stereo device the chain *is* that device, and it is
named accordingly — calling a pair of AirPods "Speakers" is simply wrong.

Classification comes from `kAudioStreamPropertyTerminalType`, which is a real
device property rather than a string match: AirPods report `'hdph'`, while USB
devices report the USB audio class numbers (0x0301 speaker, 0x0302 headphones).
Name matching survives only as a fallback for devices reporting `0`, and to pick
a model-specific icon, which terminal type cannot tell you.

### Chain A belongs to the device

On an Apple Silicon laptop, plugging headphones into the jack adds a separate
device, `External Headphones` (`BuiltInHeadphoneOutputDevice`, terminal 0x302).
Unplugging removes it, leaving `MacBook Air Speakers` (0x301). With one chain
and one global settings record, the headphone EQ stayed on and played through
the speakers.

Two parts fix it, both in `AudioEngine.refreshEnvironment`:

- **Chain A is stored per device UID.** On a change of interface the outgoing
  device's chain and loaded preset go into `chainAByDevice`, and the incoming
  device gets its own back, unsaved edits included. A device seen for the first
  time starts flat at 0 dB. Plugin states are captured before the swap, and
  `sweepPluginStates` counts the stored chains as referenced. Chain A's undo
  history is cleared, since undoing would put the other device's settings onto
  this one. Presets stay one shared library; a device only remembers which state
  it last had. Chain B stays global, because it is a channel pair, not a device.
- **Arriving headphones are followed.** A newly appeared device of kind
  headphones becomes the pick, but only when the current interface is stereo. On
  a four-output interface the headphones have their own pair already.
  `preferredInterface` breaks ties among stereo devices by headphones, then
  built-in transport, so unplugging lands on the laptop speakers rather than a
  monitor's HDMI audio.

Every switch re-runs the startup gate, so each plug and unplug fades in. That is
intended.

### Testing

There is no Xcode on this machine, only Command Line Tools, so **XCTest is not
available**. Tests use swift-testing (`import Testing`, `@Test`, `#expect`),
which CLT does ship. `swift test` runs them.

### Startup gate — do not remove

A device's first buffers after starting can contain stale ring-buffer memory,
measured at magnitudes of **5 to 12 (+14 to +21 dBFS)**. Passed through to
headphones that is dangerous, not merely ugly.

It is **not deterministic** — it depends on what the device last held, so a
fixed-length mute is not reliably long enough. The gate instead holds the input
silent until it has read below +12 dBFS for three consecutive blocks (minimum
0.1 s), then fades in, with a 2 s hard timeout so a genuinely hot source still
plays. Applied to the input *before* the EQ, so those values cannot ring the
biquads either.

Runs on every start, which includes device changes and sample-rate rebuilds —
exactly when the burst was audible.

### The watchdog: why it is not `SMAppService`

Launch at login and crash restart are one launchd user agent written to
`~/Library/LaunchAgents` by `LaunchAgent.swift`. Three findings, each measured,
each of which broke an earlier attempt:

**`SMAppService` cannot work for a self-signed build.** launchd derives a
lightweight code requirement for a bundled agent and fails:

```
Service could not initialize: Unable to get updated LWCR for (…),
error 0x16 - Invalid argument
job state = spawn failed, last exit reason = OS_REASON_CODESIGNING
```

It retries every ten seconds forever. That machinery wants a trusted signature;
this project commits to a self-signed certificate with no Developer Program
(§8a). A plain agent predates LWCR and works — restart after `kill -9` measured
at about three seconds. Do not "modernise" this to `SMAppService`.

**A launchd label is single-use per login session.** Bootstrap a label, boot it
out, and it can never be bootstrapped again until logout: the command *reports
success* and the job silently never loads. `launchctl print` says the service
does not exist while Background Task Management still lists it as enabled.
`launchctl enable`, `launchctl kickstart`, and deleting and rewriting the plist
all fail to recover it.

So labels are **generational** — `com.nahak.contour.watchdog.N`. Each install
claims a fresh one and retires the previous. The happy path (job still loaded,
executable path unchanged) does nothing at all, because reinstalling means
booting out first, which is the one action that destroys the label.

**launchd bypasses LaunchServices.** It execs the binary directly, so opening
the app from Finder while the watchdog's copy runs starts a *second* instance —
two engines building two aggregate devices over the same hardware.
`applicationWillFinishLaunching` exits duplicates with status 0, so `KeepAlive`
treats it as a clean exit rather than a crash to recover from.

`killall Contour` (SIGTERM) does **not** trip the watchdog: the signal handler
runs `NSApp.terminate`, which exits zero. Measured during `make install`: the
old copy stayed down and the installed one repointed the agent at itself. Only
a real crash or `kill -9` brings it back, in ~3 s.

### AppKit will terminate this app if you let it

Adding a `Window` scene made AppKit treat Contour as a windowed app, so with no
window open macOS terminated it as idle — logged only as
`_kLSApplicationWouldBeTerminatedByTALKey=1`, no crash report, nothing in our
own log. For this app that means **all audio stops**, since nothing else drains
BlackHole.

Held off by `NSSupportsAutomaticTermination=false` and
`NSSupportsSuddenTermination=false` in `Info.plist`,
`applicationShouldTerminateAfterLastWindowClosed → false`, and
`disableAutomaticTermination` at launch. Do not remove any of them.

### Full screen needs two macOS 15 switches

An accessory app's SwiftUI windows get the *associated* window role: able to
join another app's full screen, never to take their own. The green button and
`toggleFullScreen` do nothing, silently. Measured on the EQ window:

```
default                                   associated + fullScreenNone   no
windowFullScreenBehavior(.enabled)        associated + fullScreenAux    no
windowManagerRole(.principal)             principal  + fullScreenNone   no
both                                      principal  + fullScreenPrimary yes
```

Setting `collectionBehavior` from AppKit does not stick; SwiftUI recomputes it.
`SceneBuilder` takes no `if #available`, so `ContourMain` picks between two App
types at launch, and on macOS 14 the window simply stays windowed.

### Shelf Q, and why the control stops at 1/√2

Measured, high shelf at 8 kHz asking for **+6 dB**:

```
   Q  | sweep max  sweep min
 0.71 |      6.0        0.0     ← monotonic
 1.00 |      6.4       -0.4
 2.00 |      8.9       -2.9
18.00 |     25.1      -19.1
```

`alpha = sin(ω₀)/(2Q)` is the RBJ cookbook shelf, and Q = 1/√2 is exactly where
his slope parameter S = 1 — steepest without overshoot. Ableton feels gentler
because EQ Eight reparameterises shelves by slope and never exposes this region.

`EQBandType.editableQRange` narrows the *control* for shelves only.
`EQBand.editableQRange` widens it again when a band already carries a higher Q,
so an AutoEq or Equalizer APO curve keeps its exact value. The design itself
still accepts the full range — AutoEq targets Equalizer APO, whose `LSC`/`HSC`
are these same RBJ shelves with this same Q convention, so changing the
parameterisation would silently mistranslate every imported curve.

### Swift traps that produced audible bugs

**`didSet` runs during `init`.** A property with a default value — including
any `Optional`, which is implicitly `nil` — is already initialised when the
`init` body runs, so assigning the persisted value there *is* a re-assignment
and fires the observer. Restoring settings therefore scheduled a restart before
the engine had started: the app started twice and faded in twice. `AudioEngine`
guards every observer with `isLoading`, cleared at the end of `init`.

**A `Picker`'s binding writes back on first layout.** That is not a user
choice. `interfaceUID` restarts only when the *resolved* device changes.

### Core Audio property listeners match the address exactly

`kAudioDevicePropertyNominalSampleRate` is **global scope**. Registering it
against `kAudioObjectPropertyScopeOutput` silently never fires — measured:

```
global-scope listener fired: 1x   output-scope listener fired: 0x
```

This is not cosmetic. EQ coefficients are computed for a specific sample rate,
so an undetected rate change detunes every band. A drift backstop in the meter
poll compares the aggregate's actual rate against the engine's and rebuilds if
they diverge, in case a notification is ever missed again.

### Master bypass is a crossfade, and the processing keeps running

Both chains fall back to the dry capture, mixed over one buffer (10.7 ms at 512
frames and 48 kHz) rather than switched — a hard switch clicks. The fade is
**linear, not equal-power**: the two sides are the same signal, one processed,
so they are correlated and an equal-power curve would bulge ~3 dB through the
middle, reading as a bump rather than a comparison.

The EQ and every plugin go on rendering while bypassed. That spends CPU doing
nothing audible, deliberately: a plugin holding reverb tails or adaptive state
is still where it was when the switch flips back, so the A/B is instant in both
directions instead of only one.

The dry copy is taken **after the input trim and before the processing list**,
and output gain applies to both sides. Same reasoning as `effectiveTrimDB`: a
bypass that is louder always wins, which is the one thing an A/B control must
not do.

Not persisted. Starting up bypassed, with the EQ and plugins visibly configured
and doing nothing, is a puzzle nobody needs.

### Chain activity on a stereo-only device

`isChainActive(_:)` is the single source of truth, read by both the audio thread
and the UI. On a stereo device chain A is always active whatever the destination
says — otherwise a destination of Headphones left over from a four-output
interface silences the app completely, and the destination picker is hidden on
such devices so there is no way back.

### Realtime rules

Inside the IOProc: no allocation, no locks, no ARC traffic on new objects, no
logging. Pre-allocate every buffer at setup. Parameter changes cross from the
UI thread via a triple buffer published with an atomic index.

The IOProc reaches its state through `Unmanaged...toOpaque()` captured in the
block, deinterleaves the capture pair into planar scratch, calls one stored
`RenderBlock` closure, then interleaves the chain outputs back. Known caveat:
calling a stored Swift closure emits lock-free retain/release — no allocation
and no lock, so not a realtime hazard, but when the real chain object lands in
step 3 replace `RenderBlock` with a `(context, @convention(c) fn)` pair so the
render path is genuinely zero-ARC.

Planar scratch is 8192 frames per channel, allocated once. Callbacks larger than
that output silence rather than overrun; nothing on macOS asks for more.

### Signal flow, per chain

```
input → input trim → [ordered processing list] → output gain → channel pair
```

The processing list holds the built-in EQ and any AU plugins as reorderable
items — drag the EQ above or below a plugin. Replaces any pre/post-EQ
distinction.

### EQ engine

Ten parametric bands: Ableton's EQ Eight plus two bells. Ten because AutoEq's
Equalizer APO export is a low shelf, eight peaks and a high shelf, and with
eight bands every pasted curve lost its last two filters.

Settings and presets saved with eight bands are normalised on decode
(`EQBand.normalized`, called from `EQSettings.init(from:)`): the two new bells go
in disabled ahead of the high shelf and cut. The kernel and curve cache are
sized from `EQBand.count`, so a record with any other count must never reach
them unnormalised.

- Types: Low/High Shelf, Bell, Low/High Cut, Notch. Freq 20 Hz–20 kHz
  (log-scaled), Gain ±15 dB, Q 0.1–18, per-band enable.
- Default layout: bands 1–2 cut/shelf, 3–8 bells (3–6 on), 9–10 shelf/cut.
- Disabled bands are **excluded from the cascade**, not run at unity.
- Cascade of biquads via `vDSP_biquadmD` — double precision, both channels in
  one call. ~0.3% of one core.
- RBJ cookbook coefficients in `Double`, **with Orfanidis correction above
  ~0.25 × sample rate**. Not academic: a narrow high-Q notch at 10–12 kHz comes
  out shifted and wrong under the plain bilinear transform at 44.1 kHz.
- Never swap coefficients discontinuously — ramp with
  `vDSP_biquadm_SetTargetsDouble` over ~20 ms.
- Optional adaptive Q: Q rises with |gain| so small moves stay broad.
- Recompute on sample-rate change.

**Amount** scales how much of the curve is applied, 0–150%, per chain, in
`EQSettings.amount`. It is a gain scale, not a dry/wet mix: the EQ is
minimum-phase, so mixing it with dry partially cancels near every band and a
half-wet cut turns into a lumpy shelf. `EQSettings.effectiveBands` multiplies
each bell and shelf gain; cuts and notches have no gain and stay at full
strength. Coefficients are recomputed only when it moves, so it costs nothing
per sample.

Everything that designs or measures the response reads `effectiveBands` — the
kernel, the curve, auto-trim, Match, export. The band editor and the curve's
handles read `bands`, which hold what was set, so while Amount is not 100% the
curve at full strength is drawn dashed for the handles to sit on.
`EQBand.designGainRange` widens the design's clamp to ±22.5 dB so 150% is not
clipped back to ±15. AutoEq import resets it to 100%, as it does Adapt. Q;
export writes the scaled curve, since that is what is heard.

**Range** confines the EQ to the frequencies between two lines dragged on the
curve, in `EQSettings.range` (`EQRange`). A three-way Linkwitz-Riley split
(`RangeCrossover` design, `RangeSplitter` realtime) wraps the EQ cascade inside
`ChainEQ`: low and high parts bypass it, the middle goes through it, the three
are summed. LR4 low-pass plus high-pass is exactly a 2nd-order allpass, so the
low part runs through that allpass and a flat EQ sums flat. Crossovers sit half
an octave *inside* each line, so the curve is mostly back to 0 dB at the line
rather than half-applied there; the lines stay at least two octaves apart, and
snap to their edge within a sixth of an octave. A hard edge is impossible with
any finite filter: a band's skirt always crosses the line, and the split only
fades it, over about an octave.

Bands outside the range stay on. The crossover already keeps the EQ off the
signal there, and dropping them made a dragged band jump out the moment it
crossed a line; kept, it fades out through the crossover, and whatever of its
skirt reaches inside the range is heard and drawn. Kernel, curve, auto-trim,
Match and export all read the same network. With the curve drawn ranged,
the composite is no longer a sum of dB: `EQCurveCache` keeps each band's complex
response and adds through the crossover, because the sum depends on phase.
Per-band colour fills stay unfaded. AutoEq export cannot express the fade and
says so. With both lines on their edges, or the EQ off, the splitter fades out
and then goes idle, costing nothing; a range in use costs about as much again
as the ten bands.

Each side switches on and off as a ~21 ms linear crossfade of signals, with its
filters already at their real settings. Line moves ramp the coefficients by
hand every 32 frames. Two vDSP findings forced that, both measured in
`RangeSplitterTests`:

- `vDSP_biquadm_SetTargetsDoubleD` on a **Double** setup does not ramp. It lands
  on the target at the next sample, whatever rate and threshold say. Switching
  the range at 200 Hz jumped by ~0.9. `EQKernel` uses the same call, so band
  edits and EQ on/off snap too, despite the ramp described below.
- `vDSP_biquadm_SetCoefficientsDoubleD` **clears the filter history**.
  Re-applying identical coefficients mid-signal jumped by 0.24 on a 0.5 sine.
  It is used only right after a deliberate reset.

Crossovers at or above `EQDesign.maximumNormalizedFrequency` count as off. At
16 or 24 kHz, the rates a headset drops to in call mode, a high line at 17 kHz
would otherwise build an unstable section with finite coefficients.

**Curve display:** cache each band's magnitude on a fixed ~256-point
log-frequency grid in dB; the composite is their sum because dB adds. Dragging
band 4 recomputes only band 4, then one `vDSP_vadd`. SwiftUI `Canvas`, 30 fps
cap while dragging, idle otherwise, computed on a background actor — never on
the audio thread. No spectrum analyser (it is the single most expensive thing
in Ableton's window).

**Band colours:** a palette toggle beside Adapt. Q switches between the single
accent colour and one colour per band, Pro-Q style: each enabled band's own
response filled to 0 dB under a neutral composite. Display-only, stored in
`UserDefaults` under `colorBands`, shared by popover and window. Costs drawing
only — the per-band rows already exist in `EQCurveCache` for the composite.

**Interaction:** drag handle = freq/gain; scroll or ⌥-drag = Q; click the
number = select band; double-click = toggle enabled; ⇧-drag = fine. Numeric
entry for Freq/Gain/Q on the selected band.

**Clipping:** one-click "set input trim to −(max boost)", computed from the
cached composite response.

**Text presets:** AutoEq `ParametricEQ.txt` import/export. Types `PK`, `LSC`,
`HSC`, `LP`, `HP`, `NO`. Unknown types warn, do not fail the import. Paste and
drag-and-drop.

**Search:** the magnifying glass beside the import button, in both the popover
and the window, finds a headphone in AutoEq's published curves and applies one
through the same `AutoEqTransfer.apply` as a paste. The field is focused on opening
and keeps the last search, under `autoEqSearchQuery` in `UserDefaults`, because the
usual next step is trying another measurement of the same headphone.

The source is the GitHub repo, not autoeq.app: `results/INDEX.md` lists 8,850
measurements and each has a `ParametricEQ.txt` beside it. It is MIT licensed and
plain files, while autoeq.app's backend is undocumented. The cost is that these
are precomputed curves, so no custom target or bass and treble settings.

The list is downloaded only when a search is first opened, then cached in
Application Support and refreshed after 7 days. A failed refresh keeps the cached
copy, and only a list that parsed replaces it, so an error page or a changed
format cannot destroy a working search. Curves are not cached: once applied they
live in the chain settings.

Index paths are used exactly as written. They are already escaped, apart from
`&`, `+` and `'`, and a second round of escaping misses the file. Search ignores
case, accents and punctuation, because `hd600` and `wh1000xm4` are how people type
these. That makes `AH-D600` contain `hd600`, so a match at the start of a word
ranks above one inside a word.

### AU hosting

- Enumerate with `AVAudioUnitComponentManager`, effects only. **Cache it** —
  the scan is slow.
- `AUAudioUnit.instantiate(with:options:)` **in-process** — out-of-process
  isolation adds IPC jitter a realtime insert cannot absorb.
- `allocateRenderResources()` and `maximumFramesToRender` off the realtime
  thread, before starting.
- Render via each unit's `renderBlock` into pre-allocated buffer lists.
- Plugin UI via `requestViewController`, in a separate `NSWindow` so the
  popover can close independently.
- Persist `fullStateForDocument` per plugin.
- Sum each unit's `latency`, display the per-chain total.

### Presets

A preset is a full snapshot of **one chain**: EQ bands, input trim, output
gain, the ordered processing list, each plugin's `fullStateForDocument`, every
enabled flag. Per-chain, so headphone presets are independent of speaker
presets.

Switching must not click, gap, or stall the audio thread:

- **Same plugin set** (the common case) — instantiate nothing. Push new
  parameters through the existing triple buffer, ramp bypass over ~20 ms.
- **Different plugin set** — instantiate and `allocateRenderResources()` on a
  background thread, build the complete new chain, swap one atomic pointer in
  the render block. Release the old chain on the background thread afterwards.

JSON in Application Support. Plugin state is opaque binary, so presets only
restore on a machine with the same plugins — personal configuration, not
shareable. The **shareable** artefact is the EQ curve alone as AutoEq
`ParametricEQ.txt`. Two separate concepts; keep them separate in the UI.

Per-chain preset menu, number-key hotkeys for the first slots, explicit
"unsaved changes" indicator.

### UI

`MenuBarExtra`, `.menuBarExtraStyle(.window)`, `SMAppService.mainApp.register()`
for launch at login. Popover top to bottom: destination segmented control
(Speakers / Headphones / Both); a tab per chain with preset menu, EQ curve,
processing list, output gain; footer with backend switch (Tap / BlackHole),
latency readout, master bypass. Menu bar icon shows the active destination.
Global hotkey for destination switching from day one.

Device adaptation: read the device's channel count. 4+ outputs → both chains
and a channel-pair dropdown. Stereo-only → one chain, hide the destination
switch.

---

## Edge cases

| Event | Handling |
|---|---|
| System output isn't BlackHole | Detect on launch and on change. Clear prompt with a one-click fix; never silently process nothing. |
| System volume not 100% on BlackHole backend | BlackHole exposes a software volume control, so the slider digitally attenuates before Contour sees the audio. Detect non-unity and warn. |
| Interface unplugged | Stop cleanly, error state, poll for return. |
| Sample rate change | Rebuild aggregate, recompute coefficients, reallocate plugin resources. |
| Sleep / wake | Tear down before sleep, rebuild after. |
| Contour not running, BlackHole backend | Silence — nothing drains the virtual device. Mitigate with launch-at-login + crash-restart watchdog. |
| Contour not running, tap backend | Audio returns to normal; the mute dies with the process. **Verify explicitly** — a stuck system-wide mute is the worst possible failure. Tear the tap down on `SIGTERM`. |
| Tap permission revoked | Detect on IOProc failure, deep-link to the Settings pane, fall back to BlackHole. |
| Microphone permission missing or revoked | Checked explicitly before starting, because Core Audio reports silence rather than an error. Popover offers the prompt, or deep-links to Privacy & Security once the answer is no longer `notDetermined`. |
| Plugin crashes | Takes the process down. The watchdog is not optional. |

---

## Build order

1. **BlackHole backend + passthrough.** Aggregate device, 4 channels out, dry
   to both pairs. Confirm stable across sleep/wake and sample-rate change.
2. **Chain routing.** Destination toggle, per-chain output gain. *At this point
   it already solves the original problem — ship steps 1–2 to yourself before
   starting 3.*
3. **Parametric EQ** (8 bands then, 10 now) on chain B — DSP first, then the curve view.
4. **Menu bar UI.**
5. **AU hosting**, both chains.
6. **Presets**, per chain, including the atomic chain swap.
7. **Tap backend**, same `AudioSource` interface, switchable at runtime — which
   also gives an honest level-matched A/B against BlackHole. The only step with
   genuine unknowns.
8. Text preset import/export, watchdog, channel-pair assignment, polish.

**Current state: v2.0.0 on `main` — build-order steps 1–7 all done.** Every
part of the spec's v1 is in, the tap backend included. Tags run
`v0.6.0` → `v0.8.0` → `v1.2.0` → `v2.0.0`; there is no v1.0.0, which was
discussed and never cut, and v1.1.0 was never committed as such.

Both backends are live and switchable at runtime from the popover's Capture
row. That row is hidden while on the tap, the only backend in daily use, and
shown on BlackHole (chosen or fallen back to) so there is a way back. The tap is the default where macOS supports it; if it fails to start,
the engine falls back to BlackHole and says why, without persisting the
downgrade — so fixing the permission and relaunching just works.

Version lives in `Resources/Info.plist` as `CFBundleShortVersionString` and is
shown beside the name in the popover. Tagged releases mark states worth
returning to; `v0.6.0` is the EQ-only app, complete and in daily use.

Versioning is `scripts/version.sh`, behind `make version` and `make release`.
The last `vX.Y.Z` tag is the source of truth; `make release` reads the commit
prefixes since it (`type!:` or `BREAKING CHANGE` → major, any `feat` → minor,
else patch), writes the new version into `Info.plist`, commits
`chore: version X.Y.Z` and tags it. It never pushes — `git push --follow-tags`.
The marketing version stays committed so a source download without `.git` still
reports it. The build number (`CFBundleVersion`, commit count) and
`ContourGitDescribe` (`git describe --dirty`) are stamped into the *bundled*
copy only, never the source plist; the popover's version tooltip shows both, so
a build past its tag or with uncommitted changes says so.

Working: private aggregate build/teardown, verified channel mapping, one IOProc
doing dry passthrough into both output pairs, microphone TCC handling,
device/sample-rate/sleep-wake listeners with coalesced restart, interface
auto-pick persisted in `UserDefaults` under `interfaceUID`, per-channel input
peak metering, popover showing status + warnings for "system output isn't
BlackHole" and "BlackHole volume below unity" with one-click fixes. Measured
66 MB RSS, 0.3% CPU at 44.1 kHz, verified end to end with signal on the meters.

Diagnostics: `log show --predicate 'subsystem == "com.nahak.contour"' --last 30s
--style compact`. Meter lines are `.notice` on purpose — `.debug` is not
persisted by default, and an absent `.debug` line looks identical to a dead
callback.

Also working: destination toggle (Speakers / Headphones / Both), per-chain
output gain and input trim, 10-band parametric EQ per chain with draggable curve
and Freq/Gain/Q knobs, presets (shared library, per-chain selection), peak-hold
meters with a never-falling maximum (an output's clears on any change to its
chain, deliberately not on a timer), a large resizable EQ window, launch at
login with crash restart, and device-aware chain naming.

Also: AU plugin hosting with a reorderable processing list, AutoEq text import
and export, undo/redo, loudness-matched EQ bypass.

And the process-tap backend, with the shared realtime machinery (channel
mapping, startup gate, metering) factored into `AggregateRenderer` so both
backends run identical code below the capture point, level-matched to within
the deliberate 1 dB of headroom.

Master bypass on the chain header or the **B** key, right-click on any band
number to mute it — in both the popover and the window, which is where that
gesture had been missing.

Per-app exclusion on the tap backend: the popover's **Excluded** row leaves
chosen apps out of the capture entirely, so a DAW reaches the interface with its
own calibration and nothing else.

Not there yet: a global hotkey, scroll-wheel-for-Q, 31-band mode, spectrum
analyser.

Measured with the popover closed: **1.7% of one core**, ~80 MB RSS.

Sleep/wake is wired but has never been exercised. Sample-rate change has been
verified live.

Source layout:

```
Sources/CContourAtomics/          one atomic integer for the triple buffer
Sources/ContourDSP/               pure DSP, no UI, no Core Audio — unit tested
  BiquadCoefficients.swift        normalised section + magnitude response
  EQBand.swift                    band model, defaults, EQSettings
  EQDesign.swift                  Orfanidis peaking + RBJ cookbook
  EQCurve.swift                   cached per-band dB grid, composite via vDSP
  EQRange.swift                   the two range lines, clamping and snapping
  RangeCrossover.swift            LR4 three-way split design + its response
  RangeSplitter.swift             realtime split around the EQ, idle when off
  EQKernel.swift                  vDSP_biquadmD cascade, ramped targets
  AutoEqCatalog.swift             AutoEq's index: parsing, curve URLs, search
Sources/Contour/
  ContourApp.swift                @main + AppDelegate (starts/stops the engine)
  Model/Chain.swift               Destination, ChainParameters, ChainSettings
  Model/AutoEqLibrary.swift       downloads and caches AutoEq's index
  UI/AutoEqSearchButton.swift     search panel, shared by popover and window
  UI/PopoverView.swift            popover shell, per-chain tabs
  UI/EQCurveView.swift            curve canvas + drag/⌥/⇧/double-click
  UI/EQSection.swift              band editor, numeric entry, auto-trim
  UI/LevelMeter.swift, MeterRows.swift
  Audio/CoreAudioProperties.swift throwing AudioObject property wrapper
  Audio/AudioDevices.swift        enumeration, default output, volume
  Audio/AggregateDevice.swift     aggregate lifecycle + channel mapping
  Audio/AudioSource.swift         AudioSource protocol, RenderBuffers
  Audio/AudioProcesses.swift      HAL process table, exclusions by bundle ID
  Audio/BlackHoleSource.swift     Backend B + the IOProc
  Audio/PropertyListener.swift    scoped property listener
  Audio/TripleBuffer.swift        UI → realtime parameter handoff
  Audio/ChainEQ.swift             coefficient publisher + per-chain cascade
  Audio/AudioEngine.swift         orchestration, status, restart policy
Tests/ContourDSPTests/            swift-testing (XCTest is unavailable, below)
```

Run the tests with `swift test`, using the flags under Build. 99 tests, all passing.

---

## Performance expectation

| | RAM |
|---|---|
| Contour, no plugins | < 60 MB |
| SoundID Reference | +150–250 MB |
| CanOpener | +30–60 MB |
| Realistic both-chains total | 250–400 MB |

CPU: 10 stereo biquads is under 0.5% of one core. The curve view costs more than
the DSP. Plugins dominate both.
