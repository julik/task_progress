# frozen_string_literal: true

# The demo job in a terminal: a redrawn tree on a TTY, plain lines when piped.
#   ruby -Ilib examples/cli_demo.rb [--fail] [--speed 2.0]
#   ruby -Ilib examples/cli_demo.rb | cat
$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "task_progress"
require_relative "demo_job"

speed = ARGV.include?("--speed") ? Float(ARGV[ARGV.index("--speed") + 1]) : 1.0
TaskProgress.cli("Import catalogue", capture_output: true) do |root|
  # Plays a library that complains on $stderr and knows nothing of the tree
  library = Thread.new { 3.times { |i| sleep(0.7 / speed) && warn("exif: unknown tag in image #{i + 1}") } }
  DemoJob.run(root, fail: ARGV.include?("--fail"), speed:)
ensure
  library&.kill
end
