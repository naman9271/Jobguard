module JobGuard
  module Scenarios
    autoload :Base, "jobguard/scenarios/base"
    autoload :Baseline, "jobguard/scenarios/baseline"
    autoload :DuplicateReplay, "jobguard/scenarios/duplicate_replay"
    autoload :RetryAfterFailure, "jobguard/scenarios/retry_after_failure"
    autoload :ConcurrentReplay, "jobguard/scenarios/concurrent_replay"
    autoload :Transactional, "jobguard/scenarios/transactional"
    autoload :TransactionCommit, "jobguard/scenarios/transaction_commit"
    autoload :TransactionRollback, "jobguard/scenarios/transaction_rollback"
    autoload :Interruption, "jobguard/scenarios/interruption"
    autoload :WorkerInterrupt, "jobguard/scenarios/worker_interrupt"
    autoload :HardKill, "jobguard/scenarios/hard_kill"
    autoload :RetryExhaustion, "jobguard/scenarios/retry_exhaustion"
    autoload :DependencyFailure, "jobguard/scenarios/dependency_failure"
    autoload :InjectedFaults, "jobguard/scenarios/injected_faults"
    autoload :Overlap, "jobguard/scenarios/overlap"
    autoload :Workflow, "jobguard/scenarios/workflow"
    autoload :FaultInjection, "jobguard/scenarios/fault_injection"

    CLASSES = %i[
      Baseline DuplicateReplay RetryAfterFailure ConcurrentReplay TransactionCommit TransactionRollback
      WorkerInterrupt HardKill RetryExhaustion DependencyFailure Workflow FaultInjection
    ].freeze

    def self.all
      @all ||= CLASSES.to_h { |name| const_get(name).then { |scenario| [scenario.id, scenario] } }.freeze
    end

    def self.ids
      all.keys
    end

    def self.fetch(name)
      all[name.to_s.to_sym] || raise(DefinitionError, "unknown scenario #{name.inspect}; available: #{ids.join(", ")}")
    end
  end
end
