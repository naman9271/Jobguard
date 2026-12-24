require "jobguard/adapter_contract"

RSpec.describe "adapter contract", :jobguard do
  let(:adapter_name) { JobGuard.configuration.adapter }
  let(:job) { [SafePaymentJob, [DemoFixtures.order.id]] }

  include_examples "a JobGuard adapter"
end
