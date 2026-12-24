require "json"
require "time"

module JobGuard
  module Infrastructure
    class ResourceManifest
      FILE_NAME = "manifest.json".freeze
      WORKER_HANDLE = "workers.lock".freeze

      Resource = Struct.new(:type, :id, :created_at, :released_at, :teardown, keyword_init: true) do
        def released?
          !released_at.nil?
        end
      end

      attr_reader :path, :run_id

      def initialize(path, run_id:, adapter: nil)
        @path = path
        @run_id = run_id
        @adapter = adapter
        @resources = []
        persist
      end

      def register(type, id, &teardown)
        raise OwnershipError, "#{type} #{id} is already registered" if find(type, id)

        resource = Resource.new(type: type.to_s, id: id.to_s, created_at: Time.now.utc.iso8601(6), teardown: teardown)
        @resources << resource
        persist
        resource
      end

      def owned?(type, id)
        !find(type, id).nil?
      end

      def outstanding
        @resources.reject(&:released?)
      end

      def release(resource)
        raise OwnershipError, "#{resource.type} #{resource.id} does not belong to run #{run_id}" unless @resources.include?(resource)

        resource.teardown&.call
        resource.released_at = Time.now.utc.iso8601(6)
        persist
      end

      def release_all
        outstanding.reverse.filter_map do |resource|
          release(resource)
          nil
        rescue StandardError => e
          CleanupError.new("could not release #{resource.type} #{resource.id}: #{e.class}: #{Redactor.scrub(e.message, limit: 200)}")
        end
      end

      def to_h
        {
          "run_id" => run_id,
          "runner_pid" => Process.pid,
          "machine" => RunLock.machine,
          "adapter" => @adapter&.to_s,
          "resources" => @resources.map do |resource|
            { "type" => resource.type, "id" => resource.id, "created_at" => resource.created_at, "released_at" => resource.released_at }
          end
        }
      end

      private

      def find(type, id)
        @resources.find { |resource| resource.type == type.to_s && resource.id == id.to_s }
      end

      def persist
        AtomicFile.write(path, JSON.pretty_generate(to_h))
      end
    end
  end
end
