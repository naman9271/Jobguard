module JobGuard
  module Scenarios
    class Workflow < Base
      include InjectedFaults

      describe :workflow, "S12", "A job and every job it enqueues, checked against the expected steps"

      class << self
        def fault_types
          %i[raise_once raise_times raise_always delay]
        end

        def several_faults?
          true
        end

        def repeatable?
          true
        end

        def takes_dependency?
          true
        end
      end

      def follows_children?
        true
      end

      def worker_concurrency
        spec.workflow.threads
      end

      def validate!
        raise DefinitionError, "workflow needs .workflow { |flow| flow.step SomeJob }" unless spec.workflow
        raise DefinitionError, "workflow deliveries are always sequential" if spec.deliveries.fetch("concurrent")

        spec.workflow.validate!(spec.target.class_name)
      end

      def faults(session)
        planned_faults(session)
      end

      def execute(session)
        handles = Array.new(spec.deliveries.fetch("count")) { deliver_and_settle(session) }
        @settled = session.children_settled?
        require_faults(session)
        require_dependency(session) if spec.dependency
        handles.each do |handle|
          require_retry_policy(session, handle)
          verify_delivery(session, handle)
        end
        require_worker_process(session)
        check_workflow(session)
      end

      private

      def check_workflow(session)
        report = WorkflowReport.new(workflow: spec.workflow, session: session, settled: @settled)
        session.workflow_report = report.to_h
        detail = "#{session.children.size} job(s) enqueued by the workflow"
        detail += ", still unfinished: #{report.unfinished.tally.map { |job, count| "#{count} #{job}" }.join(", ")}" unless @settled
        session.evidence.require("the workflow came to rest", @settled, detail)
        unknown = report.unknown_origins
        detail = "nothing shows which job enqueued #{unknown.uniq.join(", ")}" if unknown.any?
        session.evidence.require("the origin of every step is known", unknown.empty?, unknown.any? ? detail : nil)
        report.violations.each { |violation| session.evidence.violate(violation) }
      end
    end
  end
end
