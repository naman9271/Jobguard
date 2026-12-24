module JobGuard
  module Integrations
    module TransactionalTests
      def self.disable(base)
        base.use_transactional_tests = false if base.respond_to?(:use_transactional_tests=)
      end
    end
  end
end
