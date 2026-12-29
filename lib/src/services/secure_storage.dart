import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Local ad-hoc builds have no provisioning profile. Use the macOS login
/// keychain, retaining encrypted storage without requiring an Apple team ID.
const accountStorage = FlutterSecureStorage(
  mOptions: MacOsOptions(usesDataProtectionKeychain: false),
);
