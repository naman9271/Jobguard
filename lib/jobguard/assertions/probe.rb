require "timeout"

module JobGuard
  module Assertions
    Assertion = Data.define(:name, :comparator, :expected, :actual, :passed) do
      def passed?
        passed
      end

      def to_h
        {
          "name" => Redactor.scrub(name, limit: 200),
          "comparator" => comparator.to_s,
          "expected" => Redactor.value(expected),
          "actual" => Redactor.value(actual),
          "passed" => passed
        }
      end
    end

    class Probe
      COMPARATORS = {
        equals: ->(actual, expected) { actual == expected },
        at_least: ->(actual, expected) { actual >= expected },
        at_most: ->(actual, expected) { actual <= expected },
        between: ->(actual, expected) { expected.cover?(actual) },
        satisfies: ->(actual, expected) { expected.call(actual) }
      }.freeze

      attr_reader :name, :comparator, :expected

      def initialize(name, comparison, block)
        raise DefinitionError, "expect needs a name" if name.to_s.strip.empty?
        raise DefinitionError, "expect(#{name.inspect}) needs a block that returns the observed value" unless block

        unless comparison.size == 1 && COMPARATORS.key?(comparison.keys.first)
          raise DefinitionError, "expect(#{name.inspect}) needs exactly one of: #{COMPARATORS.keys.join(", ")}"
        end

        @name = name.to_s
        @comparator, @expected = comparison.first
        @block = block
        raise DefinitionError, "satisfies needs a callable" if comparator == :satisfies && !expected.respond_to?(:call)
        raise DefinitionError, "between needs a Range" if comparator == :between && !expected.is_a?(Range)
      end

      def to_h
        { "name" => Redactor.scrub(name, limit: 200), "comparator" => comparator.to_s, "expected" => Redactor.value(reported_expectation) }
      end

      def evaluate(observations, timeout:)
        actual, passed = Timeout.timeout(timeout) do
          value = @block.arity.zero? ? @block.call : @block.call(observations)
          [value, COMPARATORS.fetch(comparator).call(value, expected) ? true : false]
        end
        Assertion.new(name: name, comparator: comparator, expected: reported_expectation, actual: actual, passed: passed)
      rescue *FATAL
        raise
      rescue Exception => e
        raise ProbeError, "probe #{name.inspect} did not finish within #{timeout.round(1)}s" if e.instance_of?(Timeout::Error)

        raise ProbeError, "probe #{name.inspect} raised #{e.class}: #{Redactor.scrub(e.message, limit: 300)}"
      end

      private

      def reported_expectation
        case comparator
        when :satisfies then "custom predicate"
        when :between then expected.to_s
        else expected
        end
      end
    end
  end
end
