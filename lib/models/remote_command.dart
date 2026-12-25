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

  // Numeric Keypad (0-9)
  digit0('0'),
  digit1('1'),
  digit2('2'),
  digit3('3'),
  digit4('4'),
  digit5('5'),
  digit6('6'),
  digit7('7'),
  digit8('8'),
  digit9('9'),

  // Color Keys (Teletext / Live TV / Set-Top Menus)
  colorRed('Red'),
  colorGreen('Green'),
  colorYellow('Yellow'),
  colorBlue('Blue'),

  // Text navigation helpers
  backspace('Backspace'),
  enter('Enter');

  const RemoteCommand(this.displayName);

  final String displayName;
}
