module JobGuard
  module Scenarios
    class DependencyFailure < Base
      describe :dependency_failure, "S11", "A local HTTP dependency fails first and recovers later"

      def validate!
        return if spec.dependency

        raise DefinitionError, "dependency_failure needs .dependency(env: \"NAME_OF_URL_VARIABLE\", plan: [503, :ok])"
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
        session.evidence.require("the job tried again after a failure", fixture.requests.size > failures, "retried #{retry_style(session, handle)}")
        verify_delivery(session, handle)
        require_worker_process(session)
      end

      private

      def retry_style(session, handle)
        session.attempts(handle).size > 1 ? "through the queue" : "inside one attempt"
      end
    end
  end
end
