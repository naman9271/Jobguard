require "erb"

module JobGuard
  class Badge
    COLORS = { good: "#17692f", bad: "#b3201b", open: "#855300" }.freeze
    CHARACTER_WIDTH = 6.6
    PADDING = 10

    def initialize(results)
      raise ReportError, "the report contains no results" if results.empty?

      @results = results
    end

    def message
      dates = @results.filter_map { |result| result.finished_at.to_s[/\A\d{4}-\d\d-\d\d/] }.uniq.minmax.uniq
      "#{counts} | #{backends} | #{dates.join(" to ")}"
    end

    def to_svg
      left = width("jobguard")
      right = width(message)
      title = ERB::Util.html_escape("JobGuard: #{message}. #{Passport::STATEMENT}")
      <<~SVG
        <svg xmlns="http://www.w3.org/2000/svg" width="#{left + right}" height="20" role="img" aria-label="#{title}">
        <title>#{title}</title>
        <rect width="#{left}" height="20" fill="#3b4048"/>
        <rect x="#{left}" width="#{right}" height="20" fill="#{COLORS.fetch(state)}"/>
        <g fill="#fff" font-family="Verdana,DejaVu Sans,sans-serif" font-size="11" text-anchor="middle">
        <text x="#{left / 2}" y="14">jobguard</text>
        <text x="#{left + (right / 2)}" y="14">#{ERB::Util.html_escape(message)}</text>
        </g>
        </svg>
      SVG
    end

    private

    def state
      return :bad if @results.any? { |result| result.failed? || result.infrastructure_error? }

      @results.all?(&:success?) ? :good : :open
    end

    def counts
      passed = @results.count(&:success?)
      others = (Status::ALL - [Status::PASSED]).filter_map do |status|
        count = @results.count { |result| result.status == status }
        "#{count} #{status.to_s.tr("_", " ")}" if count.positive?
      end
      ["#{passed} of #{@results.size} scenarios passed", *others].join(", ")
    end

    def backends
      @results.map { |result| Redactor.scrub(result.adapter.values_at("name", "version").compact.join(" ").tr("_", " "), limit: 60) }.uniq.sort.join(", ")
    end

    def width(text)
      ((text.length * CHARACTER_WIDTH) + PADDING).ceil
    end
  end
end
