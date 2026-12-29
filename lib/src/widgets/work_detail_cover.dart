import 'package:flutter/material.dart';
import '../models/work.dart';
import '../utils/ui_tokens.dart';
import 'artwork_image.dart';
import 'enhanced_work_card.dart';

/// Only the detail header stays alive. Keep its decoded image and Hero state
/// when lazy scrolling takes it off screen; do not pin the whole cover wall.
class WorkDetailCover extends StatefulWidget {
  const WorkDetailCover({super.key, required this.work});
  final Work work;
  @override
  State<WorkDetailCover> createState() => _WorkDetailCoverState();
}

class _WorkDetailCoverState extends State<WorkDetailCover>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  @override
  Widget build(BuildContext context) {
    super.build(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = (constraints.maxWidth * .82).clamp(0.0, 430.0).toDouble();
        // Sizing outside Hero also constrains an in-flight placeholder.
        return Center(
          child: SizedBox(
            width: width,
            height: width * 3 / 4,
            child: Hero(
              tag: 'work_cover_${widget.work.id}',
              flightShuttleBuilder: artworkFlightShuttle,
              placeholderBuilder: artworkFlightPlaceholder,
              child: Material(
                type: MaterialType.transparency,
                child: RepaintBoundary(
                  child: WorkCover(
                    work: widget.work,
                    borderRadius: UiRadii.cover,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
