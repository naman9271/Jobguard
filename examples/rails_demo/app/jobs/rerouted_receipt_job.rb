class ReroutedReceiptJob < PrematureReceiptJob
  before_enqueue { |job| job.queue_name = "rerouted" }
end
