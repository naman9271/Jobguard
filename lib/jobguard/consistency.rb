module JobGuard
  module Consistency
    module_function

    def problems(result)
      [*status_problems(result), *assertion_problems(result), *definition_problems(result), *reference_problems(result)]
    end

    def status_problems(result)
      expected = expected_status(result)
      return [] if expected.include?(result.status)

      ["its status is #{result.status}, but its evidence says #{expected.join(" or ")}"]
    end

    def expected_status(result)
      categories = result.errors.map { |error| error["category"] }
      return [Status::INFRASTRUCTURE_ERROR] if (categories - %w[unsupported inconclusive]).any? || !result.cleanup_complete
      return [Status::UNSUPPORTED] if categories.include?("unsupported")
      return [Status::INCONCLUSIVE] if categories.any? || !complete?(result)

      [violated?(result) ? Status::FAILED : Status::PASSED]
    end

    def assertion_problems(result)
      wrong = result.assertions.select { |item| item.passed? && comparable?(item.actual) && refuted?(item) }
      wrong.map { |item| "#{item.name.inspect} is marked as passed, but it observed #{item.actual.inspect}" }
    end

    def comparable?(value)
      case value
      when Integer, Float, true, false, nil then true
      else false
      end
    end

    def refuted?(item)
      case item.comparator.to_s
      when "equals" then comparable?(item.expected) && item.actual != item.expected
      when "at_least" then numbers?(item) && item.actual < item.expected
      when "at_most" then numbers?(item) && item.actual > item.expected
      else false
      end
    end

    def numbers?(item)
      [item.actual, item.expected].all?(Numeric)
    end

    def complete?(result)
      result.assertions.any? && result.requirements.all?(&:satisfied)
    end

    def violated?(result)
      result.violations.any? || !result.assertions.all?(&:passed?)
    end

    def definition_problems(result)
      return [] unless result.definition && result.fingerprint
      return [] if Fingerprint.short(result.definition) == result.fingerprint["definition"]

      ["its definition does not match its fingerprint"]
    end

    def reference_problems(result)
      deliveries = result.lineage.map { |job| job["delivery"] }
      strangers = result.timeline.filter_map { |event| event["delivery"] }.uniq - deliveries
      return [] if deliveries.empty? || deliveries.size >= Runner::LINEAGE_LIMIT || strangers.empty?

      ["its timeline mentions deliveries that are not listed"]
    end
  end
end
