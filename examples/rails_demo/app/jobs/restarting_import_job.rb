class RestartingImportJob < ApplicationJob
  def perform(import_id)
    import = Import.find(import_id)
    import.batches_from(1).each do |rows|
      import.transaction { rows.each { |external_id| import.imported_rows.create!(external_id: external_id) } }
      TestHooks.checkpoint(:after_batch_commit)
    end
    import.update!(state: "done")
  end
end
