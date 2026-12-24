require "digest"

module JobGuard
  module Infrastructure
    Endpoint = Data.define(:role, :store, :host, :port, :name) do
      def verify_allowed!(allowed_hosts)
        return self if allowed_hosts.include?(host.to_s.downcase)

        raise UnsafeEndpointError,
              "#{role} points at a host that is not in allowed_hosts; JobGuard only talks to disposable test services " \
              "(allowed: #{allowed_hosts.join(", ")})"
      end

      def fingerprint
        Digest::SHA256.hexdigest([store, host, port, name].join("|"))[0, 16]
      end

      def to_h
        { "role" => role, "store" => store, "fingerprint" => fingerprint }
      end
    end
  end
end
