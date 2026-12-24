module JobGuard
  module Commands
    class Scenarios < Base
      takes "list|validate DIRECTORY"

      private

      def add_options(options)
        options.on("--app PATH", "Application root (default: current directory)") { |value| @options[:app] = File.expand_path(value) }
      end

      def run(argv)
        action = argv.shift
        case action
        when "list" then list(argv)
        when "validate" then validate(argv)
        else usage!("scenarios needs list or validate")
        end
      end

      def list(argv)
        no_more!(argv)
        packs = Pack.all(@options[:app])
        document = {
          "schema_version" => 1, "scenarios" => JobGuard::Scenarios.all.map { |id, scenario| { "id" => id.to_s, "summary" => scenario.summary } },
          "packs" => packs.map { |pack| describe(pack) }
        }
        text = ["Scenarios"] + document["scenarios"].map { |item| "  #{item["id"].ljust(22)}#{item["summary"]}" } + ["", "Packs"]
        text += packs.map { |pack| "  #{pack.name.ljust(22)}#{pack.summary} (#{pack.scenarios.size} scenarios#{", local" unless pack.built_in?})" }
        deliver(@options[:format] == "json" ? json(document) : "#{text.join("\n")}\n")
        0
      end

      def describe(pack)
        {
          "name" => pack.name, "summary" => pack.summary, "origin" => pack.built_in? ? "jobguard" : "local", "backends" => pack.backends,
          "destructive" => pack.destructive?, "parameters" => pack.parameters, "scenarios" => pack.names
        }
      end

      def validate(argv)
        directory = argv.shift || usage!("scenarios validate needs a directory")
        no_more!(argv)
        usage!("#{directory} is not a directory") unless File.directory?(directory)
        files = Pack.files(directory).sort
        usage!("#{directory} contains no .yml files") if files.empty?
        found = files.to_h { |path| [path, problems(path)] }
        repeated_names(files, found)
        document = { "schema_version" => 1, "valid" => found.values.all?(&:empty?), "files" => found.map do |path, list|
          { "path" => path, "problems" => list }
        end }
        lines = found.flat_map { |path, list| list.empty? ? ["ok   #{path}"] : ["FAIL #{path}"] + list.map { |problem| "     #{Redactor.scrub(problem)}" } }
        deliver(@options[:format] == "json" ? json(document) : "#{lines.join("\n")}\n")
        document["valid"] ? 0 : 2
      end

      def problems(path)
        Pack.read(path).problems
      rescue DefinitionError => e
        [e.message]
      end

      def repeated_names(files, found)
        packs = files.filter_map { |path| [path, Pack.read(path).name] if found[path].empty? }
        reserved = Pack.files(Pack::BUILT_IN).to_h { |path| [Pack.read(path).name, path] }
        packs.group_by(&:last).each do |name, entries|
          taken = entries.size > 1 || (reserved.key?(name) && File.expand_path(entries.first.first) != reserved[name])
          entries.map(&:first).each { |path| found[path] << "the name #{name} is used by another pack" } if taken
        end
      end
    end
  end
end
