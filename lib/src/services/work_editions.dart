import '../models/online_models.dart';
import '../models/work_edition.dart';
import 'kikoeru_api_service.dart';
import 'work_identity.dart';

class AvailableEdition {
  const AvailableEdition(this.edition, this.work);
  final WorkEdition edition;
  final OnlineWork work;
}

/// Relationship metadata describes possible editions, not station availability.
/// Resolve and verify source identity before publishing an actionable chip.
Future<List<AvailableEdition>> availableWorkEditions(
  OnlineWork work,
  KikoeruApiService api, {
  bool force = false,
}) async {
  final pending = [...work.editions];
  final resolved = <String, AvailableEdition>{};
  Future<void> worker() async {
    while (pending.isNotEmpty) {
      final edition = pending.removeAt(0);
      try {
        final target = await api.resolveWork(
          edition.code,
          serverId: edition.serverId,
          force: force,
        );
        if (target != null &&
            canonicalWorkKey(target.rjCode) != canonicalWorkKey(work.rjCode)) {
          resolved[edition.code] = AvailableEdition(edition, target);
        }
      } catch (_) {
        /* Unverified editions are not exposed as working actions. */
      }
    }
  }

  await Future.wait([worker(), worker()]);
  return [
    for (final e in work.editions)
      if (resolved[e.code] != null) resolved[e.code]!,
  ];
}
