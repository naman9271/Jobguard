unless defined?(JOBGUARD_COVERAGE)
  JOBGUARD_COVERAGE = ENV.fetch("JOBGUARD_COVERAGE_DIR")
  require "coverage"
  Coverage.start(lines: true, branches: true)

  at_exit do
    require "fileutils"
    require "json"
    data = Coverage.peek_result.select { |path, _| path.match?(%r{/lib/jobguard(\.rb|/)}) && !path.include?("/spec/") }
    unless data.empty?
      FileUtils.mkdir_p(JOBGUARD_COVERAGE)
      name = File.join(JOBGUARD_COVERAGE, "#{Process.pid}-#{Process.clock_gettime(Process::CLOCK_REALTIME, :nanosecond)}")
      report = data.transform_values do |file|
        arms = file[:branches].flat_map { |condition, counts| counts.map { |arm, count| [[condition[0], *condition[2..], arm[0], *arm[2..]], count] } }
        { "lines" => file[:lines], "branches" => arms }
      end
      File.write("#{name}.tmp", JSON.generate(report))
      File.rename("#{name}.tmp", "#{name}.cov")
    end
  end
end
