require "jobguard"
require "jobguard/integrations/transactional_tests"
require "rspec/core"
require "rspec/matchers"

module JobGuard
  module Integrations
    module RSpec
      module Matchers
        extend ::RSpec::Matchers::DSL

        matcher :be_reliable do
          match { |result| result.is_a?(JobGuard::Result) && result.success? }

          failure_message do |result|
            next "expected a JobGuard::Result, got #{result.class}" unless result.is_a?(JobGuard::Result)

            "[#{result.status}] #{result.name}\n#{result.reasons.map { |reason| "  - #{reason}" }.join("\n")}\n\n#{Reporters::Text.render_one(result)}"
          end

          failure_message_when_negated { |result| "expected #{result.name} not to pass, but it did" }
        end
      end

      module Group
        def self.included(base)
          TransactionalTests.disable(base)
        end
      end

      def self.install
        ::RSpec.configure do |config|
          config.include Matchers, :jobguard
          config.include Group, :jobguard
        end
      end
    end
  end
end

JobGuard::Integrations::RSpec.install
