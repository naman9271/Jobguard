class ResumableImportJob < ApplicationJob
  def perform(import_id)
    import = Import.find(import_id)
    import.batches_from(import.next_row).each do |rows|
      import.transaction do
        rows.each { |external_id| import.imported_rows.create!(external_id: external_id) }
        import.update!(next_row: rows.last + 1)
      end
      TestHooks.checkpoint(:after_batch_commit)
    end
    import.update!(state: "done")
  end
end
