/// Canonical platform-agnostic remote control commands mapped by each TV adapter.
enum RemoteCommand {
  // Power & Basic
  powerToggle('Power'),
  powerOn('Power On'),
  powerOff('Power Off'),
  volumeUp('Volume Up'),
  volumeDown('Volume Down'),
  muteToggle('Mute'),
  channelUp('Channel Up'),
  channelDown('Channel Down'),

  // Navigation
  dpadUp('Up'),
  dpadDown('Down'),
  dpadLeft('Left'),
  dpadRight('Right'),
  select('OK / Enter'),
  back('Back'),
  home('Home'),
  menu('Menu'),
  settings('Settings'),

  // Media
  play('Play'),
  pause('Pause'),
  playPause('Play / Pause'),
  stop('Stop'),
  rewind('Rewind'),
  fastForward('Fast Forward'),
  previous('Previous'),
  next('Next'),

  // Additional Controls
  inputSource('Input / Source'),
  tvGuide('TV Guide'),
  info('Info'),
  subtitles('Subtitles'),
  voiceSearch('Voice Search'),

  // Text navigation helpers
  backspace('Backspace'),
  enter('Enter');

  const RemoteCommand(this.displayName);

  final String displayName;
}
