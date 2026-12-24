require "jobguard"
require "jobguard/worker/runtime"
require "jobguard/worker/instrumentation"
require "jobguard/worker/lineage"
require "jobguard/worker/hooks"

module JobGuard
  module Worker
    RUNNER_WATCH_INTERVAL = 1

    class << self
      def boot!(env = ENV)
        Infrastructure::Preflight.verify_environment!(env)
        Infrastructure::Preflight.verify_opt_in!(env)
        @ownership_handle = File.open(File.join(env.fetch("JOBGUARD_RUN_DIR"), Infrastructure::ResourceManifest::WORKER_HANDLE), File::CREAT | File::RDWR,
                                      0o600)
        settings = JSON.parse(File.read(File.join(env.fetch("JOBGUARD_RUN_DIR"), "worker.json")))
        srand(settings.fetch("seed"))
        runtime = build_runtime(env)
        JobGuard.worker_runtime = runtime
        Instrumentation.install(runtime)
        Hooks.install(runtime, runtime.plan)
        watch_runner(settings.fetch("runner_pid"))
        require settings["library"] if settings["library"]
        Adapters.fetch(settings.fetch("adapter").to_sym).run_worker(runtime, settings)
      end

      private

      def build_runtime(env)
        directory = env.fetch("JOBGUARD_RUN_DIR")
        run_id = env.fetch("JOBGUARD_RUN_ID")
        journal = Infrastructure::EventJournal.new(File.join(directory, "journal.jsonl"), run_id: run_id, source: "worker")
        plan = Faults::Plan.load(File.join(directory, "plan.json"))
        raise ConfigurationError, "the fault plan belongs to another run" unless plan.run_id == run_id

        Runtime.new(journal: journal, plan: plan, worker_id: env["JOBGUARD_WORKER_ID"])
      end

      def watch_runner(runner_pid)
        worker_pid = Process.pid
        Thread.new do
          sleep(RUNNER_WATCH_INTERVAL) while Infrastructure::ProcessTable.running?(runner_pid)
          Process.kill(:TERM, worker_pid)
          sleep(10)
          Process.kill(:KILL, -worker_pid)
        end
      end
    end
  end
end
