import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/privacy_mode.dart';
import '../utils/ui_tokens.dart';
import 'library_visuals.dart';
import 'privacy_cover_blur.dart';

/// Paints one image stream. Callers keep their source/fallback order and choose
/// the decode size; the first-frame feedback is the same for every source.
class ArtworkImage extends StatelessWidget {
  const ArtworkImage({
    super.key,
    required this.image,
    this.identity,
    this.fit = BoxFit.cover,
    this.radius = UiRadii.cover,
    this.fallbackLabel,
    this.errorBuilder,
  });

  final ImageProvider? image;
  final Object? identity;
  final BoxFit fit;
  final double radius;
  final String? fallbackLabel;
  final ImageErrorWidgetBuilder? errorBuilder;

  @override
  Widget build(BuildContext context) {
    final privacy = context.watch<PrivacyModeStore>().current;
    final fallback = ArtworkPlaceholder(
      radius: radius,
      label: privacy.coverShouldBlur || privacy.hidesArtist
          ? null
          : fallbackLabel,
    );
    final provider = image;
    if (provider == null) return fallback;
    final pending = ArtworkPlaceholder(radius: radius, loading: true);
    return Image(
      key: ValueKey((identity, provider)),
      image: provider,
      fit: fit,
      width: double.infinity,
      height: double.infinity,
      excludeFromSemantics: true,
      gaplessPlayback: false,
      errorBuilder: errorBuilder ?? (_, _, _) => fallback,
      frameBuilder: (context, child, frame, synchronous) {
        if (frame == null) return pending;
        // Only pixels (not the pending/failure UI) are filtered. Keep the
        // Image and its stream mounted when privacy changes.
        final pixels = PrivacyCoverBlur(borderRadius: radius, child: child);
        return synchronous
            ? pixels
            : _AsyncArtworkReveal(
                instant: MediaQuery.disableAnimationsOf(context),
                placeholder: pending,
                child: pixels,
              );
      },
    );
  }
}

class _AsyncArtworkReveal extends StatefulWidget {
  const _AsyncArtworkReveal({
    required this.instant,
    required this.placeholder,
    required this.child,
  });
  final bool instant;
  final Widget placeholder, child;

  @override
  State<_AsyncArtworkReveal> createState() => _AsyncArtworkRevealState();
}

class _AsyncArtworkRevealState extends State<_AsyncArtworkReveal>
    with SingleTickerProviderStateMixin {
  late final _fade = AnimationController(
    vsync: this,
    duration: UiMotion.fast,
    value: widget.instant ? 1 : 0,
  );

  @override
  void initState() {
    super.initState();
    if (!widget.instant) _fade.forward();
  }

  @override
  void didUpdateWidget(covariant _AsyncArtworkReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.instant && !oldWidget.instant) _fade.value = 1;
  }

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _fade,
    child: widget.child,
    builder: (context, child) => Stack(
      fit: StackFit.expand,
      children: [
        if (_fade.value < 1) widget.placeholder,
        Opacity(
          opacity: UiMotion.entryCurve.transform(_fade.value),
          child: child,
        ),
      ],
    ),
  );
}

/// Keep the endpoint stream subscribed while its overlay shuttle is visible.
Widget artworkFlightPlaceholder(
  BuildContext context,
  Size size,
  Widget child,
) => SizedBox.fromSize(
  size: size,
  child: Offstage(child: TickerMode(enabled: false, child: child)),
);

/// A flight can outlive either route's build. Follow the same privacy store
/// in the overlay and keep the source size to reuse the original decode key.
Widget artworkFlightShuttle(
  BuildContext context,
  Animation<double> animation,
  HeroFlightDirection direction,
  BuildContext from,
  BuildContext to,
) => _ArtworkFlight(
  sourceSize: (from.findRenderObject()! as RenderBox).size,
  privacy: from.read<PrivacyModeStore>(),
  child: (from.widget as Hero).child,
);

class _ArtworkFlight extends StatelessWidget {
  const _ArtworkFlight({
    required this.sourceSize,
    required this.privacy,
    required this.child,
  });
  final Size sourceSize;
  final PrivacyModeStore privacy;
  final Widget child;

  @override
  Widget build(BuildContext context) => ChangeNotifierProvider.value(
    value: privacy,
    child: Builder(builder: _buildFlight),
  );

  Widget _buildFlight(BuildContext context) {
    final privacy = context.watch<PrivacyModeStore>().current;
    final pixels = FittedBox(
      fit: BoxFit.cover,
      clipBehavior: Clip.hardEdge,
      child: SizedBox.fromSize(size: sourceSize, child: child),
    );
    return IgnorePointer(
      child: ExcludeSemantics(
        child: Material(
          type: MaterialType.transparency,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Offstage(offstage: privacy.coverShouldBlur, child: pixels),
              if (privacy.coverShouldBlur)
                const ArtworkPlaceholder(loading: true),
            ],
          ),
        ),
      ),
    );
  }
}
