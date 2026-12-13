require 'xcodeproj'

project = Xcodeproj::Project.new('DuoLaunchProbes.xcodeproj')
app = project.new_target(:application, 'DuoNativeProbe', :ios, '15.0')
tests = project.new_target(:ui_test_bundle, 'DuoLaunchUITests', :ios, '15.0')
tests.add_dependency(app)
app.source_build_phase.add_file_reference(project.main_group.new_file('NativeProbe.swift'))
tests.source_build_phase.add_file_reference(project.main_group.new_file('ColdLaunchTests.swift'))

app.build_configurations.each do |config|
  config.build_settings['PRODUCT_BUNDLE_IDENTIFIER'] = 'com.gibby503.duolaunchprobe.native'
  config.build_settings['INFOPLIST_FILE'] = 'NativeInfo.plist'
  config.build_settings['SWIFT_VERSION'] = '5.0'
end
tests.build_configurations.each do |config|
  config.build_settings['PRODUCT_BUNDLE_IDENTIFIER'] = 'com.gibby503.duolaunchprobe.tests'
  config.build_settings['GENERATE_INFOPLIST_FILE'] = 'YES'
  config.build_settings['TEST_TARGET_NAME'] = app.name
  config.build_settings['SWIFT_VERSION'] = '5.0'
end
project.save

scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(app)
scheme.add_test_target(tests)
scheme.set_launch_target(app)
scheme.save_as(project.path, 'DuoLaunchProbes', true)
