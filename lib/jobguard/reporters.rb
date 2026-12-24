module JobGuard
  module Reporters
    autoload :Json, "jobguard/reporters/json"
    autoload :Text, "jobguard/reporters/text"
    autoload :Junit, "jobguard/reporters/junit"
    autoload :Html, "jobguard/reporters/html"

    FORMATS = { "text" => :Text, "json" => :Json, "junit" => :Junit, "html" => :Html }.freeze

    def self.render(format, results)
      name = FORMATS[format.to_s] || raise(ConfigurationError, "unknown report format #{format.inspect}; use #{FORMATS.keys.join(", ")}")
      const_get(name).render(results)
    end
  end
end
