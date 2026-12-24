require "erb"

module JobGuard
  module Reporters
    module Html
      TEMPLATE = File.expand_path("html.erb", __dir__)

      module_function

      def render(results, drift: nil, matrix: nil)
        context = Context.new(results, drift: drift, matrix: matrix)
        ERB.new(File.read(TEMPLATE), trim_mode: "-").result(context.binding_for_template)
      end

      Lanes = Data.define(:rows, :from, :to) do
        def x(milliseconds)
          (Context::LABEL_WIDTH + ((milliseconds - from).fdiv(to - from) * Context::LANE_WIDTH)).round(1)
        end

        def height
          (rows.size * Context::LANE_HEIGHT) + 6
        end

        def width
          Context::LABEL_WIDTH + Context::LANE_WIDTH + 12
        end

        def bars
          rows.each_with_index.map do |(attempt, events), index|
            ending = events.find { |event| Context::ENDINGS.include?(event["event"]) }
            first = events.map { |event| event["at_ms"] }.min
            last = ending ? ending["at_ms"] : to
            {
              "label" => ["delivery #{events.filter_map { |event| event["delivery"] }.first || "?"}", "attempt #{attempt}"].join(", "),
              "top" => index * Context::LANE_HEIGHT, "left" => x(first), "width" => [x(last) - x(first), 3].max,
              "state" => ending ? ending["event"].delete_prefix("attempt_") : "open", "marks" => marks(events)
            }
          end
        end

        def marks(events)
          events.select { |event| Context::MARKS.include?(event["event"]) }.map { |event| { "x" => x(event["at_ms"]), "event" => event["event"].tr("_", " ") } }
        end
      end

      class Context
        LANE_WIDTH = 720
        LANE_HEIGHT = 22
        LABEL_WIDTH = 170
        ENDINGS = %w[attempt_finished attempt_failed attempt_interrupted].freeze
        MARKS = %w[fault_triggered retry_observed retry_stopped job_discarded child_enqueued worker_killed worker_signaled].freeze

        def initialize(results, drift:, matrix:)
          @results = results
          @drift = drift
          @matrix = matrix
          @graph = Graph.new(results)
          @document = Json.document(results)
        end

        def binding_for_template
          binding
        end

        def h(value)
          ERB::Util.html_escape(value.to_s)
        end

        def label(result)
          Text::LABELS.fetch(result.status)
        end

        def details(event)
          hidden = Commands::Timeline::HIDDEN
          event.except(*hidden).map { |key, value| "#{key.tr("_", " ")}: #{value}" }.join(", ")
        end

        def cause(event)
          return "" unless event["cause"]

          "after ##{event["cause"]}#{" (inferred)" if event["link"] == "inferred"}"
        end

        def lanes(timeline)
          rows = timeline.select { |event| event["attempt"] }.group_by { |event| event["attempt"] }
          return if rows.empty?

          times = timeline.map { |event| event["at_ms"] }
          Lanes.new(rows: rows.sort, from: times.min, to: [times.max, times.min + 1].max)
        end

        def display(value)
          case value
          when Hash then value.compact.map { |key, item| "#{key}: #{item}" }.join(", ")
          when nil then "—"
          else value.to_s
          end
        end
      end
    end
  end
end
