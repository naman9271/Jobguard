require "jobguard/minitest"
require "jobguard/integrations/rspec"

RSpec.describe "test framework integrations" do
  def result(status, optional: false)
    JobGuard::Result.new(
      run_id: "r", name: "n", scenario: "baseline", job_class: "J", mode: "real_worker", adapter: { "name" => "x" }, status: status, optional: optional,
      duration_ms: 1, requirements: [], facts: {}, assertions: [], violations: ["it broke"], limitations: [], errors: [], deliveries: 1, attempts: 1,
      cleanup_complete: true
    )
  end

  let(:minitest) do
    Class.new do
      include Minitest::Assertions, JobGuard::MinitestAssertions

      attr_writer :assertions

      def assertions = @assertions || 0
    end.new
  end

  it "gives Minitest the same meaning as RSpec" do
    expect(minitest.assert_reliable(result(:passed))).to be_success
    expect { minitest.assert_reliable(result(:failed)) }.to raise_error(Minitest::Assertion, /it broke/)
    expect { minitest.assert_reliable(result(:unsupported, optional: true)) }.to raise_error(Minitest::Skip)
    %i[inconclusive infrastructure_error unsupported].each do |status|
      expect { minitest.assert_reliable(result(status)) }.to raise_error(JobGuard::Integrations::Minitest::ScenarioError, /\[#{status}\]/)
    end
  end

  it "shows the status and the reasons in the RSpec failure" do
    extend JobGuard::Integrations::RSpec::Matchers

    expect(result(:passed)).to be_reliable
    expect { expect(result(:inconclusive)).to be_reliable }.to raise_error(RSpec::Expectations::ExpectationNotMetError, /\[inconclusive\] n\n  - it broke/)
    expect { expect(1).to be_reliable }.to raise_error(RSpec::Expectations::ExpectationNotMetError, /got Integer/)
    expect(result(:failed).inspect).to include("failed", "it broke")
  end

  it "turns off transactional tests for the group" do
    group = Class.new { singleton_class.attr_accessor :use_transactional_tests }
    group.use_transactional_tests = true
    group.include(JobGuard::Integrations::RSpec::Group)

    expect(group.use_transactional_tests).to be(false)
  end
end
