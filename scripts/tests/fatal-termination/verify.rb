require 'json'
require 'fileutils'
require 'timeout'

app, out = ARGV
binary = File.join(app, 'Contents/MacOS/DockAltTabCrashReview')
FileUtils.mkdir_p(out)
def run(binary, out, mode, label, fatal)
  log = File.join(out, label + '.log')
  pid = Process.spawn({ 'DAT_REVIEW_MODE' => mode }, binary, '-crashPolicy', '0', '-SUEnableAutomaticChecks', 'NO', out: log, err: [:child, :out])
  begin
    _, result = Timeout.timeout(35) { Process.wait2(pid) }
  rescue Timeout::Error
    Process.kill('KILL', pid) rescue nil
    Process.wait(pid) rescue nil
    abort "Timed out: #{label}; see #{log}"
  end
  summary = { test: label, pid: pid, signal: result.termsig, exit: result.exitstatus }
  File.open(File.join(out, 'statuses.jsonl'), 'a') { |file| file.puts(JSON.generate(summary)) }
  puts JSON.generate(summary)
  valid = fatal ? result.signaled? && [5, 6].include?(result.termsig) : result.success?
  abort "Unexpected termination: #{label}; see #{log}" unless valid
  text = File.read(log)
  abort "AppCenter did not initialize: #{label}" unless text.include?('REVIEW handlers after-appcenter')
  abort "No trigger reached: #{label}" unless text.include?('REVIEW handlers before-trigger')
  if fatal
    crash = nil
    60.times do
      crash = Dir.glob(File.expand_path('~/Library/Logs/DiagnosticReports/DockAltTabCrashReview*.ips')).find do |path|
        begin
          JSON.parse(File.readlines(path).drop(1).join)['pid'] == pid
        rescue JSON::ParserError
          false
        end
      end
      break if crash
      sleep 0.5
    end
    abort "No macOS crash report for #{label} (pid #{pid})" unless crash
    FileUtils.cp(crash, File.join(out, label + '.ips'))
  else
    abort "Orderly cleanup missing: #{label}" unless text.include?('REVIEW captures-drained main=true count=0') && text.include?('REVIEW hotkey-restoration-completed main=true')
    if mode == 'verify-crash'
      abort "AppCenter did not recover/confirm crash: #{label}" unless text.include?('REVIEW lastCrash=true') && text.include?('REVIEW confirmation count=1')
    end
  end
end
%w[trap fatal exception-operation exception-appkit].each do |mode|
  run(binary, out, mode, mode, true)
  recovery = mode == 'trap' ? 'verify-clean' : 'verify-crash'
  run(binary, out, recovery, mode + '-recovery', false)
end
%w[term quit].each do |mode|
  run(binary, out, mode, mode, false)
  abort "Capture drain not exercised: #{mode}" unless File.read(File.join(out, mode + '.log')).include?('REVIEW pending-capture-finished')
  run(binary, out, 'verify-clean', mode + '-recovery', false)
end
puts 'PASS: fatal signal statuses, macOS reports, AppCenter recovery/confirmation, orderly termination'
