/// Represents a selectable TV input source (e.g. HDMI 1, HDMI 2, Live TV, AV).
class TvInputSource {
  const TvInputSource({
    required this.id,
    required this.label,
    this.isActive = false,
  });

  final String id;
  final String label;
  final bool isActive;
}
