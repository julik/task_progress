# frozen_string_literal: true
# rbs_inline: enabled

class TaskProgress
  # A line between a Mount and the Ractor that works on it: batches come in on its port, cancel
  # requests go out to the Ractor. What Pipes is to a child process. Starting the Ractor is yours,
  # and so is handing it the port, along with the job:
  #
  #     line = mount.ractor_line
  #     ractor << [job, line.port]
  #     line.follow
  #
  # The Ractor wraps the job in TaskProgress.report_to, which does its end of the line. Make the
  # line and follow it in the same Ractor, since only the one that made a port may receive from
  # it. Ruby 4.0 and up only
  class RactorLine
    # Said by the Ractor once it is through with the job - always the last thing it sends
    FINISHED = :finished #: Symbol

    # Where the Ractor reports to - hand it over with the job. It is for one job only
    attr_reader :port #: ::Ractor::Port[untyped]

    # @rbs @mount: Mount
    # @rbs @lock: Thread::Mutex
    # @rbs @control: ::Ractor::Port[untyped]?
    # @rbs @waiting: Array[String]

    # A line for the mount - see Mount#ractor_line, which makes them. Raises NotImplementedError
    # before Ruby 4.0
    #: (Mount) -> void
    def initialize(mount)
      TaskProgress.needs_ractors!
      @mount = mount
      @port = ::Ractor::Port.new
      @lock = Mutex.new
      @control = nil
      @waiting = []
      mount.forward_cancels { pass_on(it) }
    end

    # Mounts what the Ractor sends until it is through with the job, and returns the mount's task.
    # It blocks, so following several lines takes a thread for each. A job that ended without
    # finishing its root fails the mount.
    #
    # Give it the Ractor, if you know which one has the job, and the mount fails when that Ractor
    # goes away halfway. Without it nobody notices, and this waits on.
    #
    # Interrupted, it cancels the mount and raises on; any other error fails it. Once this has
    # returned or raised the port is closed: a job still running is called off as it next
    # reports, and one nobody has taken yet will not begin
    #: (?::Ractor?) -> TaskProgress
    def follow(ractor = nil)
      ractor&.monitor(@port)
      ending = receive_all(ractor)
      task = @mount.task
      task.fail!(ending) unless task.finished?
      task
    rescue Interrupt => e
      @mount.task.cancel!(TaskProgress.interrupted_by(e))
      raise
    rescue Exception => e # rubocop:disable Lint/RescueException
      @mount.task.fail!(e)
      raise
    ensure
      ractor&.unmonitor(@port) # a Ractor from a pool outlives the job
      @port.close
    end

    private

    # Returns what to fail the mount with, should it still be open
    #: (::Ractor?) -> String
    def receive_all(ractor)
      # 4.0 sends the bare symbol when a monitored Ractor ends, 4.1 puts the Ractor in front
      gone = %i[exited aborted].flat_map { [it, [ractor, it]] }
      loop do
        case (message = @port.receive)
        when Batch then @mount << message
        when ::Ractor::Port then connect(message)
        when FINISHED then return "The job ended without finishing its task"
        when *gone then return "The Ractor went away without finishing"
        end
      end
    end

    # Cancels asked for while the job was still in the queue go out first
    #: (::Ractor::Port[untyped]) -> void
    def connect(control)
      @lock.synchronize do
        @control = control
        @waiting.each { control << it }
        @waiting.clear
      end
    rescue ::Ractor::ClosedError
      nil
    end

    #: (String) -> (:forwarded | :moot)
    def pass_on(line)
      @lock.synchronize do
        return :moot if @port.closed?
        (@control || @waiting) << line
      end
      :forwarded
    rescue ::Ractor::ClosedError
      :moot
    end
  end
end
