require_relative "test_helper"
require "pty"
require "rbconfig"
require "timeout"

class CapturedIOTest < Minitest::Test
  LIB = File.expand_path("../lib", __dir__)

  class Screen < StringIO
    def tty? = true
  end

  # What a person would be looking at once the program is through
  def on_a_terminal(code)
    out = +""
    Timeout.timeout(20) do
      PTY.spawn({"CI" => nil}, RbConfig.ruby, "-I#{LIB}", "-rtask_progress", "-e", code) do |reader, _, pid|
        begin
          loop { out << reader.readpartial(4096) }
        rescue EOFError, Errno::EIO
          nil
        end
        Process.wait(pid)
      end
    end
    rows = [+""]
    out.force_encoding("UTF-8").gsub(/\e\[[\d;]*m/, "").scan(/\e\[(\d+)A\e\[J|(\r?\n)|([^\e\r\n]+)/) do |up, newline, text|
      if up
        rows = rows.take([rows.length - 1 - up.to_i, 0].max) << +""
      elsif newline
        rows << +""
      else
        rows.last << text
      end
    end
    rows.reject(&:empty?)
  end

  def captured
    screen = Screen.new
    before = [$stderr, $stdout]
    $stderr = $stdout = screen
    terminal = TaskProgress::TerminalOutput.new(screen, interval: nil)
    root = TaskProgress.new("R", outputs: [terminal])
    release = TaskProgress::CapturedIO.stand_in(terminal)
    yield root, screen, release
  ensure
    $stderr, $stdout = before
  end

  WORK = <<~RUBY
    { |root| root.subtask("Files", total: 6) { |files| 6.times { |i| warn "err \#{i}"; puts "out \#{i}"; sleep 0.05; files.tick } } }
  RUBY

  def test_what_the_work_writes_stays_above_the_tree
    rows = on_a_terminal("TaskProgress.cli('Converting', capture_output: true) #{WORK}")
    assert_equal 6.times.flat_map { ["err #{it}", "out #{it}"] }, rows[0...-1]
    assert_match(/\A✓ Converting/, rows.last)
  end

  def test_an_uncaught_error_is_still_reported_after_the_tree
    rows = on_a_terminal("TaskProgress.cli('Converting', capture_output: true) { warn 'careful'; raise 'boom' }")
    assert_equal "careful", rows[0]
    assert_match(/\A✗ Converting.*boom/, rows[1])
    assert_match(/boom \(RuntimeError\)/, rows[2])
  end

  def test_a_bar_captures_until_the_program_ends
    rows = on_a_terminal("bar = TaskProgress.bar('Rows', total: 3, capture_output: true); 3.times { puts \"row \#{it}\"; sleep 0.05; bar.tick }; puts 'bye'")
    assert_equal ["row 0", "row 1", "row 2"], rows.grep(/\Arow/)
    assert_includes rows, "bye"
  end

  def test_nothing_is_captured_unless_asked_for
    screen = Screen.new
    before = $stderr
    ci = ENV.delete("CI")
    $stderr = screen
    TaskProgress.cli("R", io: screen) { assert_same screen, $stderr }
    TaskProgress.cli("R", io: screen, capture_output: true) { assert_kind_of TaskProgress::CapturedIO, $stderr }
    assert_same screen, $stderr
    TaskProgress.cli("R", io: StringIO.new, capture_output: true) { assert_same screen, $stderr, "no tree is redrawn, so nothing gets erased" }
  ensure
    $stderr = before
    ENV["CI"] = ci
  end

  def test_leaves_alone_what_does_not_go_to_the_terminal
    captured do |_, screen, release|
      release.call
      $stdout = file = StringIO.new
      release = TaskProgress::CapturedIO.stand_in(TaskProgress::TerminalOutput.new(screen, interval: nil))
      assert_same file, $stdout
      assert_kind_of TaskProgress::CapturedIO, $stderr
      release.call
    end
  end

  def test_every_way_of_writing_goes_above_the_tree
    captured do |_, screen, release|
      screen.truncate(0)
      screen.rewind
      $stdout.puts "puts", ["nested"]
      $stdout.print "pri", "nt\n"
      $stdout.printf("%03d\n", 7)
      $stdout << "shov" << "el\n"
      $stdout.putc "c"
      $stdout.putc "\n"
      assert_equal 4, $stdout.write("sys\n")
      $stdout.write_nonblock("nonblock\n")
      p :p
      release.call
      said = screen.string.lines.map { it.delete_prefix("\e[1A\e[J").chomp }.grep_v(/R  ░/)
      assert_equal %w[puts nested print 007 shovel c sys nonblock :p], said
    end
  end

  def test_an_unfinished_line_waits_and_comes_out_on_release
    captured do |_, screen, release|
      $stderr.print "half a "
      refute_includes screen.string, "half"
      held = $stderr
      release.call
      assert screen.string.end_with?("half a ")
      held.puts "line"
      assert screen.string.end_with?("half a line\n"), "one held on to goes straight through"
    end
  end

  def test_a_replacement_put_in_meanwhile_is_left_in_place
    captured do |_, _, release|
      theirs = $stderr = StringIO.new
      release.call
      assert_same theirs, $stderr
    end
  end

  def test_bytes_that_are_not_utf8_get_through
    captured do |_, screen, release|
      $stderr.write("caf\xC3".b, "\xA9 \xFF\n".b)
      release.call
      assert_includes screen.string, "café �\n"
    end
  end

  def test_a_signal_handler_can_write
    captured do |_, screen, release|
      before = trap("USR1") { warn "from the trap" }
      Process.kill("USR1", Process.pid)
      sleep(0.01) until screen.string.include?("from the trap")
      release.call
    ensure
      trap("USR1", before || "DEFAULT")
    end
  end

  def test_threads_writing_at_once_lose_nothing
    captured do |root, screen, release|
      4.times.map { |n| Thread.new { 50.times { |i| warn("line #{n}-#{i}") && nil || root.note(i.to_s) } } }.each(&:join)
      release.call
      assert_equal 200, screen.string.scan(/line \d-\d+$/).uniq.length
    end
  end
end
