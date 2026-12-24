module JobGuard
  module Worker
    module Hooks
      BUSY = :jobguard_hook

      class << self
        attr_accessor :runtime

        def install(runtime, plan)
          self.runtime = runtime
          install_transactions if Faults::Plan::TRANSACTION_CHECKPOINTS.any? { |name| plan.targets?(name) }
          install_requests if Faults::Plan::REQUEST_CHECKPOINTS.any? { |name| plan.targets?(name) }
        end

        def reach(name)
          return if Thread.current[BUSY] || Thread.current[Lineage::BUSY] || runtime.nil? || !runtime.running?

          begin
            Thread.current[BUSY] = true
            runtime.checkpoint(name)
          ensure
            Thread.current[BUSY] = nil
          end
        end

        private

        def install_transactions
          ActiveSupport.on_load(:active_record) do
            ::ActiveRecord::ConnectionAdapters::TransactionManager.prepend(TransactionStart)
            ::ActiveRecord::ConnectionAdapters::RealTransaction.prepend(TransactionCommit)
          end
        end

        def install_requests
          require "net/http"
          ::Net::HTTP.prepend(HttpRequest)
        end
      end

      module TransactionStart
        def within_new_transaction(**options, &)
          Hooks.reach(:before_transaction) if open_transactions.zero?
          super
        end
      end

      module TransactionCommit
        def commit
          real = materialized?
          Hooks.reach(:before_commit) if real
          super.tap { Hooks.reach(:after_commit) if real }
        end
      end

      module HttpRequest
        def request(*, &)
          return super unless started?

          Hooks.reach(:before_request)
          super.tap { Hooks.reach(:after_response) }
        end
      end
    end
  end
end
