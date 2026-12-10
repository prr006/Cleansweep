Pod::Spec.new do |s|
  s.name             = 'storage_volume_info'
  s.version          = '0.1.0'
  s.summary          = 'Read-only capacity information for accessible volumes.'
  s.description      = 'Queries FileManager capacity for app-accessible iOS storage.'
  s.homepage         = 'https://github.com/prr006/Cleansweep'
  s.license          = { :type => 'MIT' }
  s.author           = { 'CleanSweep' => 'maintainers@example.invalid' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.platform = :ios, '12.0'
  s.swift_version = '5.0'
end
