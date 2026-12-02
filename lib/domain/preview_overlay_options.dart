/// 主控预览窗的角标设置，与观众端浮窗分别保存。
class PreviewOverlayOptions {
  const PreviewOverlayOptions({
    this.timeEnabled = false,
    this.qrEnabled = true,
  });

  final bool timeEnabled;
  final bool qrEnabled;

  PreviewOverlayOptions copyWith({bool? timeEnabled, bool? qrEnabled}) =>
      PreviewOverlayOptions(
        timeEnabled: timeEnabled ?? this.timeEnabled,
        qrEnabled: qrEnabled ?? this.qrEnabled,
      );

  @override
  bool operator ==(Object other) =>
      other is PreviewOverlayOptions &&
      timeEnabled == other.timeEnabled &&
      qrEnabled == other.qrEnabled;

  @override
  int get hashCode => Object.hash(timeEnabled, qrEnabled);
}
