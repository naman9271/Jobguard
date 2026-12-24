module JobGuard
  module Infrastructure
    class RunLock
      FILE_NAME = "runner.lock".freeze
      BOOT_ID = "/proc/sys/kernel/random/boot_id".freeze

      def self.machine
        File.read(BOOT_ID).strip
      rescue SystemCallError
        nil
      end

      def self.held?(directory)
        File.open(File.join(directory, FILE_NAME), File::RDWR | File::NOFOLLOW) { |file| !file.flock(File::LOCK_EX | File::LOCK_NB) }
      rescue Errno::ENOENT
        false
      end

      def initialize(directory)
        @file = File.open(File.join(directory, FILE_NAME), File::RDWR | File::CREAT | File::EXCL, 0o600)
        @file.flock(File::LOCK_EX)
      end

      def release
        @file.close unless @file.closed?
      end
    end
  end
end
