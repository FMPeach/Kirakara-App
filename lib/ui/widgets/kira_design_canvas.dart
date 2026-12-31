import 'package:flutter/material.dart';

class KiraDesignCanvas extends StatelessWidget {
  const KiraDesignCanvas({
    super.key,
    required this.child,
  });

  static const Size stageSize = Size(1920, 1080);

  final Widget child;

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

  @override
  Widget build(BuildContext context) {
    return Center(
      child: FittedBox(
        fit: BoxFit.contain,
        child: SizedBox(
          width: stageSize.width,
          height: stageSize.height,
          child: child,
        ),
      ),
    );
  }
}
