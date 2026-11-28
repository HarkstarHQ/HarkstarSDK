require 'json'

package = JSON.parse(File.read(File.join(__dir__, 'package.json')))

# The React Native module, and the iOS library compiled into it from its Swift sources (copied into
# ios/native by scripts/sync-react-native.sh) — without Firebase: React Native Firebase brings Firebase
# through Swift Package Manager, and a second pod depending on it breaks that app's build. The token
# comes from React Native Firebase in JavaScript instead.
Pod::Spec.new do |s|
  s.name         = 'HarkstarReactNative'
  s.version      = package['version']
  s.summary      = package['description']
  s.homepage     = package['homepage']
  s.license      = package['license']
  s.authors      = 'Harkstar'
  s.platforms    = { :ios => '15.1' }
  s.source       = { :git => 'https://github.com/HarkstarHQ/HarkstarSDK.git', :tag => "v#{s.version}" }
  s.source_files = 'ios/*.mm', 'ios/native/HarkstarCore/**/*.swift', 'ios/native/Harkstar/**/*.swift'
  s.swift_version = '6.0'
  # What the library collects, for the app's privacy report: the iOS library's manifest, copied in.
  s.resource_bundles = { 'HarkstarReactNative_privacy' => ['ios/native/Harkstar/PrivacyInfo.xcprivacy'] }
  s.pod_target_xcconfig = {
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS' => '$(inherited) HARKSTAR_NO_FIREBASE',
    # The library's two Swift modules become one here; `package` declarations need a package name.
    'OTHER_SWIFT_FLAGS' => '$(inherited) -package-name harkstar',
    'DEFINES_MODULE' => 'YES',
    # What events report as context.library's version, and Harkstar.version in JavaScript.
    'GCC_PREPROCESSOR_DEFINITIONS' => "$(inherited) HARKSTAR_REACT_NATIVE_VERSION=@\\\"#{s.version}\\\"",
  }

  install_modules_dependencies(s)
end
