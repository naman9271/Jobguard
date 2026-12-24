module JobGuard
  module Scenarios
    class Transactional < Base
      def validate!
        raise DefinitionError, "#{id} needs Active Record" unless defined?(::ActiveRecord::Base)
      end

      private

      def connection_class
        spec.transaction&.fetch(:on) || ::ActiveRecord::Base
      end

      def in_transaction(session)
        handle = nil
        connection_class.transaction do
          session.journal.append("transaction_opened")
          body = spec.transaction&.fetch(:body)
          session.bounded { body.call } if body
          handle = session.deliver
          observe_before_end(session, handle)
          yield handle
        end
        handle
      end

      def observe_before_end(session, handle)
        visible = false
        session.pause(session.config.transaction_hold_seconds) do
          visible ||= session.observe_from_another_connection(handle).state != :absent
          false
        end
        @started_early = started?(session, handle)
        session.evidence.record("queued_before_transaction_end", visible || @started_early)
      end

      def started?(session, handle)
        session.attempts(handle).any?
      end

      def record_policy(session)
        job_class = spec.target.job_class
        policy = job_class.respond_to?(:enqueue_after_transaction_commit) ? job_class.enqueue_after_transaction_commit : nil
        session.evidence.record("enqueue_after_transaction_commit", policy.is_a?(Symbol) ? policy.to_s : policy)
        session.evidence.record("queue_topology", session.adapter.topology) if session.adapter.topology
      end
    end
  end
end
