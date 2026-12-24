module JobGuard
  module Commands
    class Migrate < Matrix
      takes "assess scenarios.rb --from sidekiq --to solid_queue", formats: %w[text json]

      private

      def add_options(options)
        options.on("--app PATH", "Application root (default: current directory)") { |value| @options[:app] = File.expand_path(value) }
        options.on("--config PATH", "JobGuard configuration file") { |value| @options[:config] = value }
        options.on("--from NAME", "Adapter in use today") { |value| @options[:from] = value }
        options.on("--to NAME", "Adapter to move to") { |value| @options[:to] = value }
        add_run_options(options)
      end

      def run(argv)
        usage!("migrate only knows assess; it never moves jobs") unless argv.shift == "assess"
        collect_files(argv)
        usage!("migrate assess needs --from and --to") unless @options[:from] && @options[:to]
        migration = Migration.new(comparison([@options[:from], @options[:to]]).call, from: @options[:from], to: @options[:to])
        show(migration)
        migration.exit_code
      end
    end
  end
end
