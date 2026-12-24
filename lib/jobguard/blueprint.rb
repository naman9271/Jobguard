module JobGuard
  module Blueprint
    module_function

    def of(spec)
      {
        "scenario" => spec.scenario.id.to_s,
        "job" => spec.target.class_name,
        "faults" => spec.faults.map { |fault| fault_of(fault) },
        "expectations" => spec.probes.map(&:to_h),
        "expected_outcome" => spec.expected_outcome.to_s,
        "expected_attempts" => spec.expected_attempts,
        "recovery" => spec.recovery.to_s,
        "deliveries" => spec.deliveries,
        "timeout_seconds" => spec.timeout,
        "dependency" => dependency_of(spec.dependency),
        "idempotency" => spec.idempotency&.kind&.to_s,
        "workflow" => spec.workflow&.to_h
      }
    end

    def fault_of(fault)
      {
        "type" => fault.type.to_s, "checkpoint" => fault.checkpoint, "error" => fault.error_class, "attempt" => fault.attempt,
        "times" => fault.times, "seconds" => fault.seconds, "job" => fault.job_class
      }.compact
    end

    def dependency_of(dependency)
      dependency && { "name" => dependency.fetch(:name), "env" => dependency.fetch(:env), "plan" => dependency.fetch(:plan).map(&:to_s) }
    end
  end
end
