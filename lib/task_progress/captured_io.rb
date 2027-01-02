# frozen_string_literal: true
# rbs_inline: enabled

require "delegate"
require "stringio"

class TaskProgress
  # Stands in for `$stderr` or `$stdout` while a TerminalOutput draws on the same terminal, and
  # has it print what gets written above the tree instead of through it - see
  # `capture_output:` of TaskProgress.cli. Only whole lines go out; an unfinished one waits for
  # its newline, or for the release. Everything but writing goes to the IO it stands in for
  class CapturedIO < SimpleDelegator
    # @rbs @terminal: TerminalOutput
    # @rbs @unfinished: String
    # @rbs @released: bool

    # Puts one in place of each of `$stderr` and `$stdout` that is a terminal. Returns what puts
    # the originals back
    #: (TerminalOutput) -> ^() -> void
    def self.stand_in(terminal)
      stderr = new($stderr, terminal) if $stderr.tty?
      stdout = new($stdout, terminal) if $stdout.tty?
      $stderr = stderr if stderr
      $stdout = stdout if stdout
      lambda do
        # Somebody may have put in one of their own since, which is theirs to take out
        $stderr = stderr.__getobj__ if stderr && $stderr.equal?(stderr)
        $stdout = stdout.__getobj__ if stdout && $stdout.equal?(stdout)
        [stderr, stdout].compact.each(&:release)
      end
    end

    # For `io`, printing through `terminal`
    #: (untyped, TerminalOutput) -> void
    def initialize(io, terminal)
      super(io)
      @terminal = terminal
      @unfinished = "".b
      @released = false
    end

    # Prints the lines that are complete, and returns the number of bytes as IO#write does
    #: (*_ToS) -> Integer
    def write(*texts)
      text = texts.join
      return __getobj__.write(text) if @released
      begin
        @terminal.print_lines { complete(text) }
      rescue ThreadError
        # From a signal handler, or from within the drawing itself: there is no locking here, and
        # a line that may get drawn over beats none
        __getobj__.write(text)
      end
      text.bytesize
    end

    # As IO#syswrite, by way of #write
    #: (_ToS) -> Integer
    def syswrite(text) = write(text)

    # As IO#write_nonblock, by way of #write
    #: (_ToS, **untyped) -> Integer
    def write_nonblock(text, **) = write(text)

    # As IO#<<, by way of #write
    #: (_ToS) -> self
    def <<(text)
      write(text)
      self
    end

    # As IO#puts, by way of #write
    #: (*untyped) -> nil
    def puts(*args) = formatted { it.puts(*args) }

    # As IO#print, by way of #write
    #: (*untyped) -> nil
    def print(*args) = formatted { it.print(*args) }

    # As IO#printf, by way of #write
    #: (String, *untyped) -> nil
    def printf(format, *args) = formatted { it.printf(format, *args) }

    # As IO#putc, by way of #write
    #: (untyped) -> untyped
    def putc(char)
      formatted { it.putc(char) }
      char
    end

    # Writes straight to the IO from now on, starting with the line left unfinished - for whoever
    # still holds on to this one after it was taken out
    #: () -> void
    def release
      @released = true
      __getobj__.write(TaskProgress.utf8(@unfinished)) unless @unfinished.empty?
      @unfinished = "".b
    end

    private

    #: () { (StringIO) -> void } -> nil
    def formatted
      buffer = StringIO.new
      yield buffer
      write(buffer.string)
      nil
    end

    #: (String) -> Array[String]
    def complete(text)
      *lines, @unfinished = (@unfinished + text.b).split("\n", -1)
      lines.map { TaskProgress.utf8(it).to_s }
    end
  end
end
