module JobGuard
  module Children
    Child = Data.define(:ordinal, :id, :backend_id, :job_class, :queue, :parent_id, :scheduled, :index)

    module_function

    def list(events, deliveries)
      withdrawn = events.select { |event| event.type == "child_withdrawn" }.to_h { |event| [event["delivery_id"], true] }
      events = events.reject { |event| event.type == "child_enqueued" && withdrawn.key?(event["delivery_id"]) }
      known = deliveries.to_h { |handle| [handle.id, true] }
      events.filter_map do |event|
        next unless event.type == "child_enqueued" && !known.key?(event["delivery_id"])

        known[event["delivery_id"]] = true
        build(event, known.size)
      end
    end

    def build(event, ordinal)
      Child.new(
        ordinal: ordinal, id: event["delivery_id"], backend_id: event["backend_id"], job_class: event["job_class"], queue: event["queue"],
        parent_id: event["parent_delivery_id"], scheduled: event["scheduled"] ? true : false, index: event.index
      )
    end

    def strangers(events, deliveries)
      known = (deliveries + list(events, deliveries)).to_h { |job| [job.id, true] }
      events.select { |event| event.type == "attempt_started" && event["within"].nil? && !known.key?(event["delivery_id"]) }
    end
  end
end
