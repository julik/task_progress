require_relative "test_helper"
require "timeout"

class RactorTest < Minitest::Test
  def setup
    skip "Ractors need Ruby 4.0 - on #{RUBY_VERSION} they crash the VM" unless TaskProgress::RACTORS
    @experimental = Warning[:experimental]
    Warning[:experimental] = false
  end

  def teardown
    Warning[:experimental] = @experimental unless @experimental.nil?
  end

  def test_a_tree_built_in_a_ractor_mounts_outside_it
    local = TaskProgress.new("local")
    mounts = 3.times.map { local.mount("ractor #{it}") }
    port = Ractor::Port.new

    ractors = mounts.each_index.map do |n|
      Ractor.new(port, n) do |port, n|
        root = TaskProgress.new("worker #{n}", outputs: [TaskProgress::RactorOutput.new(port)])
        begin
          root.run do
            root.subtask("Crunch", total: 50) { |t| 50.times { t.tick } }
            root.subtask("Fail") { raise "nope" }
          end
        rescue RuntimeError
          nil
        end
      ensure
        port.send([:finished, n]) # even when it dies, or the loop below waits forever
      end
    end

    finished = 0
    by_log = {}
    while finished < ractors.length
      message = port.receive
      if message.is_a?(Array) && message.first == :finished
        finished += 1
      else
        by_log[message.log] ||= mounts[by_log.size]
        assert_equal :applied, by_log[message.log] << message
      end
    end
    ractors.each(&:join)

    mounts.each do |mount|
      assert_equal :failed, mount.task.status
      assert_equal [["Crunch", :done, 50], ["Fail", :failed, 0]], mount.task.subtasks.map { [it.name, it.status, it.count] }
    end
  end

  def test_batches_cross_as_deep_frozen_copies
    batch = TaskProgress::Batch.new(log: +"x", prev: 0, seq: 1, at: 0.0, events: [TaskProgress::Event.new(path: [], op: :open, value: {name: +"n"})])
    sink = Object.new
    def sink.<<(value) = @sent = value
    def sink.sent = @sent
    TaskProgress::RactorOutput.new(sink).call(batch, nil)
    assert Ractor.shareable?(sink.sent)
    refute batch.events.first.value.frozen?, "the original is left alone"
  end

  def test_a_job_reports_over_a_line_and_returns_its_value
    line = mount("job").ractor_line
    worker = Ractor.new(line.port) do |port|
      TaskProgress.report_to(port, "worker", total: 3) { |root| 3.times { root.tick } && :result }
    end
    task = within { line.follow(worker) }
    assert_equal [:done, 3, "job"], [task.status, task.count, task.name]
    assert_equal :result, within { worker.value }
  end

  # What goes wrong with one job must not show in the next one
  def test_one_ractor_does_many_jobs_and_leaves_nothing_behind
    worker, results = pool(1)
    outcomes = %i[ok raises ok lazy slow ok].map do |kind|
      mount = mount(kind)
      line = mount.ractor_line
      worker.first << [kind, line.port]
      cancel_once_it_runs(mount) if kind == :slow
      within { line.follow(worker.first) }
      result = within { results.receive }
      [kind, mount.task.status, mount.task.error&.slice(:class, :message), *result.drop(1)]
    end
    threads = outcomes.map(&:last).uniq
    assert_equal [
      [:ok, :done, nil, 5],
      [:raises, :failed, {class: "ArgumentError", message: "bad row"}, "ArgumentError"],
      [:ok, :done, nil, 5],
      [:lazy, :failed, {class: "RuntimeError", message: "The job ended without finishing its task"}, :left],
      [:slow, :canceled, nil, nil],
      [:ok, :done, nil, 5]
    ], outcomes.map { it[0..3] }
    assert_equal [1], threads, "a job left a thread behind"
  ensure
    stop(worker)
  end

  # Here nobody but the queue knows which Ractor took which job
  def test_several_ractors_take_jobs_off_one_queue
    handover = Ractor::Port.new
    queue = Ractor.new(handover) do |handover|
      handover << (idle = Ractor::Port.new)
      while (worker = idle.receive) != :closed
        worker << Ractor.receive
      end
    end
    idle = within { handover.receive }
    workers, results = pool(3, idle)
    kinds = %i[ok raises slow] * 4
    mounts = kinds.map { mount(it) }
    followers = kinds.zip(mounts).map do |kind, mount|
      line = mount.ractor_line
      queue << [kind, line.port]
      cancel_once_it_runs(mount) if kind == :slow
      Thread.new { line.follow }
    end
    within { followers.each(&:join) }
    assert_equal %i[done failed canceled] * 4, mounts.map { it.task.status }
    assert_equal kinds.tally, within { 12.times.map { results.receive.first } }.tally
  ensure
    workers&.each { queue << nil }
    within { workers&.each(&:join) }
    idle&.<< :closed
  end

  def test_a_cancel_stops_the_work_in_the_ractor
    mount = mount("job")
    line = mount.ractor_line
    worker = counting_worker(line.port)
    cancel_once_it_runs(mount, "enough")
    task = within { line.follow(worker) }
    assert_equal [:canceled, "enough"], [task.status, task.message]
    assert_operator within { worker.value }, :<, 500
  end

  def test_a_cancel_made_before_a_ractor_took_the_job_is_kept_for_it
    mount = mount("job")
    line = mount.ractor_line
    mount.task.cancel!("never mind")
    worker = counting_worker(line.port)
    within { line.follow }
    assert_equal :canceled, mount.task.status
    assert_operator within { worker.value }, :<, 500
  end

  def test_a_line_for_a_mount_already_canceled_calls_the_job_off
    mount = mount("job")
    mount.task.cancel!
    line = mount.ractor_line
    worker = counting_worker(line.port)
    within { line.follow }
    assert_operator within { worker.value }, :<, 500
  end

  def test_one_task_inside_the_ractor_can_be_canceled
    mount = mount("job")
    line = mount.ractor_line
    worker = Ractor.new(line.port) do |port|
      TaskProgress.report_to(port, interval: 0.01) do |root|
        root.subtask("Long", cancelable: true) { |t| 500.times { t.tick && sleep(0.01) } }
        root.subtask("Fixed") { |t| t.tick }
        :went_on
      end
    end
    outcome = nil
    asker = Thread.new do
      sleep 0.005 until (long = mount.task.subtasks.first)&.cancelable?
      outcome = @root.request_cancel(long.path, "skip it")
    end
    within { line.follow(worker) && asker.join }
    assert_equal :forwarded, outcome
    assert_equal :went_on, within { worker.value }
    assert_equal [["Long", :canceled, "skip it"], ["Fixed", :done, nil]], mount.task.subtasks.map { [it.name, it.status, it.message] }
    assert_equal :done, mount.task.status
    assert_equal :moot, mount.request_cancel([]), "nobody is there to ask any more"
  end

  def test_a_ractor_that_goes_away_fails_the_mount
    [true, false].each do |raises|
      line = mount("job").ractor_line
      worker = Ractor.new(line.port, raises) do |port, raises|
        Thread.current.report_on_exception = false
        TaskProgress::RactorOutput.new(port).then { TaskProgress.new("worker", total: 10, outputs: [it]) }.tick
        raise "out of luck" if raises
      end
      task = within { line.follow(worker) }
      assert_equal [:failed, 1, "The Ractor went away without finishing"], [task.status, task.count, task.error[:message]]
    end
  end

  def test_a_ractor_dead_before_it_is_followed_fails_the_mount
    worker = Ractor.new {}
    within { worker.join }
    task = within { mount("job").ractor_line.follow(worker) }
    assert_equal :failed, task.status
  end

  def test_an_interrupted_follow_cancels_the_mount_and_the_work
    mount = mount("job")
    line = mount.ractor_line
    worker = counting_worker(line.port)
    follower = Thread.new { line.follow(worker) }
    follower.report_on_exception = false
    within { sleep 0.005 until mount.task.count.positive? }
    follower.raise(Interrupt, "going home")
    assert_raises(Interrupt) { within { follower.join } }
    assert_equal [:canceled, "going home"], [mount.task.status, mount.task.message]
    assert_operator within { worker.value }, :<, 500
  end

  def test_a_follow_that_raises_fails_the_mount_and_calls_the_work_off
    mount = mount("job")
    line = mount.ractor_line
    worker = counting_worker(line.port)
    follower = Thread.new { line.follow(worker) }
    follower.report_on_exception = false
    within { sleep 0.005 until mount.task.count.positive? }
    follower.raise("the roof is on fire")
    assert_raises(RuntimeError) { within { follower.join } }
    assert_equal [:failed, "the roof is on fire"], [mount.task.status, mount.task.error[:message]]
    assert_operator within { worker.value }, :<, 500
  end

  def test_a_job_nobody_follows_any_more_does_not_begin
    port = Ractor::Port.new
    port.close
    worker = Ractor.new(port) { |port| [TaskProgress.report_to(port) { :ran }, Thread.list.size] }
    assert_equal [nil, 1], within { worker.value }
  end

  # An on_cancel may raise into the work, and do so when the work is already over
  def test_an_on_cancel_that_raises_into_the_work_ends_it_quietly
    mount = mount("job")
    line = mount.ractor_line
    worker = Ractor.new(line.port) do |port|
      result = TaskProgress.report_to(port, interval: 0.01) do |root|
        me = Thread.current
        root.on_cancel { me.raise(TaskProgress::Canceled.new(root)) }
        root.tick
        sleep
      end
      [result, Thread.list.size]
    end
    cancel_once_it_runs(mount)
    within { line.follow(worker) }
    assert_equal [nil, 1], within { worker.value }
  end

  private

  def mount(name)
    @root ||= TaskProgress.new("Pool")
    @root.mount(name.to_s, cancelable: true)
  end

  # Ractors gone wrong tend to hang rather than fail
  def within(seconds = 20, &block) = Timeout.timeout(seconds, Minitest::Assertion, "Took over #{seconds} seconds", &block)

  def cancel_once_it_runs(mount, reason = nil)
    Thread.new do
      sleep 0.005 until mount.task.count.positive?
      mount.task.cancel!(reason)
    end
  end

  # Its value is how many of the 500 steps it got to
  def counting_worker(port)
    Ractor.new(port) do |port|
      steps = 0
      TaskProgress.report_to(port, total: 500, interval: 0.01) do |root|
        500.times do
          steps += 1
          root.tick
          sleep 0.01
        end
      end
      steps
    end
  end

  # Sends [kind, what came of it, how many threads there are] for every job
  def pool(size, idle = nil)
    results = Ractor::Port.new
    workers = size.times.map do
      Ractor.new(results, idle) do |results, idle|
        loop do
          idle << Ractor.current if idle
          job = Ractor.receive or break
          kind, port = job
          result = begin
            catch(:leave) do
              TaskProgress.report_to(port, interval: 0.01) do |root|
                case kind
                when :ok then 5.times { root.tick } && root.count
                when :raises then raise ArgumentError, "bad row"
                when :lazy then throw :leave, :left
                when :slow then 500.times { root.tick && sleep(0.01) }
                end
              end
            end
          rescue => e
            e.class.name
          end
          results << [kind, result, Thread.list.size]
        end
      end
    end
    [workers, results]
  end

  def stop(workers)
    workers&.each do |worker|
      worker << nil
      within { worker.join }
    end
  end
end

class RactorGateTest < Minitest::Test
  def test_ractor_output_refuses_to_run_before_ruby_4
    skip "on Ruby #{RUBY_VERSION} Ractors are supported" if TaskProgress::RACTORS
    error = assert_raises(NotImplementedError) { TaskProgress::RactorOutput.new(Object.new) }
    assert_match(/Ruby 4\.0/, error.message)
  end

  def test_lines_and_report_to_refuse_to_run_before_ruby_4
    skip "on Ruby #{RUBY_VERSION} Ractors are supported" if TaskProgress::RACTORS
    assert_raises(NotImplementedError) { TaskProgress.new.mount("job").ractor_line }
    assert_raises(NotImplementedError) { TaskProgress.report_to(Object.new) { flunk } }
  end
end
