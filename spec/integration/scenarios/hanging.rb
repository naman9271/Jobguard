JobGuard.define("held") do
  order = Order.create!(amount_cents: 1)
  JobGuard.scenario(:worker_interrupt).job(SafePaymentJob, order.id).fault(:terminate_worker, checkpoint: :after_charge)
          .expect("probe that never returns", equals: 1) { File.write(ENV.fetch("PROBE_MARKER"), "x") && sleep }
end
