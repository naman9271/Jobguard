module JobGuard
  module Commands
    autoload :Badge, "jobguard/commands/badge"
    autoload :Base, "jobguard/commands/base"
    autoload :Bundle, "jobguard/commands/bundle"
    autoload :Chaos, "jobguard/commands/chaos"
    autoload :Diff, "jobguard/commands/diff"
    autoload :Drift, "jobguard/commands/drift"
    autoload :Graph, "jobguard/commands/graph"
    autoload :Impact, "jobguard/commands/impact"
    autoload :Matrix, "jobguard/commands/matrix"
    autoload :Migrate, "jobguard/commands/migrate"
    autoload :Passport, "jobguard/commands/passport"
    autoload :Replay, "jobguard/commands/replay"
    autoload :Report, "jobguard/commands/report"
    autoload :Retries, "jobguard/commands/retries"
    autoload :Scenarios, "jobguard/commands/scenarios"
    autoload :Timeline, "jobguard/commands/timeline"

    def self.fetch(name)
      const_get(name.capitalize)
    end
  end
end
