require "active_job"

RSpec.describe JobGuard::JobTarget do
  def refusal(error = JobGuard::DefinitionError)
    yield
    nil
  rescue error => e
    e.message
  end

  describe JobGuard::JobTarget::SidekiqTarget do
    let(:pushes) { [] }

    before do
      stub_const("Sidekiq::Job", Module.new)
      recorded = pushes
      stub_const("NativeJob", Class.new do
        include Sidekiq::Job

        singleton_class.attr_accessor :get_sidekiq_options, :jid
        define_singleton_method(:set) do |**options|
          recorded << options
          self
        end
        define_singleton_method(:perform_async) { |*args| recorded.last[:args] = args and jid }
      end)
      NativeJob.get_sidekiq_options = {}
      NativeJob.jid = "abc"
    end

    it "only takes arguments that survive the trip through Redis" do
      loop_back = []
      loop_back << loop_back

      expect(refusal { JobGuard::JobTarget.build(NativeJob, [1], { a: 1 }, nil) }).to include("cannot take keyword arguments")
      expect(refusal { JobGuard::JobTarget.build(NativeJob, [:symbol], {}, nil) }).to include("plain JSON types")
      expect(refusal { JobGuard::JobTarget.build(NativeJob, [Float::NAN], {}, nil) }).to include("cannot be converted to JSON")
      expect(refusal { JobGuard::JobTarget.build(NativeJob, [loop_back], {}, nil) }).to include("cannot be converted to JSON")
      expect(refusal { JobGuard::JobTarget.build(NativeJob, [], {}, proc { :late }).arguments }).to include("plain JSON types")
    end

    it "keeps retries on the queue of the run" do
      target = JobGuard::JobTarget.build(NativeJob, ["x", 1], {}, nil)
      expect(target.enqueue("run")).to eq(%w[abc abc])
      NativeJob.get_sidekiq_options = { "retry_queue" => "low" }
      target.enqueue("run")

      expect(pushes).to eq([{ queue: "run", args: ["x", 1] }, { queue: "run", retry_queue: "run", args: ["x", 1] }])
    end

    it "notices a push that middleware stopped" do
      NativeJob.jid = nil

      target = JobGuard::JobTarget.build(NativeJob, [], {}, nil)

      expect(refusal(JobGuard::EnqueueError) { target.enqueue("run") }).to include("not accepted by Sidekiq")
      expect(refusal(JobGuard::UnsupportedError) { target.perform_directly }).to include("only available for Active Job")
    end
  end

  describe JobGuard::JobTarget::ActiveJobTarget do
    before do
      stub_const("StoppedJob", Class.new(ActiveJob::Base) do
        before_enqueue { throw(:abort) }
        def perform; end
      end)
      stub_const("RefusedJob", Class.new(ActiveJob::Base) do
        def enqueue(*)
          self.enqueue_error = ActiveJob::EnqueueError.new("password=hunter2")
          nil
        end
      end)
    end

    it "says why the queue did not accept the job, without its message" do
      stopped = refusal(JobGuard::EnqueueError) { JobGuard::JobTarget.build(StoppedJob, [], {}, nil).enqueue("run") }
      refused = refusal(JobGuard::EnqueueError) { JobGuard::JobTarget.build(RefusedJob, [], {}, nil).enqueue("run") }

      expect(stopped).to include("a callback aborted the enqueue")
      expect(refused).to include("ActiveJob::EnqueueError").and(satisfy { |text| !text.include?("hunter2") })
    end
  end
end
