module JobGuard
  module Infrastructure
    module QueryCache
      module_function

      def clear
        return unless defined?(::ActiveRecord::Base) && ::ActiveRecord::Base.respond_to?(:clear_query_caches_for_current_thread)

        ::ActiveRecord::Base.clear_query_caches_for_current_thread
      end
    end
  end
end
