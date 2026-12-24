Rails.application.configure do
  config.enable_reloading = false
  config.active_support.deprecation = :stderr
  config.active_record.maintain_test_schema = false
end
