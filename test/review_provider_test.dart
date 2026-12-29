import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:kiko_local/src/models/online_models.dart';
import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:kiko_local/src/providers/mirror_provider.dart';
import 'package:kiko_local/src/providers/review_provider.dart';
import 'package:kiko_local/src/services/kikoeru_api_service.dart';
import 'package:kiko_local/src/services/local_library_database.dart';

class ReviewApi extends KikoeruApiService {
  WorkReview value = const WorkReview(
    progress: 'listening',
    rating: 4,
    text: 'keep',
  );
  Completer<void>? wait;
  int gets = 0, sends = 0;
  bool fail = false, ignore = false;
  @override
  Future<OnlineWork> getWork(int workId) async {
    gets++;
    await wait?.future;
    return OnlineWork(
      id: workId,
      title: 'fixture',
      progress: value.progress,
      myRating: value.rating,
      reviewText: value.text,
    );
  }
}

class Session extends MirrorProvider {
  Session() : super(initialize: false);
  final reviewApi = ReviewApi();
  String owner = 'account-A';
  bool signedIn = true;
  @override
  String get accountKey => signedIn ? owner : 'local';
  @override
  bool get hasAnyLogin => signedIn;
  void switchAccount(String key) {
    owner = key;
    notifyListeners();
  }

  @override
  Future<T?> withLoginHost<T>(
    Future<T> Function(KikoeruApiService) task,
  ) async => task(reviewApi);
  @override
  Future<bool> saveReviewProgress(
    int workId, {
    String? progress,
    int? rating,
    String? reviewText,
  }) async {
    reviewApi.sends++;
    if (reviewApi.fail) throw StateError('network down');
    if (!reviewApi.ignore)
      reviewApi.value = WorkReview(
        progress: progress,
        rating: rating,
        text: reviewText ?? '',
      );
    accountDataChanged();
    return true;
  }

  @override
  Future<bool> deleteReview(int workId) async {
    reviewApi.sends++;
    if (reviewApi.fail) throw StateError('network down');
    reviewApi.value = const WorkReview();
    accountDataChanged();
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late Database raw;
  late LibraryProvider library;
  late Session session;
  late ReviewProvider reviews;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await LocalLibraryDatabase.runMigrations(
      raw,
      from: 1,
      to: 15,
      withBaseTables: true,
    );
    library = LibraryProvider.forDatabase(
      LocalLibraryDatabase.fromDatabase(raw),
    );
    await library.ready;
    session = Session();
    reviews = ReviewProvider(session, library);
  });
  tearDown(() async {
    reviews.dispose();
    session.reviewApi.close();
    session.dispose();
    library.dispose();
    await raw.close();
  });
  const code = 'RJ123456';
  test(
    'initial read is single-flight; independent progress/rating clears preserve all other values',
    () async {
      session.reviewApi.wait = Completer<void>();
      final first = reviews.load(code, 31),
          second = reviews.load(code, 31, force: true);
      await Future<void>.delayed(Duration.zero);
      expect(session.reviewApi.gets, 1);
      session.reviewApi.wait!.complete();
      await Future.wait([first, second]);
      expect(reviews.review(code, 31).text, 'keep');
      await reviews.save(code, 31, const WorkReview(rating: 4, text: 'keep'));
      expect(session.reviewApi.value.progress, isNull);
      expect(session.reviewApi.value.rating, 4);
      expect(session.reviewApi.value.text, 'keep');
      await reviews.save(
        code,
        31,
        const WorkReview(progress: 'listened', text: 'keep'),
      );
      expect(session.reviewApi.value.rating, isNull);
      expect(session.reviewApi.value.progress, 'listened');
      expect(session.reviewApi.value.text, 'keep');
      expect(reviews.review(code, 31).pending, isFalse);
    },
  );
  test(
    'failed update survives restart, does not leak to another account, retries on its owner',
    () async {
      await reviews.load(code, 31);
      session.reviewApi.fail = true;
      await reviews.save(
        code,
        31,
        const WorkReview(progress: 'listened', rating: 5, text: 'offline edit'),
      );
      expect(reviews.review(code, 31).pending, isTrue);
      reviews.dispose();
      reviews = ReviewProvider(session, library);
      await reviews.load(code, 31);
      expect(reviews.review(code, 31).text, 'offline edit');
      session.switchAccount('account-B');
      await reviews.load(code, 31);
      expect(reviews.review(code, 31).text, 'keep');
      session.reviewApi.fail = false;
      session.switchAccount('account-A');
      await reviews.load(code, 31);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await reviews.retry(code, 31);
      expect(session.reviewApi.value.text, 'offline edit');
      expect(reviews.review(code, 31).pending, isFalse);
    },
  );
  test(
    'ignored server success remains pending, and a late read cannot overwrite newer edits',
    () async {
      await reviews.load(code, 31);
      session.reviewApi.ignore = true;
      await reviews.save(
        code,
        31,
        const WorkReview(progress: 'listened', rating: 5),
      );
      expect(reviews.review(code, 31).pending, isTrue);
      session.reviewApi.ignore = false;
      await reviews.save(
        code,
        31,
        const WorkReview(progress: 'replay', rating: 3),
      );
      expect(reviews.review(code, 31).progress, 'replay');
      expect(reviews.review(code, 31).pending, isFalse);
    },
  );
}
