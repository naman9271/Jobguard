module JobGuard
  module Infrastructure
    class WorkerSupervisor
      LOG_LIMIT = 64 * 1024
      POLL = 0.05

      StopReport = Data.define(:worker_id, :pid, :exited, :exit_status, :signal, :forced, :remaining) do
        def clean?
          remaining.empty?
        end

        def to_h
          { "worker_id" => worker_id, "exited" => exited, "exit_status" => exit_status, "signal" => signal, "forced" => forced }
        end
      end

      class OwnedWorker
        attr_reader :id, :pid, :pgid, :status

        def initialize(id:, pid:, reader:)
          @id = id
          @pid = pid
          @pgid = pid
          @status = nil
          @log = +""
          @mutex = Mutex.new
          @collector = Thread.new { collect(reader) }
          @collector.report_on_exception = false
        end

        def leader_alive?
          reap
          status.nil?
        end

        def members
          reap
          ProcessTable.group_members(pgid)
        end

        def alive?
          members.any? || leader_alive?
        end

        def owns?(candidate)
          candidate.is_a?(Integer) && candidate.positive? && ProcessTable.group_of(candidate) == pgid && members.include?(candidate)
        end

        def log_tail(bytes = 4000)
          @mutex.synchronize { @log.byteslice([@log.bytesize - bytes, 0].max, bytes).to_s.dup }
        end

        def close
          @collector.join(1)
          @collector.kill if @collector.alive?
        end

        private

        def reap
          return if @status

          reaped, status = Process.wait2(pid, Process::WNOHANG)
          @status = status if reaped
        rescue Errno::ECHILD
          @status = :unknown
        end

        def collect(reader)
          loop do
            chunk = reader.readpartial(4096)
            @mutex.synchronize do
              @log << chunk
              @log = @log.byteslice(@log.bytesize - LOG_LIMIT, LOG_LIMIT) if @log.bytesize > LOG_LIMIT
            end
          end
        rescue IOError
          nil
        ensure
          reader.close
        end
      end

      attr_reader :workers

      def initialize
        @workers = []
      end

      def start(id:, argv:, env:, chdir:)
        validate_argv!(argv)
        reader, writer = IO.pipe
        program = argv.first
        pid = Process.spawn(env, [program, program], *argv.drop(1), pgroup: true, chdir: chdir, in: File::NULL, out: writer, err: writer)
        writer.close
        worker = OwnedWorker.new(id: id, pid: pid, reader: reader)
        @workers << worker
        worker
      rescue SystemCallError => e
        reader&.close
        writer&.close unless writer&.closed?
        raise WorkerBootError, "could not start the worker process: #{e.class}"
      end

      def owner_of(pid)
        workers.find { |worker| worker.owns?(pid) }
      end

      def signal(worker, signal)
        ensure_owned!(worker)
        raise ProcessOwnershipError, "worker #{worker.id} is no longer running" unless worker.leader_alive?

        Process.kill(signal, worker.pid)
      rescue Errno::ESRCH
        raise ProcessOwnershipError, "worker #{worker.id} is no longer running"
      end

      def kill_member(pid)
        worker = owner_of(pid)
        raise ProcessOwnershipError, "refusing to signal pid #{pid.inspect}: it is not part of a worker started by this run" unless worker

        Process.kill(:KILL, pid)
        worker
      end

      def wait_exit(worker, deadline)
        deadline.wait_until(interval: POLL) { !worker.alive? } ? true : false
      end

      def stop(worker, deadline:, force: true)
        ensure_owned!(worker)
        signal_leader(worker, :TERM)
        exited = wait_exit(worker, deadline)
        forced = false
        if !exited && force
          forced = true
          kill_group(worker)
          wait_exit(worker, Deadline.after(5, label: "forced worker teardown"))
        end
        report(worker, exited, forced)
      end

      def stop_all(deadline)
        workers.select(&:alive?).map { |worker| stop(worker, deadline: deadline) }
      ensure
        workers.each { |worker| worker.close unless worker.alive? }
      end

      def report(worker, exited, forced)
        status = worker.status.is_a?(Process::Status) ? worker.status : nil
        StopReport.new(
          worker_id: worker.id, pid: worker.pid, exited: exited, exit_status: status&.exitstatus,
          signal: status&.termsig, forced: forced, remaining: worker.members
        )
      end

      private

      def ensure_owned!(worker)
        return if workers.any? { |known| known.equal?(worker) }

        raise ProcessOwnershipError, "refusing to signal a process that this run did not start"
      end

      def signal_leader(worker, signal)
        Process.kill(signal, worker.pid) if worker.leader_alive?
      rescue Errno::ESRCH
        nil
      end

      def kill_group(worker)
        Process.kill(:KILL, -worker.pgid)
      rescue Errno::ESRCH
        nil
      end

      def validate_argv!(argv)
        valid = argv.is_a?(Array) && argv.any? && argv.all? { |part| part.is_a?(String) && !part.include?("\0") }
        raise WorkerBootError, "worker command must be an argument vector of strings" unless valid
      end
    end
  end
end
