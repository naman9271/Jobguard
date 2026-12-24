class ProviderRecord < ActiveRecord::Base
  self.abstract_class = true

  connects_to database: { writing: :provider }
end
