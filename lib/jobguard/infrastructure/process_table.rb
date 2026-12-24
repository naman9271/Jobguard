module JobGuard
  module Infrastructure
    module ProcessTable
      module_function

      def linux?
        File.directory?("/proc/self")
      end

      def group_members(pgid)
        return proc_members(pgid) if linux?

        Process.kill(0, -pgid)
        [pgid]
      rescue Errno::ESRCH
        []
      rescue Errno::EPERM
        [pgid]
      end

      def group_of(pid)
        Process.getpgid(pid)
      rescue Errno::ESRCH
        nil
      end

      def running?(pid)
        return stat(pid).then { |entry| !entry.nil? && entry[:state] != "Z" } if linux?

        Process.kill(0, pid)
        true
      rescue Errno::ESRCH
        false
      rescue Errno::EPERM
        true
      end

      def environment_includes?(pid, name, value)
        return false unless linux?

        File.binread("/proc/#{Integer(pid)}/environ").split("\0").include?("#{name}=#{value}")
      rescue SystemCallError, ArgumentError
        false
      end

      def with_environment(name, value)
        return [] unless linux?

        pids.select { |pid| environment_includes?(pid, name, value) && running?(pid) }
      end

      def holding(path)
        return [] unless linux?

        pids.select { |pid| holds?(pid, path) && running?(pid) }
      end

      def holds?(pid, path)
        descriptors = "/proc/#{Integer(pid)}/fd"
        Dir.children(descriptors).any? { |number| same_target?(File.join(descriptors, number), path) }
      rescue SystemCallError
        false
      end

      def same_target?(descriptor, path)
        File.readlink(descriptor) == path
      rescue SystemCallError
        false
      end

      def proc_members(pgid)
        pids.select do |pid|
          entry = stat(pid)
          entry && entry[:pgid] == pgid && entry[:state] != "Z"
        end
      end

      def pids
        Dir.children("/proc").grep(/\A\d+\z/).map(&:to_i)
      end

      def stat(pid)
        content = File.binread("/proc/#{Integer(pid)}/stat")
        fields = content[(content.rindex(")") + 2)..].split
        { state: fields[0], pgid: fields[2].to_i }
      rescue SystemCallError
        nil
      end
    end
  end
end
