import 'package:flutter/material.dart';

class KiraDesignCanvas extends StatelessWidget {
  const KiraDesignCanvas({
    super.key,
    required this.child,
    this.size = stageSize,
  });

  static const Size stageSize = Size(1920, 1080);

  final Widget child;
  final Size size;

  /// Fit the route stack as a whole so dialogs and popups use the same
  /// coordinates as the controller. Consume system insets before scaling.
  static Widget fitNavigator(BuildContext context, Widget? navigator) {
    final window = MediaQuery.of(context);
    final isIPad = Theme.of(context).platform == TargetPlatform.iOS;
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Padding(
        padding: window.padding + window.viewInsets,
        // Some large screens and multi-window hosts ignore activity orientation.
        child: RotatedBox(
          quarterTurns: window.orientation == Orientation.portrait ? 1 : 0,
          child: LayoutBuilder(builder: (context, constraints) {
            final routes = MediaQuery(
              data: window.copyWith(
                size: isIPad ? constraints.biggest : stageSize,
                padding: EdgeInsets.zero,
                viewPadding: EdgeInsets.zero,
                viewInsets: EdgeInsets.zero,
                displayFeatures: const [],
                textScaler: isIPad ? window.textScaler : TextScaler.noScaling,
              ),
              child: navigator!,
            );
            return isIPad ? routes : KiraDesignCanvas(child: routes);
          }),
        ),
      ),
    );
  }

  static Widget fitController(BuildContext context, Widget controller) {
    final window = MediaQuery.of(context);
    final available = window.size;
    final fit = applyBoxFit(BoxFit.contain, stageSize, available);
    final size = available.isEmpty
        ? stageSize
        : available / (fit.destination.width / stageSize.width);
    return KiraDesignCanvas(
      size: size,
      child: MediaQuery(
        data: window.copyWith(size: size, textScaler: TextScaler.noScaling),
        child: controller,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: FittedBox(
        fit: BoxFit.contain,
        child: SizedBox.fromSize(size: size, child: child),
      ),
    );
  }
}
