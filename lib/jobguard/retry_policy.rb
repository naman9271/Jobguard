module JobGuard
  class RetryPolicy
    MANY_ATTEMPTS = 30
    SIDEKIQ_DEFAULT = 25
    SOURCE = %r{active_job/exceptions\.rb\z}

    Rule = Data.define(:kind, :exceptions, :attempts, :wait, :queue, :handled) do
      def initialize(handled: false, **)
        super
      end

      def to_h
        { "kind" => kind, "exceptions" => exceptions, "attempts" => attempts, "wait" => wait, "queue" => queue, "handled" => handled }
      end
    end

    Finding = Data.define(:kind, :basis, :detail) do
      def to_h
        { "kind" => kind, "basis" => basis, "detail" => Redactor.scrub(detail) }
      end
    end

    attr_reader :job_class, :adapter

    def initialize(job_class, adapter:, results: [])
      @job_class = job_class
      @adapter = adapter.to_s
      @results = results.select { |result| result.job_class == job_class.name && result.adapter["name"] == @adapter }
    end

    def rules
      @rules ||= active_job? ? active_job_rules : []
    end

    def backend
      @backend ||= send(:"#{adapter}_policy")
    rescue NoMethodError
      @backend = { "attempts" => nil, "source" => "unknown for #{adapter}", "queue" => nil }
    end

    def max_attempts(error = "StandardError")
      rule = rule_for(error)
      return 1 if rule&.kind == "discard"

      own = rule ? rule.attempts : 1
      return own if %w[unlimited unknown].include?(own)
      return own if rule&.handled
      return "unknown" if backend["attempts"].nil?
      return "unlimited" if backend["attempts"] == "unlimited"

      own + backend["attempts"]
    end

    def findings
      @findings ||= [*missing_policy, *unbounded, *hidden_rules, *nested, *many, *moved] + observed_findings
    end

    def observations
      @observations ||= @results.map do |result|
        waits = result.timeline.filter_map { |event| event["wait"] if event["event"] == "retry_observed" }
        routes = result.timeline.filter_map { |event| event["requested_queue"] if event["event"] == "retry_routed" }.uniq
        {
          "scenario" => result.name, "status" => result.status.to_s, "attempts" => result.attempts, "job_outcome" => result.job_outcome&.to_s,
          "mechanism" => result.facts["retry_mechanism"], "waits" => waits, "queues" => routes
        }
      end
    end

    def to_h
      {
        "job" => job_class.name, "adapter" => adapter, "declared" => rules.map(&:to_h), "backend" => backend, "max_attempts" => max_attempts,
        "observed" => observations, "findings" => findings.map(&:to_h)
      }
    end

    def to_text
      lines = ["#{job_class.name} on #{adapter}"]
      rules.each { |rule| lines << "  declared: #{sentence(rule)}" }
      lines << "  declared: no retry_on or discard_on" if rules.empty? && active_job?
      lines << "  backend: #{backend["source"]}"
      lines << "  up to #{max_attempts} attempt(s) for a StandardError"
      observations.each { |item| lines << "  observed: #{item["attempts"]} attempt(s), ended as #{item["job_outcome"] || "unknown"} in #{item["scenario"]}" }
      lines << "  observed: nothing yet; run retry_after_failure or retry_exhaustion and pass the report" if observations.empty?
      findings.each { |finding| lines << "  #{finding.kind.tr("_", " ")} (#{finding.basis}): #{finding.detail}" }
      Redactor.scrub(lines.join("\n"), limit: 100_000)
    end

    private

    def active_job?
      defined?(::ActiveJob::Base) && job_class < ::ActiveJob::Base
    end

    def active_job_rules
      job_class.rescue_handlers.group_by(&:last).map { |handler, entries| rule_from(handler, entries.map(&:first)) }
    end

    def rule_from(handler, exceptions)
      return Rule.new(kind: "custom", exceptions: exceptions, attempts: "unknown", wait: nil, queue: nil) unless built_in?(handler)

      scope = handler.binding
      return Rule.new(kind: "discard", exceptions: exceptions, attempts: 1, wait: nil, queue: nil) unless scope.local_variable_defined?(:attempts)

      attempts = scope.local_variable_get(:attempts)
      Rule.new(
        kind: "retry", exceptions: exceptions, attempts: attempts == :unlimited ? "unlimited" : attempts,
        wait: wait_text(scope.local_variable_get(:wait)), queue: scope.local_variable_get(:queue)&.to_s,
        handled: scope.eval("block_given?", __FILE__, __LINE__)
      )
    end

    def built_in?(handler)
      handler.is_a?(Proc) && handler.source_location&.first.to_s.match?(SOURCE)
    end

    def wait_text(wait)
      return "computed" if wait.respond_to?(:call)

      wait.is_a?(Symbol) ? wait.to_s : wait.to_f
    end

    def sentence(rule)
      names = rule.exceptions.join(", ")
      return "discard_on #{names}" if rule.kind == "discard"
      return "rescue_from #{names} with its own code, which JobGuard cannot read" if rule.kind == "custom"

      ["retry_on #{names}, #{rule.attempts} attempt(s), wait #{rule.wait}", rule.queue && "queue #{rule.queue}",
       rule.handled ? "then its own block" : nil].compact.join(", ")
    end

    def rule_for(name)
      error = constant(name)
      rules.reverse.find { |rule| rule.exceptions.any? { |item| covers?(constant(item), error) } }
    end

    def constant(name)
      Object.const_get(name)
    rescue NameError
      nil
    end

    def covers?(wide, narrow)
      !wide.nil? && !narrow.nil? && narrow <= wide
    end

    def sidekiq_policy
      options = job_class.respond_to?(:get_sidekiq_options) ? job_class.get_sidekiq_options : {}
      setting = options.fetch("retry", true)
      count = { true => ::Sidekiq.default_configuration[:max_retries] || SIDEKIQ_DEFAULT, false => 0, nil => 0 }.fetch(setting, setting)
      source = count.to_i.zero? ? "Sidekiq does not retry this job" : "Sidekiq retries up to #{count} time(s) after an error leaves the job"
      { "attempts" => count.to_i, "source" => source, "queue" => options["retry_queue"]&.to_s }
    end

    def solid_queue_policy
      { "attempts" => 0, "source" => "Solid Queue does not retry by itself; a failed job waits for someone to retry it", "queue" => nil }
    end

    def good_job_policy
      unlimited = ::GoodJob.retry_on_unhandled_error ? true : false
      source = unlimited ? "GoodJob retries every unhandled error without a limit" : "GoodJob does not retry unhandled errors"
      { "attempts" => unlimited ? "unlimited" : 0, "source" => source, "queue" => nil }
    end

    def finding(kind, detail, basis = "declared")
      Finding.new(kind: kind, basis: basis, detail: detail)
    end

    def missing_policy
      return [] if rules.any? { |rule| rule.kind != "discard" } || backend["attempts"] != 0

      [finding("never_retries", "no automatic retry is declared, so one temporary error ends the job")]
    end

    def unbounded
      found = rules.select { |rule| rule.attempts == "unlimited" }.map { |rule| "retry_on #{rule.exceptions.join(", ")} has no limit" }
      found << backend["source"] if backend["attempts"] == "unlimited"
      found.map { |detail| finding("unbounded", detail) }
    end

    def hidden_rules
      rules.each_with_index.flat_map do |rule, index|
        rules.drop(index + 1).flat_map do |later|
          hidden = rule.exceptions.select { |name| later.exceptions.any? { |wide| covers?(constant(wide), constant(name)) } }
          hidden.map do |name|
            finding("conflict", "#{sentence(later)} is declared later and also covers #{name}, so the earlier #{rule.kind}_on is never used")
          end
        end
      end
    end

    def nested
      own = rules.select { |rule| rule.kind == "retry" && !rule.handled && rule.attempts.is_a?(Integer) }
      return [] if own.empty? || !backend["attempts"].is_a?(Integer) || backend["attempts"].zero?

      detail = "after the last retry_on attempt the error reaches #{adapter}, which retries again: up to #{max_attempts(own.last.exceptions.first)} attempts " \
               "in total"
      [finding("nested_retries", detail)]
    end

    def many
      count = max_attempts
      count.is_a?(Integer) && count > MANY_ATTEMPTS ? [finding("many_attempts", "one job can run #{count} times")] : []
    end

    def moved
      queues = rules.filter_map(&:queue) + [backend["queue"]].compact
      queues.uniq.map { |queue| finding("queue_change", "retries move to the queue #{queue}; a worker has to listen to it") }
    end

    def observed_findings
      @results.select { |result| result.scenario == "retry_exhaustion" && Drift::DECIDED.include?(result.status) }.filter_map do |result|
        error = Array(result.definition&.fetch("faults", nil)).first&.fetch("error", nil) || "JobGuard::InjectedFault"
        limit = max_attempts(error)
        next if limit == result.attempts || !limit.is_a?(Integer)

        finding("unexpected_attempts", "#{limit} attempt(s) are declared for #{error}, #{result.attempts} were observed in #{result.name}", "observed")
      end
    end
  end
end
