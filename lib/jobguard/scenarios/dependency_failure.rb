module JobGuard
  module Scenarios
    class DependencyFailure < Base
      describe :dependency_failure, "S11", "A local HTTP dependency fails first and recovers later"

      def validate!
        raise DefinitionError, "dependency_failure needs .dependency(env: \"NAME_OF_URL_VARIABLE\", plan: [503, :ok])" unless spec.dependency
        return if Infrastructure::HttpFixture.failures_in(spec.dependency.fetch(:plan)).positive?

        raise DefinitionError, "a dependency plan needs at least one failure, such as 503, :timeout or :accept_then_drop"
      end

      def execute(session)
        handle = deliver_and_settle(session)
        fixture = session.dependency
        failures = fixture.failed_requests
        session.evidence.record("requests", fixture.requests.size)
        session.evidence.record("accepted_requests", fixture.accepted_requests)
        session.evidence.record("accepted_effects", fixture.accepted_effects)
        session.evidence.require("the job called the local dependency", fixture.requests.any?, "#{fixture.requests.size} request(s)")
        session.evidence.require("every planned failure was served", failures >= fixture.planned_failures, "#{failures} of #{fixture.planned_failures}")
        requeued = session.attempts(handle).size > 1
        retried = fixture.retried_after_failure?(anywhere: requeued)
        session.evidence.require("the job tried again after a failure", retried, retry_detail(retried, requeued))
        verify_delivery(session, handle)
        require_worker_process(session)
      end

      private

      def retry_detail(retried, requeued)
        return "the last failed request was not repeated" unless retried

        requeued ? "retried through the queue" : "retried inside one attempt"
      end
    end
  end
end
