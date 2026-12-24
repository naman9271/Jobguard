module JobGuard
  module Commands
    class Retries < Base
      takes "--job PaymentJob"

      private

      def add_options(options)
        add_project_options(options)
        add_report_option(options)
        options.on("--job NAME", "Job class, can be repeated (default: every job in the report or the application)") do |value|
          (@options[:jobs] ||= []) << value
        end
      end

      def run(argv)
        no_more!(argv)
        results = @options[:report] ? ReportFile.read(@options[:report]).results : []
        project.load!
        project.adapter.verify_installed!
        policies = classes(results).map { |job| RetryPolicy.new(job, adapter: project.adapter.name, results: results) }
        document = { "schema_version" => 1, "format" => "jobguard-retries", "jobs" => policies.map(&:to_h) }
        deliver(@options[:format] == "json" ? json(document) : "#{policies.map(&:to_text).join("\n\n")}\n")
        0
      end

      def classes(results)
        names = @options[:jobs] || results.filter_map(&:job_class).uniq
        found = names.empty? ? every_job : names.map { |name| job_class(name) }
        usage!("no job class was found; pass --job") if found.empty?
        found
      end

      def job_class(name)
        usage!("#{name.inspect} is not a class name") unless name.match?(/\A[A-Z]\w*(::[A-Z]\w*)*\z/)

        found = Object.const_get(name)
        return found if JobTarget.active_job?(found) || JobTarget.sidekiq_job?(found)

        usage!("#{name} is neither an Active Job class nor a Sidekiq::Job")
      rescue NameError
        usage!("the application has no class #{name}")
      end

      def runnable?(job)
        job.instance_method(:perform).owner != ::ActiveJob::Execution
      end

      def every_job
        ::Rails.application.eager_load! if defined?(::Rails) && ::Rails.respond_to?(:application) && ::Rails.application
        return [] unless defined?(::ActiveJob::Base)

        root = "#{File.expand_path(@options[:app])}/"
        ::ActiveJob::Base.descendants.select { |job| job.name && Object.const_source_location(job.name)&.first.to_s.start_with?(root) && runnable?(job) }
                         .sort_by(&:name)
      end
    end
  end
end
