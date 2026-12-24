require "jobguard"
require "rspec/core"

module JobGuard
  module Integrations
    class ContractRun
      attr_reader :session

      def initialize(adapter, job_class, arguments, **settings)
        JobGuard.adapter_override = adapter.to_sym
        config = JobGuard.configuration.with(write_reports: false, **settings)
        spec = ScenarioBuilder.new(:baseline, config: config).job(job_class, *arguments).expect("contract", equals: true) { true }.build
        @session = Session.new(run_id: Runner.generate_run_id, config: config, spec: spec, adapter: Adapters.fetch(adapter))
      end

      def adapter
        session.adapter
      end

      def open
        adapter.preflight!(Runner::PreflightContext.new(config: session.config, target: session.target))
        session.prepare!
        yield session
      ensure
        close
      end

      def close
        failures = session.manifest ? session.manifest.release_all : []
        FileUtils.remove_entry(session.run_dir) if session.run_dir && File.directory?(session.run_dir)
        raise failures.first if failures.any?
      end
    end
  end
end

RSpec.shared_examples "a JobGuard adapter" do
  let(:run) { JobGuard::Integrations::ContractRun.new(adapter_name, *job) }
  let(:adapter) { run.adapter }

  it "declares its version and an answer for every scenario" do
    capabilities = adapter.capabilities

    expect(capabilities.version).to match(/\A\d+\.\d+/)
    expect(capabilities.entries.map(&:scenario)).to eq(JobGuard::Scenarios.ids)
    expect(capabilities.entries.reject(&:supported?).map(&:note)).to all(be_a(String))
    expect(capabilities).to be_supports(:baseline)
  end

  it "describes its stores without revealing where they are" do
    adapter.stores.each do |store|
      expect(store.endpoint.to_h.keys).to contain_exactly("role", "store", "fingerprint")
      expect(store).to respond_to(:read_marker, :write_marker, :empty?, :verify_host!)
    end
  end

  it "delivers to a separate process, reports a final state, and stops cleanly" do
    supervisor = run.session.supervisor
    run.open do |session|
      session.begin_deadline!
      session.boot_workers!
      ready = session.journal.events("worker_ready")
      expect(ready.map(&:pid)).not_to include(Process.pid)
      expect(supervisor.owner_of(ready.first.pid)).to eq(supervisor.workers.first)

      handle = session.deliver
      expect(session.settle(handle)).to eq(:completed)
      expect(session.attempts(handle).map(&:state)).to eq([:finished])
      expect(session.attempts(handle).map(&:pid)).not_to include(Process.pid)
    end
    expect(supervisor.workers.flat_map(&:members)).to be_empty
  end

  it "sees a waiting job and removes only its own on cleanup" do
    neighbour = JobGuard::Integrations::ContractRun.new(adapter_name, *job)
    neighbour.open do |other|
      foreign = other.deliver
      own = nil
      run.open do |session|
        own = session.deliver
        expect(adapter.observe(own, session).state).to eq(:pending)
      end
      expect(adapter.observe(own, run.session).state).to eq(:absent)
      expect(neighbour.adapter.observe(foreign, other).state).to eq(:pending)
    end
  end

  it "gives up on a worker that does not become ready in time" do
    impatient = JobGuard::Integrations::ContractRun.new(adapter_name, *job, boot_timeout_seconds: 0.05)

    expect { impatient.open(&:boot_workers!) }.to raise_error(JobGuard::WorkerBootError)
    expect(impatient.session.supervisor.workers.flat_map(&:members)).to be_empty
  end

  it "reports unsupported jobs instead of trying them" do
    target = Struct.new(:kind, :job_class).new(:unknown_kind, Object)

    expect { adapter.verify_target!(target) }.to raise_error(JobGuard::UnsupportedError)
  end
end
