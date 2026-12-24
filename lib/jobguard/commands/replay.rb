module JobGuard
  module Commands
    class Replay < Base
      takes "failure-bundle.json"

      private

      def add_options(options)
        add_project_options(options)
        options.on("--file PATH", "Scenario file to use instead of the recorded one, can be repeated") { |value| @options[:files] << value }
        options.on("--times COUNT", Integer, "Try up to COUNT times until the failure shows again (default: 1)") { |value| @options[:times] = value }
      end

      def run(argv)
        path = argv.shift || usage!("replay needs a bundle file")
        no_more!(argv)
        times = @options[:times] || 1
        usage!("--times must be between 1 and #{JobGuard::Replay::MAX_TIMES}") unless times.between?(1, JobGuard::Replay::MAX_TIMES)

        replay = JobGuard::Replay.read(path)
        @options[:adapter] ||= replay.adapter
        files = @options[:files].any? ? @options[:files] : [replay.source(@options[:app])]
        project.define(files)
        JobGuard.override(**replay.settings)
        replay.run(JobGuard.definitions, times: times) { |definition| run_definitions([definition]).first }
        show(replay)
        replay.exit_code
      end
    end
  end
end
