require 'fileutils'

root, out, identifier = ARGV
abort 'Usage: prepare.rb checkout disposable-copy bundle-identifier' unless identifier
abort 'Refusing to instrument the checkout' if File.realpath(root) == File.realpath(out)
def replace(path, old, replacement)
  source = File.read(path)
  abort "Expected one occurrence in #{path}: #{old}" unless source.scan(old).count == 1
  File.write(path, source.sub(old, replacement))
end
main = File.join(out, 'src/main.swift')
replace(main, 'App.shared.run()', 'TerminationReview.install()' + "\nApp.shared.run()")
File.open(main, 'a') { |file| file.write("\n" + File.read(File.join(root, 'scripts/tests/fatal-termination/Faults.swift'))) }
app = File.join(out, 'src/ui/App.swift')
replace(app, 'App.appCenterDelegate = AppCenterCrash()', "App.appCenterDelegate = AppCenterCrash()\n        TerminationReview.didInitializeCrashes()")
replace(app, 'setNativeCommandTabEnabled(true)', "setNativeCommandTabEnabled(true)\n        TerminationReview.didRestoreHotkeys()")
replace(app, 'makeSureAllCapturesAreFinished()', "makeSureAllCapturesAreFinished()\n        TerminationReview.didDrainCaptures()")
config = File.join(out, 'config/base.xcconfig')
replace(config, 'PRODUCT_NAME = DockAltTab', 'PRODUCT_NAME = DockAltTabCrashReview')
replace(config, 'PRODUCT_BUNDLE_IDENTIFIER = com.steventheworker.DockAltTab', "PRODUCT_BUNDLE_IDENTIFIER = #{identifier}")
replace(File.join(out, 'Info.plist'), '#APPCENTER_SECRET#', '00000000-0000-0000-0000-000000000001')
replace(File.join(out, 'src/logic/events/CliEvents.swift'), 'com.lwouis.alt-tab-macos.cli', identifier + '.cli')
