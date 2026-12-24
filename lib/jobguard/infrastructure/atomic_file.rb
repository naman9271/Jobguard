require "fileutils"
require "securerandom"

module JobGuard
  module Infrastructure
    module AtomicFile
      def self.write(path, content)
        directory = File.dirname(path)
        FileUtils.mkdir_p(directory)
        temporary = File.join(directory, ".#{File.basename(path)}.#{SecureRandom.hex(6)}.tmp")
        File.open(temporary, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
          file.write(content)
          file.flush
          file.fsync
        end
        File.rename(temporary, path)
        path
      ensure
        FileUtils.rm_f(temporary) if temporary
      end
    end
  end
end
