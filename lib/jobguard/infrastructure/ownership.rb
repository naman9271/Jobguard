module JobGuard
  module Infrastructure
    module Ownership
      MARKER_PREFIX = "jobguard:owned:v1:".freeze
      REDIS_KEY = "jobguard:owner".freeze

      module_function

      def marker_for(owner)
        "#{MARKER_PREFIX}#{owner}"
      end

      def verify!(resource, owner)
        found = resource.read_marker
        return if found == marker_for(owner)

        if found.to_s.start_with?(MARKER_PREFIX)
          raise OwnershipError, "#{resource.description} is claimed by another owner; give every project its own disposable services"
        end

        raise OwnershipError,
              "#{resource.description} has no JobGuard ownership marker. If it is a disposable test service, recreate it empty " \
              "and run `jobguard claim`"
      end

      def claim!(resource, owner)
        found = resource.read_marker
        return :already_claimed if found == marker_for(owner)
        raise OwnershipError, "#{resource.description} is already claimed by another owner" if found.to_s.start_with?(MARKER_PREFIX)

        unless resource.empty?
          raise OwnershipError,
                "#{resource.description} already contains data, so it cannot be claimed as disposable. Recreate it empty and claim it again"
        end

        resource.write_marker(marker_for(owner))
        :claimed
      end
    end
  end
end
