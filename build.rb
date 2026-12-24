require 'xcodeproj'
project = Xcodeproj::Project.new('ZWRokid.xcodeproj')
target = project.new_target(:framework, 'ZWRokid', :ios, '16.0')
target.add_file_references([project.main_group.new_file('RokidSession.swift')])
target.build_configurations.each do |config|
  config.build_settings.merge!({
    'SWIFT_VERSION' => '5.0',
    'PRODUCT_BUNDLE_IDENTIFIER' => 'com.zw.rokid.session',
    'GENERATE_INFOPLIST_FILE' => 'YES',
    'FRAMEWORK_SEARCH_PATHS' => ['$(inherited)', '$(SRCROOT)/Frameworks'],
    'OTHER_LDFLAGS' => ['$(inherited)', '-framework', 'RGCxrClient'],
    'LD_RUNPATH_SEARCH_PATHS' => ['$(inherited)', '@loader_path/..', '@executable_path/Frameworks']
  })
end
project.save
project.recreate_user_schemes(true)
