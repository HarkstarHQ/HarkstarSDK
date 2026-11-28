require 'json'

package = JSON.parse(File.read(File.join(__dir__, 'package.json')))

# The notification service extension's class, for images — the iOS library's, unchanged, under the
# same module name, so the extension's code is the native app's: `class NotificationService:
# HarkstarNotificationService {}`. The Expo config plugin adds the extension target and this pod.
Pod::Spec.new do |s|
  s.name         = 'HarkstarReactNativeNotificationService'
  s.module_name  = 'HarkstarNotificationService'
  s.version      = package['version']
  s.summary      = 'Images in Harkstar notifications, for a React Native app\'s notification service extension.'
  s.homepage     = package['homepage']
  s.license      = package['license']
  s.authors      = 'Harkstar'
  s.platforms    = { :ios => '15.1' }
  s.source       = { :git => 'https://github.com/HarkstarHQ/HarkstarSDK.git', :tag => "v#{s.version}" }
  s.source_files = 'ios/native/HarkstarNotificationService/**/*.swift'
  s.swift_version = '6.0'
  s.resource_bundles = { 'HarkstarNotificationService_privacy' => ['ios/native/HarkstarNotificationService/PrivacyInfo.xcprivacy'] }
end
