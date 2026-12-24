require "erb"

module JobGuard
  module Reporters
    module Html
      TEMPLATE = File.expand_path("html.erb", __dir__)

      module_function

      def render(results)
        context = Context.new(results)
        ERB.new(File.read(TEMPLATE), trim_mode: "-").result(context.binding_for_template)
      end

      class Context
        def initialize(results)
          @results = results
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
