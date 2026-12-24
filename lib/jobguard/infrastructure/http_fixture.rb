require "socket"
require "digest"

module JobGuard
  module Infrastructure
    class HttpFixture
      ACTIONS = %i[ok slow timeout reset accept_then_drop].freeze
      SUCCESSES = %i[ok slow].freeze
      LOOKUPS = %w[GET HEAD OPTIONS TRACE].freeze
      MAX_BODY = 1024 * 1024
      READ_TIMEOUT = 5

      Request = Data.define(:index, :verb, :path, :action, :status, :accepted, :duplicate, :key_digest) do
        def effect?
          HttpFixture.effect?(verb)
        end

        def accepted?
          accepted
        end

        def failed?
          !SUCCESSES.include?(action)
        end

        def to_h
          {
            "index" => index, "method" => verb, "path" => path, "action" => action.to_s, "status" => status,
            "accepted" => accepted, "duplicate" => duplicate, "key_digest" => key_digest
          }
        end
      end

      attr_reader :port

      def self.validate_plan!(plan)
        list = Array(plan)
        valid = list.any? && list.all? { |step| ACTIONS.include?(step) || (step.is_a?(Integer) && step.between?(200, 599)) }
        return list.freeze if valid

        raise DefinitionError, "a dependency plan is a list of HTTP status codes or #{ACTIONS.map(&:inspect).join(", ")}"
      end

      def self.effect?(verb)
        !LOOKUPS.include?(verb)
      end

      def self.failures_in(plan)
        plan.count { |step| !SUCCESSES.include?(step) && !(step.is_a?(Integer) && step < 400) }
      end

      def initialize(plan:, timeout_hold: 2, slow_by: 0.5, &observer)
        @plan = self.class.validate_plan!(plan)
        @timeout_hold = timeout_hold
        @slow_by = slow_by
        @observer = observer
        @requests = []
        @keys = {}
        @mutex = Mutex.new
        @clients = []
      end

      def start
        @server = TCPServer.new("127.0.0.1", 0)
        @port = @server.addr[1]
        @acceptor = Thread.new { accept_loop }
        @acceptor.report_on_exception = false
        self
      end

      def url
        "http://127.0.0.1:#{port}"
      end

      def requests
        @mutex.synchronize { @requests.dup }
      end

      def accepted_requests
        requests.count(&:accepted?)
      end

      def accepted_effects(path = nil)
        requests.count { |request| request.effect? && request.accepted? && !request.duplicate && (path.nil? || request.path == path) }
      end

      def distinct_keys
        requests.select(&:effect?).map { |request| request.key_digest || "missing-#{request.index}" }.uniq.size
      end

      def failed_requests
        requests.count(&:failed?)
      end

      def planned_failures
        self.class.failures_in(@plan)
      end

      def retried_after_failure?(anywhere: false)
        served = requests
        index = served.rindex(&:failed?)
        return false unless index

        failure = served[index]
        served.drop(index + 1).any? { |request| anywhere || (request.verb == failure.verb && request.path == failure.path) }
      end

      def stop
        @server&.close
        @acceptor&.join(1)
        @mutex.synchronize { @clients.dup }.each { |thread| thread.join(@timeout_hold + 1) }
      end

      private

      def accept_loop
        loop do
          socket = @server.accept
          thread = Thread.new(socket) { |client| serve(client) }
          thread.report_on_exception = false
          @mutex.synchronize { @clients << thread }
        end
      rescue IOError, Errno::EBADF
        nil
      end

      def serve(socket)
        socket.timeout = READ_TIMEOUT
        verb, path, headers = read_head(socket)
        return unless verb

        socket.read([headers.fetch("content-length", "0").to_i, MAX_BODY].min)
        request = record(verb, path, headers["idempotency-key"])
        respond(socket, request)
      rescue IOError, SystemCallError
        nil
      ensure
        socket.close
      end

      def read_head(socket)
        verb, target, = socket.gets("\r\n", 8192).to_s.split
        headers = {}
        while (line = socket.gets("\r\n", 8192)) && line != "\r\n"
          name, value = line.split(":", 2)
          headers[name.strip.downcase] = value.to_s.strip
        end
        [verb, target.to_s.split("?").first.to_s.dup.force_encoding(Encoding::UTF_8).scrub("?"), headers]
      end

      def record(verb, path, key)
        request = @mutex.synchronize do
          step = @plan.fetch(@requests.size, :ok)
          action = step.is_a?(Integer) ? :status : step
          status = { ok: 200, slow: 200, status: step }[action]
          accepted = action == :accept_then_drop || (!status.nil? && status.between?(200, 299))
          digest = key && Digest::SHA256.hexdigest(key)[0, 12]
          duplicate = accepted && !digest.nil? && @keys.key?(digest)
          @keys[digest] = true if accepted && digest
          Request.new(
            index: @requests.size + 1, verb: verb, path: path, action: action == :status && status < 400 ? :ok : action,
            status: status, accepted: accepted, duplicate: duplicate, key_digest: digest
          ).tap { |entry| @requests << entry }
        end
        @observer&.call(request)
        request
      end

      def respond(socket, request)
        return if request.action == :accept_then_drop
        return reset(socket) if request.action == :reset
        return sleep(@timeout_hold) if request.action == :timeout

        sleep(@slow_by) if request.action == :slow

        body = %({"request":#{request.index},"duplicate":#{request.duplicate}})
        headers = ["HTTP/1.1 #{request.status} Fixture", "Content-Type: application/json", "Content-Length: #{body.bytesize}", "Connection: close"]
        socket.write("#{headers.join("\r\n")}\r\n\r\n#{body}")
      end

      def reset(socket)
        socket.setsockopt(Socket::SOL_SOCKET, Socket::SO_LINGER, [1, 0].pack("ii"))
      end
    end
  end
end
