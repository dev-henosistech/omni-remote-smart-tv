/// Explicit feature capability flags declared by each TV protocol adapter.
///
/// UI screens inspect these capabilities to avoid pretending an unsupported
/// command works and to display clear notices when a platform lacks a feature.
enum TvCapability {
  powerOff('Power Off'),
  powerOnWol('Power On (Wake-on-LAN)'),
  powerOnNetwork('Power On (Network Command)'),
  volumeControl('Volume Up/Down/Mute'),
  volumeFeedback('Live Volume Readout'),
  volumeAbsolute('Direct Volume Slider'),
  channelControl('Channel Up/Down'),
  numericKeypad('0-9 Number Pad'),
  colorKeys('Color Keys (R/G/Y/B)'),
  dpadNavigation('D-Pad Navigation'),
  mediaControls('Media Playback Controls'),
  inputSource('Input / Source Selection'),
  inputSourceList('Direct HDMI / Input Picker'),
  tvGuide('TV Guide'),
  infoButton('Info Display'),
  subtitles('Subtitles / Captions'),
  voiceSearch('Voice / Assistant Trigger'),
  touchpadPointer('Native Pointer / Cursor'),
  touchpadSwipe('Touchpad Swipe Navigation'),
  twoFingerScroll('Two-Finger Scroll'),
  textInput('Keyboard Text Input'),
  listInstalledApps('List Installed Apps'),
  launchApps('Launch TV Apps'),
  pinPairing('PIN Pairing'),
  onScreenPromptPairing('TV On-Screen Approval Pairing'),
  preSharedKeyAuth('Pre-Shared Key Authentication');

  const TvCapability(this.label);

  final String label;
}
