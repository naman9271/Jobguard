require "jobguard"
require "jobguard/integrations/transactional_tests"
require "minitest"

module JobGuard
  module Integrations
    module Minitest
      class ScenarioError < StandardError; end

      def self.included(base)
        TransactionalTests.disable(base)
      end

      def assert_reliable(result)
        raise ArgumentError, "expected a JobGuard::Result, got #{result.class}" unless result.is_a?(JobGuard::Result)

        report = Reporters::Text.render_one(result)
        skip("[unsupported] #{result.name}: #{result.reasons.join("; ")}") if result.skipped?
        raise ScenarioError, "[#{result.status}] #{result.name}\n#{report}" unless result.success? || result.failed?

        assert(result.success?, "[failed] #{result.name}\n#{report}")
        result
      end
    end
  end

  MinitestAssertions = Integrations::Minitest
end
