module TestHooks
  def self.checkpoint(name)
    JobGuard.checkpoint(name) if defined?(JobGuard)
  end
end
