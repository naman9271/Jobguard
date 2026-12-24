require "json"

root = File.expand_path("..", __dir__)
directory = ENV.fetch("JOBGUARD_COVERAGE_DIR")
minimum = { "lines" => ENV.fetch("MINIMUM_LINES", "95").to_f, "branches" => ENV.fetch("MINIMUM_BRANCHES", "90").to_f }
files = Dir[File.join(directory, "**/*.cov")]
abort "no coverage data in #{directory}" if files.empty?

found = { "lines" => Hash.new { |hash, key| hash[key] = {} }, "branches" => Hash.new { |hash, key| hash[key] = {} } }
files.each do |file|
  JSON.parse(File.read(file)).each do |path, data|
    name = path[%r{lib/jobguard(\.rb|/.*)}]
    data["lines"].each_with_index { |count, index| found["lines"][name][index + 1] = found["lines"][name].fetch(index + 1, 0) + count if count }
    data["branches"].each { |key, count| found["branches"][name][key] = found["branches"][name].fetch(key, 0) + count }
  end
end

unseen = Dir.chdir(root) { Dir["lib/jobguard.rb", "lib/jobguard/**/*.rb"] } - found["lines"].keys
puts "#{files.size} processes, worker processes included"
puts "never loaded: #{unseen.join(", ")}" if unseen.any?
low = minimum.reject do |kind, limit|
  counts = found[kind].values.flat_map(&:values)
  share = counts.empty? ? 0.0 : 100.0 * counts.count(&:positive?) / counts.size
  puts "#{kind}: #{counts.count(&:positive?)} of #{counts.size}, #{share.round(2)}% (at least #{limit.round}%)"
  share >= limit
end
if ENV["DETAILS"]
  found["lines"].sort.each do |name, lines|
    missed = lines.select { |_, count| count.zero? }.keys
    arms = found["branches"][name].select { |_, count| count.zero? }.keys.map { |key| "#{key[1]}:#{key[5]}@#{key[6]}" }
    puts "#{name} lines #{missed.join(",")} branches #{arms.join(" ")}" if missed.any? || arms.any?
  end
end
abort "coverage is below the limit" if low.any? || unseen.any?
