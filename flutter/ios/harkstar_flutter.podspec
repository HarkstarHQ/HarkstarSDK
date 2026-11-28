# CocoaPods' build of the package — Flutter's default before 3.44, and still used by apps that turn
# Swift Package Manager off. The same files as Package.swift, in one pod: the plugin, the launch
# observer, and the iOS library's sources copied in by ../../scripts/sync-flutter.sh.
version = File.read(File.join(__dir__, '..', 'pubspec.yaml'))[/^version:\s*(\S+)/, 1]

Pod::Spec.new do |s|
  s.name             = 'harkstar_flutter'
  s.version          = version
  s.summary          = 'Harkstar for Flutter, over the iOS library.'
  s.homepage         = 'https://harkstar.com'
  s.license          = { :file => '../LICENSE' }
  s.author           = 'Harkstar'
  s.source           = { :path => '.' }
  s.source_files     = 'harkstar_flutter/Sources/harkstar_flutter/**/*.swift',
                       'harkstar_flutter/Sources/harkstar_flutter_launch/**/*.{h,m}'
  s.public_header_files = 'harkstar_flutter/Sources/harkstar_flutter_launch/include/*.h'
  # The iOS library's privacy manifest, copied in with its sources: one manifest for both.
  s.resource_bundles = { 'harkstar_flutter_privacy' => ['harkstar_flutter/Sources/harkstar_flutter/native/Harkstar/PrivacyInfo.xcprivacy'] }
  s.dependency 'Flutter'
  # A wide range, so the app's own Firebase — FlutterFire's, which pins one version — is the one
  # used, never a second copy (ADR-0028).
  s.dependency 'FirebaseMessaging', '>= 11.0', '< 14.0'
  s.platform = :ios, '15.0'
  s.swift_version = '5.9'
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS' => '$(inherited) HARKSTAR_ONE_MODULE',
    # The library's two Swift modules become one here; `package` declarations need a package name.
    'OTHER_SWIFT_FLAGS' => '$(inherited) -package-name harkstar_flutter',
  }
end
