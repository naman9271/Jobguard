module EdgeCases
  class IterableImportJob
    include Sidekiq::IterableJob

    def build_enumerator(import_id, cursor:)
      array_enumerator((1..Import.find(import_id).total_rows).to_a, cursor: cursor)
    end

    def each_iteration(external_id, import_id)
      Import.find(import_id).imported_rows.find_or_create_by!(external_id: external_id)
      TestHooks.checkpoint(:after_row)
    end
  end
end
