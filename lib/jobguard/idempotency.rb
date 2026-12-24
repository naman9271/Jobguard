module JobGuard
  class Idempotency
    Kind = Data.define(:effect, :needs_state)

    KINDS = {
      payment: Kind.new(effect: "accepted charges", needs_state: true),
      email: Kind.new(effect: "sent emails", needs_state: false),
      webhook: Kind.new(effect: "accepted events", needs_state: false),
      database: Kind.new(effect: "stored records", needs_state: false),
      inventory: Kind.new(effect: "stock movements", needs_state: true),
      order: Kind.new(effect: "created orders", needs_state: false),
      subscription: Kind.new(effect: "active subscriptions", needs_state: true),
      api: Kind.new(effect: "accepted API operations", needs_state: false),
      file: Kind.new(effect: "written files", needs_state: false),
      business_transaction: Kind.new(effect: "completed transactions", needs_state: true)
    }.freeze

    attr_reader :kind, :times, :after_points, :effect_path

    def initialize(kind, times: 1)
      @kind = kind.to_s.to_sym
      raise DefinitionError, "unknown kind of effect #{kind.inspect}; available: #{KINDS.keys.join(", ")}" unless KINDS.key?(@kind)
      raise DefinitionError, "times must be a positive Integer" unless times.is_a?(Integer) && times.positive?

      @times = times
      @states = []
      @after_points = []
    end

    def accepted(&block)
      @accepted = block
      self
    end

    def requests(&block)
      @requests = block
      self
    end

    def keys(&block)
      @keys = block
      self
    end

    def after(*checkpoints)
      names = checkpoints.map { |name| Faults::Plan.checkpoint_name!(name) }
      early = names.find { |name| name.start_with?("before_") }
      raise DefinitionError, "check.after(#{early.inspect}) names a point before the effect" if early

      @after_points |= names
      self
    end

    def path(value)
      raise DefinitionError, "check.path needs the path of a request, such as \"/charges\"" unless value.is_a?(String) && value.start_with?("/")

      @effect_path = value
      self
    end

    def state(name = "local state", **comparison, &block)
      @states << Assertions::Probe.new("#{kind}: #{name}", comparison, block)
      self
    end

    alias preserves state

    def validate!(dependency:)
      raise DefinitionError, "check.path only applies to a scenario with a dependency" if effect_path && !dependency
      if @accepted.nil? && !dependency
        raise DefinitionError, "idempotent(#{kind.inspect}) needs check.accepted { ... }, a block that counts the #{definition.effect} where they are stored"
      end
      return unless definition.needs_state && @states.empty?

      raise DefinitionError,
            "idempotent(#{kind.inspect}) needs check.state(equals: ...) { ... }: one accepted effect is not enough when the local record is never updated"
    end

    def counted_elsewhere?
      !@accepted.nil? && effect_path.nil?
    end

    def probes
      @probes ||= [accepted_probe, keys_probe, *@states].compact.freeze
    end

    def summary(observations, assertions, repeated:)
      accepted = value_of(assertions, accepted_probe)
      keys = keys_probe && value_of(assertions, keys_probe)
      states = @states.map { |probe| assertions.find { |item| item.name == probe.name } }.compact
      requests = count_requests(observations)
      {
        "kind" => kind.to_s, "expected" => times, "attempts" => observations.attempt_count, "requests" => requests, "accepted" => accepted,
        "duplicates" => accepted && [accepted - times, 0].max, "distinct_keys" => keys,
        "reconciled" => states.empty? ? nil : states.all?(&:passed?), "repeated" => repeated,
        "verdict" => verdict(accepted, keys, states, repeated)
      }
    end

    private

    def definition
      KINDS.fetch(kind)
    end

    def accepted_probe
      block = @accepted
      @accepted_probe ||= Assertions::Probe.new(
        "#{kind}: #{definition.effect}", { equals: times }, ->(seen) { whole_number(block ? block.call : seen.accepted_effects(effect_path)) }
      )
    end

    def keys_probe
      return unless @keys

      block = @keys
      @keys_probe ||= Assertions::Probe.new("#{kind}: distinct idempotency keys", { equals: times }, ->(_) { distinct(block.call) })
    end

    def distinct(keys)
      raise ArgumentError, "check.keys must return a list" unless keys.respond_to?(:to_a)

      keys.to_a.each_with_index.map { |key, index| key.to_s.empty? ? [:missing, index] : key.to_s }.uniq.size
    end

    def whole_number(value)
      return value if value.is_a?(Integer) && !value.negative?

      raise ArgumentError, "the number of effects must be a whole number, got #{value.class}"
    end

    def count_requests(observations)
      return whole_number(@requests.call) if @requests

      observations.request_count
    end

    def value_of(assertions, probe)
      assertions.find { |item| item.name == probe.name }&.actual
    end

    def verdict(accepted, keys, states, repeated)
      return "unknown" if accepted.nil?
      return "duplicated" if accepted > times
      return "missing" if accepted < times
      return "changing_keys" if keys && keys != times
      return "not_reconciled" unless states.all?(&:passed?)

      repeated ? "held" : "not_exercised"
    end
  end
end
