require File.join(Rails.root, "spec/jobguard/fixtures")

module SlowCommit
  def append(type, **)
    sleep(1.5) if type == "transaction_committed"
    super
  end
end

JobGuard::Infrastructure::EventJournal.prepend(SlowCommit)

JobGuard.define("job starts right after the commit") do
  order = DemoFixtures.order
  JobGuard.scenario(:transaction_commit)
          .transaction { order.update!(state: "paid") }
          .job(DeferredReceiptJob, order.id)
          .expect("receipts", equals: 1) { order.receipts.count }
end
