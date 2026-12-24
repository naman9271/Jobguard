module JobGuard
  class Impact
    def initialize(results, name)
      @results = results
      @graph = Graph.new(results)
      @name = name
      node = @graph.nodes.find { |item| item["name"] == name }
      raise ConfigurationError, "#{name.inspect} is not in the report; known: #{known}" unless node

      @type = node["type"]
    end

    def direct
      return [{ "job" => @name, "basis" => "observed" }] if @type == "job"

      @graph.edges.select { |edge| edge.to == @name && Graph::TARGETS.key?(edge.type) }.map { |edge| { "job" => edge.from, "basis" => edge.basis } }
    end

    def transitive
      found = direct.to_h { |item| [item["job"], { "path" => [item["job"]], "basis" => item["basis"] }] }
      queue = found.keys
      while (name = queue.shift)
        downstream(name).each do |edge|
          next if found.key?(edge.to)

          found[edge.to] = { "path" => found[name]["path"] + [edge.to], "basis" => weakest(found[name]["basis"], edge.basis) }
          queue << edge.to
        end
      end
      found.except(*direct.map { |item| item["job"] }).map { |job, details| { "job" => job }.merge(details) }
    end

    def consequences
      jobs = (direct + transitive).map { |item| item["job"] }
      involved = @results.select { |result| relevant?(result) }
      involved.flat_map { |result| missing(result, jobs) + duplicates(result) + incomplete(result) }.uniq
    end

    def to_h
      {
        "schema_version" => 1, "format" => "jobguard-impact", "name" => @name, "type" => @type, "direct" => direct, "transitive" => transitive,
        "consequences" => consequences, "cycles" => @graph.cycles, "note" => "Only jobs that appear in the report are considered."
      }
    end

    def to_text
      lines = ["#{@name} (#{@type})", "Directly affected:"]
      lines.concat(listed(direct) { |item| "#{item["job"]} (#{item["basis"]})" })
      lines << "Affected through other jobs:"
      lines.concat(listed(transitive) { |item| "#{item["path"].join(" -> ")} (#{item["basis"]})" })
      lines << "Seen in the reported runs:"
      lines.concat(listed(consequences) { |item| "#{item["scenario"]}: #{item["detail"]}" })
      lines << to_h["note"]
      "#{Redactor.scrub(lines.join("\n"), limit: 1_000_000)}\n"
    end

    private

    def known
      names = Graph::TARGETS.values.flat_map { |type| @graph.names(type) } + @graph.names("job")
      names.empty? ? "nothing" : names.join(", ")
    end

    def listed(items, &)
      items.empty? ? ["  none"] : items.map(&).map { |line| "  #{line}" }
    end

    def downstream(name)
      @graph.edges.select { |edge| edge.from == name && !Graph::TARGETS.key?(edge.type) }
    end

    def weakest(*bases)
      bases.max_by { |basis| Graph::BASES.index(basis) }
    end

    def relevant?(result)
      return result.dependencies.any? { |item| item["name"] == @name && item["failed"].positive? } if @type == "dependency"

      result.job_class == @name || result.lineage.any? { |job| [job["job"], job["queue"]].include?(@name) }
    end

    def consequence(result, kind, detail)
      { "scenario" => result.name, "kind" => kind, "detail" => detail }
    end

    def missing(result, jobs)
      steps(result).select { |step| jobs.include?(step["job"]) && step["observed"] < step["expected"] && !step["optional"] }.map do |step|
        consequence(result, "missing_execution", "#{step["job"]} ran #{step["observed"]} of #{step["expected"]} time(s)")
      end
    end

    def duplicates(result)
      extra = steps(result).select { |step| step["observed"] > step["expected"] }.map do |step|
        consequence(result, "duplicate_execution", "#{step["job"]} was enqueued #{step["observed"]} time(s), expected #{step["expected"]}")
      end
      count = result.idempotency&.fetch("duplicates", nil).to_i
      count.positive? ? extra + [consequence(result, "duplicate_effects", "#{count} duplicate #{result.idempotency["kind"]} effect(s)")] : extra
    end

    def incomplete(result)
      failed = steps(result).select { |step| (step["outcomes"].keys - %w[completed]).any? }
      jobs = failed.map { |step| consequence(result, "incomplete", "#{step["job"]} ended as #{(step["outcomes"].keys - %w[completed]).join(", ")}") }
      return jobs unless %w[failed discarded lost missing].include?(result.job_outcome.to_s)

      jobs + [consequence(result, "incomplete", "#{result.job_class} ended as #{result.job_outcome}")]
    end

    def steps(result)
      result.workflow ? result.workflow.fetch("steps", []) : []
    end
  end
end
