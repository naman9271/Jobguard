module JobGuard
  class Graph
    BASES = %w[observed inferred declared].freeze
    TARGETS = { "calls" => "dependency", "uses" => "resource", "queued_on" => "queue" }.freeze

    Edge = Struct.new(:from, :to, :type, :basis, :times, keyword_init: true)

    attr_reader :edges

    def initialize(results)
      @results = results
      @edges = {}
      results.each do |result|
        add_lineage(result)
        add_dependencies(result)
        add_declarations(result)
      end
      @edges = @edges.values.freeze
    end

    def nodes
      jobs = @results.flat_map { |result| [result.job_class, *result.lineage.map { |job| job["job"] }] }
      found = jobs.compact.to_h { |name| [name, "job"] }
      edges.each do |edge|
        found[edge.from] ||= "job"
        found[edge.to] ||= TARGETS.fetch(edge.type, "job")
      end
      found.map { |name, type| { "name" => name, "type" => type } }
    end

    def cycles
      jobs = edges.reject { |edge| TARGETS.key?(edge.type) }.group_by(&:from)
      jobs.keys.select { |name| reachable(name, jobs).include?(name) }.sort
    end

    def shared
      edges.select { |edge| TARGETS.key?(edge.type) }.group_by(&:to).filter_map do |name, list|
        jobs = list.map(&:from).uniq.sort
        { "name" => name, "type" => TARGETS.fetch(list.first.type), "jobs" => jobs } if jobs.size > 1
      end
    end

    def to_h
      {
        "schema_version" => 1, "format" => "jobguard-graph", "nodes" => nodes,
        "edges" => edges.map { |edge| edge.to_h.transform_keys(&:to_s) }, "shared" => shared, "cycles" => cycles,
        "note" => "The graph only contains what the reported runs did and what scenarios declare. Other jobs may exist."
      }
    end

    def to_dot
      shapes = { "job" => "box", "dependency" => "ellipse", "resource" => "cylinder", "queue" => "cds" }
      styles = { "observed" => "solid", "inferred" => "dashed", "declared" => "dotted" }
      lines = nodes.map { |node| "  #{quote(node["name"])} [shape=#{shapes.fetch(node["type"])}];" }
      lines += edges.map { |edge| "  #{quote(edge.from)} -> #{quote(edge.to)} [label=#{quote(edge.type.tr("_", " "))}, style=#{styles.fetch(edge.basis)}];" }
      "digraph jobguard {\n  rankdir=LR;\n#{lines.join("\n")}\n}\n"
    end

    def to_text
      lines = ["#{nodes.count { |node| node["type"] == "job" }} job(s), #{edges.size} connection(s)"]
      edges.each { |edge| lines << "  #{edge.from} #{edge.type.tr("_", " ")} #{edge.to} (#{edge.basis}#{", #{edge.times} time(s)" if edge.times.positive?})" }
      shared.each { |item| lines << "  shared #{item["type"]} #{item["name"]}: #{item["jobs"].join(", ")}" }
      lines << "  cycle through #{cycles.join(", ")}" if cycles.any?
      lines << to_h["note"]
      "#{Redactor.scrub(lines.join("\n"), limit: 1_000_000)}\n"
    end

    def names(type)
      nodes.select { |node| node["type"] == type }.map { |node| node["name"] }
    end

    private

    def reachable(start, by_source)
      seen = []
      queue = by_source.fetch(start, []).map(&:to)
      while (name = queue.shift)
        next if seen.include?(name)

        seen << name
        queue.concat(by_source.fetch(name, []).map(&:to))
      end
      seen
    end

    def quote(text)
      "\"#{Redactor.scrub(text).gsub("\\") { "\\\\" }.gsub('"') { '\\"' }.tr("\r\n", "  ")}\""
    end

    def add(from, target, type, basis, count = 1)
      return if from.nil? || target.nil?

      edge = @edges[[from, target, type]] ||= Edge.new(from: from, to: target, type: type, basis: basis, times: 0)
      edge.basis = basis if BASES.index(basis) < BASES.index(edge.basis)
      edge.times += count
    end

    def add_lineage(result)
      jobs = result.lineage.to_h { |job| [job["delivery"], job["job"]] }
      result.lineage.each do |job|
        add(jobs[job["parent"]], job["job"], "enqueues", "observed") if job["parent"]
        add(job["job"], job["queue"], "queued_on", "observed") if job["queue"]
      end
    end

    def add_dependencies(result)
      events = result.timeline.to_h { |event| [event["seq"], event] }
      jobs = result.lineage.to_h { |job| [job["delivery"], job["job"]] }
      calls = result.timeline.select { |event| event["event"] == "dependency_request" }
      calls.each { |event| add(jobs[events.dig(event["cause"], "delivery")], event["name"], "calls", "inferred") }
      result.dependencies.each do |item|
        add(result.job_class, item["name"], "calls", "inferred", 0) if item["requests"].positive? && calls.none? { |event| event["cause"] }
      end
    end

    def add_declarations(result)
      definition = result.definition || {}
      add(result.job_class, definition.dig("dependency", "name"), "calls", "declared", 0) if unseen_dependency?(result)
      Array(definition.dig("workflow", "steps")).each do |step|
        Array(step["from"]).each { |parent| add(parent, step["job"], "enqueues", "declared", 0) }
        Array(step["after"]).each { |earlier| add(earlier, step["job"], "precedes", "declared", 0) }
        Array(step["uses"]).each { |resource| add(step["job"], resource, "uses", "declared", 0) }
      end
    end

    def unseen_dependency?(result)
      result.dependencies.none? { |item| item["requests"].positive? }
    end
  end
end
