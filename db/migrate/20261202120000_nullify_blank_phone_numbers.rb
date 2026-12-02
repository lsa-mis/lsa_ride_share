class NullifyBlankPhoneNumbers < ActiveRecord::Migration[8.1]
  # phone_number is encrypted, so blank values are stored as ciphertext and
  # cannot be detected in SQL. Decrypt each record in Ruby and set blanks to NULL.
  class MigrationStudent < ActiveRecord::Base
    self.table_name = "students"
    encrypts :phone_number
  end

  class MigrationManager < ActiveRecord::Base
    self.table_name = "managers"
    encrypts :phone_number
  end

  def up
    [MigrationStudent, MigrationManager].each do |model|
      model.where.not(phone_number: nil).find_each do |record|
        record.update_column(:phone_number, nil) if record.phone_number.blank?
      end
    end
  end

  def down
    # irreversible data cleanup; nothing to restore
  end
end
