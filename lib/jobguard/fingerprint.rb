require "digest"
require "json"

module JobGuard
  module Fingerprint
    VOLATILE_SETTINGS = %w[seed artifacts_dir].freeze

    module_function

    def canonical(object)
      case object
      when Hash then "{#{object.transform_keys(&:to_s).sort_by(&:first).map { |key, value| "#{JSON.generate(key)}:#{canonical(value)}" }.join(",")}}"
      when Array then "[#{object.map { |item| canonical(item) }.join(",")}]"
      when Symbol then JSON.generate(object.to_s)
      else JSON.generate(object)
      end
    end

    def digest(object)
      Digest::SHA256.hexdigest(canonical(object))
    end

    def short(object)
      digest(object)[0, 16]
    end

    def of(definition:, configuration:, adapter:, environment:, source:, app_path:)
      {
        "definition" => short(definition),
        "configuration" => short(configuration.except(*VOLATILE_SETTINGS)),
        "environment" => short({ "adapter" => adapter, "environment" => environment }),
        "revision" => revision(app_path)
      }.merge(source_of(source, app_path))
    end

    def source_of(path, app_path)
      return { "source_path" => nil, "source_digest" => nil } unless path && File.file?(path)

      root = "#{File.realpath(app_path)}/"
      real = File.realpath(path)
      relative = real.start_with?(root) ? real.delete_prefix(root) : File.basename(real)
      { "source_path" => relative, "source_digest" => Digest::SHA256.file(real).hexdigest }
    end

    def revision(app_path)
      git = locate_git(app_path)
      return nil unless git

      head = File.read(File.join(git, "HEAD"), 200).strip
      return head if head.match?(/\A\h{40,64}\z/)

      reference = head[%r{\Aref: (refs/[\w./-]+)\z}, 1]
      return nil if reference.nil? || reference.include?("..")

      loose_reference(git, reference) || packed_reference(git, reference)
    rescue SystemCallError
      nil
    end

    def locate_git(path)
      directory = File.expand_path(path)
      loop do
        candidate = File.join(directory, ".git")
        return candidate if File.directory?(candidate)

        parent = File.dirname(directory)
        return nil if parent == directory

        directory = parent
      end
    end

    def loose_reference(git, reference)
      path = File.join(git, reference)
      File.file?(path) ? File.read(path, 100).strip[/\A\h{40,64}\z/] : nil
    end

    def packed_reference(git, reference)
      path = File.join(git, "packed-refs")
      return nil unless File.file?(path)

      File.foreach(path) { |line| return line[/\A\h{40,64}/] if line.strip.end_with?(" #{reference}") }
      nil
    end
  end
end
