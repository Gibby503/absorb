require 'xcodeproj'

project = Xcodeproj::Project.new('AudioClockControl.xcodeproj')
app = project.new_target(:application, 'AudioClockControl', :ios, '26.5')
tests = project.new_target(:ui_test_bundle, 'AudioClockControlUITests', :ios, '26.5')
tests.add_dependency(app)
project.root_object.attributes['TargetAttributes'] = { tests.uuid => { 'TestTargetID' => app.uuid } }

[[app, 'AudioClockControl.swift'], [tests, 'AudioClockControlUITests.swift']].each do |target, source|
  target.source_build_phase.add_file_reference(project.main_group.new_file(source))
  target.build_configurations.each do |configuration|
    settings = configuration.build_settings
    settings['SWIFT_VERSION'] = '5.0'
    settings['TARGETED_DEVICE_FAMILY'] = '1'
    settings['SUPPORTED_PLATFORMS'] = 'iphonesimulator'
    settings['CODE_SIGNING_ALLOWED'] = 'NO'
    settings['PRODUCT_BUNDLE_IDENTIFIER'] = 'com.gibby503.absorbduo.audio-clock-control'
    if target == app
      settings['INFOPLIST_FILE'] = 'Probe-Info.plist'
    else
      settings['PRODUCT_BUNDLE_IDENTIFIER'] += '.uitests'
      settings['GENERATE_INFOPLIST_FILE'] = 'YES'
      settings['TEST_TARGET_NAME'] = app.name
    end
  end
end
app.resources_build_phase.add_file_reference(project.main_group.new_file('harbor.m4a'))
Xcodeproj::Plist.write_to_path({
  'CFBundleIdentifier' => '$(PRODUCT_BUNDLE_IDENTIFIER)', 'CFBundleName' => '$(PRODUCT_NAME)',
  'CFBundleExecutable' => '$(EXECUTABLE_NAME)', 'CFBundleVersion' => '1',
  'CFBundleShortVersionString' => '1.0', 'CFBundlePackageType' => 'APPL',
  'UILaunchScreen' => {}, 'LSRequiresIPhoneOS' => true,
  'UIApplicationSceneManifest' => { 'UISceneConfigurations' => { 'UIWindowSceneSessionRoleApplication' => [
    { 'UISceneConfigurationName' => 'Audio clock', 'UISceneDelegateClassName' => 'AudioClockSceneDelegate' }
  ] } }
}, 'Probe-Info.plist')
project.save
scheme = Xcodeproj::XCScheme.new
scheme.configure_with_targets(app, tests, launch_target: true)
scheme.save_as(project.path, 'AudioClockControl', true)
